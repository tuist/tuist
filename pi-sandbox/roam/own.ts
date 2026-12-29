// Names only this plugin's facets share.
import {
	arr,
	lit,
	method,
	nul,
	obj,
	Server,
	type Static,
	str,
	union,
	WorkspaceId,
} from "@earendil-works/pi-roam/v1";
import { SandboxFacts, TuistSandboxId } from "./contract.ts";
import { tuistPlugin } from "./plugin.ts";

/** The server user's Tuist sign-in, as the make form shows it. */
export const SignInState = union([
	obj({ kind: lit("checking") }),
	obj({ kind: lit("signedOut") }),
	obj({ kind: lit("waiting"), code: str(), url: str() }),
	obj({ kind: lit("signedIn"), accounts: arr(str()) }),
	obj({ kind: lit("failed"), why: str() }),
]);

export type SignInState = Static<typeof SignInState>;

/** Signs the server's user in to Tuist, where the Tuist CLI keeps its session. Owners only. */
export const TuistSignIn = tuistPlugin.remote("sign-in", {
	version: 1,
	params: {},
	hostAddress: () => Server(),
	admission: obj({}),
	state: { signIn: SignInState },
	methods: { start: method(undefined, nul()) },
});

/** Which sandbox a session's agent works in, answered only while the agent holds Work on `machine`. No credential. */
export const TuistTargets = tuistPlugin.remote("targets", {
	version: 1,
	params: { workspace: WorkspaceId, machine: TuistSandboxId },
	hostAddress: () => Server(),
	admission: obj({}),
	methods: { target: method(undefined, SandboxFacts) },
});

/** The file namespace of a machine's environments: the same on the server and the workers. */
export function filesOf(machine: TuistSandboxId): string {
	return `tuist.sandboxes:${machine}`;
}
