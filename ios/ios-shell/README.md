# iOS shell (Capacitor)

A thin WKWebView shell for the CC Fusion mobile web UI. It loads
`https://8.166.138.207/code/` directly, so the phone and the browser share the
same page and the same `/web` API. The device must trust the server's TLS
certificate (install the root CA under Settings > General > About >
Certificate Trust Settings if it is self-signed); cleartext HTTP is disabled.

The bundle ID is `app.eggplant3398.jade5994`, matching the ad-hoc provisioning
profile for team `DRZW96XQYC`. The dependency-free native shell in
`../ios-native` is the preferred target for signed builds; this Capacitor shell
is kept as a fallback.

## Build locally (macOS only)

```bash
npm install
npx cap add ios
npx cap sync ios
npx cap open ios
```

## CI

The signed-build workflow draft lives at `ios/workflows/ios-cc-signed.yml` and
targets the dependency-free native shell. The legacy
`.github/workflows/ios-unsigned-ipa.yml` runs on `macos-26`, adds the
iOS platform, builds an unsigned archive, packages
`ClaudeRemote-unsigned.ipa`, and publishes it as the `ios-latest` GitHub
release.

## Server address (build-time environment)

`capacitor.config.ts` reads the server address from the environment **when
`npx cap sync ios` runs** (the CLI evaluates the file and bakes the result into
`ios/App/App/capacitor.config.json`; nothing is read at app runtime). With no
variables set the output is the previous hard-coded production value, so
existing builds are unchanged.

| Variable                  | Meaning                                                              |
| ------------------------- | -------------------------------------------------------------------- |
| `CC_WEB_ORIGIN`           | Origin only; the `/code/` path is kept. e.g. `https://cc.example.com` |
| `CC_WEB_URL`              | Full URL including path; wins over `CC_WEB_ORIGIN`.                  |
| `CC_WEB_ALLOW_NAVIGATION` | Comma-separated hosts the WebView may navigate to (defaults to the host of the resolved URL). |

```bash
# point a local build at another server (e.g. a HTTPS domain instead of the bare IP)
CC_WEB_ORIGIN=https://cc.example.com npx cap sync ios

# or a full URL, plus extra hosts the page may redirect to
CC_WEB_URL=https://staging.example.com/code/ \
CC_WEB_ALLOW_NAVIGATION=staging.example.com,auth.example.com \
npx cap sync ios
```

In CI, set the same variables on the sync step (repository/organization
variables or workflow `env:`). Invalid values (unparseable URL, non-`http(s)`
scheme) fall back to the production default so a typo cannot ship an app that
loads nothing.

## Notes

- The app requires the server reachable over HTTPS; no ATS cleartext exception
  is added (`http://` origins are accepted by the config for Android/dev only).
- To change the public address, set `CC_WEB_ORIGIN` (or `CC_WEB_URL`) at sync
  time as above instead of editing `capacitor.config.ts`.

The shell is deployed from CI; see `.github/workflows/ios-unsigned-ipa.yml`.
