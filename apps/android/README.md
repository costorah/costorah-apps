# Costorah for Android

Native phone app for Costorah Personal. It talks to the same cloud HTTP API as the web app at `/approve`: passkey sign-in, waiting approvals, deleted-file undo, and the remote kill switch.

**You cannot sign in with this app yet.** Passkeys need a cloud that is updated and set up for the app, and an app signed with a key that the cloud lists. Neither exists today, and the app has never run on a phone. See [Passkeys](#passkeys). Until then, use `/approve` in the phone's browser.

Default cloud origin: `https://app.costorah.com`. You can point the app at another origin on the sign-in screen or under Account.

This project lives in `apps/android` only. It does not change the Rust crates.

## What the app is built to do

- Sign in with a passkey, create an account, or recover with a recovery code
- List waiting approval requests; **Approve with passkey** or **Deny**
- Show deleted files; **Put back with passkey** or **Keep deleted**; pick files on the Undo tab
- Turn the kill switch on (asks for confirmation first, no passkey) and off (passkey required)
- Show the signed-in account, passkeys, and laptops; add a passkey; sign out

Approving, putting files back, and turning agents back on always ask for a passkey. There is no path that skips it: when the passkey step cannot run or does not finish, the app shows why and does nothing else.

Keep deleted is local to this phone, the same as the web app.

## Open and build

1. Install [Android Studio](https://developer.android.com/studio) with Android SDK 36 and JDK 17 or newer.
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

- Unit tests (Robolectric, not a device): the passkey steps with a stand-in for the cloud and the browser, the ways a step can fail, the app being closed while the tab is open, origin rules for each build type, dropping a saved http origin, and the "Stop all agents now" confirmation.
- By hand, on a computer: the app's view model ran every passkey step against a real local cloud. The cloud's page was open in desktop Chrome with a virtual passkey, and a real `aineb-agent` checked the signatures. The test program carried the addresses between the app and Chrome, which is the Auth Tab's job on a phone.
- Debug and release builds compile, and lint runs on both.

Not tested: the app has never been installed on a phone or emulator. So the Auth Tab itself, the browser's check that the app belongs to the cloud, and the screens on a device have never been tried.

## Point the app at a cloud origin

On first launch the origin field defaults to `https://app.costorah.com`.

- Production: `https://app.costorah.com`
- Local cloud, debug builds only: `http://localhost:<port>`. The cloud itself accepts a plain http origin only for `localhost` and `127.0.0.1`, so forward the port to the phone with `adb reverse tcp:<port> tcp:<port>`, and use the same origin the cloud is configured with.

Release builds refuse plain http. The origin field shows a message when you enter an http address, and `network_security_config.xml` blocks unencrypted traffic. If an earlier build saved an http origin, a release build drops it with its session and goes back to the default. Debug builds allow http through `src/debug`.

Passkeys work with a local cloud in debug builds only. The tab then returns to `com.costorah.phone.dev://return`, because an Auth Tab does not return to an http address.

Changing the origin clears the saved session.

The laptop must use the same cloud:

```sh
aineb-agent login --server https://app.costorah.com
```

## How the client uses the current API

The app stores the session cookie (`__Host-costorah` on HTTPS, `costorah_session` on HTTP) and sends `Origin: <cloud origin>` on API calls. Cookie-authenticated writes on the cloud require that Origin header to match the configured web origin.

| Action | API |
|---|---|
| Every passkey step | `GET /v1/app`, `POST /v1/app/start`, the page in the browser, `POST /v1/app/finish` |
| Codes by e-mail | `POST /v1/signup/email`, `POST /v1/recover/start` |
| Session | `GET /v1/me`, `POST /v1/logout` |
| Approvals | `GET /v1/approvals`, `POST /v1/approvals/{id}` `{decision: "deny"}` |
| Undo | `GET /v1/undo` |
| Kill switch on | `POST /v1/kill` `{on: true}` |

Signing in, signing up, recovering, adding a passkey, approving, putting files back and turning agents back on are passkey steps. The cloud makes what is signed; the app never does. Deny does not need a passkey.

## Passkeys

The cloud and the laptops accept a passkey only when it was used on the cloud's own web address. So the app opens a page of the cloud, `<origin>/app/passkey`, in a browser tab (an [Auth Tab](https://developer.chrome.com/docs/android/custom-tabs/guide-auth-tab)). You see there what you are about to approve, and use your passkey. The tab closes and hands the app a one-time code, which is worth nothing without a secret that only the app has. The protocol and its threats are in [docs/ANDROID_PASSKEYS.md](../../docs/ANDROID_PASSKEYS.md).

What has to be in place first:

1. **The cloud** has the passkey page and serves `/.well-known/assetlinks.json`.
2. **A signing key** for the app. There is none yet. Debug builds are signed with your own debug key.
3. **The key's SHA-256 fingerprint** is in the cloud's `COSTORAH_ANDROID_CERT_SHA256`. The browser gives the result only to an app that is signed with a listed key.
4. **On the phone**, Chrome 137 or newer, or another default browser that has Auth Tabs.

The app checks all of this before it sends a sign-up or recovery code, so that an invite is not lost.

| What happens | What the app does |
|---|---|
| You close the tab or tap Cancel on the page | says that nothing was changed. The step can be continued for up to 5 minutes |
| The step takes too long | says so; start again |
| No browser with Auth Tabs | says which browser is needed. The app does not fall back to an ordinary Custom Tab, because its result would come as a link, which another app could open or send |
| Android closes the app while the tab is open | the step is saved on the phone, and the result is taken up when the app is back |
| The cloud does not have the page yet, or is not set up for the app | says so, and nothing is sent |
| The browser cannot confirm that the app belongs to the cloud | says so, and nothing is changed |
| No connection when the result is sent | keeps it; "Continue" sends it again. The code is valid for 2 minutes |

## Other limits

Push notifications are not in this build. The current cloud delivers alerts with Web Push to the browser service worker (`/v1/push/subscribe`). A store app would need FCM (and APNs on iOS) plus a cloud change. The app polls `/v1/approvals` and `/v1/undo` every few seconds while it is open, the same interval as the web app.

Creating a passkey on this phone still needs confirming on each laptop (`aineb-agent approvers`) before that laptop will accept approvals from it.
