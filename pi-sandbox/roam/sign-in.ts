// `TuistSignIn`: the server user's Tuist session, shared with the Tuist CLI. Credentials never leave the server.
import type { FacetHost, PiRoamPrincipal } from "@earendil-works/pi-roam/v1";
import { admitOwner } from "@earendil-works/pi-roam/v1/server";
import { hasTuistCredentials, TuistAuthenticationError, tuistAccounts, tuistLogin } from "../dist/machine.js";
import { type SignInState, TuistSignIn } from "./own.ts";

export function serveSignIn(host: FacetHost<PiRoamPrincipal>): void {
	host.serve(
		TuistSignIn,
		(_params, _principal, _admitted, self) => {
			const signIn = self.writable<SignInState>({ kind: "checking" });
			const ended = new AbortController();
			self.open(
				async () => ended,
				(opened) => opened.abort(),
			);
			self.onLive(async () => signIn.set(await signedIn()));
			return {
				signIn: self.derive([signIn], ([now]) => now),
				start: async () => {
					if (signIn.value.kind === "waiting" || signIn.value.kind === "checking") return null;
					signIn.set({ kind: "checking" });
					// Runs on while the owner approves the code; the form follows `signIn`.
					void tuistLogin(
						(_message, prompt) => {
							if (prompt !== undefined) signIn.set({ kind: "waiting", code: prompt.userCode, url: prompt.url });
						},
						{ signal: ended.signal, openBrowser: false },
					)
						.then(signedIn)
						.catch(failed)
						.then((state) => {
							if (!ended.signal.aborted) signIn.set(state);
						});
					return null;
				},
			};
		},
		{ admit: admitOwner },
	);
}

/** The sign-in as it stands: its accounts, checked with Tuist. */
async function signedIn(): Promise<SignInState> {
	try {
		if (!(await hasTuistCredentials())) return { kind: "signedOut" };
		const handle = process.env.TUIST_ACCOUNT_HANDLE;
		return { kind: "signedIn", accounts: handle ? [handle] : await tuistAccounts() };
	} catch (error) {
		return failed(error);
	}
}

function failed(error: unknown): SignInState {
	if (error instanceof TuistAuthenticationError) return { kind: "signedOut" };
	return { kind: "failed", why: error instanceof Error ? error.message : String(error) };
}
