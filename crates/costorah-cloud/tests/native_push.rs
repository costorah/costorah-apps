//! Native FCM / APNs registration and delivery. Tests never call Google or Apple.

use aineb_core::cloudproto::{self, b64};
use axum::body::Body;
use axum::http::{Request, StatusCode};
use costorah_cloud::{mail::Mailer, native::Native, router, AppState, Config};
use ed25519_dalek::SigningKey;
use http_body_util::BodyExt;
use serde_json::{json, Value};
use std::sync::Arc;
use tower::ServiceExt;
use url::Url;
use webauthn_authenticator_rs::softpasskey::SoftPasskey;
use webauthn_authenticator_rs::WebauthnAuthenticator;

const ORIGIN: &str = "http://localhost:8787";
const FCM: &str = "dXExampleTokenValue01:APA91bHxxxx";
const APNS: &str = "aabbccddeeff00112233445566778899aabbccddeeff00112233445566778899";

struct T {
    st: Arc<AppState>,
    app: axum::Router,
    mailer: Mailer,
    cookie: Option<String>,
}

impl T {
    fn with_native(n: Native) -> T {
        let mailer = Mailer::memory();
        let cfg = Config {
            origin: Url::parse(ORIGIN).unwrap(),
            db_path: ":memory:".into(),
            key_path: None,
            mail_from: "Costorah <no-reply@localhost>".into(),
            new_key: false,
        };
        let st = Arc::new(
            AppState::new(cfg, mailer.clone())
                .unwrap()
                .with_pusher(costorah_cloud::push::Pusher::memory())
                .with_native(n),
        );
        T {
            app: router(st.clone()),
            st,
            mailer,
            cookie: None,
        }
    }

    fn memory() -> T {
        T::with_native(Native::memory())
    }

    async fn req(
        &mut self,
        method: &str,
        path: &str,
        body: Option<Value>,
        extra: &[(&str, String)],
    ) -> (StatusCode, Value) {
        let mut b = Request::builder()
            .method(method)
            .uri(path)
            .header("origin", ORIGIN);
        if let Some(c) = &self.cookie {
            b = b.header("cookie", c.clone());
        }
        for (k, v) in extra {
            b = b.header(*k, v.clone());
        }
        let body = match body {
            Some(v) => {
                b = b.header("content-type", "application/json");
                Body::from(v.to_string())
            }
            None => Body::empty(),
        };
        let res = self
            .app
            .clone()
            .oneshot(b.body(body).unwrap())
            .await
            .unwrap();
        let status = res.status();
        if let Some(sc) = res.headers().get("set-cookie") {
            let c = sc.to_str().unwrap().split(';').next().unwrap().to_string();
            self.cookie = if c.ends_with('=') { None } else { Some(c) };
        }
        let bytes = res.into_body().collect().await.unwrap().to_bytes();
        (
            status,
            serde_json::from_slice(&bytes).unwrap_or(Value::Null),
        )
    }

    async fn post(&mut self, path: &str, body: Value) -> (StatusCode, Value) {
        self.req("POST", path, Some(body), &[]).await
    }

    async fn signup(&mut self, email: &str) {
        let mut auth = WebauthnAuthenticator::new(SoftPasskey::new(true));
        assert_eq!(
            self.post("/v1/signup/email", json!({ "email": email }))
                .await
                .0,
            StatusCode::OK
        );
        let mail = self.mailer.last_to(email).unwrap();
        let code: String = mail
            .split_whitespace()
            .find(|w| w.len() == 6 && w.chars().all(|c| c.is_ascii_digit()))
            .unwrap()
            .into();
        let (s, v) = self
            .post("/v1/signup/verify", json!({ "email": email, "code": code }))
            .await;
        assert_eq!(s, StatusCode::OK, "{v}");
        let cred = auth
            .do_registration(
                Url::parse(ORIGIN).unwrap(),
                serde_json::from_value(v["options"].clone()).unwrap(),
            )
            .unwrap();
        assert_eq!(
            self.post(
                "/v1/signup/finish",
                json!({ "ceremony": v["ceremony"], "credential": cred, "name": "test" })
            )
            .await
            .0,
            StatusCode::OK
        );
    }

    async fn enroll(&mut self, key: &SigningKey, name: &str) -> String {
        let pk = b64(&key.verifying_key().to_bytes());
        let proof = cloudproto::sign_b64(key, &cloudproto::code_message(&pk, name, "linux"));
        let (_, code) = self
            .post(
                "/v1/device/code",
                json!({ "public_key": pk, "name": name, "platform": "linux", "proof": proof }),
            )
            .await;
        let dc = code["device_code"].as_str().unwrap().to_string();
        self.post(
            "/v1/device/approve",
            json!({ "user_code": code["user_code"], "approve": true }),
        )
        .await;
        let tproof = cloudproto::sign_b64(key, &cloudproto::token_message(&dc));
        let (s, v) = self
            .post(
                "/v1/device/token",
                json!({ "device_code": dc, "proof": tproof }),
            )
            .await;
        assert_eq!(s, StatusCode::OK, "{v}");
        v["device_id"].as_str().unwrap().to_string()
    }

    async fn signed(
        &mut self,
        key: &SigningKey,
        device: &str,
        method: &str,
        path: &str,
        body: Option<Value>,
        nonce: &str,
    ) -> (StatusCode, Value) {
        let bytes = body
            .as_ref()
            .map(|b| b.to_string().into_bytes())
            .unwrap_or_default();
        let h = cloudproto::sign_request(
            key,
            device,
            method,
            path,
            &bytes,
            costorah_cloud::now(),
            nonce,
        );
        let saved = self.cookie.take();
        let r = self.req(method, path, body, &h).await;
        self.cookie = saved;
        r
    }
}

async fn wait_native(t: &T) {
    for _ in 0..50 {
        if !t.st.native.sent().is_empty() {
            return;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
}

#[tokio::test]
async fn registration_requires_a_session() {
    let mut t = T::memory();
    assert_eq!(
        t.post(
            "/v1/push/device",
            json!({ "platform": "fcm", "token": FCM })
        )
        .await
        .0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        t.req(
            "DELETE",
            "/v1/push/device",
            Some(json!({ "token": FCM })),
            &[]
        )
        .await
        .0,
        StatusCode::UNAUTHORIZED
    );
    t.signup("n@example.com").await;
    let cookie = t.cookie.clone().unwrap();
    let res = t
        .app
        .clone()
        .oneshot(
            Request::builder()
                .method("POST")
                .uri("/v1/push/device")
                .header("origin", "https://evil.example")
                .header("cookie", cookie)
                .header("content-type", "application/json")
                .body(Body::from(
                    json!({ "platform": "fcm", "token": FCM }).to_string(),
                ))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(res.status(), StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn bad_tokens_and_platforms_are_rejected() {
    let mut t = T::memory();
    t.signup("n@example.com").await;
    assert_eq!(
        t.post(
            "/v1/push/device",
            json!({ "platform": "web", "token": FCM })
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        t.post(
            "/v1/push/device",
            json!({ "platform": "fcm", "token": "short" })
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        t.post(
            "/v1/push/device",
            json!({ "platform": "apns", "token": "not-a-hex-token" })
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        t.post(
            "/v1/push/device",
            json!({ "platform": "fcm", "token": FCM })
        )
        .await
        .0,
        StatusCode::OK
    );
    assert_eq!(
        t.post(
            "/v1/push/device",
            json!({ "platform": "apns", "token": APNS })
        )
        .await
        .0,
        StatusCode::OK
    );
    assert_eq!(
        t.req(
            "DELETE",
            "/v1/push/device",
            Some(json!({ "token": FCM })),
            &[]
        )
        .await
        .0,
        StatusCode::OK
    );
    let n: i64 =
        t.st.db()
            .query_row("SELECT COUNT(*) FROM push_devices", [], |r| r.get(0))
            .unwrap();
    assert_eq!(n, 1);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn notify_attempts_native_delivery_through_a_test_double() {
    let mut t = T::memory();
    t.signup("n@example.com").await;
    t.post(
        "/v1/push/subscribe",
        json!({ "endpoint": "https://fcm.googleapis.com/fcm/send/phone1" }),
    )
    .await;
    assert_eq!(
        t.post(
            "/v1/push/device",
            json!({ "platform": "fcm", "token": FCM })
        )
        .await
        .0,
        StatusCode::OK
    );
    assert_eq!(
        t.post(
            "/v1/push/device",
            json!({ "platform": "apns", "token": APNS })
        )
        .await
        .0,
        StatusCode::OK
    );
    let key = SigningKey::from_bytes(&[11u8; 32]);
    let device = t.enroll(&key, "laptop").await;
    let ask = json!({ "id": "req_nativepush0000001", "tool": "Bash", "summary": "git push --force origin main", "action_hash": "ab".repeat(32), "expires_in": 60 });
    let (s, v) = t
        .signed(
            &key,
            &device,
            "POST",
            "/v1/device/approvals",
            Some(ask),
            &"a1".repeat(16),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{v}");
    wait_native(&t).await;
    let sent = t.st.native.sent();
    assert_eq!(sent.len(), 2, "{sent:?}");
    for s in &sent {
        assert_eq!(
            (s.title.as_str(), s.body.as_str(), s.kind.as_str()),
            ("Costorah", "Your laptop needs a decision.", "approval")
        );
        let blob = format!("{}{}{}{}", s.title, s.body, s.kind, s.token);
        assert!(
            !blob.contains("git push") && !blob.contains("Bash") && !blob.contains("origin main"),
            "{blob}"
        );
    }
    assert_eq!(
        t.st.pusher.sent(),
        vec!["https://fcm.googleapis.com/fcm/send/phone1".to_string()]
    );

    // undo news also wakes native tokens, with kind=undo, still without file names
    t.signed(&key, &device, "POST", "/v1/device/undo", Some(json!({ "files": [{ "offer": "a".repeat(64), "file": "secret/path.txt", "project": "shop", "agent": "cursor", "ts": costorah_cloud::now() }], "news": true })), &"a2".repeat(16)).await;
    for _ in 0..50 {
        if t.st.native.sent().iter().any(|s| s.kind == "undo") {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    let undo: Vec<_> =
        t.st.native
            .sent()
            .into_iter()
            .filter(|s| s.kind == "undo")
            .collect();
    assert_eq!(undo.len(), 2, "{undo:?}");
    assert!(undo
        .iter()
        .all(|s| s.body == "Your laptop needs a decision."
            && !s.body.contains("secret")
            && !s.body.contains("path.txt")));
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn missing_credentials_do_not_break_the_server() {
    let mut t = T::with_native(Native::off());
    t.signup("n@example.com").await;
    assert_eq!(
        t.post(
            "/v1/push/device",
            json!({ "platform": "fcm", "token": FCM })
        )
        .await
        .0,
        StatusCode::OK
    );
    t.post(
        "/v1/push/subscribe",
        json!({ "endpoint": "https://fcm.googleapis.com/fcm/send/phone1" }),
    )
    .await;
    let key = SigningKey::from_bytes(&[12u8; 32]);
    let device = t.enroll(&key, "laptop").await;
    let ask = json!({ "id": "req_nativepush0000002", "tool": "Bash", "summary": "ls", "action_hash": "cd".repeat(32), "expires_in": 60 });
    let started = std::time::Instant::now();
    let (s, v) = t
        .signed(
            &key,
            &device,
            "POST",
            "/v1/device/approvals",
            Some(ask),
            &"a3".repeat(16),
        )
        .await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert!(
        started.elapsed() < std::time::Duration::from_secs(2),
        "laptop must not wait on push"
    );
    for _ in 0..50 {
        if !t.st.pusher.sent().is_empty() {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    assert_eq!(t.st.pusher.sent().len(), 1, "browser Web Push still works");
    let n: i64 =
        t.st.db()
            .query_row("SELECT COUNT(*) FROM push_devices", [], |r| r.get(0))
            .unwrap();
    assert_eq!(n, 1, "token stays stored when credentials are missing");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_gone_token_is_removed() {
    let mut t = T::memory();
    t.signup("n@example.com").await;
    t.post(
        "/v1/push/device",
        json!({ "platform": "fcm", "token": FCM }),
    )
    .await;
    t.st.native.mark_gone(FCM);
    let key = SigningKey::from_bytes(&[13u8; 32]);
    let device = t.enroll(&key, "laptop").await;
    let ask = json!({ "id": "req_nativepush0000003", "tool": "Bash", "summary": "ls", "action_hash": "ef".repeat(32), "expires_in": 60 });
    assert_eq!(
        t.signed(
            &key,
            &device,
            "POST",
            "/v1/device/approvals",
            Some(ask),
            &"a4".repeat(16)
        )
        .await
        .0,
        StatusCode::OK
    );
    for _ in 0..50 {
        let n: i64 =
            t.st.db()
                .query_row(
                    "SELECT COUNT(*) FROM push_devices WHERE token=?1",
                    [FCM],
                    |r| r.get(0),
                )
                .unwrap();
        if n == 0 {
            return;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    panic!("gone token was not removed");
}

#[tokio::test]
async fn native_tokens_are_capped_like_web_push() {
    let mut t = T::memory();
    t.signup("n@example.com").await;
    for i in 0..11 {
        let token = format!("dXExampleTokenValue{i:02}:APA91bHxxxx");
        assert_eq!(
            t.post(
                "/v1/push/device",
                json!({ "platform": "fcm", "token": token })
            )
            .await
            .0,
            StatusCode::OK
        );
    }
    let n: i64 =
        t.st.db()
            .query_row("SELECT COUNT(*) FROM push_devices", [], |r| r.get(0))
            .unwrap();
    assert_eq!(n, 10);
}

#[test]
fn from_env_without_credentials_is_off() {
    let n = Native::from_lookup(&|_| None);
    assert!(matches!(n, Native::Off));
}
