# iOS shell (Capacitor)

A thin WKWebView shell for the RCS mobile web UI. It loads
`http://8.166.138.207/code/` directly, so the phone and the browser share the
same page and the same `/web` API.

CI builds and signs the IPA with the distribution certificate and profile in
the repository secrets; a local build can still be signed with Sideloadly.
There is no native business logic here.

## Transport security and login persistence (preconditions)

The shell currently loads `http://8.166.138.207/code/` with `cleartext: true`
because iPhone installs do not yet trust the server's self-signed root CA.
Do not switch `server.url` to `https://` (and do not set
`cleartext: false`) until the trust precondition below holds; otherwise
existing installs fail with a TLS error instead of loading the UI.

- **HTTPS entry requires the device to trust the server root certificate.**
  Install the server's root CA certificate (served over plain HTTP as
  `http://<host>/rc-ca.crt`) as a profile, then enable it under Settings >
  General > About > Certificate Trust Settings. Only after the device trusts
  the CA should `server.url` be changed to `https://`.
- **On plain HTTP, login persistence requires an explicit server opt-in.**
  The account session cookie is `Secure` by default
  (`rc_server/src/accounts/session.ts`), so WKWebView/browsers will not store
  it over `http://`. A plain-HTTP deployment must set
  `RCS_ACCOUNT_COOKIE_INSECURE=1` on the server to stay logged in, and that
  also means the session token and all traffic travel in clear text. HTTPS
  with a trusted CA remains the recommended setup.
- Any in-app "insecure transport" runtime warning/prompt is owned by the Web
  UI group; this shell only hosts the web page and performs no native network
  requests of its own.

## Server upload contract

The web UI accepts image messages up to 65 MiB (8 x 8 MiB images + 1 MiB JSON
envelope; see `rc_server/src/http/limits.ts`). The deployed nginx configs set
`client_max_body_size 70m` so the proxy is never the tighter limit. The shell
adds no body limit of its own; do not lower the nginx value below the app
ceiling without changing the application limits.

## Build locally (macOS only)

```bash
npm install
npx cap add ios
npx cap sync ios
npx cap open ios
```

## CI

`.github/workflows/ios-signed-shell.yml` runs on the `runner` input (default
`macos-15-intel`), adds the iOS platform, signs the app with the certificate
and provisioning profile stored in the repository secrets, packages
`ClaudeRemote-signed.ipa`, and publishes it as the `ios-signed-latest` GitHub
release.

The bundle ID in `capacitor.config.ts` is `app.jade5197.ccremote`, deliberately
different from the App Store `Agents Anywhere` build
(`app.jade5197.gypsum9420`). iOS refuses to install a sideloaded binary over an
App Store app with the same bundle ID, because the signing team differs; a
distinct ID lets both coexist. CI overrides the ID to the signed App ID
(`app.eggplant3398.jade5994`) so the build matches the distribution profile.

## Notes

- The app needs the server reachable over HTTP; the workflow adds the ATS
  exception to the generated `Info.plist`.
- Change `server.url` in `capacitor.config.ts` when the public address changes.
- ProMotion 120 Hz is enabled by `CADisableMinimumFrameDurationOnPhone` in
  `Info.plist`; the Capacitor iOS template does not include it, so the
  workflow adds it. Without the key WKWebView stays capped at 60 fps.

The shell is deployed from CI; see `.github/workflows/ios-signed-shell.yml`.
