import { execFileSync } from "node:child_process";
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, symlinkSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const extensionsDir = fileURLToPath(new URL("../extensions/", import.meta.url));
const scope = "@earendil-works";

function findPackage(name, candidates) {
	for (const dir of candidates) {
		if (!dir || !existsSync(path.join(dir, "dist/index.js"))) continue;
		const metadata = path.join(dir, "package.json");
		if (existsSync(metadata) && JSON.parse(readFileSync(metadata, "utf8")).name === `${scope}/${name}`) return dir;
	}
	throw new Error(`找不到 ${scope}/${name}；可用 PI_AGENT_PKG / PI_TUI_PATH 指定包目录`);
}

function fromOverride(override, name) {
	return override ? [path.resolve(override), path.resolve(override, scope, name)] : [];
}

function findPiPackages() {
	let bin;
	try {
		bin = path.dirname(realpathSync(execFileSync("sh", ["-c", "command -v pi"], { encoding: "utf8" }).trim()));
	} catch {}
	const roots = bin ? [bin, path.dirname(bin)] : [];
	const agent = findPackage("pi-coding-agent", [
		...fromOverride(process.env.PI_AGENT_PKG, "pi-coding-agent"),
		...roots.flatMap((root) => [
			root,
			path.join(root, "lib/node_modules/pi-monorepo"),
			path.join(root, "lib/node_modules", scope, "pi-coding-agent"),
			path.join(root, "node_modules", scope, "pi-coding-agent"),
		]),
	]);
	const tui = findPackage("pi-tui", [
		...fromOverride(process.env.PI_TUI_PATH, "pi-tui"),
		path.join(agent, "node_modules", scope, "pi-tui"),
		path.join(path.dirname(agent), "pi-tui"),
	]);
	return { agent, tui };
}

export async function withPiExtensions(files, run) {
	const packages = findPiPackages();
	const sandbox = mkdtempSync(path.join(tmpdir(), "pi-extension-test-"));
	try {
		const scopeDir = path.join(sandbox, "node_modules", scope);
		mkdirSync(scopeDir, { recursive: true });
		for (const [kind, name] of [["agent", "pi-coding-agent"], ["tui", "pi-tui"]]) {
			symlinkSync(packages[kind], path.join(scopeDir, name), "junction");
		}
		cpSync(path.join(extensionsDir, "lib"), path.join(sandbox, "lib"), { recursive: true });
		for (const file of files) cpSync(path.join(extensionsDir, file), path.join(sandbox, file));
		const load = (file) => import(pathToFileURL(path.join(sandbox, file)).href);
		const agent = await import(pathToFileURL(path.join(packages.agent, "dist/index.js")).href);
		const tui = await import(pathToFileURL(path.join(packages.tui, "dist/index.js")).href);
		await run({ agent, tui, load, sandbox });
	} finally {
		rmSync(sandbox, { recursive: true, force: true });
	}
}
