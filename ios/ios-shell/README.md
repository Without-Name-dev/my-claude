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

## Notes

- The app requires the server reachable over HTTPS; no ATS cleartext exception
  is added.
- Change `server.url` in `capacitor.config.ts` when the public address changes.

The shell is deployed from CI; see `.github/workflows/ios-unsigned-ipa.yml`.
