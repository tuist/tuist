// The plugin on the server: the machine kind over its store, its connector, the workers' targets and the sign-in.
import { type Ctx, contribute, defineFacet, type PiRoamPrincipal, reportError } from "@earendil-works/pi-roam/v1";
import { MachineHosts, reconnectMachine } from "@earendil-works/pi-roam/v1/server/environments";
import { tuistConnector } from "./connector.ts";
import { tuistPlugin } from "./plugin.ts";
import { serveSandbox } from "./sandbox.ts";
import { serveSignIn } from "./sign-in.ts";
import { SandboxStore, serveStore } from "./store.ts";
import { serveTargets } from "./targets.ts";

export default defineFacet((host) => {
	serveStore(host);
	serveSandbox(host);
	serveTargets(host);
	serveSignIn(host);
	contribute(host, tuistPlugin.id("connector"), (self) => {
		let live: Ctx<PiRoamPrincipal> | undefined;
		self.onLive(async (ctx) => {
			live = ctx;
			await new Promise<void>((resolve) => ctx.abortSignal?.addEventListener("abort", () => resolve(), { once: true }));
			live = undefined;
		});
		self.contribute(
			MachineHosts,
			tuistConnector(self.get(SandboxStore, {}), (machine) => {
				if (live === undefined) return;
				const ctx = live;
				reconnectMachine(machine, ctx).catch((error: unknown) =>
					reportError("tuist: letting go of a lost connection", error, ctx),
				);
			}),
		);
	});
});
