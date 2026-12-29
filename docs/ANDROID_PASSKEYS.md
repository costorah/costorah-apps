# Passkeys in the Android app

A passkey answer names where it was made. On the web that is the cloud's own address, and the cloud and every laptop
accept nothing else. An Android app that uses a passkey itself, also in its WebView, is named by its signing key instead
(`android:apk-key-hash:...`), so its answers are refused.

The app therefore opens a page of the cloud in a browser tab, an
[Auth Tab](https://developer.chrome.com/docs/android/custom-tabs/guide-auth-tab). The page does the passkey step on the
cloud's own address, and the tab hands a one-time code back to the app. What the cloud and the laptops accept is the same
as before.

Code: `crates/costorah-cloud/src/app_passkey.rs`, `src/web/app-passkey.html`, `src/web/app-passkey.js`.
Tests: `crates/costorah-cloud/tests/app_passkey.rs`.

## The steps

```mermaid
sequenceDiagram
  participant A as Android app
  participant T as Browser tab
  participant C as Cloud
  A->>A: make a secret (32 random bytes) and keep it
  A->>C: POST /v1/app/start {purpose, secret_hash, ...}
  C-->>A: ceremony, url
  A->>T: open url (/app/passkey#CEREMONY)
  T->>C: POST /v1/app/page {ceremony}
  C-->>T: what to show, passkey options
  T->>T: the person reads it, then uses the passkey
  T->>C: POST /v1/app/page/done {ceremony, credentials}
  C-->>T: return address with a one-time code
  T->>A: Android hands the return address to the app
  A->>C: POST /v1/app/finish {ceremony, code, secret}
  C-->>A: the result (and the session, for a sign-in)
```

1. **Before it starts**, the app reads `GET /v1/app`: `{version, return_url, package, certs}`. A 404 is a cloud without
   this page. The app also checks that its own signing certificate is in `certs`, because otherwise the browser would
   refuse to hand the result back. `start` refuses by itself when the cloud has no certificate set. Both happen before
   an e-mail code, a recovery code or an invite is sent.
2. **`start`** takes a purpose and `secret_hash`, the base64url SHA-256 of the app's secret (as PKCE's `S256`):

   | Purpose | Other fields | Needs the app's session |
   |---|---|---|
   | `sign_in` | `email` | no |
   | `sign_up` | `email`, `code`, `invite?`, `name?` | no |
   | `recover` | `email`, `code`, `recovery_code`, `name?`, `keep_passkeys` | no |
   | `add_passkey` | `name?` | yes, signed in within 10 minutes |
   | `approve` | `id` | yes |
   | `put_back` | `laptops: [{device_id, offers}]` | yes |
   | `kill_off` | | yes |

   The server makes the challenge. For approve, put back and kill switch off it makes it from its own records, and one
   for each laptop when files are put back. It answers `{ceremony, url, expires_in}`.
3. **The page** gets what to show and the passkey options for the ceremony in its address. It shows the account and what
   is about to happen (the laptop, the tool and the call; the file names; the laptops that start again) before the
   button that asks for the passkey.
4. **`page/done`** checks the answers and changes nothing yet. A wrong answer can be tried again on the page. A right one
   closes the step for the page and gives the return address with a code.
5. **`finish`** needs the code, the secret and, for a step that belongs to a session, that same session. It deletes the
   step and then calls the functions that the web app's own endpoints use, which check the passkey answer again. The
   session cookie and new recovery codes are only in this answer.

Cancel returns `?error=cancelled` and leaves the step open until its time is over, so the app can open it again.

A step lasts 5 minutes, or as long as the laptop still waits when that is shorter. The code lasts 2 minutes.

## Threats

| Threat | What stands in the way |
|---|---|
| The page is used to sign something else | it takes no challenge, text or account from its address or from the caller, only the number of a step. Extra fields sent to `start` are ignored (`an_approval_is_what_the_laptop_checks`) |
| Someone starts a sign-in with a victim's e-mail address and sends them the link | nothing comes back to the sender: `start` and `page` never give a result, and there is nothing to poll. The code goes to the browser the victim uses, and the sender does not have it. The page also says to go on only when the person started it (`sending_the_link_to_someone_gives_the_sender_nothing`) |
| The code is seen by someone (a log, another app, the browser history) | it is useless without the secret, which never leaves the app until `finish`. A wrong try does not use the step up, so seeing the code is not enough to spoil it either (`only_the_app_that_started_a_step_finishes_it`) |
| Another app on the phone answers to the same return address | see the next section |
| Another app on the phone starts its own sign-in, with its own secret, and shows the person the real page | the browser hands the return address only to an app whose certificate the cloud lists, so that app never gets the code |
| An old step is used again, or late | one use, short times, and a new step has new challenges (`a_step_works_once_and_not_for_long`) |
| An answer for one purpose is used for another, or one account's for another | the purpose and account are fixed in the server's row at `start`; `finish` takes neither (`answers_for_one_purpose_do_nothing_for_another`, `only_the_app_that_started_a_step_finishes_it`) |
| The browser is signed in to another account | the page neither reads nor sets that session for the step, and says so when the accounts differ (`the_page_says_when_the_browser_is_signed_in_to_another_account`) |
| Codes or sessions in addresses, logs or referrers | the ceremony's number comes after `#`, which browsers do not send. E-mail codes, recovery codes, passkey answers and the secret travel in request bodies only. The one-time code is in the return address; `referrer-policy` is `no-referrer`, and the nginx log in `deploy/gcp` leaves out everything after `?` |
| Another site calls these addresses | JSON bodies, the `Origin` check on every write, `SameSite=Strict` cookies and the same Content-Security-Policy as the web app (`other_sites_are_refused`) |
| A failed or cancelled passkey step costs the invite | it does not: `finish` uses up the invite when it makes the account, as on the web. A failed or cancelled passkey can be tried again while the step lasts, and after that a new sign-up can use the same invite (`an_invite_is_not_lost_to_the_tab`). The invite is not reserved meanwhile: if it is used up, stopped or expires first, `finish` refuses and no account is made |
| Steps pile up | 5 unfinished ones for each session, and the limits that the web app's sign-in and sign-up have |
| A breached cloud | as in the [threat model](THREAT_MODEL.md): the page comes from the server, so a breached cloud can show one thing and ask for a signature over another call that a laptop is waiting on |

While a step runs, the database holds the public options, the passkey's answer, and hashes of the secret, the code and the
session. The row is deleted at `finish` or when its time is over.

## Why the tab returns to an https address

An Auth Tab can return to a scheme of the app's own (`com.costorah.phone://...`) or to an https address.

| | Own scheme | https |
|---|---|---|
| Who gets the result | the app that opened the tab. Nothing checks who that is | the app that opened the tab, and only if the site's `assetlinks.json` names its package and certificate |
| Another app registers the same address | an Auth Tab does not ask who registered it, so nothing | the same |
| Another app starts its own step and opens the real page | it gets the code, and has its own secret: **it is signed in as the person** if they go on | the browser gives it an error and no code |
| Needs | nothing | `COSTORAH_ANDROID_CERT_SHA256` on the cloud ([guide](GUIDE.md#costorah-cloud-optional)) |

The third row decides it: the cloud uses `https://YOUR-CLOUD/app/return`. The app must be signed with a listed key, and
`assetlinks.json` must be served, before any passkey step in the app can work.

Chrome compares host and path exactly and takes the page's navigation before it loads. `/app/return` loads only when no app
took it. It then takes the code out of the address bar and says that nothing was changed.

A cloud on plain http, which can only be localhost, returns to `com.costorah.phone.dev://return`, because an Auth Tab
accepts no http address. Only debug builds of the app accept that.

## Browsers without Auth Tab

Auth Tab needs Chrome 137 or newer, or another browser that has it. The AndroidX library otherwise opens an ordinary
Custom Tab, which cannot return a result to the app that opened it. The result would have to come as a link that Android
opens in some app: for https only a verified one gets it, for an own scheme any app that registered it, and the app
would have to accept links from anyone. The secret still protects the code, but an app that started its own step has a
secret as well.

The app therefore does not use the fallback. It says which browser is needed, before a code or an invite is used.

## What is not proven

The page and the cloud were driven end to end in desktop Chrome with a virtual passkey, up to a real `aineb-agent` that
checked the signatures. What an Auth Tab does on a phone (the certificate check, handing back the address) is taken
from the documentation and from the source of Chromium and AndroidX. It has not been tried on a device.
