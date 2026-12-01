/**
 * simple-perm —— 只做三件事：项目边界、写白名单、bash 沙箱。
 *
 *   ro    项目内读写；项目外只读（写入直接拒绝）；bash 沙箱项目可写
 *   ask   项目内读写；项目外写入需确认（可记住目录）；bash 沙箱同 ro
 *   yolo  完全不限制，不沙箱
 *
 * 白名单（列出的目录读写全放行）按顺序合并、去重，`/tmp` 恒可写：
 *   1. ~/.pi/agent/simple-perm.json        dotfiles 软链过来的声明式配置，扩展只读
 *   2. ~/.pi/agent/simple-perm.local.json  ~/.pi 下的真实文件，扩展往里写「永久允许」
 *   3. <project>/.pi/simple-perm.json      仅受信任的项目可追加
 * 前两个文件都是 {"allowWrite": ["~/x", "/abs/y"]} 的格式，软链那个永远不被扩展改写。
 *
 * 模式记忆：~/.pi/agent/simple-perm-state.json（真实文件）。
 * 切换：ctrl+y 循环、/perm <mode>、启动 --perm <mode>、PI_PERMISSION_MODE 环境变量。
 *
 * 沙箱实现：在 tool_call 里把 bash 命令改写成
 *   Linux  bwrap --ro-bind / / --bind <项目> ... -- /bin/sh -c '<原命令>'
 *   macOS  sandbox-exec -p '<Seatbelt profile>' /bin/sh -c 'cd <项目> && <原命令>'
 * 语义一致：整个文件系统只读，只有项目目录 + 白名单 + /tmp 可写。不依赖任何 npm 包，
 * Linux 需要 PATH 里有 bwrap（bubblewrap），macOS 用系统自带的 /usr/bin/sandbox-exec。
 */

import { spawnSync } from "node:child_process";
import { constants, existsSync, lstatSync, readFileSync, realpathSync, statSync, writeFileSync } from "node:fs";
import { access, mkdir, readFile, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import path from "node:path";
import {
	createEditToolDefinition,
	createWriteToolDefinition,
	DynamicBorder,
	getAgentDir,
	type ExtensionAPI,
	type ExtensionContext,
	type Theme,
} from "@earendil-works/pi-coding-agent";
import { type Component, SelectList, truncateToWidth, visibleWidth } from "@earendil-works/pi-tui";
import { registerFooterProvider } from "./lib/footer.ts";

// ---------------------------------------------------------------------------
// 模式定义
// ---------------------------------------------------------------------------

type Mode = "ro" | "ask" | "yolo";

/** label 只用于 footer 状态栏：ASCII、dim 色，和 token 统计行保持一致 */
const MODES: Record<Mode, { label: string; hint: string }> = {
	ro: { label: "RO", hint: "项目外可读不可写，bash 沙箱" },
	ask: { label: "ASK", hint: "项目外写入需确认，bash 沙箱" },
	yolo: { label: "YOLO", hint: "完全不限制，无沙箱" },
};

const CYCLE: Mode[] = ["ro", "ask", "yolo"];
const DEFAULT_MODE: Mode = "ro";
const CYCLE_KEY = "ctrl+y";

const isMode = (v: unknown): v is Mode => v === "ro" || v === "ask" || v === "yolo";

/** 读操作的工具；其他路径型工具按写操作处理 */
const READ_TOOLS = new Set(["read", "ls", "grep", "find"]);

// ---------------------------------------------------------------------------
// 文件位置
// ---------------------------------------------------------------------------

/** dotfiles 软链，扩展只读 */
const globalWhitelistFile = () => path.join(getAgentDir(), "simple-perm.json");
/** ~/.pi 下的真实文件，「永久允许」写这里 */
const localWhitelistFile = () => path.join(getAgentDir(), "simple-perm.local.json");
/** 只存模式 */
const stateFile = () => path.join(getAgentDir(), "simple-perm-state.json");
/** 项目级追加 */
const projectWhitelistFile = (cwd: string) => path.join(cwd, ".pi", "simple-perm.json");

/**
 * Darwin 的用户临时目录（/var/folders/…/T，0700、按 uid 隔离）。
 * macOS 上 TMPDIR 基本一定指向这里而不是 /tmp，不放行的话 mktemp、python tempfile、
 * node os.tmpdir、编译器中间文件全部 EPERM——所以它和 /tmp 一样属于「平台自带可写」。
 */
function darwinUserTempDir(): string | undefined {
	try {
		const probe = spawnSync("getconf", ["DARWIN_USER_TEMP_DIR"], { encoding: "utf-8" });
		const dir = probe.status === 0 ? probe.stdout.trim() : "";
		return dir ? dir.replace(/\/+$/, "") : process.env.TMPDIR || undefined;
	} catch {
		return process.env.TMPDIR || undefined;
	}
}

/**
 * 恒可写的目录：不写在任何配置文件里也生效（bash 沙箱要靠它，路径工具也用同一份）。
 * /tmp 在 macOS 上是 /private/tmp 的软链，Seatbelt 只认真实路径——不过这里不用管，
 * writableDirs() 会在真正拼沙箱参数前 canonicalize 一遍。
 */
const ALWAYS_WRITABLE: string[] = (() => {
	const list = ["/tmp"];
	if (process.platform === "darwin") {
		const dir = darwinUserTempDir();
		if (dir) list.push(dir);
	}
	return list;
})();

// ---------------------------------------------------------------------------
// 白名单加载 / 持久化
// ---------------------------------------------------------------------------

function expandHome(p: string): string {
	if (p === "~" || p === "$HOME") return homedir();
	if (p.startsWith("~/")) return path.join(homedir(), p.slice(2));
	if (p.startsWith("$HOME/")) return path.join(homedir(), p.slice(6));
	return p;
}

/** 读一个配置文件（不存在或坏掉时返回空对象并把原因记进 errors） */
function readConfigFile(file: string, errors: string[]): Record<string, unknown> {
	try {
		const parsed = JSON.parse(readFileSync(file, "utf-8")) as unknown;
		if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) {
			throw new Error("配置根节点必须是对象");
		}
		return parsed as Record<string, unknown>;
	} catch (e) {
		if ((e as NodeJS.ErrnoException).code !== "ENOENT") errors.push(`${file}: ${e instanceof Error ? e.message : String(e)}`);
		return {};
	}
}

/** 除 bash 外还要当 shell 命令处理的工具（pi 自己 spawn、不经过 bash 工具的那些） */
const DEFAULT_COMMAND_TOOLS = ["bg_run"];

function loadPermConfig(ctx: ExtensionContext) {
	const errors: string[] = [];
	const allowWrite = new Set(ALWAYS_WRITABLE);
	const commandTools = new Set(DEFAULT_COMMAND_TOOLS);
	const files = [globalWhitelistFile(), localWhitelistFile()];
	if (ctx.isProjectTrusted()) files.push(projectWhitelistFile(ctx.cwd));
	for (const file of files) {
		const config = readConfigFile(file, errors);
		for (const [key, values] of [["allowWrite", allowWrite], ["commandTools", commandTools]] as const) {
			const raw = config[key];
			if (raw === undefined) continue;
			if (!Array.isArray(raw) || raw.some((entry) => typeof entry !== "string")) {
				errors.push(`${file}: ${key} 必须是字符串数组`);
				continue;
			}
			for (const entry of raw) values.add(key === "allowWrite" ? expandHome(entry) : entry);
		}
	}
	return { allowWrite: [...allowWrite], commandTools, errors };
}

/** 只修改本地配置的 allowWrite，文件有误时不覆盖。 */
function updateLocalAllowWrite(update: (before: string[]) => string[]): boolean {
	const file = localWhitelistFile();
	const errors: string[] = [];
	const config = readConfigFile(file, errors);
	if (errors.length) throw new Error(errors.join("；"));
	const before = config.allowWrite === undefined ? [] : config.allowWrite;
	if (!Array.isArray(before) || before.some((entry) => typeof entry !== "string")) {
		throw new Error(`${file}: allowWrite 必须是字符串数组`);
	}
	const after = update(before);
	if (after.length === before.length && after.every((entry, i) => before[i] === entry)) return false;
	writeFileSync(file, `${JSON.stringify({ ...config, allowWrite: after }, null, "\t")}\n`);
	return true;
}

// ---------------------------------------------------------------------------
// 模式记忆
// ---------------------------------------------------------------------------

function loadPersistedMode(): Mode | undefined {
	try {
		const raw = JSON.parse(readFileSync(stateFile(), "utf-8")) as { mode?: unknown };
		return isMode(raw.mode) ? raw.mode : undefined;
	} catch {
		return undefined;
	}
}

function persistMode(next: Mode): void {
	try {
		writeFileSync(stateFile(), `${JSON.stringify({ mode: next }, null, "\t")}\n`);
	} catch {
		// 写不进去不影响当前会话
	}
}

// ---------------------------------------------------------------------------
// 路径判定（follow symlink，避免项目内软链指向外部时误判）
// ---------------------------------------------------------------------------

/**
 * 解析 symlink：对最长的已存在前缀做 realpath，其余尾段原样拼接。
 * 目标文件还不存在（新建写入）时也不抛错。
 */
function canonicalize(p: string): string {
	let current = path.resolve(p);
	const tail: string[] = [];
	for (;;) {
		try {
			const real = realpathSync(current);
			return tail.length ? path.join(real, ...tail) : real;
		} catch {
			const parent = path.dirname(current);
			if (parent === current) return tail.length ? path.join(current, ...tail) : current;
			tail.unshift(path.basename(current));
			current = parent;
		}
	}
}

/** 新文件允许缺失的路径段，但不把断链或无法检查的路径当作新文件。 */
function resolveWriteTarget(absolutePath: string): string {
	let current = absolutePath;
	const tail: string[] = [];
	for (;;) {
		try {
			return path.join(realpathSync(current), ...tail);
		} catch (error) {
			if ((error as NodeJS.ErrnoException).code !== "ENOENT") throw error;
		}
		let missing = false;
		try {
			lstatSync(current);
		} catch (error) {
			if ((error as NodeJS.ErrnoException).code !== "ENOENT") throw error;
			missing = true;
		}
		const parent = path.dirname(current);
		if (!missing || parent === current) throw new Error(`simple-perm: 无法解析写入路径 ${absolutePath}`);
		tail.unshift(path.basename(current));
		current = parent;
	}
}

/** target（已解析）是否在 dir 之内 */
function isWithin(dir: string, target: string): boolean {
	const rel = path.relative(canonicalize(dir), target);
	return rel !== ".." && !rel.startsWith(`..${path.sep}`) && !path.isAbsolute(rel);
}

function isOutside(root: string, p: string): boolean {
	return !isWithin(root, canonicalize(path.resolve(root, p)));
}

// ---------------------------------------------------------------------------
// bash 沙箱：Linux 用 bwrap，macOS 用 sandbox-exec（Seatbelt）
// ---------------------------------------------------------------------------

type SandboxKind = "bwrap" | "seatbelt";

const SANDBOX_EXEC = "/usr/bin/sandbox-exec";

/**
 * 探测可用的沙箱后端。macOS 走系统自带的 /usr/bin/sandbox-exec（Seatbelt，Apple 私有的
 * 内核沙箱，bwrap 那套 Linux namespace 在 Darwin 上根本不存在）。它没有 --version，
 * 只能拿最小 profile 真跑一次；跑不通（SIP 收紧、被 EDR 拦、以后真被删掉）就诚实报不可用，
 * 让上层退回逐条确认——绝不静默无沙箱执行。
 */
const sandbox: SandboxKind | null = (() => {
	try {
		if (process.platform === "darwin") {
			const probe = spawnSync(SANDBOX_EXEC, ["-p", "(version 1)(allow default)", "/usr/bin/true"], {
				stdio: "ignore",
			});
			return probe.status === 0 ? "seatbelt" : null;
		}
		const probe = spawnSync("bwrap", ["--ro-bind", "/", "/", "--", "/bin/sh", "-c", ":"], { stdio: "ignore" });
		return probe.status === 0 ? "bwrap" : null;
	} catch {
		return null;
	}
})();

/** 通知/报错里显示的后端名：sandbox-exec 是用户直接能 man 到的那个二进制名 */
const sandboxLabel = sandbox === "bwrap" ? "bwrap" : sandbox === "seatbelt" ? "sandbox-exec" : "无沙箱";

/** 单引号包裹，供外层 shell 再解析一次 */
const shQuote = (s: string): string => `'${s.split("'").join("'\\''")}'`;

/** SBPL 里的字符串字面量：路径里出现 `"` 或 `\` 会把 profile 解析炸掉 */
const sbplString = (s: string): string => `"${s.replace(/\\/g, "\\\\").replace(/"/g, '\\"')}"`;

/** 可写目录：项目目录 + 白名单（含 /tmp）里实际存在的目录 */
function writableDirs(cwd: string, allowWrite: string[]): string[] {
	const dirs = new Set<string>([canonicalize(cwd)]);
	for (const entry of allowWrite) {
		const abs = canonicalize(path.resolve(cwd, entry));
		if (existsSync(abs)) dirs.add(abs);
	}
	return [...dirs];
}

/**
 * bwrap 只把当前 uid 映射进 user namespace，其他 uid 一律显示成 65534(nobody)。
 * /etc/ssh/ssh_config 及其 Include 的 store 文件都是 root 的 → 在沙箱里变成 nobody，
 * 而 OpenSSH 读 Include 进来的配置时会校验属主（必须 root 或当前用户）：
 *   Bad owner or permissions on .../ssh_config.d/20-systemd-ssh-proxy.conf
 * 于是沙箱里的 ssh / git push / git fetch 全部 exit 255 / 128。
 *
 * 解法：把用户自己的 ~/.ssh 盖到 /etc/ssh 上——系统 config 整个消失（OpenSSH 允许没有它），
 * ssh 照旧读 ~/.ssh/config，而且 ~/.ssh 属于当前用户，属主校验天然通过。
 * 不要改成只盖 /etc/ssh/ssh_config：NixOS 上那是软链，bwrap 会拒绝
 *（Can't mount on symlink destination）。
 * 代价：沙箱内看不见系统的 ssh_known_hosts / ssh_config.d（本机无 config.d）。
 *
 * 这一整个 hack 只对 bwrap 有意义：Seatbelt 不动 uid，root 的文件照旧是 root，
 * macOS 上不需要（也不该做）这层 bind。
 */
function sshDirOverride(): string[] {
	const sshDir = path.join(homedir(), ".ssh");
	return existsSync(sshDir) && existsSync("/etc/ssh") ? ["--ro-bind", sshDir, "/etc/ssh"] : [];
}

// ---------------------------------------------------------------------------
// bash 越界写检测（ask 模式用）
// ---------------------------------------------------------------------------

/** 写类命令：命中就把它的非选项参数都当候选路径（宁可多问一次） */
const WRITE_COMMANDS = new Set([
	"rm",
	"rmdir",
	"unlink",
	"shred",
	"mv",
	"cp",
	"install",
	"ln",
	"rsync",
	"touch",
	"mkdir",
	"mktemp",
	"truncate",
	"tee",
	"dd",
	"chmod",
	"chown",
	"chgrp",
]);

/** 这些命令后面的 token 仍处于命令起始位置（`sudo rm …`、`timeout 5 rm …`） */
const WRAPPERS = new Set([
	"sudo",
	"doas",
	"env",
	"command",
	"exec",
	"nohup",
	"nice",
	"ionice",
	"time",
	"setsid",
	"stdbuf",
	"timeout",
	"xargs",
]);

const SHELLS = new Set(["sh", "bash", "zsh", "dash", "ksh", "fish"]);

/** 这些只改内容/元数据，绑文件本身就是够的（rm/mv 这类要目录可写，不在此列） */
const CONTENT_ONLY_COMMANDS = new Set(["chmod", "chown", "chgrp", "truncate", "tee"]);

interface WriteTarget {
	/** canonical 绝对路径（解析过软链），只用于边界/白名单判断与去重 */
	path: string;
	/** 词法绝对路径，真正拿去 --bind 用（否则 /etc/hosts 会被解成 /nix/store/…） */
	bind: string;
	/** true = 需要目标所在目录可写（unlink / rename / 新建） */
	needsDir: boolean;
}

/** 写到这些设备不算越界，否则 `2>/dev/null` 会天天弹窗 */
const SAFE_OUTSIDE_RE = /^\/dev\/(null|zero|stdin|stdout|stderr|tty|urandom|random|fd\/\d+)$/;

/** 会切断“当前命令”的 token */
const SEPARATORS = new Set([";", "&&", "||", "|", "&", "\n", "(", ")", ">", ">>"]);

/** heredoc 起始：`<<` / `<<-` + 可带引号的分隔符（不匹配 `<<<` herestring） */
const HEREDOC_START_RE = /<<(-?)[ \t]*(?:"([A-Za-z_][A-Za-z0-9_]*)"|'([A-Za-z_][A-Za-z0-9_]*)'|([A-Za-z_][A-Za-z0-9_]*))/g;

/** 找 heredoc 结束行；返回正文末尾（含结束行换行）的偏移，找不到返回 -1 */
function findHeredocEnd(text: string, delimiter: string, allowIndent: boolean): number {
	let offset = 0;
	for (;;) {
		const nl = text.indexOf("\n", offset);
		const line = nl < 0 ? text.slice(offset) : text.slice(offset, nl);
		const candidate = allowIndent ? line.replace(/^\t+/, "") : line;
		if (candidate.replace(/\r$/, "") === delimiter) return nl < 0 ? text.length : nl + 1;
		if (nl < 0) return -1;
		offset = nl + 1;
	}
}

/**
 * 砍掉 heredoc 正文，只给分析看（拼沙箱时用的还是原命令）。
 *
 * 正文是数据不是 shell 代码：`cat > x.js <<'EOF'` 里 `=> "/Users/me"` 这样的 JS
 * 会被当成「重定向到 /Users/me」，于是写个脚本就弹窗要放行家目录。未闭合的 heredoc
 * 一律不动（交给沙箱判），宁可漏报也不改动命令语义。
 */
function stripHeredocBodies(command: string): string {
	let result = "";
	let cursor = 0;
	HEREDOC_START_RE.lastIndex = 0;
	for (let match = HEREDOC_START_RE.exec(command); match; match = HEREDOC_START_RE.exec(command)) {
		const delimiter = match[2] ?? match[3] ?? match[4] ?? "";
		const nl = command.indexOf("\n", match.index + match[0].length);
		if (nl < 0) break; // `<<EOF` 后面没有正文
		const end = findHeredocEnd(command.slice(nl + 1), delimiter, match[1] === "-");
		if (end < 0) break; // 没闭合：不认这个 heredoc
		result += command.slice(cursor, nl + 1);
		cursor = nl + 1 + end;
		HEREDOC_START_RE.lastIndex = cursor;
	}
	return result + command.slice(cursor);
}

/** 切 token：引号内的空格不断开，控制符单独成 token */
function splitTokens(input: string): string[] {
	const tokens: string[] = [];
	let current = "";
	let hasToken = false;
	let quote: '"' | "'" | null = null;

	const push = () => {
		if (hasToken) {
			tokens.push(current);
			current = "";
			hasToken = false;
		}
	};
	const pushSeparator = (sep: string) => {
		push();
		tokens.push(sep);
	};

	for (let i = 0; i < input.length; i++) {
		const ch = input[i];
		if (quote === "'") {
			if (ch === "'") quote = null;
			else current += ch;
			continue;
		}
		if (quote === '"') {
			if (ch === '"') quote = null;
			else current += ch;
			continue;
		}
		if (ch === "'" || ch === '"') {
			quote = ch;
			hasToken = true;
			continue;
		}
		if (ch === ">") {
			if (input[i + 1] === ">") {
				pushSeparator(">>");
				i++;
			} else pushSeparator(">");
			continue;
		}
		if (ch === ";" || ch === "(" || ch === ")" || ch === "\n") {
			pushSeparator(ch);
			continue;
		}
		if (ch === "&") {
			if (input[i + 1] === "&") {
				pushSeparator("&&");
				i++;
			} else pushSeparator("&");
			continue;
		}
		if (ch === "|") {
			if (input[i + 1] === "|") {
				pushSeparator("||");
				i++;
			} else pushSeparator("|");
			continue;
		}
		if (ch === " " || ch === "\t" || ch === "\r") {
			push();
			continue;
		}
		current += ch;
		hasToken = true;
	}
	push();
	return tokens;
}

const baseName = (token: string): string => token.split("/").pop() || token;

/** 该 token 是否处于命令起始位置（避免把 `grep rm file` 里的 rm 当命令） */
function isCommandStart(tokens: string[], index: number): boolean {
	if (index === 0) return true;
	const prev = tokens[index - 1];
	if (SEPARATORS.has(prev)) return true;
	if (WRAPPERS.has(baseName(prev))) return true;
	if (/^[A-Za-z_][A-Za-z0-9_]*=/.test(prev)) return true;
	if (/^\d+$/.test(prev) && index >= 2 && WRAPPERS.has(baseName(tokens[index - 2]))) return true;
	return false;
}

/** 看起来像路径：含 `/`，或以 `~`/`$HOME`/`.` 开头 */
function looksLikePath(token: string): boolean {
	return (
		token.includes("/") ||
		token === "." ||
		token === ".." ||
		token.startsWith("~") ||
		token.startsWith("$HOME")
	);
}

/**
 * 找出「会被写到项目外、且不在白名单里」的目标（canonical 绝对路径）。
 * 只看三类信号：重定向目标、写类命令的参数、`sh -c '…'` 里的内嵌脚本（递归）。
 * 漏判不会出事——照旧由 bwrap 在内核层拒掉，只是不弹窗。
 */
function outsideWriteTargets(
	command: string,
	cwd: string,
	allowWrite: string[],
	depth = 0,
): WriteTarget[] {
	if (depth > 3) return [];
	const tokens = splitTokens(stripHeredocBodies(command));
	const found: WriteTarget[] = [];

	const consider = (raw: string | undefined, needsDir: boolean) => {
		if (!raw || raw.startsWith("-")) return;
		if (!looksLikePath(raw)) return;
		const expanded = raw.startsWith("~") || raw.startsWith("$HOME") ? expandHome(raw) : raw;
		if (SAFE_OUTSIDE_RE.test(expanded)) return;
		if (!isOutside(cwd, expanded)) return;
		const abs = path.resolve(cwd, expanded);
		const real = canonicalize(abs);
		for (const dir of allowWrite) {
			if (isWithin(canonicalize(path.resolve(cwd, dir)), real)) return;
		}
		if (found.some((t) => t.path === real && t.needsDir)) return;
		const existing = found.find((t) => t.path === real);
		if (existing) existing.needsDir ||= needsDir;
		else found.push({ path: real, bind: abs, needsDir });
	};

	for (let i = 0; i < tokens.length; i++) {
		const token = tokens[i];

		// sh -c '…' / bash -lc '…'：递归扫内嵌脚本
		if (/^-[A-Za-z]*c$/.test(token) && i >= 1 && SHELLS.has(baseName(tokens[i - 1]))) {
			for (const target of outsideWriteTargets(tokens[i + 1] ?? "", cwd, allowWrite, depth + 1)) {
				found.push(target);
			}
			continue;
		}
		// 重定向目标：写已存在的文件只需那个文件本身，新建需要目录
		if (token === ">" || token === ">>") {
			const target = tokens[i + 1];
			consider(target, !(target && existsSync(path.resolve(cwd, expandHome(target)))));
			i++;
			continue;
		}
		if (WRITE_COMMANDS.has(baseName(token)) && isCommandStart(tokens, i)) {
			const name = baseName(token);
			// rm/mv/cp… 要「目录可写」才做得成；chmod/chown 这类只动元数据/内容
			const needsDir = !CONTENT_ONLY_COMMANDS.has(name);
			for (let j = i + 1; j < tokens.length && !SEPARATORS.has(tokens[j]); j++) consider(tokens[j], needsDir);
		}
	}
	return found;
}

/** 从 p 往上找第一个存在的路径（给「还不存在的新目录」找可放行的祖先） */
function nearestExisting(p: string): string | undefined {
	for (let cur = p; ; cur = path.dirname(cur)) {
		if (existsSync(cur)) return cur;
		if (path.dirname(cur) === cur) return undefined; // 到 / 了
	}
}

/**
 * 把要放行的目标转成额外的可写 bind。
 * 注意：只绑文件的话，`rm` 依然会 EROFS —— unlink/rename 需要的是**父目录**可写权限，
 * 所以只有“纯内容写”才绑文件本身，其余一律绑父目录（粒度宽一格，但能真的做成语义）。
 * 父目录还不存在（`mkdir -p ~/新目录/x`）时往上找到最近的祖先，否则这种命令永远只会 EPERM、
 * 连弹窗都没有（ask 模式下白名单里人也加不进去）。
 */
function grantPaths(targets: WriteTarget[]): string[] {
	const out: string[] = [];
	for (const target of targets) {
		const candidate =
			!target.needsDir && existsSync(target.bind) && !statSync(target.bind).isDirectory()
				? target.bind
				: path.dirname(target.bind);
		const entry = nearestExisting(candidate);
		if (entry && !out.includes(entry)) out.push(entry);
	}
	return out;
}

function wrapBwrap(command: string, cwd: string, writable: string[]): string {
	const args = [
		"--ro-bind",
		"/",
		"/",
		"--dev-bind",
		"/dev",
		"/dev",
		"--proc",
		"/proc",
		...sshDirOverride(),
	];
	for (const dir of writable) args.push("--bind", dir, dir);
	args.push("--chdir", cwd, "--die-with-parent", "--", "/bin/sh", "-c", command);
	return `exec bwrap ${args.map(shQuote).join(" ")}`;
}

/**
 * 「整个文件系统只读，只有 writable 里可写」的 Seatbelt 写法。
 *
 * Seatbelt 的规则是**后面的覆盖前面的**，所以先 (allow default) 把读、网络、mach 端口、
 * 进程这些照旧放开，再用 (deny file-write*) 单独把「写文件」收回来，最后按白名单逐个放开
 * ——效果等价于 bwrap 的 `--ro-bind / /` 加若干 `--bind`。
 * 写设备要单独放（/dev/null、/dev/tty、/dev/fd/N…），否则 `2>/dev/null` 直接 EPERM。
 * 路径必须是真实路径：macOS 上 /tmp、/var 都是软链，Seatbelt 按解析后的 vnode 路径匹配，
 * 好在 writableDirs() 已经 canonicalize 过。
 *
 * 与 bwrap 的已知差异（都不影响边界强度）：
 *   - 没有 bind mount：ask 模式放行项目外写入时只是把目标加进 profile 的允许列表
 *     （bwrap 那侧是额外 `--bind` 一层），对写入边界的收敛程度一样。
 *   - unlink 已放行的单个文件也能成功（bwrap 下 EROFS，因为要父目录可写）。
 *   - 没有 --die-with-parent：pi 被 kill 后子进程不会被连带收走。
 */
function wrapSeatbelt(command: string, cwd: string, writable: string[]): string {
	const lines = ["(version 1)", "(allow default)", "(deny file-write*)"];
	for (const dir of writable) lines.push(`(allow file-write* (subpath ${sbplString(dir)}))`);
	lines.push(`(allow file-write-data (subpath ${sbplString("/dev")}))`);
	// sandbox-exec 没有 --chdir，在沙箱内先 cd。profile 会被子进程继承，
	// 沙箱里再套多少层 shell 也逃不出去（这点和 bwrap 的 mount namespace 等价）。
	const inner = `cd ${shQuote(cwd)} && ${command}`;
	return `exec ${SANDBOX_EXEC} -p ${shQuote(lines.join("\n"))} /bin/sh -c ${shQuote(inner)}`;
}

/** 只做分发：调用点已经确认 sandbox 可用 */
function wrapCommand(command: string, cwd: string, writable: string[]): string {
	return sandbox === "seatbelt" ? wrapSeatbelt(command, cwd, writable) : wrapBwrap(command, cwd, writable);
}

// ---------------------------------------------------------------------------
// 权限弹窗（ask 模式）
// ---------------------------------------------------------------------------

/** 命令在弹窗里最多压到多少列（真正的截断在弹窗里按终端宽度做） */
const COMMAND_MAX_COLS = 96;
/** 单条路径最多显示多少列 */
const PATH_MAX_COLS = 40;
/** 路径列表最多列几条，其余折成「+N 个」 */
const PATH_LIST_MAX = 2;

/** 折回 ~，只用于显示 */
function tildeify(p: string): string {
	const home = homedir();
	if (p === home) return "~";
	return p.startsWith(`${home}/`) ? `~${p.slice(home.length)}` : p;
}

/** 一行命令：折叠所有空白再截断（命令经常几千字符） */
function showCommand(command: string, maxCols = COMMAND_MAX_COLS): string {
	return truncateToWidth(command.replace(/\s+/g, " ").trim(), maxCols, "…");
}

/** 一行路径：~ 开头 + 截断 */
function showPath(p: string, maxCols = PATH_MAX_COLS): string {
	return truncateToWidth(tildeify(p), maxCols, "…");
}

/** 路径列表：最多 PATH_LIST_MAX 条，剩下的折成「+N 个」 */
function showPathList(paths: string[], maxCols = PATH_MAX_COLS): string {
	const shown = paths.slice(0, PATH_LIST_MAX).map((p) => showPath(p, maxCols));
	const rest = paths.length - shown.length;
	return rest > 0 ? `${shown.join(", ")}（+${rest} 个）` : shown.join(", ");
}

/** 弹窗返回的动作；用显式值而不是中文 label 比较，改文案改不坏逻辑 */
type PermAction = "once" | "session" | "permanent" | "deny";

interface PermItem {
	value: PermAction;
	label: string;
	/** 右侧灰字，太长会被 SelectList 静默剪掉，控制在 20 列左右 */
	description?: string;
}

/** 弹窗里要显示的东西（全部是纯文本，颜色由 PermDialog 决定） */
interface PermPrompt {
	/** 第一行：accent + bold */
	title: string;
	/** 要执行的命令 / 要写的路径（dim） */
	detail: string;
	/** 放行目标（muted） */
	grantLine: string;
	items: PermItem[];
}

/**
 * 两个弹窗共用的 4 个动作。description 控制在 8 列以内：SelectList 的说明列放不下时是**静默剪掉**，
 * 不补省略号，太长在窄终端上会变成半句话。
 */
function permItems(_grants: string[]): PermItem[] {
	return [
		{ value: "once", label: "允许一次", description: "仅本次" },
		{ value: "session", label: "本会话允许", description: "本次会话内" },
		{ value: "permanent", label: "永久允许", description: "写入配置文件" },
		{ value: "deny", label: "拒绝" },
	];
}

/**
 * 底部提示。故意用写死的键名 + 传进来的 theme：
 * pi 导出的 keyHint()/rawKeyHint() 用的是 pi 内部那个 theme 单例，扩展经 jiti 加载时
 * 它可能没初始化（pi 自己在 DynamicBorder 的注释里提过这个坑）；这里只求好读，不跟 remap 联动。
 * 统一用 · 分隔，和 footer、thinking 弹窗的调子一致。
 */
function dialogHint(theme: Theme): string {
	const pair = (key: string, label: string) => `${theme.fg("dim", key)} ${theme.fg("muted", label)}`;
	return [pair("↑↓", "选择"), pair("enter", "确认"), pair("esc", "取消"), pair("1-4", "直选")].join(
		` ${theme.fg("dim", "·")} `,
	);
}

/**
 * ask 模式的权限弹窗。
 *
 * 为什么不用 ctx.ui.select()：它的标题不是弹层，而是直接替换输入框画在 editor 区域里、
 * 没有滚动条——命令一长整个 dock 就超过终端高度，editor 区域被压扁（fullscreen 下
 * shrink 到 minSize 3），选项直接跑到屏幕外（已经踩过一次）。改用 ctx.ui.custom +
 * overlay：
 *   - overlay 有自己的定位/尺寸，不再挤 editor，选项永远在
 *   - 每行都在 render(width) 里按**真实宽度**截断，不会把弹窗撑高
 *   - 颜色自己分配：标题 accent、命令 dim、放行目标 muted，选项交给 SelectList
 * 选项列表直接用 pi 的 SelectList，快捷键/选中样式/描述列和 pi 自带弹窗一致。
 */
class PermDialog implements Component {
	private readonly theme: Theme;
	private readonly prompt: PermPrompt;
	private readonly requestRender: () => void;
	private readonly done: (value: PermAction | undefined) => void;
	private readonly list: SelectList;

	constructor(
		theme: Theme,
		prompt: PermPrompt,
		requestRender: () => void,
		done: (value: PermAction | undefined) => void,
	) {
		this.theme = theme;
		this.prompt = prompt;
		this.requestRender = requestRender;
		this.done = done;
		this.list = new SelectList(
			prompt.items.map((item) => ({ value: item.value, label: item.label, description: item.description })),
			prompt.items.length,
			{
				selectedPrefix: (t) => theme.fg("accent", t),
				selectedText: (t) => theme.fg("accent", t),
				description: (t) => theme.fg("muted", t),
				scrollInfo: (t) => theme.fg("dim", t),
				noMatch: (t) => theme.fg("warning", t),
			},
		);
		this.list.onSelect = (item) => done(item.value as PermAction);
		this.list.onCancel = () => done(undefined);
	}

	handleInput(data: string): void {
		// 1-4 直选，不用按两下方向键
		const digit = /^[1-9]$/.exec(data);
		const item = digit ? this.prompt.items[Number(digit[0]) - 1] : undefined;
		if (item) {
			this.done(item.value);
			return;
		}
		this.list.handleInput(data);
		this.requestRender();
	}

	invalidate(): void {}

	render(width: number): string[] {
		const theme = this.theme;
		const pad = " ";
		const inner = Math.max(1, width - 2);
		const border = new DynamicBorder((t) => theme.fg("border", t)).render(width)[0] ?? "";
		const lines = [
			border,
			"",
			pad + theme.fg("accent", theme.bold(truncateToWidth(this.prompt.title, inner, "…"))),
			"",
			pad + theme.fg("dim", truncateToWidth(this.prompt.detail, inner, "…")),
			pad + theme.fg("muted", truncateToWidth(this.prompt.grantLine, inner, "…")),
			"",
		];
		for (const line of this.list.render(inner)) lines.push(pad + line);
		lines.push("", pad + truncateToWidth(dialogHint(theme), inner, "…"), "", border);
		// overlay 是叠在现有画面上，每行必须自己补满宽度，否则底下的聊天会从行尾透出来
		return lines.map((line) => {
			const clipped = truncateToWidth(line, width, "");
			return clipped + " ".repeat(Math.max(0, width - visibleWidth(clipped)));
		});
	}
}

/**
 * 弹一个 ask 模式确认框，返回用户选了哪个动作（undefined = esc/取消，调用方按拒绝处理）。
 * 非 TUI（RPC 等）没有 custom 组件，退回内置 select；文案同样先裁短，选项一律用短 label。
 */
async function pickPermission(ctx: ExtensionContext, prompt: PermPrompt): Promise<PermAction | undefined> {
	if (ctx.mode !== "tui") {
		const picked = await ctx.ui.select(
			[prompt.title, "", prompt.detail, prompt.grantLine].join("\n"),
			prompt.items.map((item) => item.label),
		);
		return prompt.items.find((item) => item.label === picked)?.value;
	}
	return ctx.ui.custom<PermAction | undefined>((tui, theme, _keybindings, done) => new PermDialog(theme, prompt, () => tui.requestRender(), done), {
		overlay: true,
		overlayOptions: {
			anchor: "bottom-center",
			width: "100%",
			maxHeight: "100%",
			margin: { left: 0, right: 0, bottom: 0 },
		},
	});
}

// ---------------------------------------------------------------------------
// 扩展主体
// ---------------------------------------------------------------------------

export default function (pi: ExtensionAPI) {
	let mode: Mode = DEFAULT_MODE;
	/** 合并后的白名单（dotfiles 软链 + 本地真实文件 + 项目文件 + /tmp） */
	let allowWrite: string[] = [...ALWAYS_WRITABLE];
	/** 除 bash 外还要包装的工具名（bg_run 这类 pi 自己 spawn 的命令） */
	let commandTools: Set<string> = new Set(DEFAULT_COMMAND_TOOLS);
	/** ask 模式下「本会话允许」记住的目录（内存，不落盘） */
	const sessionWriteDirs = new Set<string>();

	let requestFooterRender: (() => void) | null = null;

	// 模式标签注册成 footer 的 chip（右对齐在第一行）。故意用 id "perm"，和
	// setStatus 的 key 同名：host 看到同名 provider 就不会再把 status 画一遍。
	// 同时保留 setStatus 作为兜底 —— 万一 host 扩展没加载，内置 footer 会在
	// 第三行把它显示出来。
	const unregisterFooter = registerFooterProvider({
		id: "perm",
		kind: "chip",
		render: ({ theme, requestRender }) => {
			requestFooterRender = requestRender;
			return modeLabel(mode, theme);
		},
	});

	/**
	 * 标签颜色：
	 *   ro   → theme.fg("dim")，和统计行一致
	 *   ask  → theme.fg("accent")，和 tps 统计行里 tok/s 那个数字同色
	 *   yolo → #DA524B。主题色板（ThemeColor）是固定联合类型，加不了自定义槽位，
	 *          dark 的 red 又是 #cc6666，所以自己发 ANSI：truecolor 用 38;2，
	 *          256 色模式降级到最近的 xterm 索引（#d75f5f = 167）。
	 */
	const YOLO_RGB = [0xda, 0x52, 0x4b] as const;
	const YOLO_ANSI256 = 167;
	const modeLabel = (m: Mode, theme: ExtensionContext["ui"]["theme"]): string => {
		const text = MODES[m].label;
		if (m !== "yolo") return theme.fg(m === "ask" ? "accent" : "dim", text);
		const escape =
			theme.getColorMode() === "256color"
				? `\x1b[38;5;${YOLO_ANSI256}m`
				: `\x1b[38;2;${YOLO_RGB[0]};${YOLO_RGB[1]};${YOLO_RGB[2]}m`;
		return `${escape}${text}\x1b[39m`;
	};

	pi.on("session_shutdown", () => {
		unregisterFooter();
		requestFooterRender = null;
	});

	const setStatus = (ctx: ExtensionContext) => {
		ctx.ui.setStatus("perm", modeLabel(mode, ctx.ui.theme));
		requestFooterRender?.();
	};

	const reloadWhitelist = (ctx: ExtensionContext) => {
		const loaded = loadPermConfig(ctx);
		allowWrite = loaded.allowWrite;
		commandTools = loaded.commandTools;
		for (const err of loaded.errors) ctx.ui.notify(`simple-perm: 配置有问题 — ${err}`, "warning");
	};

	const persistGrants = (grants: string[], ctx: ExtensionContext) => {
		try {
			updateLocalAllowWrite((before) => [...new Set([...before, ...grants])]);
		} catch (error) {
			ctx.ui.notify(`simple-perm: 无法保存永久白名单，仅本次放行 — ${error}`, "warning");
			return;
		}
		reloadWhitelist(ctx);
		ctx.ui.notify(`simple-perm: 已永久允许 ${grants.join(", ")}（写进 ${localWhitelistFile()}，/perm forget <dir> 可撤）`, "info");
	};

	// Pi 可以并行执行 write/edit。需要弹窗的调用排队，已放行的调用不等弹窗。
	let permissionTail = Promise.resolve();
	const fileWriteDenial = async (toolName: string, target: string, ctx: ExtensionContext): Promise<string | undefined> => {
		const allowed = () => mode === "yolo" || isWithin(ctx.cwd, target) ||
			allowWrite.some((dir) => isWithin(path.resolve(ctx.cwd, dir), target)) ||
			(mode === "ask" && [...sessionWriteDirs].some((dir) => isWithin(dir, target)));
		const readOnly = () => mode === "ro";
		const readOnlyReason = `simple-perm: ro 模式（项目外只读）拒绝写入项目外的 ${target}`;
		if (allowed()) return;
		if (readOnly()) return readOnlyReason;
		if (!ctx.hasUI) return `simple-perm: 项目外写入 ${target} 需要确认，但当前没有 UI`;

		const previous = permissionTail;
		let release!: () => void;
		permissionTail = new Promise<void>((resolve) => { release = resolve; });
		await previous;
		try {
			ctx.signal?.throwIfAborted();
			if (allowed()) return;
			if (readOnly()) return readOnlyReason;
			const dir = path.dirname(target);
			const action = await pickPermission(ctx, {
				title: `${toolName} 要写项目外（ask）`,
				detail: showPath(target),
				grantLine: `放行 ${showPath(dir)}`,
				items: permItems([dir]),
			});
			ctx.signal?.throwIfAborted();
			if (action === undefined || action === "deny") return `simple-perm: 用户拒绝了项目外写入 ${target}`;
			if (action === "session") sessionWriteDirs.add(dir);
			if (action === "permanent") persistGrants([dir], ctx);
		} finally {
			release();
		}
	};

	const authorizeWrite = async (toolName: string, absolutePath: string, ctx: ExtensionContext) => {
		const target = resolveWriteTarget(absolutePath);
		const reason = await fileWriteDenial(toolName, target, ctx);
		if (reason) throw new Error(reason);
		return target;
	};

	// 用 Pi 文件操作层交给我们的路径授权，保留内置 schema、渲染和写入队列。
	const localWrite = createWriteToolDefinition(process.cwd());
	pi.registerTool({
		...localWrite,
		defaultActive: false,
		async execute(id, input, signal, onUpdate, ctx) {
			if (mode === "yolo") return localWrite.execute(id, input, signal, onUpdate, ctx);
			return createWriteToolDefinition(ctx.cwd, {
				operations: {
					// 等拿到完整的文件路径再授权和创建父目录，不单独放行 mkdir。
					mkdir: async () => {},
					async writeFile(absolutePath, content) {
						const target = await authorizeWrite("write", absolutePath, ctx);
						signal?.throwIfAborted();
						await mkdir(path.dirname(target), { recursive: true });
						signal?.throwIfAborted();
						await writeFile(target, content, "utf-8");
					},
				},
			}).execute(id, input, signal, onUpdate, ctx);
		},
	});

	const localEdit = createEditToolDefinition(process.cwd());
	pi.registerTool({
		...localEdit,
		defaultActive: false,
		async execute(id, input, signal, onUpdate, ctx) {
			if (mode === "yolo") return localEdit.execute(id, input, signal, onUpdate, ctx);
			let approved: Promise<string> | undefined;
			const getTarget = (absolutePath: string) => approved ??= authorizeWrite("edit", absolutePath, ctx);
			return createEditToolDefinition(ctx.cwd, {
				operations: {
					async access(absolutePath) {
						const target = await getTarget(absolutePath);
						signal?.throwIfAborted();
						await access(target, constants.R_OK | constants.W_OK);
					},
					readFile: async (absolutePath) => readFile(await getTarget(absolutePath)),
					async writeFile(absolutePath, content) {
						const target = await getTarget(absolutePath);
						signal?.throwIfAborted();
						await writeFile(target, content, "utf-8");
					},
				},
			}).execute(id, input, signal, onUpdate, ctx);
		},
	});

	/**
	 * 把当前写入边界作事实披露注入系统提示。section 名固定，pi 按 tag 做增量替换，
	 * 模式 / 白名单一变，下一轮请求就会带上新的一段。yolo 无限制，直接删掉本节。
	 *
	 * 只陈述事实（哪些可写），不写“不要重试/该怎么绕过”那类指令。
	 */
	const writeBoundarySection = (ctx: ExtensionContext): string | undefined => {
		if (mode === "yolo") return undefined;
		const writable = writableDirs(ctx.cwd, allowWrite).map(tildeify);
		const suffix = mode === "ask" ? "；写到边界外会弹窗确认" : "";
		return `simple-perm ${mode}：可写 ${writable.join("、")}；其余路径只读${suffix}。`;
	};

	pi.on("before_agent_start", (event, ctx) => {
		const section = writeBoundarySection(ctx);
		if (section) event.systemPromptOptions.sections.write_boundaries = section;
		else delete event.systemPromptOptions.sections.write_boundaries;
	});

	const switchMode = (next: Mode, ctx: ExtensionContext) => {
		mode = next;
		process.env.PI_PERMISSION_MODE = mode; // 传给子 pi 进程
		pi.appendEntry("perm-mode", { mode }); // 本会话（resume / /reload）
		persistMode(mode); // 跨会话（下次启动）
		setStatus(ctx);
	};

	pi.registerFlag("perm", { description: `启动权限模式：${CYCLE.join(" | ")}`, type: "string" });

	pi.registerShortcut(CYCLE_KEY, {
		description: "循环权限模式",
		handler: (ctx) => {
			const next = CYCLE[(CYCLE.indexOf(mode) + 1) % CYCLE.length];
			switchMode(next, ctx);
			ctx.ui.notify(`权限模式 → ${MODES[next].label}：${MODES[next].hint}`, "info");
		},
	});

	pi.registerCommand("perm", {
		description: `查看或切换权限模式：/perm [${CYCLE.join("|")}|clear|forget <dir>]`,
		handler: async (args, ctx) => {
			const arg = args.trim().toLowerCase();
			if (!arg) {
				ctx.ui.notify(
					`模式 ${MODES[mode].label}（${MODES[mode].hint}）｜沙箱 ${sandbox ? `${sandboxLabel} 可用` : "不可用"}\n` +
						`白名单：${allowWrite.join(", ")}\n` +
						`本会话放行：${sessionWriteDirs.size ? [...sessionWriteDirs].join(", ") : "(无)"}\n` +
						`永久允许写在：${localWhitelistFile()}`,
					"info",
				);
				return;
			}
			if (arg === "clear") {
				sessionWriteDirs.clear();
				ctx.ui.notify("simple-perm: 已清空本会话的项目外写入放行", "info");
				return;
			}
			if (/^forget(?:\s|$)/.test(arg)) {
				const raw = args.trim().slice("forget".length).trim();
				if (!raw) {
					ctx.ui.notify("simple-perm: 用法 /perm forget <目录>", "warning");
					return;
				}
				const configPath = (p: string) => canonicalize(path.resolve(ctx.cwd, expandHome(p)));
				const target = configPath(raw);
				try {
					const removed = updateLocalAllowWrite((before) => before.filter((dir) => configPath(dir) !== target));
					if (removed) reloadWhitelist(ctx);
					ctx.ui.notify(removed ? `simple-perm: 已从 ${localWhitelistFile()} 移除 ${target}（声明式白名单不变）`
						: `simple-perm: 永久白名单里没有 ${target}`, removed ? "info" : "warning");
				} catch (error) {
					ctx.ui.notify(`simple-perm: 无法更新永久白名单 — ${error}`, "warning");
				}
				return;
			}
			if (!isMode(arg)) {
				ctx.ui.notify(`simple-perm: 未知模式 "${arg}"，可选 ${CYCLE.join(" | ")}`, "warning");
				return;
			}
			switchMode(arg, ctx);
			ctx.ui.notify(`权限模式 → ${MODES[arg].label}：${MODES[arg].hint}`, "info");
		},
	});

	pi.on("session_start", (_event, ctx) => {
		reloadWhitelist(ctx);

		let resolved: Mode | undefined;
		const flag = String(pi.getFlag("perm") ?? "").toLowerCase();
		if (isMode(flag)) resolved = flag;
		for (const entry of resolved ? [] : ctx.sessionManager.getEntries()) {
			if (entry.type === "custom" && entry.customType === "perm-mode") {
				const data = entry.data as { mode?: unknown } | undefined;
				if (isMode(data?.mode)) resolved = data.mode;
			}
		}
		if (!resolved && isMode(process.env.PI_PERMISSION_MODE?.toLowerCase())) {
			resolved = process.env.PI_PERMISSION_MODE?.toLowerCase() as Mode;
		}
		if (!resolved) resolved = loadPersistedMode();

		mode = resolved ?? DEFAULT_MODE;
		// 子进程（bash/`!`/子 pi）继承当前模式。只在切模式时写的话，重启后从状态文件
		// 恢复的这次不会导出，文档里“环境变量继承”就不成立。
		process.env.PI_PERMISSION_MODE = mode;
		setStatus(ctx);

		if (!sandbox) {
			ctx.ui.notify(
				`simple-perm: 找不到可用的沙箱（Linux 要 PATH 里有 bwrap，macOS 要 /usr/bin/sandbox-exec）；` +
					`模式 ro/ask 下的 bash 会改为逐条确认（${CYCLE_KEY} / /perm 切换模式）`,
				"warning",
			);
		}
	});

	pi.on("tool_call", async (event, ctx) => {
		if (mode === "yolo") return undefined;

		// --- bash / bg_run 等命令型工具：改写成沙箱包裹的命令 ---
		if (event.toolName === "bash" || commandTools.has(event.toolName)) {
			const input = event.input as { command?: unknown };
			if (typeof input.command !== "string") return undefined;

			if (!sandbox) {
				// 沙箱不可用时不静默放行
				if (!ctx.hasUI) {
					return { block: true, reason: "simple-perm: 沙箱不可用，拒绝在无沙箱的情况下执行 bash" };
				}
				const ok = await ctx.ui.confirm(
					"沙箱不可用",
					`找不到可用的沙箱后端（Linux 要 bwrap，macOS 要 /usr/bin/sandbox-exec），是否不沙箱执行？\n\n${showCommand(input.command)}`,
				);
				if (!ok) return { block: true, reason: "simple-perm: 用户拒绝了无沙箱执行" };
				return undefined;
			}

			const extraWritable: string[] = [];
			if (mode === "ask") {
				// 先算出「项目外且不在白名单」的写入目标需要额外 bind 哪些目录/文件
				const grants = grantPaths(outsideWriteTargets(input.command, ctx.cwd, allowWrite));
				// 只为「本会话还没放行过」的那些问一次
				const pending = grants.filter(
					(entry) => ![...sessionWriteDirs].some((granted) => isWithin(granted, entry)),
				);
				if (pending.length > 0) {
					if (!ctx.hasUI) {
						return {
							block: true,
							reason: `simple-perm: bash 要写项目外 ${pending.join(", ")}，但当前没有 UI 可确认`,
						};
					}
					const action = await pickPermission(ctx, {
						title: `${event.toolName} 要写项目外（ask）`,
						detail: showCommand(input.command),
						grantLine: `放行 ${showPathList(grants)}`,
						items: permItems(grants),
					});
					if (action === undefined || action === "deny") {
						return { block: true, reason: `simple-perm: 用户拒绝了 bash 写项目外：${pending.join(", ")}` };
					}
					if (action === "session") {
						for (const dir of grants) sessionWriteDirs.add(dir);
					} else if (action === "permanent") {
						persistGrants(grants, ctx);
					}
				}
				// 已授权的也必须带上 bind，否则“本会话允许”之后命令依旧 EROFS
				for (const dir of grants) {
					if (!allowWrite.some((w) => isWithin(canonicalize(path.resolve(ctx.cwd, w)), dir))) {
						extraWritable.push(dir);
					}
				}
			}

			const writable = writableDirs(ctx.cwd, allowWrite);
			for (const dir of extraWritable) if (!writable.includes(dir)) writable.push(dir);
			input.command = wrapCommand(input.command, canonicalize(ctx.cwd), writable);
			return undefined;
		}

		// 内置 write/edit 已在文件操作层检查，第三方路径型工具保留通用预检。
		if (event.toolName === "write" || event.toolName === "edit" || READ_TOOLS.has(event.toolName)) return;
		const input = event.input as { path?: unknown };
		if (typeof input.path !== "string") return;
		const target = resolveWriteTarget(path.resolve(ctx.cwd, input.path));
		const reason = await fileWriteDenial(event.toolName, target, ctx);
		if (reason) return { block: true, reason };


	});
}
