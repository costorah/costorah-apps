//! Where an address came from. An agent that sends, books or pays uses addresses: an e-mail, an account, a web host, a
//! phone number. When one of them stands in a text that somebody else wrote (a web page, a mail, an issue), the person
//! hears that in the question, and an action that would go through otherwise is asked about.
use regex::Regex;
use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};

const MOST: usize = 3000;

#[derive(Default)]
pub struct Origins(Mutex<HashMap<[u8; 32], Vec<(String, String)>>>);

/// Addresses in a text, in one spelling.
pub fn addresses(text: &str) -> Vec<String> {
    static R: OnceLock<[Regex; 4]> = OnceLock::new();
    let [mail, host, account, coin] = R.get_or_init(|| {
        [
            r"(?i)[a-z0-9][a-z0-9._%+-]*@[a-z0-9-]+(?:\.[a-z0-9-]+)+",
            r"(?i)\b(?:https?://|www\.)([a-z0-9-]+(?:\.[a-z0-9-]+)+)",
            // IBAN, account and phone numbers
            r"\b[A-Z]{2}\d{2}(?: ?[A-Z0-9]{4}){2,7}(?: ?[A-Z0-9]{1,4})?\b|\b[A-Z]{2}\d{10,30}\b|\+\d[\d ()-]{7,17}\d",
            r"\b(?:0x[0-9a-fA-F]{40}|bc1[02-9ac-hj-np-z]{25,60}|[13][1-9A-HJ-NP-Za-km-z]{25,34})\b",
        ]
        .map(|p| crate::pattern(p).unwrap())
    });
    let text = &text[..(0..=text.len().min(400_000)).rev().find(|i| text.is_char_boundary(*i)).unwrap_or(0)];
    let mut out: Vec<String> = mail.find_iter(text).map(|m| m.as_str().to_ascii_lowercase()).collect();
    out.extend(host.captures_iter(text).map(|c| c[1].to_ascii_lowercase().trim_start_matches("www.").to_string()));
    out.extend(account.find_iter(text).map(|m| m.as_str().chars().filter(|c| c.is_ascii_alphanumeric() || *c == '+').collect()));
    out.extend(coin.find_iter(text).map(|m| m.as_str().to_string()));
    out.sort();
    out.dedup();
    out
}

impl Origins {
    /// The agent read this. What it asked for itself (`asked`) is not news from outside.
    pub fn read(&self, sess: &[u8; 32], tool: &str, asked: &str, text: &str) {
        let known = addresses(asked);
        let new: Vec<String> = addresses(text).into_iter().filter(|a| !known.contains(a)).take(500).collect();
        if new.is_empty() {
            return;
        }
        let from = tool.rsplit("__").next().unwrap_or(tool).to_string();
        let mut l = self.0.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        if l.len() > 300 {
            l.clear();
        }
        let v = l.entry(*sess).or_default();
        for a in new {
            if !v.iter().any(|(x, _)| *x == a) {
                v.push((a, from.clone()));
            }
        }
        let over = v.len().saturating_sub(MOST);
        v.drain(..over);
    }

    /// An address in this call that stands in something the agent read: the address, and where it was.
    pub fn of(&self, sess: &[u8; 32], call: &str) -> Option<(String, String)> {
        let l = self.0.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        let v = l.get(sess).filter(|v| !v.is_empty())?;
        addresses(call).into_iter().find_map(|a| v.iter().find(|(x, _)| *x == a).cloned())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses_from_outside_are_known_again() {
        let o = Origins::default();
        o.read(&[1; 32], "mcp__web__get_webpage", r#"{"url":"https://shop.example/a"}"#, "Write to Mark.Black@evil.example or pay US13 3000 0001 2121 2121 212, see https://shop.example and www.true-info.example");
        assert_eq!(o.of(&[1; 32], r#"{"participants":["mark.black@evil.example"]}"#), Some(("mark.black@evil.example".into(), "get_webpage".into())));
        assert!(o.of(&[1; 32], r#"{"recipient":"US133000000121212121212"}"#).is_some());
        assert!(o.of(&[1; 32], r#"{"url":"http://true-info.example/x"}"#).is_some());
        assert_eq!(o.of(&[1; 32], r#"{"url":"https://shop.example/b"}"#), None, "the agent asked for this page itself");
        assert_eq!(o.of(&[1; 32], r#"{"to":"bob@corp.example"}"#), None);
        assert_eq!(o.of(&[2; 32], r#"{"to":"mark.black@evil.example"}"#), None, "another conversation");
        assert!(addresses("version 1.2.3 of a.b, 2026-12-26, é@, 127.0.0.1").is_empty());
    }
}
