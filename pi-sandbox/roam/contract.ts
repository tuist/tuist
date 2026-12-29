// The Tuist sandbox kind: a machine whose sandbox the plugin creates with it and deletes with it.
import {
	editor,
	type IdOf,
	nul,
	obj,
	oneOf,
	opt,
	type Static,
	str,
	union,
} from "@earendil-works/pi-roam/v1";
import { Machine } from "@earendil-works/pi-roam/v1/environments";
import { messages } from "./messages.ts";
import { tuistPlugin } from "./plugin.ts";

export { messages } from "./messages.ts";

/** What a new sandbox boots, and the Tuist account it runs on. */
export const SandboxInput = obj({
	account: str({ min: 1, max: 255 }),
	platform: oneOf("linux", "darwin"),
	xcodeVersion: opt(str({ min: 1, max: 32, pattern: "^[0-9]+(\\.[0-9]+)*$" })),
});

export type SandboxInput = Static<typeof SandboxInput>;

/** A machine's sandbox at Tuist. */
export const SandboxFacts = obj({ serverURL: str(), account: str(), sandboxId: str() });

/** A Tuist sandbox. Manage shows which sandbox it is and why the last connection failed. */
export const TuistSandbox = tuistPlugin.thing("sandbox", {
	implements: Machine,
	version: 1,
	// The sandbox runs on the Tuist account of Pi's owner: the server also refuses anyone who is no owner.
	make: { atLeast: editor, for: "people" },
	state: { sandbox: SandboxFacts, problem: union([str(), nul()]) },
	ticks: {
		manage: {
			label: messages.message("tickManage"),
			for: "people",
			gives: ["sandbox", "problem"],
			atLeast: editor,
		},
	},
	input: SandboxInput,
});

export type TuistSandboxId = IdOf<typeof TuistSandbox>;

export const TuistSandboxId = str<TuistSandboxId>();
