import assert from "node:assert/strict";
import { mkdirSync, readFileSync, realpathSync, writeFileSync } from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { withPiExtensions } from "./pi-sdk.mjs";

await withPiExtensions(["simple-perm.ts"], async ({ agent, load, sandbox }) => {
	const agentDir = path.join(sandbox, "agent");
	const cwd = path.join(sandbox, "project");
	const whitelist = path.join(agentDir, "simple-perm.local.json");
	process.env.PI_CODING_AGENT_DIR = agentDir;
	delete process.env.PI_PERMISSION_MODE;
	assert.equal(agent.getAgentDir(), agentDir);
	mkdirSync(agentDir);
	mkdirSync(path.join(cwd, ".pi"), { recursive: true });
	const allowed = path.join(sandbox, "project-allowed");
	mkdirSync(allowed);
	writeFileSync(path.join(cwd, ".pi/simple-perm.json"), JSON.stringify({ allowWrite: [allowed] }));
	const config = { allowWrite: ["./previous"], commandTools: ["test_shell"], extra: { keep: true } };
	writeFileSync(whitelist, JSON.stringify(config));
	const { default: install } = await load("simple-perm.ts");

	const hooks = new Map();
	const commands = new Map();
	const tools = new Map();
	let flag = "ro";
	let mode;
	let trusted = false;
	let selected = "永久允许";
	let selectCalls = 0;
	const notices = [];
	install({
		on: (name, handler) => hooks.set(name, handler),
		registerTool: (tool) => tools.set(tool.name, tool),
		registerCommand: (name, command) => commands.set(name, command.handler),
		registerFlag() {},
		registerShortcut() {},
		appendEntry() {},
		getFlag: () => flag,
	});
	const ctx = {
		cwd, mode: "rpc", hasUI: true,
		isProjectTrusted: () => trusted,
		sessionManager: { getEntries: () => [{ type: "custom", customType: "perm-mode", data: { mode: "ask" } }] },
		ui: {
			theme: { fg: (_color, text) => text, getColorMode: () => "truecolor" },
			setStatus: (_id, label) => { mode = label; },
			notify: (text) => notices.push(text),
			select: async () => { selectCalls++; return selected; },
		},
	};
	const start = () => hooks.get("session_start")({}, ctx);
	const boundary = () => {
		const sections = {};
		hooks.get("before_agent_start")({ systemPromptOptions: { sections } }, ctx);
		return sections.write_boundaries;
	};
	start();
	assert.equal(mode, "RO", "CLI flag takes precedence over the last session mode");
	assert.ok(!boundary().includes(allowed));
	trusted = true;
	start();
	assert.ok(boundary().includes(allowed));
	const legacy = { systemPrompt: "base", systemPromptOptions: {} };
	assert.match(hooks.get("before_agent_start")(legacy, ctx).systemPrompt, /<write_boundaries>\nsimple-perm ro：/);
	flag = "yolo";
	start();
	assert.equal(hooks.get("before_agent_start")(legacy, ctx), undefined);
	flag = "ro";
	start();

	// 真实 Pi write/edit 定义：用已经规范化的目标进行授权，正常新建/编辑语义不变。
	const write = tools.get("write");
	const edit = tools.get("edit");
	assert.equal(write.defaultActive, false);
	assert.equal(edit.defaultActive, false);
	const target = path.join(cwd, "..draft", "here.txt");
	const signal = new AbortController().signal;
	await write.execute("write-1", { path: pathToFileURL(target).href, content: "before\n" }, signal, undefined, ctx);
	const result = await edit.execute("edit-1", { path: "..draft/here.txt", edits: [{ oldText: "before", newText: "after" }] }, signal, undefined, ctx);
	assert.equal(readFileSync(target, "utf8"), "after\n");
	assert.match(result.details.diff, /after/);

	const runPerm = (args) => commands.get("perm")(args, ctx);
	const getConfig = () => JSON.parse(readFileSync(whitelist, "utf8"));
	await runPerm("forget ./previous");
	assert.deepEqual(getConfig(), { ...config, allowWrite: [] });

	// 测试第三方路径工具的权限判定，不实际执行工具或碰系统文件。
	const outside = path.join(realpathSync(path.parse(cwd).root), "etc");
	const inspect = () => hooks.get("tool_call")({ toolName: "test_path_tool", input: { path: path.join(outside, "pi-test.txt") } }, ctx);
	assert.equal((await inspect()).block, true);
	flag = undefined;
	start();
	assert.equal(mode, "ASK");
	assert.equal(await inspect(), undefined);
	const granted = realpathSync(outside);
	assert.deepEqual(getConfig(), { ...config, allowWrite: [granted] });
	assert.equal(selectCalls, 1);
	assert.equal(await inspect(), undefined);
	assert.equal(selectCalls, 1);
	await runPerm(`forget ${granted}`);
	assert.deepEqual(getConfig(), { ...config, allowWrite: [] });
	writeFileSync(whitelist, "{ broken");
	start();
	assert.equal(await inspect(), undefined);
	assert.equal(readFileSync(whitelist, "utf8"), "{ broken");
	assert.ok(notices.some((text) => text.includes("仅本次放行")));
	selected = "拒绝";
	assert.equal((await inspect()).block, true);

	let choose;
	ctx.ui.select = () => {
		selectCalls++;
		return new Promise((resolve) => { choose = resolve; });
	};
	const beforeParallel = selectCalls;
	const pending = Promise.all([inspect(), inspect()]);
	await Promise.resolve();
	assert.equal(selectCalls, beforeParallel + 1, "parallel approvals display one prompt at a time");
	choose("本会话允许");
	assert.deepEqual(await pending, [undefined, undefined]);
	assert.equal(selectCalls, beforeParallel + 1, "second call sees the first call's grant");
	hooks.get("session_shutdown")();
});
console.log("simple-perm-smoke: 写入/编辑、模式优先级、信任和白名单均通过");
