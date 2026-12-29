/**
 * Mastra's shared sandbox and filesystem conformance suites
 * (`@internal/workspace-test-utils`, private to the Mastra repository) against
 * real Tuist sandboxes. `aube run test:conformance` copies the suites from a
 * mastra-ai/mastra checkout at MASTRA_REPO into test/.mastra-test-utils.
 *
 * Needs TUIST_TOKEN (account:sandboxes:write) and TUIST_ACCOUNT_HANDLE.
 * TUIST_PLATFORM picks `linux` (default) or `darwin`. The filesystem suite
 * writes under `/`, which only Linux's root user can, so it runs on Linux.
 *
 * The shared suite boots its main sandbox in a 2-minute hook, and a macOS
 * sandbox can take longer to boot, so an outer hook boots it first and the
 * suite's first `createSandbox()` reattaches to it by `sandboxId`.
 */
import type { MastraSandbox } from '@mastra/core/workspace';
import { beforeAll, describe, it } from 'vitest';

import { createFilesystemTestSuite } from './.mastra-test-utils/filesystem/index.js';
import { createSandboxTestSuite } from './.mastra-test-utils/sandbox/index.js';
import { TuistSandbox } from '../src/index.js';

const hasCredentials = !!(process.env.TUIST_TOKEN && process.env.TUIST_ACCOUNT_HANDLE);
const platform = (process.env.TUIST_PLATFORM ?? 'linux') as 'linux' | 'darwin';
const capacityWaitMs = 5 * 60_000;

describe.skipIf(hasCredentials)('TuistSandbox conformance (skipped without credentials)', () => {
  it('requires TUIST_TOKEN and TUIST_ACCOUNT_HANDLE', () => {});
});

if (hasCredentials) {
  let prebootedSandboxId: string | undefined;
  beforeAll(async () => {
    const sandbox = new TuistSandbox({ platform, capacityWaitMs, lifetimeSeconds: 3600 });
    await sandbox._start();
    prebootedSandboxId = sandbox.sandboxId;
  }, capacityWaitMs + 300_000);

  createSandboxTestSuite({
    suiteName: `TuistSandbox Conformance (${platform})`,
    createSandbox: options => {
      const sandboxId = options?.env ? undefined : prebootedSandboxId;
      prebootedSandboxId = undefined;
      return new TuistSandbox({
        ...(sandboxId && { sandboxId }),
        platform,
        capacityWaitMs,
        lifetimeSeconds: 3600,
        timeout: 120_000,
        ...(options?.env && { env: options.env }),
      });
    },
    cleanupSandbox: async sandbox => {
      await sandbox._destroy().catch(() => {});
    },
    killSandboxExternally: async sandbox => {
      const tuist = sandbox as TuistSandbox;
      await tuist.client.request('DELETE', `/${tuist.sandboxId}`);
    },
    capabilities: {
      supportsMounting: false,
      supportsReconnection: true,
      supportsConcurrency: true,
      supportsEnvVars: true,
      supportsWorkingDirectory: true,
      supportsTimeout: true,
      supportsStreaming: true,
      supportsStdin: true,
      supportsCloseStdin: true,
      defaultCommandTimeout: 30_000,
    },
    testTimeout: 300_000,
  });

  if (platform === 'linux') {
    let sandbox: MastraSandbox | undefined;
    createFilesystemTestSuite({
      suiteName: 'TuistSandboxFilesystem Conformance (linux)',
      // The first call boots the suite's sandbox. Later calls only need a new
      // instance, which starts a sandbox on its first file operation.
      createFilesystem: async () => {
        if (sandbox) return new TuistSandbox({ platform }).filesystem;
        const tuist = new TuistSandbox({ platform, capacityWaitMs, lifetimeSeconds: 3600 });
        sandbox = tuist;
        await tuist._start();
        return tuist.filesystem;
      },
      cleanupFilesystem: async () => {
        await sandbox?._destroy().catch(() => {});
      },
      capabilities: {
        supportsAppend: true,
        supportsBinaryFiles: true,
        supportsForceDelete: true,
        supportsOverwrite: true,
        supportsEmptyDirectories: true,
        supportsConcurrency: true,
        supportsSymlinks: false,
        supportsPermissions: false,
        supportsMounting: false,
      },
      testTimeout: 60_000,
    });
  }
}
