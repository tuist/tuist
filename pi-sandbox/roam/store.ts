// Each machine's sandbox, and its folders, and why its last connection failed (in memory only).
import {
	type FacetHost,
	type FolderPath,
	keyed,
	method,
	nul,
	obj,
	type PiRoamPrincipal,
	str,
	union,
} from "@earendil-works/pi-roam/v1";
import { SandboxFacts, TuistSandboxId } from "./contract.ts";
import { tuistPlugin } from "./plugin.ts";

const LastProblem = obj({ problem: union([str(), nul()]) });

const Sandboxes = tuistPlugin.document("sandboxes", {
	schema: SandboxFacts,
	version: 1,
	keyed: true,
	persist: true,
	initial: () => ({ serverURL: "", account: "", sandboxId: "" }),
	checkpointWhen: () => true,
});

/** Where a sandbox keeps things, as its daemon said once: known without waking it. */
const Folders = obj({ home: str<FolderPath>(), uploads: str() });

const FoldersOf = tuistPlugin.document("folders", {
	schema: Folders,
	version: 1,
	keyed: true,
	persist: true,
	initial: () => ({ home: "" as FolderPath, uploads: "" }),
	checkpointWhen: () => true,
});

const Problems = tuistPlugin.document("problems", {
	schema: LastProblem,
	version: 1,
	keyed: true,
	initial: () => ({ problem: null }),
});

export const SandboxStore = tuistPlugin.local("store", {
	version: 1,
	params: {},
	members: {
		sandboxes: keyed(SandboxFacts),
		problems: keyed(LastProblem),
		folders: keyed(Folders),
		set: method(obj({ thing: TuistSandboxId, sandbox: SandboxFacts })),
		setFolders: method(obj({ thing: TuistSandboxId, folders: Folders })),
		report: method(obj({ thing: TuistSandboxId, problem: union([str(), nul()]) })),
		/** Safe to repeat. */
		clear: method(obj({ thing: TuistSandboxId })),
	},
});

export function serveStore(host: FacetHost<PiRoamPrincipal>): void {
	host.serve(SandboxStore, (_params, self) => {
		const sandboxes = self.document(Sandboxes);
		const problems = self.document(Problems);
		const folders = self.document(FoldersOf);
		return {
			sandboxes,
			problems,
			folders,
			set: async ({ thing, sandbox }, ctx) => {
				await sandboxes.change(thing, (draft) => void Object.assign(draft, sandbox), ctx);
				return null;
			},
			setFolders: async ({ thing, folders: known }, ctx) => {
				await folders.change(thing, (draft) => void Object.assign(draft, known), ctx);
				return null;
			},
			report: async ({ thing, problem }, ctx) => {
				await problems.change(
					thing,
					(draft) => {
						draft.problem = problem;
					},
					ctx,
				);
				return null;
			},
			clear: async ({ thing }, ctx) => {
				await sandboxes.retire(thing, ctx);
				await problems.retire(thing, ctx);
				await folders.retire(thing, ctx);
				return null;
			},
		};
	});
}
