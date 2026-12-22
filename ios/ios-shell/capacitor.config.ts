import type { CapacitorConfig } from '@capacitor/cli'

/**
 * Thin native shell around the CC web UI.
 *
 * The app loads the CC web UI from the deployed server instead of bundling a
 * copy of it, so the phone always gets the same page (and the same /web API)
 * as the browser. The bundled `www` page is only a fallback for launch errors.
 */
const config: CapacitorConfig = {
  appId: 'app.eggplant3398.jade5994',
  appName: 'CC Fusion',
  webDir: 'www',
  server: {
    url: 'https://8.166.138.207/code/',
    allowNavigation: ['8.166.138.207'],
  },
  ios: {
    // The web page owns the safe-area insets and the keyboard layout.
    contentInset: 'never',
    backgroundColor: '#f8f7f5',
  },
}

export default config
