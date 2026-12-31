//! Native push to the Android and iOS store apps. Browser Web Push stays in `push.rs`.
//!
//! The store apps cannot use a browser's push service. After sign-in they register an FCM token (Android) or an
//! APNs device token (iOS). When a laptop needs a decision, the cloud wakes those tokens with a generic alert.
//! Nothing about the request (summary, file names, tool names) goes through Google or Apple; the app fetches the
//! waiting request with the person's own session.
//!
//! Credentials come from the environment. If they are missing or unreadable, the cloud still starts, tokens can
//! still be stored, and native sending is skipped with a log line.
//!
//! Android (FCM HTTP v1):
//!   COSTORAH_FCM_PROJECT_ID          Firebase / Google Cloud project id
//!   COSTORAH_FCM_SERVICE_ACCOUNT     path to a service-account JSON file, or the JSON itself
//!
//! iOS (APNs token authentication):
//!   COSTORAH_APNS_KEY_ID             10-character key id of the .p8 key
//!   COSTORAH_APNS_TEAM_ID            Apple Developer Team ID
//!   COSTORAH_APNS_KEY                the .p8 contents, or a path to the file
//!   COSTORAH_APNS_TOPIC              app bundle id (default com.costorah.phone)
//!   COSTORAH_APNS_SANDBOX            yes to use Apple's sandbox (Xcode / TestFlight development builds)

use crate::now;
use crate::push::Sent;
use aineb_core::cloudproto::b64;
use p256::ecdsa::{signature::Signer, Signature, SigningKey};
use p256::pkcs8::DecodePrivateKey;
use rsa::pkcs1v15::SigningKey as RsaSigningKey;
use rsa::pkcs8::DecodePrivateKey as _;
use rsa::sha2::Sha256 as RsaSha256;
use rsa::signature::{SignatureEncoding, Signer as _};
use rsa::RsaPrivateKey;
use serde::Deserialize;
use sha2::Sha256;
use std::sync::{Arc, Mutex};

/// Visible alert shown on the lock screen. No laptop details.
pub const ALERT_TITLE: &str = "Costorah";
pub const ALERT_BODY: &str = "Your laptop needs a decision.";
pub const DEFAULT_TOPIC: &str = "com.costorah.phone";

const FCM_SCOPE: &str = "https://www.googleapis.com/auth/firebase.messaging";
const FCM_AUD: &str = "https://oauth2.googleapis.com/token";
const MAX_SECRET: usize = 64 * 1024;

/// One recorded native send, for tests.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NativeSend {
    pub platform: String,
    pub token: String,
    pub title: String,
    pub body: String,
    pub kind: String,
}

#[derive(Clone)]
pub enum Native {
    /// credentials missing: registration still works, sending is skipped
    Off,
    Live(Arc<Live>),
    /// tests: tokens pushed to; optional tokens reported as gone
    Memory {
        sent: Arc<Mutex<Vec<NativeSend>>>,
        gone: Arc<Mutex<Vec<String>>>,
    },
}

pub struct Live {
    fcm: Option<Fcm>,
    apns: Option<Apns>,
}

struct Fcm {
    project_id: String,
    email: String,
    key: RsaPrivateKey,
    access: Mutex<Option<(String, i64)>>,
}

struct Apns {
    key_id: String,
    team_id: String,
    topic: String,
    sandbox: bool,
    key: SigningKey,
    jwt: Mutex<Option<(String, i64)>>,
}

impl Native {
    pub fn from_env() -> Native {
        Native::from_lookup(&|k| std::env::var(k).ok().filter(|v| !v.is_empty()))
    }

    pub fn from_lookup(env: &dyn Fn(&str) -> Option<String>) -> Native {
        let fcm = load_fcm(env);
        let apns = load_apns(env);
        if fcm.is_none() && apns.is_none() {
            Native::Off
        } else {
            Native::Live(Arc::new(Live { fcm, apns }))
        }
    }

    pub fn off() -> Native {
        Native::Off
    }

    pub fn memory() -> Native {
        Native::Memory {
            sent: Arc::new(Mutex::new(vec![])),
            gone: Arc::new(Mutex::new(vec![])),
        }
    }

    pub fn sent(&self) -> Vec<NativeSend> {
        match self {
            Native::Memory { sent, .. } => sent.lock().unwrap().clone(),
            _ => vec![],
        }
    }

    /// Tests: the next send to `token` is treated as gone.
    pub fn mark_gone(&self, token: &str) {
        if let Native::Memory { gone, .. } = self {
            gone.lock().unwrap().push(token.to_string());
        }
    }

    pub fn configured_for(&self, platform: &str) -> bool {
        match self {
            Native::Off => false,
            Native::Memory { .. } => true,
            Native::Live(l) => match platform {
                "fcm" => l.fcm.is_some(),
                "apns" => l.apns.is_some(),
                _ => false,
            },
        }
    }
}

fn env_yes(v: Option<String>) -> bool {
    matches!(
        v.as_deref()
            .map(|s| s.trim().to_ascii_lowercase())
            .as_deref(),
        Some("yes" | "1" | "true" | "sandbox")
    )
}

/// A setting that is either the secret itself or a path to a file that holds it.
fn secret_or_path(raw: &str) -> Result<String, String> {
    let t = raw.trim();
    if t.is_empty() {
        return Err("empty".into());
    }
    if t.contains('\n') || t.starts_with('{') || t.contains("BEGIN") {
        if t.len() > MAX_SECRET {
            return Err("too large".into());
        }
        return Ok(t.to_string());
    }
    let meta = std::fs::metadata(t).map_err(|e| format!("{t}: {e}"))?;
    if meta.len() > MAX_SECRET as u64 {
        return Err(format!("{t}: too large"));
    }
    std::fs::read_to_string(t).map_err(|e| format!("{t}: {e}"))
}

#[derive(Deserialize)]
struct ServiceAccount {
    #[serde(default)]
    project_id: Option<String>,
    client_email: String,
    private_key: String,
}

fn load_fcm(env: &dyn Fn(&str) -> Option<String>) -> Option<Fcm> {
    let raw = env("COSTORAH_FCM_SERVICE_ACCOUNT")?;
    let json = match secret_or_path(&raw) {
        Ok(j) => j,
        Err(e) => {
            eprintln!("costorah-cloud: FCM service account could not be read ({e}); Android native push is off");
            return None;
        }
    };
    let sa: ServiceAccount = match serde_json::from_str(&json) {
        Ok(s) => s,
        Err(e) => {
            eprintln!("costorah-cloud: FCM service account is not valid JSON ({e}); Android native push is off");
            return None;
        }
    };
    let project_id = env("COSTORAH_FCM_PROJECT_ID")
        .or(sa.project_id)
        .filter(|s| !s.is_empty());
    let Some(project_id) = project_id else {
        eprintln!("costorah-cloud: COSTORAH_FCM_PROJECT_ID is missing; Android native push is off");
        return None;
    };
    if !project_id
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b':')
    {
        eprintln!("costorah-cloud: COSTORAH_FCM_PROJECT_ID is not a project id; Android native push is off");
        return None;
    }
    if sa.client_email.is_empty() || sa.private_key.is_empty() {
        eprintln!("costorah-cloud: FCM service account is missing client_email or private_key; Android native push is off");
        return None;
    }
    let key = match RsaPrivateKey::from_pkcs8_pem(sa.private_key.trim()) {
        Ok(k) => k,
        Err(_) => match rsa::pkcs1::DecodeRsaPrivateKey::from_pkcs1_pem(sa.private_key.trim()) {
            Ok(k) => k,
            Err(e) => {
                eprintln!("costorah-cloud: FCM private key could not be read ({e}); Android native push is off");
                return None;
            }
        },
    };
    Some(Fcm {
        project_id,
        email: sa.client_email,
        key,
        access: Mutex::new(None),
    })
}

fn load_apns(env: &dyn Fn(&str) -> Option<String>) -> Option<Apns> {
    let (Some(key_id), Some(team_id), Some(raw)) = (
        env("COSTORAH_APNS_KEY_ID"),
        env("COSTORAH_APNS_TEAM_ID"),
        env("COSTORAH_APNS_KEY"),
    ) else {
        if env("COSTORAH_APNS_KEY_ID").is_some()
            || env("COSTORAH_APNS_TEAM_ID").is_some()
            || env("COSTORAH_APNS_KEY").is_some()
        {
            eprintln!("costorah-cloud: APNs needs COSTORAH_APNS_KEY_ID, COSTORAH_APNS_TEAM_ID and COSTORAH_APNS_KEY; iOS native push is off");
        }
        return None;
    };
    let pem = match secret_or_path(&raw) {
        Ok(p) => p,
        Err(e) => {
            eprintln!("costorah-cloud: APNs key could not be read ({e}); iOS native push is off");
            return None;
        }
    };
    let key = match SigningKey::from_pkcs8_pem(pem.trim()) {
        Ok(k) => k,
        Err(e) => {
            eprintln!("costorah-cloud: APNs key could not be read ({e}); iOS native push is off");
            return None;
        }
    };
    let topic = env("COSTORAH_APNS_TOPIC")
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| DEFAULT_TOPIC.to_string());
    Some(Apns {
        key_id,
        team_id,
        topic,
        sandbox: env_yes(env("COSTORAH_APNS_SANDBOX")),
        key,
        jwt: Mutex::new(None),
    })
}

/// `platform` is `fcm` or `apns`. Tokens are device secrets: no whitespace, no path characters.
pub fn valid_token(platform: &str, token: &str) -> bool {
    if token.is_empty()
        || token.len() > 4096
        || token
            .bytes()
            .any(|b| b.is_ascii_whitespace() || b.is_ascii_control())
    {
        return false;
    }
    match platform {
        "fcm" => {
            token.len() >= 16
                && token
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || matches!(b, b':' | b'-' | b'_' | b'.'))
        }
        "apns" => {
            (32..=200).contains(&token.len())
                && token.len() % 2 == 0
                && token.bytes().all(|b| b.is_ascii_hexdigit())
        }
        _ => false,
    }
}

pub fn valid_platform(platform: &str) -> bool {
    platform == "fcm" || platform == "apns"
}

/// Kind the app uses to open the right screen. Only these two are sent.
pub fn valid_kind(kind: &str) -> bool {
    kind == "approval" || kind == "undo"
}

fn jwt_es256(k: &SigningKey, header: &str, claims: &str) -> String {
    let input = format!("{}.{}", b64(header.as_bytes()), b64(claims.as_bytes()));
    let sig: Signature = k.sign(input.as_bytes());
    format!("{input}.{}", b64(&sig.to_bytes()))
}

fn jwt_rs256(k: &RsaPrivateKey, header: &str, claims: &str) -> String {
    let input = format!("{}.{}", b64(header.as_bytes()), b64(claims.as_bytes()));
    let signer = RsaSigningKey::<RsaSha256>::new(k.clone());
    let sig = signer.sign(input.as_bytes());
    format!("{input}.{}", b64(&sig.to_vec()))
}

impl Fcm {
    fn access_token(&self, t: i64) -> Result<String, String> {
        {
            let g = self.access.lock().unwrap_or_else(|e| e.into_inner());
            if let Some((tok, exp)) = g.as_ref() {
                if *exp > t + 60 {
                    return Ok(tok.clone());
                }
            }
        }
        let header = r#"{"alg":"RS256","typ":"JWT"}"#;
        let claims = serde_json::json!({ "iss": self.email, "scope": FCM_SCOPE, "aud": FCM_AUD, "iat": t, "exp": t + 3600 }).to_string();
        let assertion = jwt_rs256(&self.key, header, &claims);
        let agent = ureq::AgentBuilder::new()
            .timeout(std::time::Duration::from_secs(10))
            .redirects(0)
            .build();
        let body = format!(
            "grant_type={}&assertion={}",
            urlencoding_form("urn:ietf:params:oauth:grant-type:jwt-bearer"),
            urlencoding_form(&assertion)
        );
        let res = agent
            .post(FCM_AUD)
            .set("Content-Type", "application/x-www-form-urlencoded")
            .send_string(&body)
            .map_err(|e| e.to_string())?;
        let text = res.into_string().map_err(|e| e.to_string())?;
        let v: serde_json::Value = serde_json::from_str(&text).map_err(|e| e.to_string())?;
        let tok = v["access_token"]
            .as_str()
            .ok_or_else(|| "FCM token response had no access_token".to_string())?
            .to_string();
        let exp = t + v["expires_in"].as_i64().unwrap_or(3600);
        *self.access.lock().unwrap_or_else(|e| e.into_inner()) = Some((tok.clone(), exp));
        Ok(tok)
    }

    fn send(&self, token: &str, kind: &str, t: i64) -> Sent {
        let access = match self.access_token(t) {
            Ok(a) => a,
            Err(e) => return Sent::Failed(e),
        };
        let url = format!(
            "https://fcm.googleapis.com/v1/projects/{}/messages:send",
            self.project_id
        );
        let payload = serde_json::json!({
            "message": {
                "token": token,
                "notification": { "title": ALERT_TITLE, "body": ALERT_BODY },
                "data": { "kind": kind },
                "android": { "priority": "HIGH" }
            }
        });
        let agent = ureq::AgentBuilder::new()
            .timeout(std::time::Duration::from_secs(10))
            .redirects(0)
            .build();
        match agent
            .post(&url)
            .set("Authorization", &format!("Bearer {access}"))
            .set("Content-Type", "application/json")
            .send_string(&payload.to_string())
        {
            Ok(_) => Sent::Ok,
            Err(ureq::Error::Status(code, res)) => {
                let body = res.into_string().unwrap_or_default();
                if fcm_gone(code, &body) {
                    Sent::Gone
                } else {
                    Sent::Failed(format!("FCM {code}"))
                }
            }
            Err(e) => Sent::Failed(e.to_string()),
        }
    }
}

fn fcm_gone(code: u16, body: &str) -> bool {
    if code == 404 {
        return true;
    }
    let Ok(v) = serde_json::from_str::<serde_json::Value>(body) else {
        return false;
    };
    let status = v["error"]["status"].as_str().unwrap_or("");
    if status == "NOT_FOUND" {
        return true;
    }
    v["error"]["details"]
        .as_array()
        .into_iter()
        .flatten()
        .any(|d| d["errorCode"].as_str() == Some("UNREGISTERED"))
}

impl Apns {
    fn provider_jwt(&self, t: i64) -> String {
        {
            let g = self.jwt.lock().unwrap_or_else(|e| e.into_inner());
            if let Some((tok, exp)) = g.as_ref() {
                if *exp > t + 60 {
                    return tok.clone();
                }
            }
        }
        let header = format!(r#"{{"alg":"ES256","kid":"{}"}}"#, self.key_id);
        let claims = serde_json::json!({ "iss": self.team_id, "iat": t }).to_string();
        let tok = jwt_es256(&self.key, &header, &claims);
        *self.jwt.lock().unwrap_or_else(|e| e.into_inner()) = Some((tok.clone(), t + 50 * 60));
        tok
    }

    fn send(&self, token: &str, kind: &str, t: i64) -> Sent {
        let host = if self.sandbox {
            "https://api.sandbox.push.apple.com"
        } else {
            "https://api.push.apple.com"
        };
        let url = format!("{host}/3/device/{token}");
        let payload = serde_json::json!({
            "aps": { "alert": { "title": ALERT_TITLE, "body": ALERT_BODY }, "sound": "default" },
            "kind": kind
        });
        let client = match reqwest::blocking::Client::builder()
            .http2_prior_knowledge()
            .timeout(std::time::Duration::from_secs(10))
            .redirect(reqwest::redirect::Policy::none())
            .build()
        {
            Ok(c) => c,
            Err(e) => return Sent::Failed(e.to_string()),
        };
        match client
            .post(&url)
            .header("authorization", format!("bearer {}", self.provider_jwt(t)))
            .header("apns-topic", &self.topic)
            .header("apns-push-type", "alert")
            .header("apns-priority", "10")
            .header("content-type", "application/json")
            .body(payload.to_string())
            .send()
        {
            Ok(res) => {
                let code = res.status().as_u16();
                if code == 200 {
                    Sent::Ok
                } else {
                    let body = res.text().unwrap_or_default();
                    if apns_gone(code, &body) {
                        Sent::Gone
                    } else {
                        Sent::Failed(format!("APNs {code}"))
                    }
                }
            }
            Err(e) => Sent::Failed(e.to_string()),
        }
    }
}

fn apns_gone(code: u16, body: &str) -> bool {
    if code == 410 {
        return true;
    }
    let Ok(v) = serde_json::from_str::<serde_json::Value>(body) else {
        return false;
    };
    matches!(
        v["reason"].as_str(),
        Some("Unregistered" | "ExpiredToken" | "BadDeviceToken")
    )
}

fn urlencoding_form(s: &str) -> String {
    let mut out = String::new();
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char)
            }
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}

/// Send one native push (blocking; call from a blocking task). Missing credentials skip with a log line.
pub fn send(n: &Native, platform: &str, token: &str, kind: &str) -> Sent {
    let kind = if valid_kind(kind) { kind } else { "approval" };
    match n {
        Native::Off => Sent::Ok,
        Native::Memory { sent, gone } => {
            if gone.lock().unwrap().iter().any(|t| t == token) {
                return Sent::Gone;
            }
            sent.lock().unwrap().push(NativeSend {
                platform: platform.to_string(),
                token: token.to_string(),
                title: ALERT_TITLE.to_string(),
                body: ALERT_BODY.to_string(),
                kind: kind.to_string(),
            });
            Sent::Ok
        }
        Native::Live(live) => {
            let t = now();
            match platform {
                "fcm" => match &live.fcm {
                    Some(f) => f.send(token, kind, t),
                    None => {
                        eprintln!(
                            "costorah-cloud: native push skipped: FCM credentials are not set"
                        );
                        Sent::Ok
                    }
                },
                "apns" => match &live.apns {
                    Some(a) => a.send(token, kind, t),
                    None => {
                        eprintln!(
                            "costorah-cloud: native push skipped: APNs credentials are not set"
                        );
                        Sent::Ok
                    }
                },
                _ => Sent::Failed("unknown platform".into()),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tokens_and_platforms() {
        assert!(valid_platform("fcm") && valid_platform("apns"));
        assert!(!valid_platform("web") && !valid_platform("FCM"));
        assert!(valid_token("fcm", "dXExampleTokenValue01:APA91bH"));
        assert!(!valid_token("fcm", "short"));
        assert!(!valid_token("fcm", "has space in token!!!!"));
        assert!(!valid_token("fcm", "https://evil.example/x"));
        let apns = "aa".repeat(32);
        assert!(valid_token("apns", &apns));
        assert!(!valid_token("apns", "not-hex-and-too-short"));
        assert!(!valid_token("apns", &("gg".repeat(32))));
        assert!(!valid_token("web", &apns));
    }

    #[test]
    fn missing_credentials_leave_native_off() {
        let n = Native::from_lookup(&|_| None);
        assert!(matches!(n, Native::Off));
        assert!(!n.configured_for("fcm") && !n.configured_for("apns"));
        assert!(matches!(
            send(&n, "fcm", "dXExampleTokenValue01:APA91bH", "approval"),
            Sent::Ok
        ));
    }

    #[test]
    fn memory_records_generic_alert_and_kind() {
        let n = Native::memory();
        let token = "dXExampleTokenValue01:APA91bH";
        assert!(matches!(send(&n, "fcm", token, "approval"), Sent::Ok));
        let s = n.sent();
        assert_eq!(s.len(), 1);
        assert_eq!(
            (s[0].title.as_str(), s[0].body.as_str(), s[0].kind.as_str()),
            (ALERT_TITLE, ALERT_BODY, "approval")
        );
        assert!(!s[0].body.contains("git") && !s[0].title.contains("Bash"));
        n.mark_gone(token);
        assert!(matches!(send(&n, "fcm", token, "approval"), Sent::Gone));
    }

    #[test]
    fn fcm_and_apns_gone_detection() {
        assert!(fcm_gone(404, ""));
        assert!(fcm_gone(
            400,
            r#"{"error":{"status":"NOT_FOUND","details":[{"errorCode":"UNREGISTERED"}]}}"#
        ));
        assert!(!fcm_gone(401, r#"{"error":{"status":"UNAUTHENTICATED"}}"#));
        assert!(apns_gone(410, r#"{"reason":"Unregistered"}"#));
        assert!(apns_gone(400, r#"{"reason":"BadDeviceToken"}"#));
        assert!(!apns_gone(403, r#"{"reason":"InvalidProviderToken"}"#));
    }
}
