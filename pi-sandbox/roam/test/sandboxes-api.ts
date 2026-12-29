// A stand-in for Tuist's sandboxes API: each sandbox is a home folder on this machine, its commands real processes, so
// pi-env runs for real. Pausing ends the commands, as the end of a sandbox's lifetime does.
import { type ChildProcess, spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import { mkdtemp, rm } from "node:fs/promises";
import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";

type Command = {
	readonly child: ChildProcess;
	readonly lines: object[];
	readonly waiting: Set<() => void>;
	done: boolean;
};
type Sandbox = {
	readonly home: string;
	state: "running" | "paused";
	ends: number;
	pausing: Promise<void> | undefined;
	readonly commands: Map<string, Command>;
};

const LIFETIME_MS = 2 * 60 * 60_000;
/** How often pi-env's client sends a keepalive. */
const KEEPALIVE_MS = 5000;

export type SandboxesApi = {
	readonly url: string;
	/** Each request so far: its method and path, without the account's prefix. */
	readonly requests: string[];
	readonly sandboxes: ReadonlyMap<string, Sandbox>;
	close(): Promise<void>;
};

export async function sandboxesApi(token: string): Promise<SandboxesApi> {
	const sandboxes = new Map<string, Sandbox>();
	const uploads = new Map<string, Buffer>();
	const requests: string[] = [];
	const root = await mkdtemp(join(tmpdir(), "tuist-sandboxes-"));

	const start = (sandbox: Sandbox, script: string, env: object = {}): { id: string; command: Command } => {
		const child = spawn("bash", ["-c", script], {
			cwd: sandbox.home,
			env: { PATH: process.env.PATH, HOME: sandbox.home, ...env },
			detached: true,
		});
		const command: Command = { child, lines: [], waiting: new Set(), done: false };
		const add = (line: object) => {
			command.lines.push(line);
			for (const wake of command.waiting) wake();
		};
		for (const type of ["stdout", "stderr"] as const) {
			let offset = 0;
			child[type]!.on("data", (chunk: Buffer) => {
				offset += chunk.length;
				add({ type, data: chunk.toString("utf8"), offset });
			});
		}
		child.stdin!.on("error", () => {});
		child.on("close", (code) => {
			command.done = true;
			add({ type: "exit", status: code === null ? "cancelled" : "exited", exit_code: code });
		});
		const id = randomUUID();
		sandbox.commands.set(id, command);
		return { id, command };
	};
	const stop = async (command: Command): Promise<void> => {
		if (command.done) return;
		const closed = new Promise((resolve) => command.child.once("close", resolve));
		process.kill(-command.child.pid!, "SIGTERM");
		await closed;
	};
	const record = (id: string, { state, ends }: Sandbox) => ({
		id,
		state,
		expires_at: new Date(ends).toISOString(),
		platform: "linux",
		template: "default",
		vcpus: 2,
		memory_mb: 4096,
		workspace_gb: 20,
	});

	const handle = async (request: IncomingMessage, response: ServerResponse): Promise<void> => {
		const chunks: Buffer[] = [];
		for await (const chunk of request) chunks.push(chunk as Buffer);
		const bytes = Buffer.concat(chunks);
		const json = (status: number, value: unknown) => {
			response.writeHead(status, { "content-type": "application/json" }).end(JSON.stringify(value));
		};
		const path = new URL(request.url!, url).pathname;
		if (path.startsWith("/storage/")) {
			if (request.method === "PUT") uploads.set(path, bytes);
			response.end(request.method === "PUT" ? undefined : uploads.get(path));
			return;
		}
		if (request.headers.authorization !== `Bearer ${token}`) return json(401, { message: "Not signed in" });
		const [, id = "", action = "", commandId = "", verb = ""] = path
			.slice("/api/accounts/acme/sandboxes".length)
			.split("/");
		requests.push([request.method, action, verb].filter(Boolean).join(" "));
		const body = bytes.length === 0 ? {} : JSON.parse(bytes.toString("utf8"));
		if (id === "") {
			const made: Sandbox = {
				home: await mkdtemp(join(root, "home-")),
				state: "running",
				ends: Date.now() + LIFETIME_MS,
				pausing: undefined,
				commands: new Map(),
			};
			const name = randomUUID();
			sandboxes.set(name, made);
			return json(201, record(name, made));
		}
		const sandbox = sandboxes.get(id);
		if (sandbox === undefined) return json(404, { code: "not_found", message: "No such sandbox" });
		if (action === "" && request.method === "DELETE") {
			for (const command of sandbox.commands.values()) await stop(command);
			sandboxes.delete(id);
			response.writeHead(204).end();
			return;
		}
		if (action === "" || action === "extend") return json(200, record(id, sandbox));
		if (action === "pause") {
			// As a lifetime's end: the commands hear of it late, and the sandbox still says it runs for a while.
			sandbox.ends = Date.now();
			sandbox.pausing = (async () => {
				await new Promise((resolve) => setTimeout(resolve, KEEPALIVE_MS + 500));
				for (const command of sandbox.commands.values()) await stop(command);
				await new Promise((resolve) => setTimeout(resolve, 2500));
				sandbox.state = "paused";
			})();
			await sandbox.pausing;
			sandbox.pausing = undefined;
			return json(200, record(id, sandbox));
		}
		// As at Tuist, running anything in a paused sandbox resumes it, and in one being paused waits for that first.
		await sandbox.pausing;
		if (sandbox.state === "paused" || sandbox.ends <= Date.now()) sandbox.ends = Date.now() + LIFETIME_MS;
		sandbox.state = "running";
		if (action === "resume") return json(200, record(id, sandbox));
		if (action === "uploads") {
			const at = `${url}/storage/${randomUUID()}`;
			return json(200, { upload_url: at, download_url: at });
		}
		if (action === "exec") {
			const { command } = start(sandbox, body.command, body.env);
			await new Promise((resolve) => command.child.once("close", resolve));
			const text = (type: string) =>
				command.lines.map((line) => ("type" in line && line.type === type && "data" in line ? line.data : "")).join("");
			return json(200, { exit_code: command.child.exitCode, stdout: text("stdout"), stderr: text("stderr") });
		}
		if (commandId === "") {
			const { id: started, command } = start(sandbox, body.command, body.env);
			if (body.stdin !== true) command.child.stdin!.end();
			return json(200, { id: started, status: "running" });
		}
		const command = sandbox.commands.get(commandId)!;
		if (verb === "cancel") {
			await stop(command);
			return json(200, { id: commandId, status: "cancelled" });
		}
		if (verb === "stdin") {
			if (command.done) return json(409, { message: "The command ended" });
			if (body.data) command.child.stdin!.write(Buffer.from(body.data, "base64"));
			if (body.close) command.child.stdin!.end();
			return json(200, { id: commandId, status: "running" });
		}
		response.writeHead(200, { "content-type": "application/x-ndjson" });
		for (let at = 0; !response.destroyed; at++) {
			while (at >= command.lines.length) await new Promise<void>((resolve) => command.waiting.add(resolve));
			const line = command.lines[at]!;
			response.write(`${JSON.stringify(line)}\n`);
			if ("status" in line) break;
		}
		response.end();
	};

	const server = createServer((request, response) => {
		handle(request, response).catch((error: Error) => {
			if (!response.headersSent) response.writeHead(500);
			response.end(JSON.stringify({ message: error.message }));
		});
	});
	await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
	const url = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
	return {
		url,
		requests,
		sandboxes,
		close: async () => {
			for (const sandbox of sandboxes.values()) for (const command of sandbox.commands.values()) await stop(command);
			server.closeAllConnections();
			await new Promise((resolve) => server.close(resolve));
			await rm(root, { recursive: true, force: true });
		},
	};
}
