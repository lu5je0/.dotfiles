#!/usr/bin/env node
/** 加载真实 Pi SDK，验证 bash-timeout 扩展的 hook 与提示段。 */
import assert from "node:assert/strict";
import path from "node:path";
import { withPiExtensions } from "./pi-sdk.mjs";

await withPiExtensions(["bash-timeout.ts"], async ({ load, sandbox }) => {
	process.env.PI_CODING_AGENT_DIR = path.join(sandbox, "agent");
	delete process.env.PI_BASH_TIMEOUT;
	const { default: install } = await load("bash-timeout.ts");
	const hooks = new Map();
	install({ on: (event, handler) => hooks.set(event, handler) });
	assert.equal(typeof hooks.get("session_start"), "function");
	const call = (toolName, input) => {
		hooks.get("tool_call")({ toolName, input }, {});
		return input;
	};
	for (const [command, timeout, expected] of [
		["ls -la", undefined, 60],
		["nix build .#nvim", undefined, 1800],
		["npm run dev", undefined, 60],
		["echo hi", 600, 600],
		["echo hi", 86400, 21600],
		["echo hi", 0, 60],
		["echo hi", Number.NaN, 60],
		["echo hi", null, 60],
	]) {
		const input = call("bash", { command, ...(timeout === undefined ? {} : { timeout }) });
		assert.deepEqual(input, { command, timeout: expected });
	}
	assert.deepEqual(call("read", { path: "x" }), { path: "x" });
	assert.deepEqual(call("bash", { timeout: 5 }), { timeout: 5 });
	assert.equal(call("bash", { command: "echo a | b" }).command, "echo a | b");

	const sections = {};
	hooks.get("before_agent_start")({ systemPromptOptions: { sections } });
	assert.match(sections.bash_timeout, /60 秒.*21600 秒/);
	const legacy = { systemPrompt: "base", systemPromptOptions: {} };
	const result = hooks.get("before_agent_start")(legacy);
	assert.match(result.systemPrompt, /^base\n\n<bash_timeout>[\s\S]*60 秒[\s\S]*<\/bash_timeout>$/);
	assert.deepEqual(legacy.systemPromptOptions, {});
	assert.notEqual(globalThis.__piFooterProviders?.has("bash-timeout"), true);
	console.log("bash-timeout-smoke: 全部通过");
});
