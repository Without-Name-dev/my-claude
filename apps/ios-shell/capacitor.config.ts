import type { CapacitorConfig } from '@capacitor/cli'

/**
 * Thin native shell around the mobile web UI.
 *
 * The app loads the RCS web UI from the deployed server instead of bundling a
 * copy of it, so the phone always gets the same page (and the same /web API)
 * as the browser. The bundled `www` page is only a fallback for launch errors.
 */
const config: CapacitorConfig = {
  appId: 'app.jade5197.ccremote',
  appName: 'My Claude',
  webDir: 'www',
  server: {
    url: 'https://8.166.138.207/code/',
    allowNavigation: ['8.166.138.207'],
    errorPath: 'index.html',
  },
  ios: {
    // The web page owns the safe-area insets and the keyboard layout.
    contentInset: 'never',
    backgroundColor: '#EFEEE9',
  },
  plugins: {
    Keyboard: {
      resize: 'none',
      style: 'LIGHT',
      resizeOnFullScreen: false,
    },
    SplashScreen: {
      launchShowDuration: 4000,
      launchAutoHide: true,
      backgroundColor: '#EFEEE9',
      showSpinner: false,
      fadeOutDuration: 200,
      splashFullScreen: true,
      splashImmersive: false,
    },
  },
}

export default config
