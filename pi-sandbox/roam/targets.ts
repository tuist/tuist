// `TuistTargets`: which sandbox a session's agent works in, for as long as the machine rule gives it Work there.
import {
	type Admission,
	type AdmitSelf,
	allow,
	constant,
	deny,
	type FacetHost,
	type PiRoamPrincipal,
	type Watchable,
	type WorkspaceId,
} from "@earendil-works/pi-roam/v1";
import { callerOfPrincipal, givesTo } from "@earendil-works/pi-roam/v1/server";
import { machineAvailable } from "@earendil-works/pi-roam/v1/server/environments";
import { TuistSandbox, type TuistSandboxId } from "./contract.ts";
import { messages } from "./messages.ts";
import { TuistTargets } from "./own.ts";
import { SandboxStore } from "./store.ts";

export function serveTargets(host: FacetHost<PiRoamPrincipal>): void {
	host.serve(
		TuistTargets,
		({ machine }, _principal, _admitted, self) => {
			const store = self.get(SandboxStore, {});
			return {
				target: async (ctx) => {
					const sandbox = await store.sandboxes.get(machine, ctx);
					if (sandbox === undefined) throw new Error(`tuist: no sandbox for machine ${machine}`);
					return sandbox;
				},
			};
		},
		{ admit: admitWorking },
	);
}

const NOT_WORKING: Admission<never> = deny(
	"tuist: not an agent working on this sandbox here",
	messages.message("notAgent"),
);

/** One value, so an unchanged answer admits nobody anew. */
const WORKING: Admission<Record<string, never>> = allow({});

function admitWorking(
	{ workspace, machine }: { readonly workspace: WorkspaceId; readonly machine: TuistSandboxId },
	principal: PiRoamPrincipal,
	self: AdmitSelf,
): Watchable<Admission<Record<string, never>>> {
	const caller = callerOfPrincipal(principal);
	if (caller.kind !== "agent") return constant(NOT_WORKING);
	const answers = givesTo(self, workspace, caller);
	return self.derive([answers], ([now]) => {
		// `machine` is the caller's text: an inherited property is no answer.
		const answer = Object.hasOwn(now, machine) ? now[machine] : undefined;
		return answer?.kind === TuistSandbox.name && machineAvailable(caller, answer) ? WORKING : NOT_WORKING;
	});
}
