// A Tuist sandbox as a machine of a real Pi Roam server with a session's worker, over real pi-env daemons.
//
// Runs against a stand-in for Tuist's API. With TUIST_ROAM_LIVE=1 it runs the same cases against TUIST_URL with your
// Tuist sign-in: set TUIST_ACCOUNT_HANDLE, and TUIST_TEST_PLATFORMS (linux,darwin) for the systems to create.
import assert from "node:assert/strict";
import { after, before, describe, it } from "node:test";
import { fileURLToPath } from "node:url";
import { BACKGROUND_CONTEXT as context, type PiRoamPrincipal, until } from "@earendil-works/pi-roam/v1";
import { type ExecutionEnv, makeThing, Things } from "@earendil-works/pi-roam/v1/server";
import { MachineConnections, reachMachine, reconnectMachine } from "@earendil-works/pi-roam/v1/server/environments";
import {
	builtInPlugin,
	ids,
	owner as machineOwner,
	person,
	TEST_MODEL_PROVIDER,
	type TestHarness,
	type TestServer,
	testHarness,
	testServer,
	within,
} from "@earendil-works/pi-roam/v1/testing";
import { withChordHost } from "@earendil-works/pi-roam/v1/worker";
import { MachineEnvs } from "@earendil-works/pi-roam/v1/worker/environments";
import { tuistToken } from "../../dist/auth.js";
import { TuistSandbox, type TuistSandboxId } from "../contract.ts";
import { type SandboxesApi, sandboxesApi } from "./sandboxes-api.ts";

const REPOSITORY = fileURLToPath(new URL("../../", import.meta.url));
const ROAM = fileURLToPath(new URL("../", import.meta.url));
const live = process.env.TUIST_ROAM_LIVE === "1";
const platforms = (live ? (process.env.TUIST_TEST_PLATFORMS ?? "linux,darwin") : "linux").split(",") as (
	| "linux"
	| "darwin"
)[];

let api: SandboxesApi | undefined;
let t: TestServer;
let h: TestHarness;
let owner: Extract<PiRoamPrincipal, { kind: "person" }>;

before(async () => {
	if (!live) {
		api = await sandboxesApi("test-token");
		Object.assign(process.env, { TUIST_URL: api.url, TUIST_TOKEN: "test-token", TUIST_ACCOUNT_HANDLE: "acme" });
	}
	t = await testServer({ plugins: [TEST_MODEL_PROVIDER, REPOSITORY] }, context);
	const { person: id, name } = await machineOwner(t, context);
	owner = { kind: "person", person: id, name };
	h = await testHarness(t, { plugins: [ROAM, builtInPlugin("environments")] }, context);
});

after(async () => {
	await h?.close(context);
	await t?.close(context);
	await api?.close();
});

/** Calls Tuist's API about `sandbox` as the plugin's user would from elsewhere. */
async function tuist(
	method: string,
	sandbox: string,
	action = "",
	body?: object,
): Promise<{ status: number; state?: string }> {
	const account = process.env.TUIST_ACCOUNT_HANDLE;
	const response = await fetch(`${process.env.TUIST_URL}/api/accounts/${account}/sandboxes/${sandbox}${action}`, {
		method,
		headers: {
			authorization: `Bearer ${await tuistToken()}`,
			accept: "application/json",
			"content-type": "application/json",
		},
		body: body && JSON.stringify(body),
	});
	const answer = response.status === 204 ? {} : ((await response.json()) as { state?: string });
	return { status: response.status, state: answer.state };
}

function make(platform: "linux" | "darwin", by: { kind: "person"; person: typeof owner.person }) {
	return t.host.root(async (ctx) => {
		const things = await ctx.get(Things, {});
		const input = { account: process.env.TUIST_ACCOUNT_HANDLE!, platform };
		const made = await makeThing(things, TuistSandbox, { workspace: h.workspace, name: platform, input, by }, ctx);
		return made.thing as TuistSandboxId;
	}, context);
}

async function reach(machine: TuistSandboxId) {
	const keep = (await t.host.registry(MachineConnections, context)).value;
	const host = await t.host.root(
		async (ctx) => reachMachine(await ctx.get(Things, {}), keep, h.workspace, machine, ctx),
		context,
	);
	return host!;
}

async function workerEnv(machine: TuistSandboxId, folder: string): Promise<ExecutionEnv> {
	await h.held(machine, (held) => held.granted.has("work"), context);
	const entries = await until(
		await h.host.registry(MachineEnvs, context),
		(now) => now.has(TuistSandbox.name),
		within("the worker's entry", context),
	);
	const location = { machine, folder: ids.folder(folder) };
	return entries.get(TuistSandbox.name)!.env(machine, h.workspace, location, withChordHost(h.host, context));
}

async function output(env: ExecutionEnv, command: string): Promise<string> {
	let text = "";
	const ran = await env.exec(command, { onOutput: (chunk) => void (text += chunk) }, context);
	if (!ran.ok) throw ran.error;
	assert.equal(ran.value.exitCode, 0, text);
	return text;
}

async function eventually(check: () => boolean | Promise<boolean>, what: string, limit = 60_000): Promise<void> {
	for (const end = Date.now() + limit; !(await check()); ) {
		assert.ok(Date.now() < end, `timed out: ${what}`);
		await new Promise((resolve) => setTimeout(resolve, live ? 2000 : 200));
	}
}

for (const platform of platforms) {
	describe(`a ${platform} sandbox`, () => {
		let machine: TuistSandboxId;
		let sandbox: string;

		before(async () => {
			machine = await make(platform, { kind: "person", person: owner.person });
			sandbox = await t.host.root(
				async (ctx) => {
					const ref = await ctx.get(TuistSandbox.contract, { workspace: h.workspace, thing: machine });
					return (await until(ref.sandbox!, (now) => now.sandboxId !== "", ctx)).sandboxId;
				},
				context,
				{ principal: owner },
			);
		});

		// The case below deletes it: this only cleans up after a failure.
		after(() => tuist("DELETE", sandbox));

		it("gives Files and the session's agent the same machine", async () => {
			const host = await reach(machine);
			const system = platform === "darwin" ? "Darwin" : "Linux";
			assert.equal((await output(host.env, "uname -s")).trim(), system);
			const note = `${host.home}/note.txt`;
			assert.ok((await host.env.writeFile(note, "π from the server\n", context)).ok);

			const env = await workerEnv(machine, host.home);
			assert.equal(await output(env, "cat note.txt"), "π from the server\n");
			assert.equal((await output(env, "pwd")).trim(), host.home);
			if (platform === "darwin") assert.match(await output(env, "xcodebuild -version"), /^Xcode \d/);

			// Larger than a frame of the relay, and no UTF-8.
			const bytes = Uint8Array.from({ length: 300_000 }, (_, at) => (at * 17) % 256);
			assert.ok((await env.writeFile(`${host.home}/binary`, bytes, context)).ok);
			const read = await host.env.readBinaryFile(`${host.home}/binary`, context);
			assert.ok(read.ok && Buffer.from(read.value).equals(bytes));
		});

		it("never hands the Tuist credential to a command", async () => {
			const host = await reach(machine);
			const env = await workerEnv(machine, host.home);
			assert.doesNotMatch(await output(env, "env"), /TUIST_TOKEN/);
		});

		it("stays paused with watchers and a terminal open, and wakes for the next use with its files", async () => {
			const host = await reach(machine);
			const env = await workerEnv(machine, host.home);
			await output(env, "true");
			// As Pi Roam follows a session's skills and AGENTS.md files: each report has it look again, the machine reached anew.
			const reports = { server: 0, worker: 0 };
			const follow = async (side: keyof typeof reports, now: () => Promise<ExecutionEnv>) => {
				const look = async () => (await now()).fileInfo(`${host.home}/AGENTS.md`, context);
				const watching = await (await now()).watch(
					[{ path: host.home }],
					() => {
						reports[side]++;
						void look().catch(() => {});
					},
					context,
				);
				assert.ok(watching.ok);
				return watching.value;
			};
			const watchers = [
				await follow("server", async () => (await reach(machine)).env),
				await follow("worker", () => workerEnv(machine, host.home)),
			];
			const terminal = await host.terminals!.open({
				cwd: host.home,
				cols: 80,
				rows: 24,
				keep: { scope: "e2e", tag: "" },
				onData: () => {},
			});
			// Attaches as Pi Roam does on its own after a lost connection: the machine reached anew at each try.
			const attach = async () =>
				(await reach(machine)).terminals!.attach({ scope: "e2e", id: terminal.kept!, from: 0, onData: () => {} });
			let detached = false;
			terminal.exited.catch(() => void (detached = true));

			// The terminal's start may have changed the folder, which is told within about two seconds.
			await new Promise((resolve) => setTimeout(resolve, 3000));
			// Live, the shortest lifetime (five minutes) runs out, which Tuist checks every minute.
			const ending = live
				? await tuist("POST", sandbox, "/extend", { lifetime_seconds: 300 })
				: await tuist("POST", sandbox, "/pause");
			assert.ok(ending.status < 300);
			await eventually(() => detached, "the lost terminal", 8 * 60_000);
			await assert.rejects(attach(), /is paused/);
			await eventually(async () => (await tuist("GET", sandbox)).state !== "running", "the pause", 8 * 60_000);
			// pi-env's watcher retries a lost connection after 1, 2 and 4 seconds.
			for (let second = 0; second < (live ? 30 : 8); second++) {
				await new Promise((resolve) => setTimeout(resolve, 1000));
				await assert.rejects(attach(), /is paused/);
				assert.notEqual((await tuist("GET", sandbox)).state, "running", "nothing woke the sandbox");
			}

			const again = await reach(machine);
			assert.equal(await output(again.env, "cat ~/note.txt"), "π from the server\n");
			assert.equal((await tuist("GET", sandbox)).state, "running");
			(await attach()).detach();
			assert.equal(await output(await workerEnv(machine, host.home), "cat note.txt"), "π from the server\n");
			await again.terminals!.close("e2e", terminal.kept!);

			// The watchers follow the folder again by themselves.
			const before = { ...reports };
			await eventually(
				async () => {
					await output(again.env, "date > ~/AGENTS.md");
					return reports.server > before.server && reports.worker > before.worker;
				},
				"the watchers' reports",
			);
			for (const watcher of watchers) await watcher.stop(context);
		});

		it("stays paused when its connection closes just before the pause", { skip: live }, async () => {
			await output((await reach(machine)).env, "true");
			const pausing = tuist("POST", sandbox, "/pause");
			await eventually(() => api!.sandboxes.get(sandbox)!.pausing !== undefined, "the end of the lifetime");
			await t.host.root((ctx) => reconnectMachine(machine, ctx), context, { principal: owner });
			await pausing;
			await new Promise((resolve) => setTimeout(resolve, 2000));
			assert.equal((await tuist("GET", sandbox)).state, "paused");
		});

		it("is deleted with its machine", async () => {
			await t.host.root(async (ctx) => (await ctx.get(Things, {})).remove({ thing: machine }, ctx), context);
			await eventually(async () => {
				const { status, state } = await tuist("GET", sandbox);
				return status === 404 || state === "deleting" || state === "deleted";
			}, "the sandbox's deletion");
		});
	});
}

it("refuses a make by someone who is no owner, and creates nothing", { skip: live }, async () => {
	const guest = await person(t, { name: "Guest", in: [h.workspace] }, context);
	const before = api!.sandboxes.size;
	await assert.rejects(make("linux", { kind: "person", person: guest.person }), /only an owner/);
	assert.equal(api!.sandboxes.size, before);
});

it("starts the lifetime again when used, not at each request", { skip: live }, () => {
	const extended = api!.requests.filter((request) => request === "POST extend").length;
	const connections = api!.requests.filter((request) => request === "POST commands stdin").length;
	assert.ok(extended >= 2 && extended <= 6, `${extended} extends`);
	assert.ok(connections > extended);
});
