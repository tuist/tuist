// The Tuist sandbox kind on the server. Making one creates its sandbox before the machine shows up, so a refusal
// (the account's limit, no capacity) is the make's own error; deleting one deletes the sandbox.
import { type FacetHost, forbidden, type PiRoamPrincipal, PluginError } from "@earendil-works/pi-roam/v1";
import { callerKey, OwnerAccess, thingServer } from "@earendil-works/pi-roam/v1/server";
import { machineGone, machineStatus } from "@earendil-works/pi-roam/v1/server/environments";
import { createTuistMachine, deleteTuistMachine } from "../dist/machine.js";
import { TuistSandbox } from "./contract.ts";
import { messages } from "./messages.ts";
import { SandboxStore } from "./store.ts";

export function serveSandbox(host: FacetHost<PiRoamPrincipal>): void {
	thingServer(host, TuistSandbox, {
		// Device policy may restrict making machines.
		policy: { restrict: {} },
		implement: ({ thing, self }) => {
			const store = self.get(SandboxStore, {});
			const sandbox = store.sandboxes.at(thing);
			const last = store.problems.at(thing);
			return {
				status: machineStatus(self, thing),
				sandbox: () => sandbox,
				problem: () => self.derive([last], ([now]) => now.problem),
			};
		},
		making: async ({ thing, input, by }, ctx) => {
			if (by.kind === "person") {
				const key = callerKey({ kind: "person", person: by.person, name: "" });
				if (!(await ctx.get(OwnerAccess, { callerKey: key })).owner.value)
					throw forbidden("tuist: only an owner may add a sandbox", { message: messages.message("ownerOnly") });
			}
			const store = await ctx.get(SandboxStore, {});
			const sandbox = await createTuistMachine(input).catch((error) => {
				// Tuist words this one for agents and the CLI.
				if (error.code !== "fleet_busy") throw error;
				throw new PluginError("busy", error.message, { message: messages.message("busy") });
			});
			try {
				await store.set({ thing, sandbox }, ctx);
			} catch (error) {
				await deleteTuistMachine(sandbox).catch(() => {});
				throw error;
			}
		},
		// Pi Roam retries this until it succeeds, so the sandbox's id is forgotten last.
		deleted: async (thing, ctx) => {
			await machineGone(thing, ctx);
			const store = await ctx.get(SandboxStore, {});
			const sandbox = await store.sandboxes.get(thing, ctx);
			if (sandbox !== undefined) await deleteTuistMachine(sandbox);
			await store.clear({ thing }, ctx);
		},
	});
}
