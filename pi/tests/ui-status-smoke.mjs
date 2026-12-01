import assert from "node:assert/strict";
import { withPiExtensions } from "./pi-sdk.mjs";

await withPiExtensions(["footer-host.ts", "prompt-prefix.ts", "tps-status.ts"], async ({ tui, load }) => {
	const { default: host } = await load("footer-host.ts");
	const { default: prefix } = await load("prompt-prefix.ts");
	const { default: status } = await load("tps-status.ts");
	const { rightAlign, registerFooterProvider } = await load("lib/footer.ts");

	const plain = tui.stripTerminalSequences;
	const theme = { fg: (_color, text) => text, borderColor: (text) => text };
	const footerData = {
		getAvailableProviderCount: () => 1,
		getGitBranch: () => "dev",
		getExtensionStatuses: () => new Map([["bg", "bg 1 done · shift↓ · /bg-clear"], ["hidden", "fallback"]]),
		onBranchChange: () => () => {},
	};
	const hooks = new Map();
	const pi = { on: (event, handler) => hooks.set(event, [...hooks.get(event) ?? [], handler]) };
	let footer;
	let editor;
	const terminal = { terminal: { rows: 24 }, requestRender() {} };
	const ctx = {
		cwd: process.cwd(),
		sessionManager: { getEntries: () => [], getCwd: () => process.cwd(), getSessionName: () => undefined },
		getContextUsage: () => undefined,
		ui: {
			setFooter: (factory) => { footer = factory(terminal, theme, footerData); },
			setEditorComponent: (factory) => { editor = factory(terminal, theme, {}); },
		},
	};
	host(pi);
	prefix(pi);
	status(pi);
	const emit = (name, event = {}) => { for (const handler of hooks.get(name) ?? []) handler(event, ctx); };
	const unregisterPerm = registerFooterProvider({ id: "perm", kind: "chip", render: () => "RO" });
	const unregisterWide = registerFooterProvider({ id: "wide", kind: "line", render: () => "宽".repeat(30) });
	const unregisterHidden = registerFooterProvider({ id: "hidden", kind: "chip", render: () => null });
	emit("session_start");
	for (const width of [1, 2, 6, 20, 28, 120]) {
		assert.ok(footer.render(width).every((line) => tui.visibleWidth(line) <= width), `footer width ${width}`);
	}
	assert.match(plain(footer.render(28)[0]), /^RO\b/);
	assert.match(plain(footer.render(120)[0]), /fallback/);
	assert.match(rightAlign("a very long path", "RO", 6), /RO$/);

	editor.setPaddingX(2);
	editor.setText("abc\ndef");
	const frame = editor.render(20);
	assert.match(plain(frame[1]), /^> abc/);
	assert.match(plain(frame[2]), /^  def/);
	assert.ok(frame.every((line) => tui.visibleWidth(line) === 20));
	for (const [y, line] of [[1, 0], [2, 1]]) {
		editor.handleMouse({ type: "click", button: "left", x: 2, y, width: 20, height: frame.length });
		assert.deepEqual(editor.getCursor(), { line, col: 0 });
	}

	// 两条 assistant 输出各 1 秒，中间并行工具耗时 10 秒；仅累计本模型的输出和解码时间。
	let now = 1000;
	const originalClock = Object.getOwnPropertyDescriptor(performance, "now");
	Object.defineProperty(performance, "now", { configurable: true, value: () => now });
	try {
		const update = (type, delta) => emit("message_update", { assistantMessageEvent: { type, delta } });
		const endMessage = (role, output) => emit("message_end", { message: { role, usage: { output } } });
		const lines = () => plain(footer.render(120).join("\n"));
		emit("agent_start");
		update("toolcall_start");
		now = 2000;
		update("toolcall_delta", "generated tool arguments");
		endMessage("assistant", 40);
		emit("tool_execution_start", { toolName: "edit" });
		emit("tool_execution_start", { toolName: "bash" });
		now = 12000;
		emit("tool_execution_end", { toolName: "edit" });
		emit("tool_execution_end", { toolName: "bash" });
		endMessage("toolResult", 500);
		update("text_start");
		now = 13000;
		update("text_delta", "finished");
		endMessage("assistant", 60);
		emit("agent_end");
		assert.match(lines(), /\b50\.0 tok\/s\b/);
		emit("agent_start");
		assert.doesNotMatch(lines(), /tok\/s/);
		emit("session_shutdown");
		assert.equal(footer.render(120).length, 2, "the TPS provider unregisters on shutdown");
	} finally {
		if (originalClock) Object.defineProperty(performance, "now", originalClock);
		else delete performance.now;
		unregisterPerm();
		unregisterWide();
		unregisterHidden();
		footer.dispose();
	}
});
console.log("ui-status-smoke: footer 宽度、鼠标列和 TPS 通过");
