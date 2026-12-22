// A session's worker's connections, one per sandbox. Each use asks the server for the sandbox first, which answers only
// while the session's agent may work there.
import type { Context, WorkspaceId } from "@earendil-works/pi-roam/v1";
import type { ConnectionFetch, connectionFetch } from "@earendil-works/pi-roam/v1/worker";
import type { TuistMachine } from "../dist/machine.js";
import { type Connecting, connectTo, type SandboxConnection } from "./connection.ts";
import type { TuistSandboxId } from "./contract.ts";

export type WorkerConnecting = Connecting & {
	readonly connectionFetch: typeof connectionFetch;
	readonly lookup: (machine: TuistSandboxId, workspace: WorkspaceId, context: Context) => Promise<TuistMachine>;
};

type Kept = SandboxConnection & { readonly http: ConnectionFetch };

export class WorkerConnections {
	readonly #connecting: WorkerConnecting;
	readonly #kept = new Map<TuistSandboxId, Kept>();
	#closed = false;

	constructor(connecting: WorkerConnecting) {
		this.#connecting = connecting;
	}

	/** Machine `machine`'s connection. Ask again for each use: the agent may have lost its place there. */
	async to(machine: TuistSandboxId, workspace: WorkspaceId, context: Context): Promise<Kept> {
		const sandbox = await this.#connecting.lookup(machine, workspace, context);
		// Closed while the lookup waited: a connection made now would outlive its owner.
		if (this.#closed) throw new Error("tuist: the worker's sandbox connections closed");
		let kept = this.#kept.get(machine);
		if (kept === undefined) {
			const made = connectTo(sandbox, this.#connecting);
			kept = { ...made, http: this.#connecting.connectionFetch(made.connection) };
			this.#kept.set(machine, kept);
		}
		return kept;
	}

	close(): void {
		this.#closed = true;
		for (const { connection, http } of this.#kept.values()) {
			http.close();
			void connection.close();
		}
		this.#kept.clear();
	}
}
