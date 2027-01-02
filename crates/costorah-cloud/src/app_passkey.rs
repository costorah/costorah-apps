//! Passkeys for the Android app. The app cannot use a passkey itself without changing the origin the cloud and the
//! laptops accept, so it opens a page of this cloud in a browser tab (an Android Auth Tab), the page runs the passkey
//! step on the web origin, and the tab hands a one-time code back to the app. The protocol, its threats and the reasons
//! for its choices are in docs/ANDROID_PASSKEYS.md.
//!
//! The steps that matter happen in `finish`, for the app only, through the same functions the web app uses. The page
//! gets options this server built and can hand in passkey answers, nothing else.
//!
//! | Method | Path | Who | What |
//! |---|---|---|---|
//! | GET  | /v1/app | anyone | does this cloud have the page, where the tab returns to, and which app it trusts |
//! | POST | /v1/app/start `{purpose, secret_hash, ...}` | the app (its session, except to sign in, sign up or recover) | start one passkey step |
//! | POST | /v1/app/page `{ceremony}` | the page | what to show, and the passkey options |
//! | POST | /v1/app/page/done `{ceremony, credentials}` | the page | hand in the passkey's answers, get the way back with a one-time code |
//! | POST | /v1/app/finish `{ceremony, code, secret}` | the app, in the session that started it | carry the step out |
//! | GET  | /app/passkey#CEREMONY | the browser tab | the page |
//! | GET  | /app/return | the browser tab | where the tab returns to; Android hands this address to the app instead of loading it |

use super::*;
use aineb_core::passkey::{self, Assertion};
use std::collections::BTreeMap;

pub const SCHEMA: &str = r#"
CREATE TABLE IF NOT EXISTS app_ceremonies (
  id            TEXT PRIMARY KEY,
  account_id    TEXT REFERENCES accounts(id) ON DELETE CASCADE,
  email         TEXT NOT NULL,
  session_hash  BLOB,
  secret_hash   BLOB NOT NULL,
  inner_id      TEXT,
  step_json     TEXT NOT NULL,
  page_json     TEXT NOT NULL,
  code_hash     BLOB,
  code_expires  INTEGER NOT NULL DEFAULT 0,
  answers_json  TEXT,
  expires_at    INTEGER NOT NULL
);
"#;

/// The app redeems the code as soon as the tab closes.
pub const CODE_SECS: i64 = 120;
/// Unfinished steps kept for one app session; a new one takes the place of the oldest.
const PER_SESSION: i64 = 5;
const MAX_LAPTOPS: usize = 20;

/// Where the tab returns to on a cloud that runs on plain http, which is only ever localhost. Android returns an https
/// address only to the app that the address's assetlinks.json names; nothing checks a custom scheme like this one.
const DEV_RETURN: &str = "com.costorah.phone.dev://return";

fn return_url(st: &AppState) -> String {
    if st.secure {
        format!("{}/app/return", st.origin_str())
    } else {
        DEV_RETURN.into()
    }
}

async fn info(State(st): St) -> Json<Value> {
    Json(json!({ "version": 1, "return_url": return_url(&st), "package": android::PACKAGE, "certs": st.android_certs }))
}

/// What the app asks for. Challenges are never part of it: the server makes them.
#[derive(Deserialize)]
#[serde(tag = "purpose", rename_all = "snake_case")]
enum Ask {
    SignIn { email: String },
    SignUp { email: String, code: String, invite: Option<String>, name: Option<String> },
    Recover { email: String, code: String, recovery_code: String, name: Option<String>, #[serde(default)] keep_passkeys: bool },
    AddPasskey { name: Option<String> },
    Approve { id: String },
    PutBack { laptops: Vec<Laptop> },
    KillOff {},
}

#[derive(Deserialize)]
struct Laptop {
    device_id: String,
    offers: Vec<String>,
}

#[derive(Deserialize)]
struct StartReq {
    /// base64url of the SHA-256 of the app's secret (as PKCE's S256)
    secret_hash: String,
    #[serde(flatten)]
    ask: Ask,
}

/// What `finish` does, fixed when the step starts. The person's codes are checked at the start and not kept.
#[derive(serde::Serialize, Deserialize)]
#[serde(tag = "do", rename_all = "snake_case")]
enum Step {
    SignIn,
    SignUp { name: Option<String> },
    Recover { name: Option<String>, keep_passkeys: bool },
    AddPasskey { name: Option<String> },
    Approve { id: String },
    PutBack { asked_at: i64, laptops: Vec<(String, Vec<String>)> },
    KillOff,
}

fn session_hash(st: &AppState, headers: &HeaderMap) -> Option<Vec<u8>> {
    cookie_value(headers, st.cookie_name()).map(|t| sha(&[b"costorah-session", t.as_bytes()]))
}

/// Passkey options for one of our own challenges (approve, put back, kill switch off).
fn sign_options(st: &AppState, keys: &[passkey::ApproverKey], challenge: &[u8]) -> Value {
    json!({ "publicKey": {
        "challenge": b64(challenge), "rpId": phone::rp_id(st), "userVerification": "required", "timeout": 60000,
        "allowCredentials": keys.iter().map(|k| json!({ "type": "public-key", "id": k.cred_id })).collect::<Vec<_>>(),
    } })
}

async fn start(State(st): St, headers: HeaderMap, Json(r): Json<StartReq>) -> R<Json<Value>> {
    same_origin(&st, &headers)?;
    let secret_hash = unb64(&r.secret_hash).filter(|h| h.len() == 32).ok_or_else(|| bad("bad secret hash"))?;
    // before anything is used up: the tab could not return to the app
    if st.secure && st.android_certs.is_empty() {
        return Err(ApiError(StatusCode::SERVICE_UNAVAILABLE, "this Costorah cloud is not set up for the Android app yet".into()));
    }
    {
        let c = st.db();
        db::sweep(&c, now());
        // a sign-in whose passkey step was pushed out (`login_start`) goes too
        c.execute("DELETE FROM app_ceremonies WHERE inner_id IS NOT NULL AND inner_id NOT IN (SELECT id FROM ceremonies)", []).map_err(internal)?;
        let open: i64 = c.query_row("SELECT COUNT(*) FROM app_ceremonies", [], |r| r.get(0)).map_err(internal)?;
        if open >= st.limits.ceremonies {
            return Err(too_many("the server is busy; try again in a few minutes"));
        }
    }
    let mut expires = now() + CEREMONY_SECS;
    let mut show = json!({});
    let mut account: Option<String> = None;
    let mut inner: Option<String> = None;
    let mut began = |v: Json<Value>| {
        inner = v.0["ceremony"].as_str().map(String::from);
        vec![v.0["options"].clone()]
    };
    let mut typed = None;
    let (step, options) = match r.ask {
        Ask::SignIn { email } => {
            typed = Some(email.clone());
            let v = login_start(State(st.clone()), headers.clone(), Json(EmailReq { email, invite: None })).await?;
            (Step::SignIn, began(v))
        }
        Ask::SignUp { email, code, invite, name } => {
            typed = Some(email.clone());
            let v = signup_verify(State(st.clone()), Json(VerifyReq { email, code, invite })).await?;
            (Step::SignUp { name }, began(v))
        }
        Ask::Recover { email, code, recovery_code, name, keep_passkeys } => {
            typed = Some(email.clone());
            let v = recovery::verify(State(st.clone()), Json(recovery::VerifyReq { email, code, recovery_code })).await?;
            show = json!({ "keep_passkeys": keep_passkeys });
            (Step::Recover { name, keep_passkeys }, began(v))
        }
        Ask::AddPasskey { name } => {
            account = Some(session_account(&st, &headers)?);
            let v = passkey_add_start(State(st.clone()), headers.clone(), Json(Value::Null)).await?;
            (Step::AddPasskey { name }, began(v))
        }
        own => {
            let acc = session_write(&st, &headers)?;
            let c = st.db();
            let keys = phone::approver_keys(&c, &acc)?;
            if keys.is_empty() {
                return Err(bad("this account has no passkey that can approve; add one first"));
            }
            let out = match own {
                Ask::Approve { id } => {
                    let row: Option<(String, String, String, String, String, i64, String)> = c
                        .query_row(
                            "SELECT a.device_id, COALESCE(d.name, 'removed device'), a.tool, a.summary, a.action_hash, a.expires_at, a.status \
                             FROM approvals a LEFT JOIN devices d ON d.id=a.device_id WHERE a.id=?1 AND a.account_id=?2",
                            params![id, acc],
                            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?, r.get(6)?)),
                        )
                        .optional()
                        .map_err(internal)?;
                    let Some((device, device_name, tool, summary, ah, exp, status)) = row else { return Err(ApiError(StatusCode::NOT_FOUND, "no such request".into())) };
                    if status != "pending" || exp < now() {
                        return Err(ApiError(StatusCode::CONFLICT, "this request is no longer waiting (it was answered, cancelled or ran out of time)".into()));
                    }
                    expires = expires.min(exp);
                    show = json!({ "device": device_name, "tool": tool, "summary": summary });
                    let ch = passkey::approval_challenge(&device, &id, &ah, "approve");
                    (Step::Approve { id }, vec![sign_options(&st, &keys, &ch)])
                }
                Ask::PutBack { laptops } => {
                    let mut by: BTreeMap<String, Vec<String>> = BTreeMap::new();
                    for l in laptops {
                        by.entry(l.device_id).or_default().extend(l.offers);
                    }
                    if by.is_empty() || by.len() > MAX_LAPTOPS || by.values().any(|o| o.is_empty() || o.len() > phone::MAX_UNDO_FILES) {
                        return Err(bad("choose the files to put back"));
                    }
                    let (asked_at, mut options, mut names) = (now(), vec![], vec![]);
                    for (device, offers) in &mut by {
                        offers.sort_unstable();
                        offers.dedup();
                        for o in offers.iter() {
                            let f: Option<Value> = c
                                .query_row(
                                    "SELECT u.file, u.project, d.name FROM undo_files u JOIN devices d ON d.id=u.device_id WHERE u.account_id=?1 AND u.device_id=?2 AND u.offer=?3",
                                    params![acc, device, o],
                                    |r| Ok(json!({ "file": r.get::<_, String>(0)?, "project": r.get::<_, String>(1)?, "device": r.get::<_, String>(2)? })),
                                )
                                .optional()
                                .map_err(internal)?;
                            names.push(f.ok_or_else(|| ApiError(StatusCode::CONFLICT, "one of these files is not on the list any more, or was asked for already".into()))?);
                        }
                        options.push(sign_options(&st, &keys, &passkey::undo_challenge(device, asked_at, offers)));
                    }
                    show = json!({ "files": names });
                    (Step::PutBack { asked_at, laptops: by.into_iter().collect() }, options)
                }
                _ => {
                    let state: Option<(i64, i64)> = c.query_row("SELECT seq, on_ FROM kill_state WHERE account_id=?1", [&acc], |r| Ok((r.get(0)?, r.get(1)?))).optional().map_err(internal)?;
                    let Some((seq, 1)) = state else { return Err(ApiError(StatusCode::CONFLICT, "the kill switch is already off".into())) };
                    let mut q = c.prepare("SELECT name FROM devices WHERE account_id=?1 ORDER BY created_at").map_err(internal)?;
                    let devices = q.query_map([&acc], |r| r.get::<_, String>(0)).map_err(internal)?.collect::<Result<Vec<_>, _>>().map_err(internal)?;
                    show = json!({ "devices": devices });
                    (Step::KillOff, vec![sign_options(&st, &keys, &passkey::kill_off_challenge(&acc, seq + 1))])
                }
            };
            account = Some(acc);
            out
        }
    };

    let c = st.db();
    // the session, for the steps that belong to one; signing in, up and recovering are bound to the app's secret only
    let session = if account.is_some() { session_hash(&st, &headers) } else { None };
    let email = match (&account, typed) {
        (Some(a), _) => email_of(&c, a)?,
        (None, e) => e.as_deref().and_then(normalize_email).unwrap_or_default(),
    };
    if matches!(step, Step::SignIn | Step::Recover { .. }) {
        account = Some(c.query_row("SELECT id FROM accounts WHERE email=?1", [&email], |r| r.get(0)).map_err(internal)?);
    }
    if let Some(s) = &session {
        c.execute("DELETE FROM app_ceremonies WHERE id IN (SELECT id FROM app_ceremonies WHERE session_hash=?1 ORDER BY rowid DESC LIMIT -1 OFFSET ?2)", params![s, PER_SESSION - 1]).map_err(internal)?;
    }
    let step = serde_json::to_value(&step).map_err(internal)?;
    let page = json!({ "purpose": step["do"], "email": email, "show": show, "options": options, "return_url": return_url(&st) });
    let id = b64(&rand_bytes::<24>());
    c.execute(
        "INSERT INTO app_ceremonies (id, account_id, email, session_hash, secret_hash, inner_id, step_json, page_json, expires_at) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9)",
        params![id, account, email, session, secret_hash, inner, step.to_string(), page.to_string(), expires],
    )
    .map_err(internal)?;
    // after "#", so that it reaches neither a log nor a referrer
    Ok(Json(json!({ "ceremony": id, "url": format!("{}/app/passkey#{id}", st.origin_str()), "expires_in": expires - now() })))
}

struct Open {
    account: Option<String>,
    email: String,
    inner: Option<String>,
    step: String,
    page: Value,
    expires: i64,
}

fn over() -> ApiError {
    ApiError(StatusCode::GONE, "this passkey step has ended; go back to the Costorah app and start again".into())
}

/// A step the page can still work on.
fn open(c: &Connection, id: &str) -> R<Open> {
    let row = c
        .query_row("SELECT account_id, email, inner_id, step_json, page_json, expires_at FROM app_ceremonies WHERE id=?1 AND code_hash IS NULL AND expires_at>?2", params![id, now()], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get::<_, String>(4)?, r.get(5)?))
        })
        .optional()
        .map_err(internal)?;
    let (account, email, inner, step, page, expires) = row.ok_or_else(over)?;
    Ok(Open { account, email, inner, step, page: serde_json::from_str(&page).map_err(internal)?, expires })
}

#[derive(Deserialize)]
struct PageReq {
    ceremony: String,
}

async fn page(State(st): St, headers: HeaderMap, Json(r): Json<PageReq>) -> R<Json<Value>> {
    same_origin(&st, &headers)?;
    // the browser's own session plays no part in the step; the page only says so when it is another account's
    let browser = session_account(&st, &headers).ok();
    let c = st.db();
    let o = open(&c, &r.ceremony)?;
    let mut v = o.page;
    v["expires_in"] = json!(o.expires - now());
    if let Some(b) = browser {
        let b = email_of(&c, &b)?;
        if b != o.email {
            v["browser_email"] = json!(b);
        }
    }
    Ok(Json(v))
}

#[derive(Deserialize)]
struct DoneReq {
    ceremony: String,
    credentials: Vec<Value>,
}

fn parse<D: serde::de::DeserializeOwned>(v: &Value) -> R<D> {
    serde_json::from_value(v.clone()).map_err(|_| bad("the browser's answer could not be read"))
}

/// A browser's assertion in the form the laptops check.
fn assertion(v: &Value) -> R<Assertion> {
    let s = |v: &Value| v.as_str().map(String::from).ok_or_else(|| bad("the browser's answer could not be read"));
    let r = &v["response"];
    Ok(Assertion { cred_id: s(&v["rawId"])?, authenticator_data: s(&r["authenticatorData"])?, client_data_json: s(&r["clientDataJSON"])?, signature: s(&r["signature"])? })
}

/// Would these answers be accepted? Changes nothing, so the person can try again on the page (with another passkey),
/// and a wrong answer uses nothing up. `finish` checks them again.
fn check(st: &AppState, c: &Connection, o: &Open, answers: &[Value]) -> R<()> {
    let options = o.page["options"].as_array().ok_or_else(|| internal("step without options"))?;
    if answers.len() != options.len() {
        return Err(bad("the browser's answer could not be read"));
    }
    let Some(inner) = &o.inner else {
        let account = o.account.as_deref().ok_or_else(|| internal("step without account"))?;
        for (opt, a) in options.iter().zip(answers) {
            let ch = opt["publicKey"]["challenge"].as_str().and_then(unb64).ok_or_else(|| internal("options without challenge"))?;
            phone::verify_assertion(st, c, account, &ch, &assertion(a)?)?;
        }
        return Ok(());
    };
    let (kind, state): (String, String) =
        c.query_row("SELECT kind, state_json FROM ceremonies WHERE id=?1 AND expires_at>?2", params![inner, now()], |r| Ok((r.get(0)?, r.get(1)?))).optional().map_err(internal)?.ok_or_else(over)?;
    let mut state: Value = serde_json::from_str(&state).map_err(internal)?;
    if kind == "login" {
        let auth: PasskeyAuthentication = serde_json::from_value(state).map_err(internal)?;
        st.webauthn.finish_passkey_authentication(&parse(&answers[0])?, &auth).map_err(|e| bad(&format!("the passkey did not verify ({e})")))?;
        return Ok(());
    }
    if kind == "recover" {
        state = state["reg"].take();
    }
    let reg: PasskeyRegistration = serde_json::from_value(state).map_err(internal)?;
    st.webauthn.finish_passkey_registration(&parse(&answers[0])?, &reg).map_err(|e| bad(&format!("the passkey could not be registered ({e})")))?;
    Ok(())
}

fn code_hash(code: &str) -> Vec<u8> {
    sha(&[b"costorah-app-code", code.as_bytes()])
}

async fn page_done(State(st): St, headers: HeaderMap, Json(r): Json<DoneReq>) -> R<Json<Value>> {
    same_origin(&st, &headers)?;
    let c = st.db();
    let o = open(&c, &r.ceremony)?;
    check(&st, &c, &o, &r.credentials)?;
    let code = b64(&rand_bytes::<32>());
    let n = c
        .execute(
            "UPDATE app_ceremonies SET code_hash=?1, code_expires=?2, answers_json=?3 WHERE id=?4 AND code_hash IS NULL",
            params![code_hash(&code), (now() + CODE_SECS).min(o.expires), serde_json::to_string(&r.credentials).map_err(internal)?, r.ceremony],
        )
        .map_err(internal)?;
    if n != 1 {
        return Err(over());
    }
    Ok(Json(json!({ "return_to": format!("{}?code={code}", return_url(&st)) })))
}

#[derive(Deserialize)]
struct FinishReq {
    ceremony: String,
    code: String,
    secret: String,
}

/// Take a signed step for the app that started it. The same answer for every mismatch. A wrong try does not use the
/// step up, so whoever only saw the code cannot spoil it; the code and the secret are 32 random bytes each.
fn take(st: &AppState, headers: &HeaderMap, r: &FinishReq) -> R<Open> {
    type Row = (Option<Vec<u8>>, Vec<u8>, Vec<u8>, i64, Option<String>, String, Option<String>, String, String, i64);
    let no = || bad("this passkey step does not belong to this app, was used already or has expired; start again");
    let c = st.db();
    let row: Option<Row> = c
        .query_row(
            "SELECT session_hash, secret_hash, code_hash, code_expires, account_id, email, inner_id, step_json, answers_json, expires_at FROM app_ceremonies WHERE id=?1 AND code_hash IS NOT NULL AND expires_at>?2",
            params![r.ceremony, now()],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?, r.get(6)?, r.get(7)?, r.get(8)?, r.get(9)?)),
        )
        .optional()
        .map_err(internal)?;
    let (session, secret, code, code_expires, account, email, inner, step, answers, expires) = row.ok_or_else(no)?;
    let mine = ct_eq(&secret, &Sha256::digest(r.secret.as_bytes())) & ct_eq(&code, &code_hash(&r.code));
    if !mine || code_expires <= now() {
        return Err(no());
    }
    if let Some(s) = &session {
        let live: Option<String> = c.query_row("SELECT account_id FROM sessions WHERE token_hash=?1 AND expires_at>?2", params![s, now()], |r| r.get(0)).optional().map_err(internal)?;
        if session_hash(st, headers).as_ref() != Some(s) || live != account {
            return Err(no());
        }
    }
    if c.execute("DELETE FROM app_ceremonies WHERE id=?1", [&r.ceremony]).map_err(internal)? != 1 {
        return Err(no());
    }
    Ok(Open { account, email, inner, step, page: serde_json::from_str(&answers).map_err(internal)?, expires })
}

async fn finish(State(st): St, headers: HeaderMap, Json(r): Json<FinishReq>) -> R<Response> {
    same_origin(&st, &headers)?;
    let o = take(&st, &headers, &r)?;
    let step: Step = serde_json::from_str(&o.step).map_err(internal)?;
    let answers = o.page;
    let ceremony = o.inner.unwrap_or_default();
    let account = o.account.unwrap_or_default();
    match step {
        Step::SignIn => login_finish(State(st), headers, Json(AuthFinish { ceremony, credential: parse(&answers[0])? })).await,
        Step::SignUp { name } => signup_finish(State(st), Json(RegFinish { ceremony, credential: parse(&answers[0])?, name })).await,
        Step::Recover { name, keep_passkeys } => recovery::finish(State(st), Json(recovery::FinishReq { ceremony, credential: parse(&answers[0])?, name, keep_passkeys })).await,
        Step::AddPasskey { name } => Ok(passkey_add_finish(State(st), headers, Json(RegFinish { ceremony, credential: parse(&answers[0])?, name })).await?.into_response()),
        Step::Approve { id } => {
            phone::decide(&st, &account, &id, "approve", Some(&assertion(&answers[0])?))?;
            Ok(Json(json!({ "ok": true })).into_response())
        }
        Step::PutBack { asked_at, laptops } => {
            // one signature for each laptop; what one laptop's list no longer allows does not hold up the others
            let (mut asked, mut first) = (0, None);
            for (i, (device_id, offers)) in laptops.into_iter().enumerate() {
                let n = offers.len();
                match phone::ask_undo(&st, &account, phone::UndoAsk { device_id, offers, asked_at, assertion: assertion(&answers[i])? }) {
                    Ok(()) => asked += n,
                    Err(e) => first = first.or(Some(e)),
                }
            }
            match first {
                Some(e) if asked == 0 => Err(e),
                e => Ok(Json(json!({ "ok": e.is_none(), "asked": asked, "error": e.map(|e| e.1) })).into_response()),
            }
        }
        Step::KillOff => Ok(Json(phone::set_kill(&st, &account, false, Some(&assertion(&answers[0])?))?).into_response()),
    }
}

pub fn routes() -> Router<Arc<AppState>> {
    Router::new()
        .route("/v1/app", get(info))
        .route("/v1/app/start", post(start))
        .route("/v1/app/page", post(page))
        .route("/v1/app/page/done", post(page_done))
        .route("/v1/app/finish", post(finish))
        .route("/app/passkey", get(web::app_passkey))
        .route("/app/return", get(web::app_passkey))
        .route("/app-passkey.js", get(web::app_passkey_js))
}
