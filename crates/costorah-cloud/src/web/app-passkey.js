// The page the Android app opens for a passkey step (docs/ANDROID_PASSKEYS.md). Everything it signs and shows comes
// from the server, for the step named after "#" in the address; the address itself never holds anything to sign.
"use strict";

const $ = (id) => document.getElementById(id);
const id = location.hash.slice(1);
let step = null;
const answers = [];

function text(tag, cls, t) {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  e.textContent = t;
  return e;
}

function say(t) { $("msg").textContent = t; }

function end(title, why) {
  step = null;
  $("step").hidden = true;
  $("title").textContent = title;
  say(why);
}

async function post(path, body) {
  const r = await fetch(path, { method: "POST", headers: { "content-type": "application/json" }, credentials: "same-origin", body: JSON.stringify(body) });
  let v = {};
  try { v = await r.json(); } catch (_) {}
  if (!r.ok) { const e = new Error(v.error || "The server answered " + r.status + "."); e.status = r.status; throw e; }
  return v;
}

const files = (n) => (n === 1 ? "1 file" : n + " files");

const SHOW = {
  sign_in: () => ["Sign in to the Costorah app", "Continue with passkey", [text("p", "", "The Costorah app on this phone will be signed in to this account.")]],
  sign_up: () => ["Create your account", "Create my passkey", [text("p", "", "You make a passkey for your new account. The Costorah app on this phone will be signed in to it.")]],
  recover: (s) => ["Recover your account", "Make a new passkey", [text("p", "", s.keep_passkeys ? "You make a new passkey. Your older passkeys keep working." : "You make a new passkey. Your older passkeys stop working."),
    text("p", "", "Every browser is signed out, and the Costorah app on this phone is signed in.")]],
  add_passkey: () => ["Add a passkey", "Add a passkey", [text("p", "", "The new passkey can sign in to this account. Each laptop accepts approvals from it only after you confirm it there.")]],
  approve: (s) => ["Approve this step?", "Approve with passkey", [text("p", "", s.device + " wants to use " + s.tool + ":"), text("code", "code-box", s.summary)]],
  put_back: (s) => {
    const list = text("ul", "app-files", "");
    for (const f of s.files) {
      const li = text("li", "", f.file);
      li.append(text("span", "quiet", [f.project, f.device].filter(Boolean).join(", ")));
      list.append(li);
    }
    return ["Put " + files(s.files.length) + " back?", "Put " + files(s.files.length) + " back with passkey", [list]];
  },
  kill_off: (s) => ["Turn agents back on?", "Turn agents back on with passkey", [text("p", "", "The kill switch goes off, and agents can work again on " + (s.devices.length ? s.devices.join(", ") : "your laptops") + ".")]],
};

function leave(query) {
  // not a form or a link: Android hands a page's own navigation to this address back to the app
  location.replace(step.return_url + query);
}

async function go() {
  const { options } = step;
  say("");
  $("go").disabled = true;
  try {
    // one signature for each laptop when files are put back; what is signed already is kept if one is cancelled
    while (answers.length < options.length) {
      const o = options[answers.length].publicKey;
      const cred = o.user
        ? await navigator.credentials.create({ publicKey: PublicKeyCredential.parseCreationOptionsFromJSON(o) })
        : await navigator.credentials.get({ publicKey: PublicKeyCredential.parseRequestOptionsFromJSON(o) });
      answers.push(cred.toJSON());
    }
    const r = await post("/v1/app/page/done", { ceremony: id, credentials: answers });
    $("step").hidden = true;
    $("title").textContent = "Going back to the app";
    location.replace(r.return_to);
  } catch (e) {
    if (!step) return; // it ran out of time meanwhile, and the page says so
    if (e.status === 410) return end("This step has ended", e.message);
    // the server turned the answers down: sign again. Without a status the server was not reached, so they are kept
    if (e.status) answers.length = 0;
    say(e.name === "NotAllowedError" ? "The passkey step was cancelled or took too long. You can try again."
      : e.name === "InvalidStateError" ? "This device already has a passkey for this account."
      : e.name === "TypeError" && !e.status ? "Costorah could not be reached. Check your connection and try again."
      : e.message);
  } finally {
    $("go").disabled = false;
  }
}

async function start() {
  if (location.pathname === "/app/return") {
    // only seen when the browser did not hand this address to the app
    history.replaceState(null, "", "/app/return");
    return end("Go back to the Costorah app", "This browser could not hand the result to the app, so nothing was changed. Close this page and start again in the Costorah app.");
  }
  if (!id) return end("Open this from the Costorah app", "This page does a passkey step that the Costorah app starts.");
  if (!window.PublicKeyCredential || !PublicKeyCredential.parseRequestOptionsFromJSON) return end("This browser is too old", "Update it, then start again in the Costorah app.");
  try {
    step = await post("/v1/app/page", { ceremony: id });
  } catch (e) {
    return end(e.status === 410 ? "This step has ended" : "Something went wrong", e.status ? e.message : "Costorah could not be reached. Close this page and start again in the Costorah app.");
  }
  const [title, button, what] = SHOW[step.purpose](step.show);
  $("title").textContent = title;
  $("email").textContent = step.email;
  $("account").hidden = false;
  $("go").textContent = button;
  $("what").replaceChildren(...what);
  if (step.options.length > 1) $("what").append(text("p", "hint", "Your passkey is asked for once for each laptop: " + step.options.length + " times."));
  if (step.browser_email) {
    $("other").textContent = "This browser is signed in to Costorah as " + step.browser_email + ". This step is for " + step.email + " and does not change that.";
    $("other").hidden = false;
  }
  $("step").hidden = false;
  setTimeout(() => { if (step) end("This step has ended", "It took too long. Go back to the Costorah app and start again."); }, step.expires_in * 1000);
}

$("go").addEventListener("click", go);
$("back").addEventListener("click", () => leave("?error=cancelled"));
start();
