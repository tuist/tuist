import { tuistPlugin } from "./plugin.ts";

/** The plugin's texts, by key. */
export const messages = tuistPlugin.messages({
	en: {
		sandbox: "Tuist sandbox",
		tickManage: "Manage",
		ownerOnly: "Only an owner of this Pi can add Tuist sandboxes: they run on the owner's Tuist account.",
		notAgent: "Only a session's agent working on this machine may connect to it.",
		checking: "Checking your Tuist sign-in…",
		signIn: "Sign in with Tuist",
		signInWhy: "Give your sessions a Linux machine or a Mac with Xcode, on your Tuist account.",
		waiting: "Approve the sign-in in the Tuist tab. This page continues by itself.",
		signInFirst: "Sign in with Tuist first.",
		openTuist: "Open Tuist again",
		code: "Your code",
		codeHint: "Tuist shows the same code.",
		noAccounts: "No Tuist account found for this sign-in. Set TUIST_ACCOUNT_HANDLE where Pi Roam runs.",
		busy: "Every machine of this kind is busy at Tuist right now. One usually frees up within minutes, so try again in about five.",
		platform: "System",
		linux: "Linux",
		macos: "macOS with Xcode",
		xcode: "Xcode version",
		xcodeHint: "Such as 26.1.1. Leave it empty for Tuist's default.",
		account: "Tuist account",
		billing: "Tuist bills the sandbox while it runs. It pauses about two hours after its last use, and wakes when used again.",
		sandboxId: "Sandbox",
		ready: "Ready",
		unavailable: "Unavailable",
		deleting: "Deleting this machine also deletes its sandbox and the files in it.",
	},
});
