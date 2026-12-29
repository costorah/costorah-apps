//! Digital Asset Links: `/.well-known/assetlinks.json` tells Android that the Costorah phone app belongs to this cloud's
//! domain. The browser asks for it before it hands the result of a passkey step back to the app (`app_passkey.rs`). It does
//! not change which passkey answers the cloud or the laptops accept.
//!
//! The file names the app's signing certificates, so it is served only when `COSTORAH_ANDROID_CERT_SHA256` is set;
//! until then the address answers 404.

use crate::St;
use axum::extract::State;
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use axum::Json;
use serde_json::{json, Value};

/// The `applicationId` in apps/android/app/build.gradle.kts.
pub const PACKAGE: &str = "com.costorah.phone";

/// What Google's Credential Manager guide asks for, also for a WebView
/// (<https://developer.android.com/identity/credential-manager/prerequisites>). The first opens links in the app only if
/// the app itself also declares them in its manifest.
const RELATIONS: [&str; 2] = ["delegate_permission/common.handle_all_urls", "delegate_permission/common.get_login_creds"];

/// The value of `COSTORAH_ANDROID_CERT_SHA256`: SHA-256 certificate fingerprints separated by commas, each 32 bytes in
/// hex with colons between them, in either case. Returned in upper case, as Google writes them, each one once.
pub fn parse_fingerprints(v: &str) -> Result<Vec<String>, String> {
    let mut out: Vec<String> = vec![];
    for (i, f) in v.split(',').map(str::trim).enumerate().filter(|(_, f)| !f.is_empty()) {
        let bytes: Vec<&str> = f.split(':').collect();
        let wrong = |why: &str| format!("fingerprint {} {why}; expected a SHA-256 certificate fingerprint: 32 bytes in hex with colons between them (AB:CD:...), several separated by commas", i + 1);
        if !bytes.iter().all(|b| b.len() == 2 && b.bytes().all(|c| c.is_ascii_hexdigit())) {
            return Err(wrong("is not pairs of hex digits with colons between them"));
        }
        if bytes.len() != 32 {
            return Err(wrong(&format!("has {} bytes{}", bytes.len(), if bytes.len() == 20 { " (that is a SHA-1 fingerprint)" } else { "" })));
        }
        let f = f.to_ascii_uppercase();
        if !out.contains(&f) {
            out.push(f);
        }
    }
    if out.is_empty() {
        return Err("no fingerprint in it; leave it unset to serve no assetlinks.json".into());
    }
    Ok(out)
}

fn statements(fingerprints: &[String]) -> Value {
    json!([{
        "relation": RELATIONS,
        "target": { "namespace": "android_app", "package_name": PACKAGE, "sha256_cert_fingerprints": fingerprints },
    }])
}

pub async fn assetlinks(State(st): St) -> Response {
    if st.android_certs.is_empty() {
        return StatusCode::NOT_FOUND.into_response();
    }
    Json(statements(&st.android_certs)).into_response()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fp(byte: &str) -> String {
        [byte; 32].join(":")
    }

    #[test]
    fn fingerprints_are_normalized() {
        assert_eq!(parse_fingerprints(&fp("ab")).unwrap(), [fp("AB")]);
        assert_eq!(parse_fingerprints(&format!(" {} , {},{},", fp("ab"), fp("0C"), fp("AB"))).unwrap(), [fp("AB"), fp("0C")]);
    }

    #[test]
    fn malformed_fingerprints_are_refused() {
        let err = |v: &str| parse_fingerprints(v).unwrap_err();
        for v in ["", " ", ","] {
            assert!(err(v).contains("no fingerprint"), "{v:?}");
        }
        assert!(err(&["ab"; 20].join(":")).contains("SHA-1"));
        assert!(err(&["ab"; 31].join(":")).contains("has 31 bytes"));
        assert!(err(&["ab"; 33].join(":")).contains("has 33 bytes"));
        let no_colons = "ab".repeat(32);
        let two_without_comma = format!("{} {}", fp("ab"), fp("cd"));
        let with_label = format!("SHA256: {}", fp("ab"));
        for v in [no_colons.as_str(), &two_without_comma, &with_label, &fp("zz"), &fp("a"), &format!("{}:", fp("ab")), &fp("é"), "YOUR_FINGERPRINT"] {
            assert!(err(v).contains("is not pairs of hex digits"), "{v}");
        }
        // the message says which one is wrong
        assert!(err(&format!("{},nope", fp("ab"))).starts_with("fingerprint 2 "));
    }
}
