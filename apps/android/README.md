# Costorah for Android

Native phone app for Costorah Personal. It talks to the same cloud HTTP API as the web app at `/approve`: passkey sign-in, waiting approvals, deleted-file undo, and the remote kill switch.

**Passkeys are expected to fail in this app today**, so you cannot sign in with it yet, and every other screen is behind sign-in. See [Passkeys do not work yet](#passkeys-do-not-work-yet). Until that is fixed, use `/approve` in the phone's browser.

Default cloud origin: `https://app.costorah.com`. You can point the app at another origin on the sign-in screen or under Account.

This project lives in `apps/android` only. It does not change the Rust crates.

## What the app is built to do

- Sign in with a passkey, create an account, or recover with a recovery code
- List waiting approval requests; **Approve with passkey** or **Deny**
- Show deleted files; **Put back with passkey** or **Keep deleted**; pick files on the Undo tab
- Turn the kill switch on (asks for confirmation first, no passkey) and off (passkey required)
- Show the signed-in account, passkeys, and laptops; add a passkey; sign out

Approving, putting files back, and turning agents back on always ask for a passkey. There is no path that skips it: when the passkey check cannot run or does not finish, the app shows why and does nothing else.

Keep deleted is local to this phone, the same as the web app.

## Open and build

1. Install [Android Studio](https://developer.android.com/studio) with Android SDK 35 and JDK 17 or newer.
2. Open the `apps/android` folder in Android Studio (File → Open). Let Gradle sync.
3. Or from a terminal, with `ANDROID_HOME` pointing at the SDK:

```sh
cd apps/android
./gradlew assembleDebug
```

The debug APK is `app/build/outputs/apk/debug/app-debug.apk`.

`local.properties` is created by Android Studio and should contain `sdk.dir=...`. It is gitignored.

A release build is unsigned until a signing key is set up:

```sh
./gradlew assembleRelease
```

Unit tests and lint:

```sh
./gradlew testDebugUnitTest testReleaseUnitTest lintDebug lintRelease
```

The first test run downloads Robolectric's Android jars from Maven Central (about 350 MB).

### What has been tested

- Unit tests: challenge hashes, origin rules for each build type, dropping a saved http origin, what happens when a passkey ceremony fails or never answers, and the "Stop all agents now" confirmation (Compose on Robolectric, not a device).
- Debug and release builds compile, and lint runs on both.

Not tested: the app has never been installed on a phone or emulator. No passkey ceremony, no sign-in, and no request to a real cloud has been run from it.

## Point the app at a cloud origin

On first launch the origin field defaults to `https://app.costorah.com`.

- Production: `https://app.costorah.com`
- Local cloud, debug builds only: `http://localhost:<port>`. The cloud itself accepts a plain http origin only for `localhost` and `127.0.0.1`, so forward the port to the phone with `adb reverse tcp:<port> tcp:<port>`, and use the same origin the cloud is configured with.

Release builds refuse plain http. The origin field shows a message when you enter an http address, and `network_security_config.xml` blocks unencrypted traffic. If an earlier build saved an http origin, a release build drops it with its session and goes back to the default. Debug builds allow http through `src/debug`.

Changing the origin clears the saved session.

The laptop must use the same cloud:

```sh
aineb-agent login --server https://app.costorah.com
```

## How the client uses the current API

The app stores the session cookie (`__Host-costorah` on HTTPS, `costorah_session` on HTTP) and sends `Origin: <cloud origin>` on API calls. Cookie-authenticated writes on the cloud require that Origin header to match the configured web origin.

| Action | API |
|---|---|
| Sign in | `POST /v1/login/start`, passkey get, `POST /v1/login/finish` |
| Sign up | `POST /v1/signup/email`, `/verify`, passkey create, `/finish` |
| Session | `GET /v1/me`, `POST /v1/logout` |
| Approvals | `GET /v1/approvals`, `POST /v1/approvals/{id}` `{decision, assertion}` |
| Undo | `GET /v1/undo`, `POST /v1/undo` `{device_id, offers, asked_at, assertion}` |
| Kill switch | `GET/POST /v1/kill` `{on, assertion?}` |

Approval, undo, and kill-off challenges are the SHA-256 values in `crates/aineb-core/src/passkey.rs`. Deny does not need a passkey.

## Passkeys do not work yet

The app asks for a passkey from a WebView loaded at `<origin>/approve`. An earlier version of this README said that gives a real passkey prompt the current API can verify. That was never tested, and it is wrong. Three things are missing:

1. **The app does not turn passkeys on.** WebView refuses WebAuthn by default (`WEB_AUTHENTICATION_SUPPORT_NONE` in [WebSettingsCompat](https://developer.android.com/reference/androidx/webkit/WebSettingsCompat)), and this app does not opt in.
2. **Digital Asset Links.** Android lets an app use a site's passkeys only when the site lists the app. `https://app.costorah.com/.well-known/assetlinks.json` must name package `com.costorah.phone` and the SHA-256 fingerprint of the app's signing certificate, with relation `delegate_permission/common.get_login_creds`. On 2026-12-29 that address returned 404. There is no release signing key yet, so there is no fingerprint to list.
3. **The cloud and the laptop would reject the signature.** With WebView passkeys turned on, the signed origin is `android:apk-key-hash:<base64url SHA-256 of the signing certificate>`, not the web origin ([Google's guide](https://developer.android.com/identity/passkeys/architecture)). `aineb_core::passkey::verify`, which the cloud and the laptop both use, and the cloud's sign-in check accept only the web origin.

There are two ways forward, and the choice is not made yet:

- Turn on WebView passkeys, serve `assetlinks.json`, and have both the cloud and the laptop accept this app's origin.
- Run the passkey check in a browser tab on the cloud's own site, which should keep the web origin, and hand the result back to the app.

Either one has to be tested on a real device before this section can go.

## Other limits

Push notifications are not in this build. The current cloud delivers alerts with Web Push to the browser service worker (`/v1/push/subscribe`). A store app would need FCM (and APNs on iOS) plus a cloud change. The app polls `/v1/approvals` and `/v1/undo` every few seconds while it is open, the same interval as the web app.

Creating a passkey on this phone still needs confirming on each laptop (`aineb-agent approvers`) before that laptop will accept approvals from it.
