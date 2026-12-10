import { mobile } from '@e2e-dev/mobile';
import { tuistSimulators } from '@tuist/e2e';

export default {
  workers: 1,
  cleanupTimeout: 60_000,
  targets: [{
    name: 'ios',
    engine: mobile({
      platform: 'ios',
      videoTouches: false,
      device: tuistSimulators({
        xcode: process.env.TUIST_E2E_XCODE,
        runtime: process.env.TUIST_E2E_RUNTIME,
      }),
    }),
    app: { bundleId: 'com.apple.Preferences' },
  }],
};
