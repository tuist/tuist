/**
 * Tuist sandbox provider descriptor for MastraEditor.
 *
 * @example
 * ```typescript
 * import { tuistSandboxProvider } from '@tuist/mastra-sandbox';
 *
 * const editor = new MastraEditor({
 *   sandboxes: { [tuistSandboxProvider.id]: tuistSandboxProvider },
 * });
 * ```
 */
import type { SandboxProvider } from '@mastra/core/editor';

import { TuistSandbox } from './sandbox/index.js';

/** Serializable subset of TuistSandboxOptions for editor storage. */
interface TuistProviderConfig {
  token?: string;
  accountHandle?: string;
  baseURL?: string;
  sandboxId?: string;
  platform?: 'linux' | 'darwin';
  xcodeVersion?: string;
  osVersion?: string;
  repository?: string;
  lifetimeSeconds?: number;
  env?: Record<string, string>;
  timeout?: number;
}

export const tuistSandboxProvider: SandboxProvider<TuistProviderConfig> = {
  id: 'tuist',
  name: 'Tuist Sandbox',
  description: 'Linux microVM or macOS VM with Xcode, powered by Tuist',
  configSchema: {
    type: 'object',
    properties: {
      token: { type: 'string', description: 'Account token with account:sandboxes:write (falls back to TUIST_TOKEN)' },
      accountHandle: { type: 'string', description: 'Account that owns the sandboxes (falls back to TUIST_ACCOUNT_HANDLE)' },
      baseURL: { type: 'string', description: 'Tuist server (falls back to TUIST_URL, then https://tuist.dev)' },
      sandboxId: { type: 'string', description: 'Reattach to an existing Tuist sandbox by ID' },
      platform: { type: 'string', enum: ['linux', 'darwin'], default: 'linux' },
      xcodeVersion: { type: 'string', description: 'macOS: exact Xcode version, such as 26.1.1' },
      osVersion: { type: 'string', description: 'macOS: release, such as macos-27' },
      repository: { type: 'string', description: 'macOS: github.com owner/name to boot from its prebuild' },
      lifetimeSeconds: { type: 'number', description: 'Seconds the sandbox runs after each start before Tuist pauses it' },
      env: { type: 'object', description: 'Environment variables', additionalProperties: { type: 'string' } },
      timeout: { type: 'number', description: 'Default command timeout in ms' },
    },
  },
  createSandbox: config => new TuistSandbox(config),
};
