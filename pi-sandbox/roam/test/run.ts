// Runs the plugin's tests against the package as Pi Roam installs it: packed, its dependencies from npm, and Pi Roam
// itself outside it. Roam's bundler refuses what aube links from its shared store and its own files under a plugin's
// `node_modules`, and a missing file fails here instead of on npm.
import { execFileSync, spawnSync } from "node:child_process";
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../../", import.meta.url));
const dir = mkdtempSync(join(tmpdir(), "tuist-pi-roam-"));
const run = (program: string, args: string[], cwd: string) => execFileSync(program, args, { cwd, stdio: "inherit" });
try {
	run("npm", ["pack", "--silent", "--pack-destination", dir], root);
	run("sh", ["-c", "tar -xzf *.tgz && rm *.tgz"], dir);
	const repository = join(dir, "package");
	cpSync(join(root, "roam/test"), join(repository, "roam/test"), { recursive: true });
	const { devDependencies } = JSON.parse(readFileSync(join(root, "package.json"), "utf8"));
	writeFileSync(join(dir, "package.json"), JSON.stringify({ private: true, type: "module", devDependencies }));
	const install = ["install", "--ignore-scripts", "--no-audit", "--no-fund", "--loglevel=error"];
	run("npm", install, dir);
	run("npm", [...install, "--omit=dev", "--omit=peer"], repository);
	run(join(dir, "node_modules/.bin/pi-roam"), ["plugin", "check", "."], repository);
	const { status } = spawnSync(
		process.execPath,
		[
			"--disable-warning=ExperimentalWarning",
			"--import",
			"@earendil-works/pi-roam/v1/testing/register",
			"--test",
			"--test-timeout=900000",
			"--test-force-exit",
			...process.argv.slice(2),
			"roam/test/*.test.ts",
		],
		{ cwd: repository, stdio: "inherit" },
	);
	process.exitCode = status ?? 1;
} finally {
	rmSync(dir, { recursive: true, force: true });
}
