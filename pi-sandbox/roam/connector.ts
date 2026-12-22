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

async function connect(
	store: Reference<typeof SandboxStore>,
	machine: TuistSandboxId,
	lost: (machine: TuistSandboxId) => void,
	context: Context,
): Promise<MachineConnection> {
	const sandbox = await store.sandboxes.get(machine, context);
	if (sandbox === undefined) throw new Error(`tuist: no sandbox for machine ${machine}`);
	const connection = connectTo(sandbox, { Connection, piEnvDaemons }, () => lost(machine));
	const env = new RemoteExecutionEnv({ connection, id: filesOf(machine), cwd: "/" });
	let home: FolderPath;
	let uploads: string;
	try {
		const info = await connection.info(context.abortSignal);
		uploads = remoteUploadsDir(info);
		const placed = await placedFolder(env, info.home, context);
		if (!placed.ok) throw placed.error;
		home = placed.value;
	} catch (error) {
		void connection.close();
		const problem = error instanceof Error ? error.message : String(error);
		await store.report({ thing: machine, problem }, context);
		throw error;
	}
	await store.report({ thing: machine, problem: null }, context);
	const http = connectionFetch(connection);
	return {
		host: {
			env,
			hidden: [],
			platform: "posix",
			home,
			uploads,
			terminals: keptTerminals(connection),
			fetch: http.fetch,
		},
		close: () => {
			http.close();
			void connection.close();
		},
	};
}
