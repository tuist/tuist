// The plugin on a session's worker: where the agent's tools run when its session works in a Tuist sandbox.
import { contribute, defineFacet } from "@earendil-works/pi-roam/v1";
import {
	Connection,
	chord,
	connectionFetch,
	openProcess,
	piEnvDaemons,
	RemoteExecutionEnv,
	remoteUploadsDir,
} from "@earendil-works/pi-roam/v1/worker";
import { MachineEnvs } from "@earendil-works/pi-roam/v1/worker/environments";
import { thingHarness } from "@earendil-works/pi-roam/v1/worker/harness";
import { TuistSandbox, type TuistSandboxId } from "./contract.ts";
import { filesOf, TuistTargets } from "./own.ts";
import { tuistPlugin } from "./plugin.ts";
import { WorkerConnections } from "./worker-connections.ts";

export default defineFacet((host, self) => {
	thingHarness(self, TuistSandbox);
	contribute(host, tuistPlugin.id("envs"), (part) => {
		const connections = part.open(
			async () =>
				new WorkerConnections({
					Connection,
					connectionFetch,
					piEnvDaemons,
					lookup: (machine, workspace, context) =>
						chord(async (ctx) => (await ctx.get(TuistTargets, { workspace, machine })).target(ctx), context),
				}),
			(opened) => opened.close(),
		);
		// The machine part asks a kind's entry only for machines of its kind.
		part.contribute(MachineEnvs, [
			{
				kind: TuistSandbox.name,
				env: async (machine, workspace, { folder }, context) => {
					const { connection } = await connections.value.to(machine as TuistSandboxId, workspace, context);
					return new RemoteExecutionEnv({ connection, id: filesOf(machine as TuistSandboxId), cwd: folder });
				},
				process: async (machine, workspace, { folder }, options, context) => {
					const { connection } = await connections.value.to(machine as TuistSandboxId, workspace, context);
					return openProcess(connection, { ...options, cwd: folder });
				},
				fetch: async (machine, workspace, input, init, context) => {
					const { http } = await connections.value.to(machine as TuistSandboxId, workspace, context);
					return http.fetch(input, init);
				},
				uploads: async (machine, workspace, context) => {
					const { connection } = await connections.value.to(machine as TuistSandboxId, workspace, context);
					return remoteUploadsDir(await connection.info(context.abortSignal));
				},
			},
		]);
	});
});
