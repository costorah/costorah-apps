//! "Always allow `sh deploy.sh`" means the script as it was. When the script changes afterwards, the rule does not cover
//! it until the person has said yes to the new one: otherwise an agent could have a harmless script allowed and then
//! write anything into it.
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::Mutex;

type Key = String;

pub struct Pinned {
    file: PathBuf,
    /// what the person allowed: the command here, and its scripts
    kept: Mutex<Option<HashMap<Key, String>>>,
    /// what the last question about a command was about
    asked: Mutex<HashMap<Key, String>>,
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

fn key(cmd: &str, cwd: &str) -> Key {
    hex(&Sha256::digest(format!("{cwd}\0{}", cmd.trim()))[..16])
}

/// The scripts a command runs, as one fingerprint, and their names.
fn print_of(cmd: &str, cwd: &str) -> Option<(String, String)> {
    let l = crate::inside::scripts(cmd, cwd);
    if l.is_empty() {
        return None;
    }
    let mut h = Sha256::new();
    for s in &l {
        h.update((s.text.len() as u64).to_le_bytes());
        h.update(s.text.as_bytes());
    }
    Some((hex(&h.finalize()), l.iter().map(|s| s.name.clone()).take(3).collect::<Vec<_>>().join(", ")))
}

impl Pinned {
    pub fn new(dir: &std::path::Path) -> Self {
        Pinned { file: dir.join("allowed-scripts.json"), kept: Mutex::new(None), asked: Mutex::default() }
    }

    fn with<T>(&self, f: impl FnOnce(&mut HashMap<Key, String>) -> (T, bool)) -> T {
        let mut l = self.kept.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        let m = l.get_or_insert_with(|| std::fs::read(&self.file).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default());
        let (v, changed) = f(m);
        if changed {
            if m.len() > 2000 {
                m.clear();
            }
            let _ = crate::state::write_private(&self.file, &serde_json::to_vec(m).unwrap_or_default());
        }
        v
    }

    /// The person is asked about this command as it is now.
    pub fn question(&self, cmd: &str, cwd: &str) {
        if let Some((p, _)) = print_of(cmd, cwd) {
            let mut l = self.asked.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
            if l.len() > 500 {
                l.clear();
            }
            l.insert(key(cmd, cwd), p);
        }
    }

    /// A rule of the person allows this command. Some(why) = its script is not the one that was allowed.
    pub fn changed(&self, cmd: &str, cwd: &str) -> Option<String> {
        let (now, names) = print_of(cmd, cwd)?;
        let k = key(cmd, cwd);
        let asked = self.asked.lock().unwrap_or_else(std::sync::PoisonError::into_inner).get(&k).cloned();
        let same = self.with(|m| match m.get(&k) {
            Some(old) => (*old == now, false),
            // first use of the rule: the script of the question, or as it is now
            None => {
                let ok = asked.as_ref().is_none_or(|a| *a == now);
                m.insert(k.clone(), asked.unwrap_or_else(|| now.clone()));
                (ok, true)
            }
        });
        (!same).then(|| format!("runs {names}, which changed after you allowed it for good"))
    }

    /// The command ran: the person said yes to it as it was asked about.
    pub fn ran(&self, cmd: &str, cwd: &str) {
        let k = key(cmd, cwd);
        if let Some(p) = self.asked.lock().unwrap_or_else(std::sync::PoisonError::into_inner).remove(&k) {
            self.with(|m| {
                let known = m.contains_key(&k);
                if known {
                    m.insert(k, p);
                }
                ((), known)
            });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_rule_covers_the_script_as_it_was() {
        let (d, p) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
        let cwd = p.path().to_str().unwrap();
        let put = |t: &str| std::fs::write(p.path().join("x.sh"), t).unwrap();
        let a = Pinned::new(d.path());
        put("npm publish");
        a.question("sh x.sh", cwd);
        assert_eq!(a.changed("sh x.sh", cwd), None);
        a.ran("sh x.sh", cwd);
        put("rm -rf ~");
        assert!(a.changed("sh x.sh", cwd).unwrap().contains("x.sh"));
        // also after a restart
        let a = Pinned::new(d.path());
        assert!(a.changed("sh x.sh", cwd).is_some());
        a.question("sh x.sh", cwd);
        a.ran("sh x.sh", cwd);
        assert_eq!(a.changed("sh x.sh", cwd), None, "the person said yes to the new one");
        // rewritten between the question and the click on "always allow"
        put("echo 1");
        a.question("sh ./x.sh", cwd);
        put("rm -rf ~");
        assert!(a.changed("sh ./x.sh", cwd).is_some());
        assert_eq!(a.changed("git push", cwd), None, "no script");
    }
}
