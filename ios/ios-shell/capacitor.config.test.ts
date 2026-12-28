import { afterEach, describe, expect, test } from 'bun:test'
import config, { resolveWebServer } from './capacitor.config'

/**
 * P2-55: `server.url` / `server.allowNavigation` are resolved from the build
 * environment when `npx cap sync ios` evaluates capacitor.config.ts. These
 * tests pin the resolver so a change cannot silently alter the production
 * fallback or the override contract documented in README.md.
 *
 * Run from this directory: `bun test` (or from the repo root:
 * `bun test ios/ios-shell/capacitor.config.test.ts`). No dependencies are
 * needed: the type-only `@capacitor/cli` import is erased at runtime.
 */

/** Byte-for-byte the value the config hard-coded before P2-55. */
const PRODUCTION = {
  url: 'https://8.166.138.207/code/',
  allowNavigation: ['8.166.138.207'],
}
const ENV_KEYS = ['CC_WEB_ORIGIN', 'CC_WEB_URL', 'CC_WEB_ALLOW_NAVIGATION'] as const

afterEach(() => {
  for (const key of ENV_KEYS) delete process.env[key]
})

describe('resolveWebServer (P2-55)', () => {
  test('with no variables set it reproduces the previously hard-coded production value', () => {
    expect(resolveWebServer({})).toEqual(PRODUCTION)
  })

  test('blank or whitespace-only variables count as unset', () => {
    expect(
      resolveWebServer({
        CC_WEB_ORIGIN: '   ',
        CC_WEB_URL: '',
        CC_WEB_ALLOW_NAVIGATION: ' ',
      }),
    ).toEqual(PRODUCTION)
  })

  describe('CC_WEB_ORIGIN', () => {
    test('keeps the /code/ path and derives allowNavigation from the host', () => {
      expect(resolveWebServer({ CC_WEB_ORIGIN: 'https://cc.example.com' })).toEqual({
        url: 'https://cc.example.com/code/',
        allowNavigation: ['cc.example.com'],
      })
    })

    test('normalises a trailing slash and surrounding whitespace', () => {
      const expected = {
        url: 'https://cc.example.com/code/',
        allowNavigation: ['cc.example.com'],
      }
      expect(resolveWebServer({ CC_WEB_ORIGIN: 'https://cc.example.com/' })).toEqual(expected)
      expect(resolveWebServer({ CC_WEB_ORIGIN: '  https://cc.example.com  ' })).toEqual(expected)
    })

    test('accepts http with a port for local builds; allowNavigation is the hostname without the port', () => {
      expect(resolveWebServer({ CC_WEB_ORIGIN: 'http://10.0.0.5:3000' })).toEqual({
        url: 'http://10.0.0.5:3000/code/',
        allowNavigation: ['10.0.0.5'],
      })
    })
  })

  describe('CC_WEB_URL', () => {
    test('keeps its full path and wins over CC_WEB_ORIGIN', () => {
      expect(
        resolveWebServer({
          CC_WEB_ORIGIN: 'https://ignored.example.com',
          CC_WEB_URL: 'https://cc.example.com/prefix/',
        }),
      ).toEqual({
        url: 'https://cc.example.com/prefix/',
        allowNavigation: ['cc.example.com'],
      })
    })
  })

  describe('CC_WEB_ALLOW_NAVIGATION', () => {
    test('replaces the derived list; commas and blanks around hosts are trimmed', () => {
      expect(
        resolveWebServer({
          CC_WEB_ORIGIN: 'https://cc.example.com',
          CC_WEB_ALLOW_NAVIGATION: 'cc.example.com, *.cdn.example.com ,',
        }),
      ).toEqual({
        url: 'https://cc.example.com/code/',
        allowNavigation: ['cc.example.com', '*.cdn.example.com'],
      })
    })

    test('a list containing no hosts falls back to production', () => {
      expect(
        resolveWebServer({
          CC_WEB_ORIGIN: 'https://cc.example.com',
          CC_WEB_ALLOW_NAVIGATION: ' , ,',
        }),
      ).toEqual(PRODUCTION)
    })
  })

  describe('invalid values fall back instead of shipping an app that loads nothing', () => {
    test('unparseable CC_WEB_URL', () => {
      expect(resolveWebServer({ CC_WEB_URL: 'not a url' })).toEqual(PRODUCTION)
    })

    test('CC_WEB_ORIGIN without a scheme is not a URL', () => {
      expect(resolveWebServer({ CC_WEB_ORIGIN: 'cc.example.com' })).toEqual(PRODUCTION)
    })

    test('non-http(s) schemes are rejected', () => {
      expect(resolveWebServer({ CC_WEB_URL: 'ftp://cc.example.com/code/' })).toEqual(PRODUCTION)
      expect(resolveWebServer({ CC_WEB_URL: 'javascript:alert(1)' })).toEqual(PRODUCTION)
    })
  })

  test('with no argument it reads process.env, which is what `cap sync` sees', () => {
    process.env.CC_WEB_ORIGIN = 'https://from-process.example.com'
    expect(resolveWebServer()).toEqual({
      url: 'https://from-process.example.com/code/',
      allowNavigation: ['from-process.example.com'],
    })
  })
})

describe('capacitor.config default export (P2-55)', () => {
  test('embeds exactly what the resolver produced from the environment at load time', () => {
    // The module is evaluated once on import, so compare against the same
    // environment rather than assuming it was empty (CI may set overrides).
    expect(config.server).toEqual(resolveWebServer(process.env))
    expect(typeof config.server?.url).toBe('string')
    expect(Array.isArray(config.server?.allowNavigation)).toBe(true)
    expect((config.server?.allowNavigation as string[]).length).toBeGreaterThan(0)
  })

  test('leaves the unrelated fields unchanged', () => {
    expect(config.appId).toBe('app.eggplant3398.jade5994')
    expect(config.appName).toBe('CC Fusion')
    expect(config.webDir).toBe('www')
    expect(config.ios).toEqual({
      contentInset: 'never',
      backgroundColor: '#0a0a0a',
    })
  })
})
