import type { CapacitorConfig } from '@capacitor/cli'

/**
 * Thin native shell around the CC web UI.
 *
 * The app loads the CC web UI from the deployed server instead of bundling a
 * copy of it, so the phone always gets the same page (and the same /web API)
 * as the browser. The bundled `www` page is only a fallback for launch errors.
 *
 * The server address is build-time configurable (P2-55). `npx cap sync ios`
 * evaluates this file and bakes the result into
 * `ios/App/App/capacitor.config.json`, so set the variables in the
 * environment of that command (local shell or CI job); nothing is read at
 * app runtime. With no variables set the output is byte-for-byte the
 * previous hard-coded production value, so existing builds are unchanged.
 *
 *   CC_WEB_ORIGIN           Origin only; the `/code/` path is kept.
 *                           e.g. https://cc.example.com  or  http://10.0.0.5:3000
 *   CC_WEB_URL              Full URL including path; wins over CC_WEB_ORIGIN.
 *   CC_WEB_ALLOW_NAVIGATION Comma-separated hosts the WebView may navigate to
 *                           (e.g. "cc.example.com,*.cdn.example.com").
 *                           Defaults to the host of the resolved URL.
 *
 * Invalid values (unparseable URL, non-http(s) scheme) fall back to the
 * production default so a typo cannot ship an app that loads nothing.
 */
const DEFAULT_WEB_ORIGIN = 'https://8.166.138.207'
const DEFAULT_WEB_PATH = '/code/'

/** The two `server` fields this shell sets; mirrors `CapacitorConfig['server']`. */
export type WebServerConfig = { url: string; allowNavigation: string[] }

function trimmed(value: unknown): string | undefined {
  return typeof value === 'string' && value.trim() ? value.trim() : undefined
}

function productionDefault(): WebServerConfig {
  const url = `${DEFAULT_WEB_ORIGIN}${DEFAULT_WEB_PATH}`
  return { url, allowNavigation: [new URL(url).hostname] }
}

/**
 * Resolve `server.url` / `server.allowNavigation` from the build environment.
 * Exported so tests and tooling can check what a build would embed.
 */
export function resolveWebServer(
  env: Record<string, string | undefined> = process.env,
): WebServerConfig {
  const fallback = productionDefault()
  const rawUrl = trimmed(env.CC_WEB_URL)
  const rawOrigin = trimmed(env.CC_WEB_ORIGIN)
  const candidate = rawUrl
    ? rawUrl
    : rawOrigin
      ? `${rawOrigin.replace(/\/+$/, '')}${DEFAULT_WEB_PATH}`
      : fallback.url
  let parsed: URL
  try {
    parsed = new URL(candidate)
  } catch {
    return fallback
  }
  if (parsed.protocol !== 'https:' && parsed.protocol !== 'http:') return fallback

  const explicit = trimmed(env.CC_WEB_ALLOW_NAVIGATION)
  const allowNavigation = explicit
    ? explicit.split(',').map(host => host.trim()).filter(Boolean)
    : [parsed.hostname]
  if (allowNavigation.length === 0) return fallback

  return { url: parsed.toString(), allowNavigation }
}

const webServer = resolveWebServer()

const config: CapacitorConfig = {
  appId: 'app.eggplant3398.jade5994',
  appName: 'CC Fusion',
  webDir: 'www',
  server: {
    url: webServer.url,
    allowNavigation: webServer.allowNavigation,
  },
  ios: {
    // The web page owns the safe-area insets and the keyboard layout.
    contentInset: 'never',
    backgroundColor: '#0a0a0a',
  },
}

export default config
