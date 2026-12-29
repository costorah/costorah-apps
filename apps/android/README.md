# Costorah for Android

Native phone app for Costorah Personal. It talks to the same cloud HTTP API as the web app at `/approve`: passkey sign-in, waiting approvals, deleted-file undo, and the remote kill switch.

Default cloud origin: `https://app.costorah.com`. You can point the app at another origin on the sign-in screen or under Account.

This project lives in `apps/android` only. It does not change the Rust crates.

## What the app does

- Sign in with a passkey, create an account, or recover with a recovery code
- List waiting approval requests; **Approve with passkey** or **Deny**
- Show deleted files; **Put back with passkey** or **Keep deleted**; pick files on the Undo tab
- Turn the kill switch on (no passkey) and off (passkey required)
- Show the signed-in account, passkeys, and laptops; add a passkey; sign out

Approving, putting files back, and turning agents back on always ask for a passkey. There is no path that skips it.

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

Unit tests (challenge hashes and origin parsing):

```sh
./gradlew testDebugUnitTest
```

An emulator needs hardware virtualization (`/dev/kvm` on Linux). A Mac can run the emulator through the Android Emulator / Apple Hypervisor. This tree was compiled with `assembleDebug`; it was not installed on a device in the build environment used here.

## Point the app at a cloud origin

On first launch the origin field defaults to `https://app.costorah.com`.

- Production: `https://app.costorah.com`
- Local cloud: `http://127.0.0.1:<port>` or your LAN address. Passkeys need a secure context, so use HTTPS (or `http://localhost`) for sign-in and approval.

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

## Server gap: native passkeys

A native Android Credential Manager ceremony cannot finish against the current cloud and laptop checks. Two server-side pieces are missing:

1. **Digital Asset Links.** Android will only use a passkey for relying party `app.costorah.com` from package `com.costorah.phone` after `https://app.costorah.com/.well-known/assetlinks.json` lists that package and the SHA-256 of the app signing certificate, with relation `delegate_permission/common.get_login_creds`. The cloud does not serve this file today.

2. **WebAuthn origin.** `aineb_core::passkey::verify` and the cloud approval check require `clientDataJSON.origin` to equal the cloud web origin (`https://app.costorah.com`, or whatever `COSTORAH_CLOUD_ORIGIN` is configured). A Credential Manager assertion uses `android:apk-key-hash:<base64url of the signing cert hash>`. The laptop would reject that signature even if the ceremony succeeded. The same check would need to accept the Android origin (and the matching iOS origin, if an iOS app is added) without weakening the challenge binding.

Until those change, this app runs each passkey ceremony in a WebView loaded at `<origin>/approve`. The page origin is the cloud origin, so `clientDataJSON.origin` matches what the current laptop and cloud already accept. That is still a real passkey prompt (PIN, fingerprint, or face). It is not a bypass.

Push notifications are not in this build. The current cloud delivers alerts with Web Push to the browser service worker (`/v1/push/subscribe`). A store app would need FCM (and APNs on iOS) plus a cloud change. The app polls `/v1/approvals` and `/v1/undo` every few seconds while it is open, the same interval as the web app.

Creating a passkey on this phone still needs confirming on each laptop (`aineb-agent approvers`) before that laptop will accept approvals from it.
