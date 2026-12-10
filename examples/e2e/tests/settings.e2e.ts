import { test } from '@e2e-dev/mobile';
import { expect } from 'e2e';

test('launches and captures iOS Settings', async ({ app, device }) => {
  await app.open();
  expect((await device.foregroundApp()).bundleId).toBe('com.apple.Preferences');
  await app.screenshot();
});
