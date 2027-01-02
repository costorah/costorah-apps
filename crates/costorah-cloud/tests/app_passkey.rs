//! The Android app's passkey steps (docs/ANDROID_PASSKEYS.md), with the app and the browser as two separate clients:
//! each has its own cookies, and the app learns only what comes back in the return address.

use aineb_core::cloudproto::{self, b64, PolicyPayload, Signed};
use aineb_core::passkey::{self, ApproverKey, Assertion};
use axum::body::Body;
use axum::http::{Request, StatusCode};
use costorah_cloud::{beta, mail::Mailer, router, AppState, Config};
use ed25519_dalek::SigningKey;
use http_body_util::BodyExt;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::sync::Arc;
use tower::ServiceExt;
use url::Url;
use webauthn_authenticator_rs::softpasskey::SoftPasskey;
use webauthn_authenticator_rs::WebauthnAuthenticator;

const ORIGIN: &str = "https://app.costorah.example";
const RP: &str = "app.costorah.example";
const RETURN: &str = "https://app.costorah.example/app/return";
const KHAN: &str = "khan@example.com";
const SECRET: &str = "the-app-keeps-this-32-byte-secret-to-itself";

type Key = WebauthnAuthenticator<SoftPasskey>;

fn soft() -> Key {
    WebauthnAuthenticator::new(SoftPasskey::new(true))
}

fn cloud(certs: bool, signup: beta::Signup) -> (Arc<AppState>, Mailer) {
    let mailer = Mailer::memory();
    let cfg = Config { origin: Url::parse(ORIGIN).unwrap(), db_path: ":memory:".into(), key_path: None, mail_from: "x@example.com".into(), new_key: false };
    let certs = if certs { vec![["AB"; 32].join(":")] } else { vec![] };
    (Arc::new(AppState::new(cfg, mailer.clone()).unwrap().with_signup(signup).with_android_certs(certs)), mailer)
}

struct Client {
    st: Arc<AppState>,
    cookie: Option<String>,
    origin: &'static str,
}

impl Client {
    fn new(st: &Arc<AppState>) -> Client {
        Client { st: st.clone(), cookie: None, origin: ORIGIN }
    }

    async fn send(&mut self, method: &str, path: &str, body: String, extra: &[(&str, String)]) -> (StatusCode, Value) {
        let mut b = Request::builder().method(method).uri(path).header("origin", self.origin).header("content-type", "application/json");
        if let Some(c) = &self.cookie {
            b = b.header("cookie", c);
        }
        for (k, v) in extra {
            b = b.header(*k, v);
        }
        let res = router(self.st.clone()).oneshot(b.body(Body::from(body)).unwrap()).await.unwrap();
        let status = res.status();
        if let Some(c) = res.headers().get("set-cookie") {
            self.cookie = Some(c.to_str().unwrap().split(';').next().unwrap().into());
        }
        let bytes = res.into_body().collect().await.unwrap().to_bytes();
        (status, serde_json::from_slice(&bytes).unwrap_or(Value::Null))
    }

    async fn post(&mut self, path: &str, body: Value) -> (StatusCode, Value) {
        self.send("POST", path, body.to_string(), &[]).await
    }

    async fn get(&mut self, path: &str) -> (StatusCode, Value) {
        self.send("GET", path, String::new(), &[]).await
    }

    /// The app starts a step.
    async fn start(&mut self, mut ask: Value) -> (StatusCode, Value) {
        ask["secret_hash"] = json!(b64(&Sha256::digest(SECRET.as_bytes())));
        self.post("/v1/app/start", ask).await
    }

    async fn finish(&mut self, ceremony: &str, code: &str, secret: &str) -> (StatusCode, Value) {
        self.post("/v1/app/finish", json!({ "ceremony": ceremony, "code": code, "secret": secret })).await
    }
}

/// What the page's script does with the options it got.
fn sign(key: &mut Key, page: &Value) -> Vec<Value> {
    let origin = Url::parse(ORIGIN).unwrap();
    let one = |o: &Value| match o["publicKey"].get("user") {
        Some(_) => serde_json::to_value(key.do_registration(origin.clone(), serde_json::from_value(o.clone()).unwrap()).unwrap()).unwrap(),
        None => serde_json::to_value(key.do_authentication(origin.clone(), serde_json::from_value(o.clone()).unwrap()).unwrap()).unwrap(),
    };
    page["options"].as_array().unwrap().iter().map(one).collect()
}

/// The page, start to end, in a browser of its own. Returns what it showed and the one-time code.
async fn page(st: &Arc<AppState>, key: &mut Key, id: &str) -> (Value, String) {
    let mut browser = Client::new(st);
    let (s, p) = browser.post("/v1/app/page", json!({ "ceremony": id })).await;
    assert_eq!(s, StatusCode::OK, "{p}");
    let answers = sign(key, &p);
    let (s, v) = browser.post("/v1/app/page/done", json!({ "ceremony": id, "credentials": answers })).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert!(browser.cookie.is_none(), "the browser is not signed in");
    assert_eq!(v.as_object().unwrap().len(), 1);
    (p, code_in(&v))
}

/// The return address holds the one-time code and nothing else.
fn code_in(done: &Value) -> String {
    let u = Url::parse(done["return_to"].as_str().unwrap()).unwrap();
    assert_eq!(format!("{}{}", u.origin().ascii_serialization(), u.path()), RETURN);
    let q: Vec<_> = u.query_pairs().collect();
    assert_eq!((q.len(), q[0].0.as_ref(), u.fragment()), (1, "code", None));
    q[0].1.to_string()
}

fn id_of(started: &Value) -> String {
    let id = started["ceremony"].as_str().unwrap().to_string();
    assert_eq!(started["url"], format!("{ORIGIN}/app/passkey#{id}"));
    id
}

async fn run(app: &mut Client, key: &mut Key, ask: Value) -> (Value, StatusCode, Value) {
    let (s, v) = app.start(ask).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let id = id_of(&v);
    let (p, code) = page(&app.st.clone(), key, &id).await;
    let (s, v) = app.finish(&id, &code, SECRET).await;
    (p, s, v)
}

fn mailed_code(m: &Mailer, to: &str) -> String {
    m.last_to(to).unwrap().split_whitespace().find(|w| w.len() == 6 && w.bytes().all(|c| c.is_ascii_digit())).unwrap().into()
}

async fn sign_up(app: &mut Client, mailer: &Mailer, email: &str) -> (Key, Value) {
    let mut key = soft();
    assert_eq!(app.post("/v1/signup/email", json!({ "email": email })).await.0, StatusCode::OK);
    let (p, s, v) = run(app, &mut key, json!({ "purpose": "sign_up", "email": email, "code": mailed_code(mailer, email), "name": "Pixel" })).await;
    assert_eq!((s, &p["purpose"], &p["email"]), (StatusCode::OK, &json!("sign_up"), &json!(email)), "{v}");
    (key, v)
}

struct Laptop {
    key: SigningKey,
    id: String,
    n: u32,
}

impl Laptop {
    async fn join(app: &mut Client, seed: u8, name: &str) -> Laptop {
        let key = SigningKey::from_bytes(&[seed; 32]);
        let pk = b64(&key.verifying_key().to_bytes());
        let proof = cloudproto::sign_b64(&key, &cloudproto::code_message(&pk, name, "linux"));
        let (_, c) = app.post("/v1/device/code", json!({ "public_key": pk, "name": name, "platform": "linux", "proof": proof })).await;
        assert_eq!(app.post("/v1/device/approve", json!({ "user_code": c["user_code"], "approve": true })).await.0, StatusCode::OK);
        let dc = c["device_code"].as_str().unwrap();
        let (s, v) = app.post("/v1/device/token", json!({ "device_code": dc, "proof": cloudproto::sign_b64(&key, &cloudproto::token_message(dc)) })).await;
        assert_eq!(s, StatusCode::OK, "{v}");
        Laptop { key, id: v["device_id"].as_str().unwrap().into(), n: 0 }
    }

    async fn call(&mut self, st: &Arc<AppState>, method: &str, path: &str, body: Option<Value>) -> Value {
        self.n += 1;
        let body = body.map(|b| b.to_string()).unwrap_or_default();
        let h = cloudproto::sign_request(&self.key, &self.id, method, path, body.as_bytes(), costorah_cloud::now(), &format!("{:032x}", self.n));
        let (s, v) = Client::new(st).send(method, path, body, &h).await;
        assert_eq!(s, StatusCode::OK, "{v}");
        v
    }

    /// The passkeys the signed policy brings to the laptop.
    async fn approvers(&mut self, st: &Arc<AppState>) -> Vec<ApproverKey> {
        let sp: Signed = serde_json::from_value(self.call(st, "GET", "/v1/device/policy", None).await).unwrap();
        serde_json::from_slice::<PolicyPayload>(&sp.open(&st.server_pubkey(), "policy").unwrap()).unwrap().approvers
    }

    async fn ask(&mut self, st: &Arc<AppState>, id: &str, summary: &str) {
        self.call(st, "POST", "/v1/device/approvals", Some(json!({ "id": id, "tool": "Bash", "summary": summary, "action_hash": "ab".repeat(32), "expires_in": 60 }))).await;
    }
}

const REQ: &str = "req_aaaaaaaaaaaaaaaa";

/// An account made in the app, with one laptop.
async fn account() -> (Arc<AppState>, Mailer, Client, Key, Laptop) {
    let (st, mailer) = cloud(true, beta::Signup::Open);
    let mut app = Client::new(&st);
    let (key, _) = sign_up(&mut app, &mailer, KHAN).await;
    let laptop = Laptop::join(&mut app, 11, "work laptop").await;
    (st, mailer, app, key, laptop)
}

fn no_secrets(page: &Value, secrets: &[&str]) {
    for s in secrets {
        assert!(!page.to_string().contains(s), "{s} is in {page}");
    }
}

#[tokio::test]
async fn sign_up_sign_in_recover_and_add_a_passkey() {
    let (st, mailer) = cloud(true, beta::Signup::Open);
    let mut app = Client::new(&st);
    let (mut key, v) = sign_up(&mut app, &mailer, KHAN).await;
    let codes: Vec<String> = serde_json::from_value(v["recovery_codes"].clone()).unwrap();
    assert_eq!(codes.len(), 10, "shown once, in the app");
    assert_eq!(app.get("/v1/me").await.1["passkeys"][0]["name"], "Pixel");

    let mut other_phone = Client::new(&st);
    let (p, s, v) = run(&mut other_phone, &mut key, json!({ "purpose": "sign_in", "email": " Khan@Example.com " })).await;
    assert_eq!((s, &p["purpose"], &p["email"], &v["email"]), (StatusCode::OK, &json!("sign_in"), &json!(KHAN), &json!(KHAN)), "{v}");
    assert_eq!(other_phone.get("/v1/me").await.0, StatusCode::OK);
    assert_eq!(app.get("/v1/me").await.1["sessions"], 2);

    let mut second = soft();
    let (p, s, v) = run(&mut app, &mut second, json!({ "purpose": "add_passkey", "name": "Tablet" })).await;
    assert_eq!((s, &p["purpose"]), (StatusCode::OK, &json!("add_passkey")), "{v}");
    assert!(mailer.last_to(KHAN).unwrap().contains("\"Tablet\" was just added"));
    assert_eq!(app.get("/v1/me").await.1["passkeys"].as_array().unwrap().len(), 2);

    // recovery: a new passkey in place of both, and everyone else is signed out
    let mut fresh = Client::new(&st);
    assert_eq!(fresh.post("/v1/recover/start", json!({ "email": KHAN })).await.0, StatusCode::OK);
    let mail = mailed_code(&mailer, KHAN);
    let (p, s, v) = run(&mut fresh, &mut soft(), json!({ "purpose": "recover", "email": KHAN, "code": mail, "recovery_code": codes[0], "name": "New phone", "keep_passkeys": false })).await;
    assert_eq!((s, &p["show"]["keep_passkeys"], &v["passkeys_removed"], &v["codes_left"]), (StatusCode::OK, &json!(false), &json!(2), &json!(9)), "{v}");
    no_secrets(&p, &[&codes[0]]);
    assert_eq!(app.get("/v1/me").await.0, StatusCode::UNAUTHORIZED);
    assert_eq!(fresh.get("/v1/me").await.1["passkeys"].as_array().unwrap().len(), 1);
}

#[tokio::test]
async fn an_approval_is_what_the_laptop_checks() {
    let (st, _, mut app, mut key, mut laptop) = account().await;
    let approvers = laptop.approvers(&st).await;
    laptop.ask(&st, REQ, "git push --force").await;
    let challenge = passkey::approval_challenge(&laptop.id, REQ, &"ab".repeat(32), "approve");

    // the page shows the server's record, and a challenge or text sent along changes nothing
    let (p, s, v) = run(&mut app, &mut key, json!({ "purpose": "approve", "id": REQ, "challenge": "AAAA", "summary": "ls", "options": [] })).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(p["show"], json!({ "device": "work laptop", "tool": "Bash", "summary": "git push --force" }));
    assert_eq!(p["options"][0]["publicKey"]["challenge"], b64(&challenge));

    let got = laptop.call(&st, "GET", &format!("/v1/device/approvals/{REQ}?wait=0"), None).await;
    assert_eq!(got["status"], "approved");
    let a: Assertion = serde_json::from_value(got["assertion"].clone()).unwrap();
    passkey::verify(&approvers, RP, ORIGIN, &challenge, &a).unwrap();

    // answered: it cannot be started again, and an unknown one cannot be started at all
    assert_eq!(app.start(json!({ "purpose": "approve", "id": REQ })).await.0, StatusCode::CONFLICT);
    assert_eq!(app.start(json!({ "purpose": "approve", "id": "req_zzzzzzzzzzzzzzzz" })).await.0, StatusCode::NOT_FOUND);
    // a request cancelled while the page is open is not approved
    let second = "req_bbbbbbbbbbbbbbbb";
    laptop.ask(&st, second, "make deploy").await;
    let (_, v) = app.start(json!({ "purpose": "approve", "id": second })).await;
    let id = id_of(&v);
    assert!(v["expires_in"].as_i64().unwrap() <= 60, "no longer than the request itself");
    let (_, code) = page(&st, &mut key, &id).await;
    laptop.call(&st, "POST", &format!("/v1/device/approvals/{second}/cancel"), None).await;
    assert_eq!(app.finish(&id, &code, SECRET).await.0, StatusCode::CONFLICT);
}

#[tokio::test]
async fn files_come_back_on_two_laptops_and_agents_come_back_on() {
    let (st, _, mut app, mut key, mut one) = account().await;
    let mut two = Laptop::join(&mut app, 12, "home laptop").await;
    let approvers = one.approvers(&st).await;
    let (a, b, c) = ("a".repeat(64), "b".repeat(64), "c".repeat(64));
    let file = |o: &str, f: &str| json!({ "offer": o, "file": f, "project": "shop", "agent": "cursor", "ts": 1 });
    one.call(&st, "POST", "/v1/device/undo", Some(json!({ "files": [file(&a, "a.txt"), file(&b, "b.txt")] }))).await;
    two.call(&st, "POST", "/v1/device/undo", Some(json!({ "files": [file(&c, "c.txt")] }))).await;

    // a file of another laptop, or none
    for bad in [json!([]), json!([{ "device_id": one.id, "offers": [] }]), json!([{ "device_id": one.id, "offers": [c] }])] {
        assert!(app.start(json!({ "purpose": "put_back", "laptops": bad })).await.0.is_client_error());
    }
    let ask = json!({ "purpose": "put_back", "laptops": [{ "device_id": one.id, "offers": [b, a, a] }, { "device_id": two.id, "offers": [c] }] });
    let (p, s, v) = run(&mut app, &mut key, ask).await;
    assert_eq!((s, &v["ok"], &v["asked"]), (StatusCode::OK, &json!(true), &json!(3)), "{v}");
    assert_eq!(p["options"].as_array().unwrap().len(), 2, "one signature for each laptop");
    let mut names: Vec<&str> = p["show"]["files"].as_array().unwrap().iter().map(|f| f["file"].as_str().unwrap()).collect();
    names.sort();
    assert_eq!(names, ["a.txt", "b.txt", "c.txt"]);
    for (l, offers) in [(&mut one, vec![a.clone(), b.clone()]), (&mut two, vec![c.clone()])] {
        let u = l.call(&st, "GET", "/v1/device/events?kill=0&policy=999&undo=1&wait=0", None).await["undo"][0].clone();
        assert_eq!(u["offers"], json!(offers));
        let sig: Assertion = serde_json::from_value(u["assertion"].clone()).unwrap();
        passkey::verify(&approvers, RP, ORIGIN, &passkey::undo_challenge(&l.id, u["asked_at"].as_i64().unwrap(), &offers), &sig).unwrap();
    }

    // the kill switch: only off needs this, and only while it is on
    assert_eq!(app.start(json!({ "purpose": "kill_off" })).await.0, StatusCode::CONFLICT);
    assert_eq!(app.post("/v1/kill", json!({ "on": true })).await.0, StatusCode::OK);
    let (p, s, v) = run(&mut app, &mut key, json!({ "purpose": "kill_off" })).await;
    assert_eq!((s, &v["on"], &p["show"]["devices"]), (StatusCode::OK, &json!(false), &json!(["work laptop", "home laptop"])), "{v}");
    let k = one.call(&st, "GET", "/v1/device/events?kill=1&policy=999&wait=0", None).await["kill"].clone();
    let sig: Assertion = serde_json::from_value(k["assertion"].clone()).unwrap();
    let account = st.account_for_test(KHAN).unwrap();
    passkey::verify(&approvers, RP, ORIGIN, &passkey::kill_off_challenge(&account, 2), &sig).unwrap();

    // switched on once more while the page was open: the old signature does not switch it off
    assert_eq!(app.post("/v1/kill", json!({ "on": true })).await.0, StatusCode::OK);
    let id = id_of(&app.start(json!({ "purpose": "kill_off" })).await.1);
    let (_, code) = page(&st, &mut key, &id).await;
    assert_eq!(app.post("/v1/kill", json!({ "on": true })).await.0, StatusCode::OK);
    assert_eq!(app.finish(&id, &code, SECRET).await.0, StatusCode::FORBIDDEN);
    assert_eq!(app.get("/v1/kill").await.1["on"], true);
}

#[tokio::test]
async fn a_step_works_once_and_not_for_long() {
    let (st, _, mut app, mut key, _) = account().await;
    let ask = json!({ "purpose": "sign_in", "email": KHAN });
    let mut phone = Client::new(&st);

    // replay: of the page, of its answers and of the code
    let id = id_of(&phone.start(ask.clone()).await.1);
    let mut browser = Client::new(&st);
    let p = browser.post("/v1/app/page", json!({ "ceremony": id })).await.1;
    let answers = sign(&mut key, &p);
    let code = code_in(&browser.post("/v1/app/page/done", json!({ "ceremony": id, "credentials": answers })).await.1);
    assert_eq!(browser.post("/v1/app/page/done", json!({ "ceremony": id, "credentials": answers })).await.0, StatusCode::GONE);
    assert_eq!(browser.post("/v1/app/page", json!({ "ceremony": id })).await.0, StatusCode::GONE);
    assert_eq!(phone.finish(&id, &code, SECRET).await.0, StatusCode::OK);
    phone.cookie = None;
    let left: i64 = st.db().query_row("SELECT COUNT(*) FROM app_ceremonies", [], |r| r.get(0)).unwrap();
    assert_eq!(left, 0, "the step, with its code and answers, is gone");
    assert_eq!(phone.finish(&id, &code, SECRET).await.0, StatusCode::BAD_REQUEST);
    assert!(phone.cookie.is_none());
    // answers signed for one step do nothing for the next
    let next = id_of(&phone.start(ask.clone()).await.1);
    assert_eq!(browser.post("/v1/app/page/done", json!({ "ceremony": next, "credentials": answers })).await.0, StatusCode::BAD_REQUEST);

    // expiry: the code, then the step
    let (_, code) = page(&st, &mut key, &next).await;
    st.db().execute("UPDATE app_ceremonies SET code_expires=?1", [costorah_cloud::now()]).unwrap();
    assert_eq!(phone.finish(&next, &code, SECRET).await.0, StatusCode::BAD_REQUEST);
    st.db().execute("UPDATE app_ceremonies SET code_expires=?1, expires_at=?2", [costorah_cloud::now() + 60, costorah_cloud::now()]).unwrap();
    assert_eq!(phone.finish(&next, &code, SECRET).await.0, StatusCode::BAD_REQUEST);
    let late = id_of(&phone.start(ask).await.1);
    st.db().execute("UPDATE app_ceremonies SET expires_at=?1 WHERE id=?2", rusqlite::params![costorah_cloud::now(), late]).unwrap();
    assert_eq!(browser.post("/v1/app/page", json!({ "ceremony": late })).await.0, StatusCode::GONE);
    assert_eq!(browser.post("/v1/app/page/done", json!({ "ceremony": late, "credentials": answers })).await.0, StatusCode::GONE);
    assert!(phone.cookie.is_none());

    // unfinished steps of one session do not pile up
    for _ in 0..12 {
        assert_eq!(app.start(json!({ "purpose": "add_passkey" })).await.0, StatusCode::OK);
    }
    let n: i64 = st.db().query_row("SELECT COUNT(*) FROM app_ceremonies WHERE session_hash IS NOT NULL", [], |r| r.get(0)).unwrap();
    assert_eq!(n, 5);
}

#[tokio::test]
async fn only_the_app_that_started_a_step_finishes_it() {
    let (st, mailer, mut app, mut key, mut laptop) = account().await;
    let mut eve = Client::new(&st);
    sign_up(&mut eve, &mailer, "eve@example.com").await;
    laptop.ask(&st, REQ, "git push").await;

    // someone else's request cannot be started
    assert_eq!(eve.start(json!({ "purpose": "approve", "id": REQ })).await.0, StatusCode::NOT_FOUND);
    assert_eq!(Client::new(&st).start(json!({ "purpose": "approve", "id": REQ })).await.0, StatusCode::UNAUTHORIZED);

    let id = id_of(&app.start(json!({ "purpose": "approve", "id": REQ })).await.1);
    let (_, code) = page(&st, &mut key, &id).await;
    let mut same_account = Client::new(&st);
    assert_eq!(run(&mut same_account, &mut key, json!({ "purpose": "sign_in", "email": KHAN })).await.1, StatusCode::OK);

    // the right code and secret from another account, another session of the same account, or no session
    for c in [&mut eve, &mut same_account, &mut Client::new(&st)] {
        assert_eq!(c.finish(&id, &code, SECRET).await.0, StatusCode::BAD_REQUEST);
    }
    // the right session with a wrong secret (an app that only saw the code), its hash, or a changed code
    let hash = b64(&Sha256::digest(SECRET.as_bytes()));
    let mut changed = code.clone().into_bytes();
    changed[3] = if changed[3] == b'A' { b'B' } else { b'A' };
    for (c, s) in [(code.as_str(), "wrong"), (&code, ""), (&code, &hash), (std::str::from_utf8(&changed).unwrap(), SECRET), ("", SECRET)] {
        assert_eq!(app.finish(&id, c, s).await.0, StatusCode::BAD_REQUEST);
    }
    // the code of another step of the same app
    let second = id_of(&app.start(json!({ "purpose": "add_passkey" })).await.1);
    let (_, second_code) = page(&st, &mut soft(), &second).await;
    assert_eq!(app.finish(&id, &second_code, SECRET).await.0, StatusCode::BAD_REQUEST);
    assert_eq!(laptop.call(&st, "GET", &format!("/v1/device/approvals/{REQ}?wait=0"), None).await["status"], "pending");
    // none of that spoiled it for the app itself
    assert_eq!(app.finish(&id, &code, SECRET).await.0, StatusCode::OK);

    // signed out meanwhile: the step goes with the session
    let id = id_of(&app.start(json!({ "purpose": "add_passkey" })).await.1);
    let (_, code) = page(&st, &mut soft(), &id).await;
    let cookie = app.cookie.clone();
    app.post("/v1/logout", json!({})).await;
    app.cookie = cookie;
    assert_eq!(app.finish(&id, &code, SECRET).await.0, StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn answers_for_one_purpose_do_nothing_for_another() {
    let (st, _, mut app, mut key, mut laptop) = account().await;
    laptop.ask(&st, REQ, "git push").await;
    assert_eq!(app.post("/v1/kill", json!({ "on": true })).await.0, StatusCode::OK);
    let mut ids = vec![];
    for ask in [json!({ "purpose": "approve", "id": REQ }), json!({ "purpose": "kill_off" }), json!({ "purpose": "sign_in", "email": KHAN }), json!({ "purpose": "add_passkey" })] {
        ids.push(id_of(&app.start(ask).await.1));
    }
    let mut browser = Client::new(&st);
    let mut answers = vec![];
    for id in &ids {
        let p = browser.post("/v1/app/page", json!({ "ceremony": id })).await.1;
        let mut k = soft();
        answers.push(sign(if p["purpose"] == "add_passkey" { &mut k } else { &mut key }, &p));
    }
    for (i, id) in ids.iter().enumerate() {
        for (j, a) in answers.iter().enumerate().filter(|(j, _)| *j != i) {
            let (s, v) = browser.post("/v1/app/page/done", json!({ "ceremony": id, "credentials": a })).await;
            assert!(s == StatusCode::BAD_REQUEST || s == StatusCode::FORBIDDEN, "{i} with {j}: {s} {v}");
        }
        assert_eq!(browser.post("/v1/app/page/done", json!({ "ceremony": id, "credentials": [] })).await.0, StatusCode::BAD_REQUEST);
    }
    // the purposes are the server's list; there is no "sign this"
    assert!(app.start(json!({ "purpose": "sign", "challenge": "AAAA" })).await.0.is_client_error());
    // each still takes its own
    for (id, a) in ids.iter().zip(&answers) {
        assert_eq!(browser.post("/v1/app/page/done", json!({ "ceremony": id, "credentials": a })).await.0, StatusCode::OK);
    }
}

#[tokio::test]
async fn sending_the_link_to_someone_gives_the_sender_nothing() {
    let (st, _, _, mut key, _) = account().await;
    let mut eve = Client::new(&st);
    let v = eve.start(json!({ "purpose": "sign_in", "email": KHAN })).await.1;
    let id = id_of(&v);
    // the victim follows the link and uses the passkey; the code goes to the victim's browser only
    let (_, code) = page(&st, &mut key, &id).await;
    for path in ["/v1/app/page", "/v1/app/page/done", "/v1/app/finish"] {
        let (s, v) = eve.post(path, json!({ "ceremony": id, "credentials": [], "code": "", "secret": SECRET })).await;
        assert!(s.is_client_error());
        assert!(!v.to_string().contains(&code));
    }
    assert!(eve.cookie.is_none());
}

#[tokio::test]
async fn the_page_says_when_the_browser_is_signed_in_to_another_account() {
    let (st, mailer, mut app, _, _) = account().await;
    let mut browser = Client::new(&st);
    sign_up(&mut browser, &mailer, "ana@example.com").await;
    let before = browser.cookie.clone();
    let id = id_of(&app.start(json!({ "purpose": "add_passkey" })).await.1);
    let (_, p) = browser.post("/v1/app/page", json!({ "ceremony": id })).await;
    assert_eq!((&p["email"], &p["browser_email"]), (&json!(KHAN), &json!("ana@example.com")));
    let mut second = soft();
    let answers = sign(&mut second, &p);
    let code = code_in(&browser.post("/v1/app/page/done", json!({ "ceremony": id, "credentials": answers })).await.1);
    // the browser's session can neither finish the step nor is it changed by it
    assert_eq!(browser.finish(&id, &code, SECRET).await.0, StatusCode::BAD_REQUEST);
    assert_eq!(app.finish(&id, &code, SECRET).await.0, StatusCode::OK);
    assert_eq!(browser.cookie, before);
    assert_eq!(browser.get("/v1/me").await.1["passkeys"].as_array().unwrap().len(), 1);
    // signed in to the same account, there is nothing to say
    let id = id_of(&app.start(json!({ "purpose": "add_passkey" })).await.1);
    assert!(app.post("/v1/app/page", json!({ "ceremony": id })).await.1.get("browser_email").is_none());
}

#[tokio::test]
async fn other_sites_are_refused() {
    let (st, ..) = account().await;
    for origin in ["https://evil.example", "http://app.costorah.example", "null"] {
        let mut c = Client::new(&st);
        c.origin = origin;
        assert_eq!(c.start(json!({ "purpose": "sign_in", "email": KHAN })).await.0, StatusCode::FORBIDDEN);
        assert_eq!(c.post("/v1/app/page", json!({ "ceremony": "x" })).await.0, StatusCode::FORBIDDEN);
        assert_eq!(c.post("/v1/app/page/done", json!({ "ceremony": "x", "credentials": [] })).await.0, StatusCode::FORBIDDEN);
        assert_eq!(c.finish("x", "x", "x").await.0, StatusCode::FORBIDDEN);
    }
}

/// Signing up costs an invite only when the account is made (as on the web). Nothing that fails before that costs one, and
/// a passkey step that goes wrong on the page can be repeated.
#[tokio::test]
async fn an_invite_is_not_lost_to_the_tab() {
    let (st, mailer) = cloud(false, beta::Signup::Invite);
    let mut app = Client::new(&st);
    let (_, i) = app.get("/v1/app").await;
    assert_eq!((&i["return_url"], &i["package"], &i["certs"]), (&json!(RETURN), &json!("com.costorah.phone"), &json!([])));
    let invite = beta::create(&st.db(), 1, 1, 7, "test", costorah_cloud::now()).unwrap().remove(0);
    let uses = |st: &Arc<AppState>| st.db().query_row("SELECT uses_left FROM invites", [], |r| r.get::<_, i64>(0)).unwrap();
    app.post("/v1/signup/email", json!({ "email": KHAN, "invite": invite })).await;
    let ask = json!({ "purpose": "sign_up", "email": KHAN, "code": mailed_code(&mailer, KHAN), "invite": invite });
    assert_eq!(app.start(ask.clone()).await.0, StatusCode::SERVICE_UNAVAILABLE, "not set up for the app");
    assert_eq!(uses(&st), 1);

    let (st, mailer) = cloud(true, beta::Signup::Invite);
    let mut app = Client::new(&st);
    assert_eq!(app.get("/v1/app").await.1["certs"], json!(vec![["AB"; 32].join(":")]));
    let invite = beta::create(&st.db(), 1, 1, 7, "test", costorah_cloud::now()).unwrap().remove(0);
    app.post("/v1/signup/email", json!({ "email": KHAN, "invite": invite })).await;
    let ask = json!({ "purpose": "sign_up", "email": KHAN, "code": mailed_code(&mailer, KHAN), "invite": invite });
    assert_eq!(app.post("/v1/app/start", ask.clone()).await.0, StatusCode::UNPROCESSABLE_ENTITY, "no secret hash");
    let mut short = ask.clone();
    short["secret_hash"] = json!("AAAA");
    assert_eq!(app.post("/v1/app/start", short).await.0, StatusCode::BAD_REQUEST);
    assert_eq!(uses(&st), 1);

    let id = id_of(&app.start(ask).await.1);
    assert_eq!(uses(&st), 1);
    let mut browser = Client::new(&st);
    let (_, p) = browser.post("/v1/app/page", json!({ "ceremony": id })).await;
    no_secrets(&p, &[&invite, &mailed_code(&mailer, KHAN)]);
    let mut wrong = sign(&mut soft(), &p);
    wrong[0]["response"]["clientDataJSON"] = json!(b64(b"{}"));
    assert_eq!(browser.post("/v1/app/page/done", json!({ "ceremony": id, "credentials": wrong })).await.0, StatusCode::BAD_REQUEST);
    let (_, code) = page(&st, &mut soft(), &id).await;
    assert_eq!(app.finish(&id, &code, SECRET).await.0, StatusCode::OK, "the second try on the same step works");
    assert_eq!(uses(&st), 0);
}

#[tokio::test]
async fn the_page_keeps_the_headers_and_names_no_secret() {
    let (st, _) = cloud(true, beta::Signup::Open);
    for path in ["/app/passkey", "/app/return?code=abc", "/app-passkey.js"] {
        let res = router(st.clone()).oneshot(Request::builder().uri(path).body(Body::empty()).unwrap()).await.unwrap();
        assert_eq!(res.status(), StatusCode::OK);
        let h = res.headers().clone();
        assert!(h["content-security-policy"].to_str().unwrap().contains("script-src 'self'"));
        assert_eq!((h["referrer-policy"].as_bytes(), h["cache-control"].as_bytes()), (&b"no-referrer"[..], &b"no-store"[..]));
        let body = String::from_utf8(res.into_body().collect().await.unwrap().to_bytes().to_vec()).unwrap();
        assert!(!body.contains("abc") && !body.contains("<script>") && !body.contains("innerHTML"));
    }
}
