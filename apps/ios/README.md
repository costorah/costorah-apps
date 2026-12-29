# Costorah for iPhone

Native iOS app for the same phone flow as the cloud web app at `/approve`: sign in with a passkey, approve or deny waiting requests, put deleted files back, and use the remote kill switch.

The default cloud origin is `https://app.costorah.com`. You can point the app at another origin (self-hosted cloud, or `http://localhost:8787` while you run `costorah-cloud` on the Mac).

This folder is self-contained. It does not change the Rust crates.

## Open and build

You need Xcode 16 or later and an iOS 17 simulator or device.

```sh
cd apps/ios
open Costorah.xcodeproj
```

Or from the command line:

```sh
cd apps/ios
xcodebuild -scheme Costorah -destination 'platform=iOS Simulator,name=iPhone 27.2' -configuration Debug build
```

If the project file is missing, regenerate it with [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
cd apps/ios
xcodegen generate
```

Run it again after you add, move or remove a Swift file.

In Xcode, pick an iPhone simulator and press Run.

## Run the tests

```sh
cd apps/ios
xcodebuild test -scheme Costorah -destination 'platform=iOS Simulator,name=iPhone 27.2'
```

The unit tests are in `CostorahTests`. They cover the app's logic with canned cloud answers and a stand-in for the passkey prompt. They do not open the screens, contact a cloud or make a real passkey. CI does not build this app or run these tests yet, so run them before you open a pull request.

## Point the app at a cloud origin

On the sign-in screen, tap **Cloud origin**, enter the origin and tap **Use this origin**, for example:

- `https://app.costorah.com` (default)
- `http://localhost:8787` (local `costorah-cloud`; App Transport Security allows local networking)

The same setting is on **Account** after you sign in. Saving a new origin signs you out. An address the app cannot use changes nothing. If the cloud does not answer, the sign-in screen says so and keeps trying.

The origin must match `COSTORAH_CLOUD_ORIGIN` on the server. Passkeys are bound to that host.

## What the app does

| Screen | What you can do |
|---|---|
| Sign in | Passkey sign-in, create an account, recover with a recovery code |
| Recovery codes | Full screen after sign-up, until you confirm that you saved them: copy or share |
| Approvals | Waiting requests: **Approve with passkey** or **Deny**. Deleted-file cards from the last day: **Put back with passkey** or **Keep deleted**. Recent history |
| Undo | Pick files and put them back with a passkey |
| Stop | Kill switch on (no passkey). Off needs a passkey. If the cloud does not answer, the screen says the state is unknown, and you can still stop all agents |
| Account | E-mail, passkeys, laptops, how many recovery codes are left, make new codes, sign out, change origin. Removing a passkey is only in the web app |

The app uses the existing cloud HTTP API:

- Session: `POST /v1/login/start`, `POST /v1/login/finish`, `GET /v1/me`, `POST /v1/logout`
- Sign-up and recovery: `/v1/signup/*`, `/v1/recover/*`
- Recovery codes: `GET /v1/recovery`, `POST /v1/recovery/codes`
- Approvals: `GET /v1/approvals`, `POST /v1/approvals/{id}` with `{decision, assertion}`
- Undo: `GET /v1/undo`, `POST /v1/undo` with a passkey assertion
- Kill switch: `GET /v1/kill`, `POST /v1/kill`

Approving, putting files back, and turning the kill switch off always ask for a passkey. Deny and turning the kill switch on do not. There is no path that approves without a passkey assertion.

The cloud shows recovery codes once. Until you confirm that you saved them, the app keeps them in this phone's Keychain (never synced or moved to another device), so closing the app does not lose them. They are removed when you confirm, sign out, change the origin, or sign in to another account.

If the cloud does not answer when the app opens, you stay signed in, and the app keeps trying. If it stops answering later, each tab says when it was last updated.

The session is the same cookie the web app uses (`__Host-costorah` on HTTPS, `costorah_session` on HTTP localhost). Write requests send `Origin` equal to the configured cloud origin, because the server currently rejects cookie-authenticated changes whose `Origin` header is missing or different.

## Server gap that blocks real passkey approval

The client is implemented against the current API. Completing a native passkey ceremony on iPhone needs server and Apple-side setup that this repository does not have yet:

1. **Associated Domains.** The app entitlement lists `webcredentials:app.costorah.com`. A development or App Store build must be signed with an Apple team that has Associated Domains enabled for `com.costorah.phone`. Other cloud hosts need their own `webcredentials:` entry.

2. **`apple-app-site-association`.** The cloud host must serve this file at `https://<host>/.well-known/apple-app-site-association` (and Apple’s CDN must be able to fetch it) with:

   ```json
   {
     "webcredentials": {
       "apps": ["TEAMID.com.costorah.phone"]
     }
   }
   ```

   Replace `TEAMID` with the Apple Developer Team ID. The current `costorah-cloud` binary does not serve this path.

3. **Passkey origin in the assertion.** The laptop and the cloud check that `clientDataJSON.origin` equals `COSTORAH_CLOUD_ORIGIN` (for example `https://app.costorah.com`) and that the RP ID is that host. After (1) and (2), iOS platform passkeys for that relying party produce that origin. Until then, Face ID / passkey sheets fail and sign-in, approve, undo, and kill-off cannot finish.

4. **Push.** The cloud sends Web Push to a browser subscription (`POST /v1/push/subscribe`). This app does not register for APNs, and the server has no APNs path. Waiting requests still appear when the app is open (it polls every 3 seconds). Instant lock-screen alerts need a native push endpoint on the server.

5. **Self-hosted or localhost origins.** A host other than `app.costorah.com` needs its associated domain in the entitlement, a matching AASA file, and HTTPS (passkeys do not run on plain HTTP except some localhost browser cases). `http://localhost` is useful for API checks; native passkeys against a local HTTP origin will not match the production RP.

Until (1)–(3) are in place, the UI still runs: you can set the origin, open every screen, and the app will call the real passkey APIs. Sign-in and passkey-signed actions say that iOS has not linked the app to that host. They never show a fake approval.

Sign-up and recovery use up an e-mail code, and sign-up can use up an invite, before the passkey is made. So the app first asks iOS whether it links this app to the cloud's host. It does this with a silent passkey request that shows nothing on screen. If iOS refuses, no code is requested and the app says what is missing. The association file is read only to explain the refusal: when iOS accepts the host, sign-up goes ahead whatever the file says.

Deny (`POST /v1/approvals/{id}` with `decision: deny`) and turning the kill switch on (`POST /v1/kill` with `on: true`) do not need a passkey. They still need a signed-in session cookie, so they work only after a successful sign-in.
