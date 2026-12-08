import {
  HarnessCapabilityUnsupportedError,
  type HarnessV1NetworkSandboxSession,
  type HarnessV1PortEndpoint,
} from '@ai-sdk/harness';
import type { Experimental_SandboxSession as SandboxSession } from '@ai-sdk/provider-utils';
import { TUIST_PROVIDER_ID, TuistSandboxAPIError } from './tuist-sandbox-client.js';
import { TuistPortForwarder } from './tuist-port-forwarder.js';
import { TuistSandboxSession, type TuistSandboxHandle } from './tuist-sandbox-session.js';

const LIFECYCLE_RETRY_MS = 30_000;

// Refusals the API says to retry: the node is still ending an exec, or its
// connection to the server dropped and comes back within seconds (a server
// rollout or a node restart). A delete that fails on one leaves the sandbox
// running, so giving up on the first one leaks it.
const TRANSIENT_CODES = new Set(['sandbox_busy', 'node_disconnected', 'node_not_connected', 'node_timeout']);

/**
 * `HarnessV1NetworkSandboxSession` backed by a Tuist sandbox. It extends
 * {@link TuistSandboxSession} with ports and lifecycle: `stop()` pauses the
 * sandbox, keeping its disk and memory, and `destroy()` deletes it.
 *
 * Ports work on macOS sandboxes only: `getPortEndpoint()` returns a loopback
 * URL on the host that forwards to the port through the Tuist API. Linux
 * sandboxes forward no ports. There is no network policy or request
 * transformation, so `setNetworkPolicy` and the request transformation
 * methods are omitted.
 */
export class TuistNetworkSandboxSession
  extends TuistSandboxSession
  implements HarnessV1NetworkSandboxSession
{
  readonly id: string;
  readonly defaultWorkingDirectory: string;
  readonly setPorts?: (ports: ReadonlyArray<number>) => Promise<void>;
  #ports: ReadonlyArray<number>;
  readonly #forwarders = new Map<number, TuistPortForwarder>();

  constructor(handle: TuistSandboxHandle, { ports = [] }: { ports?: ReadonlyArray<number> } = {}) {
    super(handle);
    this.id = handle.sandbox.id;
    this.defaultWorkingDirectory = handle.workingDirectory;
    if (handle.sandbox.platform === 'darwin') {
      this.#ports = [...ports];
      this.setPorts = async ports => {
        this.#ports = [...ports];
        for (const [port, forwarder] of this.#forwarders) {
          if (!ports.includes(port)) {
            forwarder.close();
            this.#forwarders.delete(port);
          }
        }
      };
    } else {
      if (ports.length > 0) throw linuxPortsUnsupported();
      this.#ports = [];
    }
  }

  get ports(): ReadonlyArray<number> {
    return this.#ports;
  }

  restricted(): SandboxSession {
    return new TuistSandboxSession(this.handle);
  }

  getPortEndpoint = async ({
    port,
    protocol = 'https',
  }: {
    port: number;
    protocol?: 'http' | 'https' | 'ws';
  }): Promise<HarnessV1PortEndpoint> => {
    if (this.handle.sandbox.platform !== 'darwin') throw linuxPortsUnsupported();
    if (!this.#ports.includes(port)) {
      throw new HarnessCapabilityUnsupportedError({
        harnessId: TUIST_PROVIDER_ID,
        message: `Port ${port} is not declared on this sandbox. Declared ports: [${this.#ports.join(', ')}]. Pass it in \`ports\` when creating or resuming the session, or call setPorts().`,
      });
    }
    let forwarder = this.#forwarders.get(port);
    if (forwarder == null) {
      forwarder = new TuistPortForwarder({
        client: this.handle.client,
        sandboxId: this.id,
        port,
      });
      this.#forwarders.set(port, forwarder);
    }
    const localPort = await forwarder.listening;
    // The loopback hop is plain; the tunnel to Tuist is TLS.
    return { url: `${protocol === 'ws' ? 'ws' : 'http'}://127.0.0.1:${localPort}/` };
  };

  stop = async (): Promise<void> => {
    this.#closeForwarders();
    await retryTransient(async () => {
      try {
        await this.handle.client.request('POST', `/${this.id}/pause`);
      } catch (error) {
        // Already paused, archived or being deleted: stopping is idempotent.
        if (!(error instanceof TuistSandboxAPIError && error.code === 'invalid_state')) throw error;
      }
    });
  };

  destroy = async (): Promise<void> => {
    this.#closeForwarders();
    await retryTransient(async () => {
      try {
        await this.handle.client.request('DELETE', `/${this.id}`);
      } catch (error) {
        if (!(error instanceof TuistSandboxAPIError && error.status === 404)) throw error;
      }
    });
  };

  #closeForwarders(): void {
    for (const forwarder of this.#forwarders.values()) forwarder.close();
    this.#forwarders.clear();
  }
}

async function retryTransient(operation: () => Promise<void>): Promise<void> {
  const deadline = Date.now() + LIFECYCLE_RETRY_MS;
  while (true) {
    try {
      return await operation();
    } catch (error) {
      const transient = error instanceof TuistSandboxAPIError && error.code && TRANSIENT_CODES.has(error.code);
      if (!transient || Date.now() >= deadline) throw error;
      await new Promise(resolve => setTimeout(resolve, 1000));
    }
  }
}

function linuxPortsUnsupported(): HarnessCapabilityUnsupportedError {
  return new HarnessCapabilityUnsupportedError({
    harnessId: TUIST_PROVIDER_ID,
    message:
      'Tuist Linux sandboxes do not forward ports. Create the sandbox with platform "darwin" for adapters that need getPortEndpoint().',
  });
}
