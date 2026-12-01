import assert from "node:assert/strict";
import { detectBroadFind } from "../extensions/block-broad-find.ts";

// 只测试解析器，不执行这些 shell 字符串。
const cases = [
	["find ./src -name foo", null],
	["find / -name foo", /filesystem root/],
	["sh -c 'find $HOME'", /home directory/],
	["printf '%s' '<<NOT_A_HEREDOC'; find /", /filesystem root/],
	["cat <<'EOF'\nDocumentation example:\nfind / -name sample\nEOF", null],
	["cat <<EOF\nfind /\nEOF", null],
	["cat <<-'EOF'\n\tfind /\n\tEOF\nfind ./docs", null],
	["cat <<'FIRST' <<SECOND\nfind /\nFIRST\nfind /\nSECOND\nfind ./docs", null],
	["cat <<'EOF'\nfind ./docs\nEOF\nfind /", /filesystem root/],
	["find / <<'EOF'\nexample\nEOF", /filesystem root/],
	["# demo; find /\nfind ./docs", null],
];
for (const [source, expected] of cases) {
	const result = detectBroadFind(source);
	if (expected === null) assert.equal(result, null, source);
	else assert.match(result ?? "", expected, source);
}
console.log(`block-broad-find: ${cases.length} 项通过`);
