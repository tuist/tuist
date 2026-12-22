// A pi-env connection to a sandbox, on the server and on a session's worker alike. Each facet passes its own `Connection`
// and `piEnvDaemons`: this file imports only their types.
//
// A connection serves one start of the daemon. pi-env would otherwise start it again on its own (a file watcher retries
// for as long as it lives), which would wake a sandbox Tuist paused and keep it running, and billed, with nobody using
// it. So a lost connection closes, and the next use, which always asks for the machine again, makes a new one.

import type { Connection, PiEnvDaemons } from "@earendil-works/pi-roam/v1/worker";
import { machineTransport, type TuistMachine } from "../dist/machine.js";

export type Connecting = {
	readonly Connection: typeof Connection;
	readonly piEnvDaemons: () => PiEnvDaemons;
};

/**
 * A new connection to `sandbox`, started at its first request. `started` hears each start's outcome: why it failed, or
 * null. `lost` runs once when the connection ends by itself.
 */
export function connectTo(
	sandbox: TuistMachine,
	{ Connection, piEnvDaemons }: Connecting,
	lost: () => void,
	started: (problem: string | null) => void = () => {},
): Connection {
	const connection: Connection = new Connection({
		transport: async (token, events, signal) => {
			const starting = machineTransport(
				sandbox,
				(system) => piEnvDaemons().for(system),
				token,
				{
					...events,
					end: (reason) => {
						events.end(reason);
						if (signal.aborted) return;
						void connection.close();
						lost();
					},
				},
				signal,
			);
			try {
				const transport = await starting;
				started(null);
				return transport;
			} catch (error) {
				if (!signal.aborted) started(error instanceof Error ? error.message : String(error));
				throw error;
			}
		},
	});
	return connection;
}
