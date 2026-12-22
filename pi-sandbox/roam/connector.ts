// The machine kind's connector on the server: Files, terminals and uploads reach a sandbox through it.
import type { Context, FolderPath, Reference } from "@earendil-works/pi-roam/v1";
import {
	Connection,
	connectionFetch,
	piEnvDaemons,
	placedFolder,
	RemoteExecutionEnv,
	remoteUploadsDir,
} from "@earendil-works/pi-roam/v1/server";
import {
	keptTerminals,
	type MachineConnection,
	type MachineConnector,
} from "@earendil-works/pi-roam/v1/server/environments";
import { tuistMachineRuns } from "../dist/machine.js";
import { connectTo } from "./connection.ts";
import { TuistSandbox, type TuistSandboxId } from "./contract.ts";
import { filesOf } from "./own.ts";
import type { SandboxStore } from "./store.ts";

/** The connector; `lost` runs when a machine's connection ended by itself, so the keeper lets go of it. */
export function tuistConnector(
	store: Reference<typeof SandboxStore>,
	lost: (machine: TuistSandboxId) => void,
): MachineConnector {
	return {
		kind: TuistSandbox.name,
		// The keeper calls a kind's connector only for things of its kind.
		connect: (machine, context) => connect(store, machine as TuistSandboxId, lost, context),
	};
}

/**
 * Reaches `machine` without waking it: Pi Roam reaches a machine on its own too, to attach the terminals people left
 * open, after each lost connection and each start of the server. A paused sandbox wakes at the first use of its files,
 * commands or requests, or with a new terminal.
 */
async function connect(
	store: Reference<typeof SandboxStore>,
	machine: TuistSandboxId,
	lost: (machine: TuistSandboxId) => void,
	context: Context,
): Promise<MachineConnection> {
	const sandbox = await store.sandboxes.get(machine, context);
	if (sandbox === undefined) throw new Error(`tuist: no sandbox for machine ${machine}`);
	const report = (problem: string | null) => store.report({ thing: machine, problem }, context);
	let started = false;
	const connection = connectTo(
		sandbox,
		{ Connection, piEnvDaemons },
		() => lost(machine),
		(problem) => {
			started = problem === null;
			void report(problem).catch(() => {});
		},
	);
	const env = new RemoteExecutionEnv({ connection, id: filesOf(machine), cwd: "/" });
	let folders: { readonly home: FolderPath; readonly uploads: string };
	try {
		const runs = await tuistMachineRuns(sandbox);
		const known = await store.folders.get(machine, context);
		if (runs || known === undefined || known.home === "") {
			const info = await connection.info(context.abortSignal);
			const placed = await placedFolder(env, info.home, context);
			if (!placed.ok) throw placed.error;
			folders = { home: placed.value, uploads: remoteUploadsDir(info) };
			await store.setFolders({ thing: machine, folders }, context);
		} else folders = known;
	} catch (error) {
		void connection.close();
		await report(error instanceof Error ? error.message : String(error));
		throw error;
	}
	const http = connectionFetch(connection);
	const terminals = keptTerminals(connection);
	// Its terminals live on in a paused sandbox. A refusal has Pi Roam try again later, so they attach once it wakes.
	const awake = async (): Promise<void> => {
		if (!started && !(await tuistMachineRuns(sandbox))) throw new Error(`tuist: machine ${machine} is paused`);
	};
	return {
		host: {
			env,
			hidden: [],
			platform: "posix",
			...folders,
			terminals: {
				...terminals,
				attach: async (options) => {
					await awake();
					return terminals.attach(options);
				},
				list: async (scope) => {
					await awake();
					return terminals.list(scope);
				},
			},
			fetch: http.fetch,
		},
		close: () => {
			http.close();
			void connection.close();
		},
	};
}
