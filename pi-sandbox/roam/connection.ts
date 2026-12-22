// A pi-env connection to a sandbox, on the server and on a session's worker alike. Each facet passes its own classes of
// pi-env: this file imports only their types.
//
// One connection serves a sandbox across its pauses: a lost one starts the daemon again at the next request, which wakes
// the sandbox. Only a use may do that, or a sandbox Tuist paused would run, and be billed, with nobody using it. pi-env's
// file watchers reconnect by themselves, so here they wait until the sandbox runs again. Pi Roam looks at a session's
// folder again when a watcher fails or its machine's connection is replaced, so a pause must do neither.

import type { Connection, PiEnvDaemons, RemoteExecutionEnv } from "@earendil-works/pi-roam/v1/worker";
import { machineTransport, type TuistMachine, tuistMachineRuns } from "../dist/machine.js";

export type Connecting = {
	readonly Connection: typeof Connection;
	readonly RemoteExecutionEnv: typeof RemoteExecutionEnv;
	readonly piEnvDaemons: () => PiEnvDaemons;
};

export type SandboxConnection = {
	readonly connection: Connection;
	readonly env: (options: { readonly id: string; readonly cwd: string }) => RemoteExecutionEnv;
};

/** pi-env counts a connection's sessions from 1: a request for this one fails as on a lost connection. */
const NO_SESSION = 0;

/** A connection to `sandbox`, started at its first request. `started` hears each start's outcome: why it failed, or null. */
export function connectTo(
	sandbox: TuistMachine,
	{ Connection, RemoteExecutionEnv, piEnvDaemons }: Connecting,
	started: (problem: string | null) => void = () => {},
): SandboxConnection {
	const connection: Connection = new Connection({
		transport: async (token, events, signal) => {
			try {
				const transport = await machineTransport(
					sandbox,
					(system) => piEnvDaemons().for(system),
					token,
					events,
					signal,
				);
				started(null);
				return transport;
			} catch (error) {
				if (!signal.aborted) started(error instanceof Error ? error.message : String(error));
				throw error;
			}
		},
	});

	/** The connection as one watcher uses it: its first `watch` is a use, those after a loss are not. */
	const forWatcher = (): Connection => {
		let watched = false;
		const request: Connection["request"] = async (op, json, options) => {
			const again = watched;
			watched = true;
			if (again && !(await tuistMachineRuns(sandbox).catch(() => false))) {
				// Lost still: the watcher tries again later.
				return connection.request(op, json, { ...options, session: NO_SESSION });
			}
			return connection.request(op, json, options);
		};
		// All that watching asks of a connection.
		return { info: (signal?: AbortSignal) => connection.info(signal), request } as Connection;
	};

	return {
		connection,
		env: ({ id, cwd }) => {
			const env = new RemoteExecutionEnv({ connection, id, cwd });
			env.watch = (targets, onChange, context) =>
				new RemoteExecutionEnv({ connection: forWatcher(), id, cwd: env.cwd }).watch(targets, onChange, context);
			return env;
		},
	};
}
