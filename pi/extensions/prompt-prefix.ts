import { CustomEditor, type ExtensionAPI } from "@earendil-works/pi-coding-agent";

// 左边距来自 settings.json 的 editorPaddingX：pi 创建扩展编辑器时会用默认编辑器的
// padding 覆盖构造函数选项（interactive-mode.ts setEditorComponent），构造里传无效。
class PromptEditor extends CustomEditor {
	render(width: number): string[] {
		const lines = super.render(width);
		const pad = Math.min(this.getPaddingX(), Math.max(0, Math.floor((width - 1) / 2)));
		if (pad >= 2 && lines.length >= 3) {
			// 只替换已有左 padding，保留正文、光标与鼠标命中的列坐标。
			lines[1] = `${" ".repeat(pad - 2)}> ${lines[1].slice(pad)}`;
		}
		return lines;
	}
}

export default function (pi: ExtensionAPI) {
	pi.on("session_start", (_event, ctx) => {
		ctx.ui.setEditorComponent((tui, theme, kb) => new PromptEditor(tui, theme, kb));
	});
}
