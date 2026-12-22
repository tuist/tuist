// A session's worker's connections, one per sandbox. Each use asks the server for the sandbox first, which answers only
// while the session's agent may work there.
import type { Context, WorkspaceId } from "@earendil-works/pi-roam/v1";
import type { Connection, ConnectionFetch, connectionFetch } from "@earendil-works/pi-roam/v1/worker";
import type { TuistMachine } from "../dist/machine.js";
import { type Connecting, connectTo } from "./connection.ts";
import type { TuistSandboxId } from "./contract.ts";

export type WorkerConnecting = Connecting & {
	readonly connectionFetch: typeof connectionFetch;
	readonly lookup: (machine: TuistSandboxId, workspace: WorkspaceId, context: Context) => Promise<TuistMachine>;
};

type Kept = { readonly connection: Connection; readonly http: ConnectionFetch };

export class WorkerConnections {
	readonly #connecting: WorkerConnecting;
	readonly #kept = new Map<TuistSandboxId, Kept>();
	#closed = false;

	constructor(connecting: WorkerConnecting) {
		this.#connecting = connecting;
	}

	/** Machine `machine`'s connection, made anew when the last one was lost. Ask again for each use. */
	async to(machine: TuistSandboxId, workspace: WorkspaceId, context: Context): Promise<Kept> {
		const sandbox = await this.#connecting.lookup(machine, workspace, context);
		// Closed while the lookup waited: a connection made now would outlive its owner.
		if (this.#closed) throw new Error("tuist: the worker's sandbox connections closed");
		const kept = this.#kept.get(machine);
		if (kept !== undefined) return kept;
		const connection = connectTo(sandbox, this.#connecting, () => {
			if (this.#kept.get(machine) === made) this.#kept.delete(machine);
			made.http.close();
		});
		const made: Kept = { connection, http: this.#connecting.connectionFetch(connection) };
		this.#kept.set(machine, made);
		return made;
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
