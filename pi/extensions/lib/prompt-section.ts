type PromptEvent = {
	systemPrompt: string;
	systemPromptOptions?: { sections?: Record<string, string> | null };
};

export function setPromptSection(event: PromptEvent, tag: string, text?: string): { systemPrompt: string } | undefined {
	const sections = event.systemPromptOptions?.sections;
	if (sections) {
		if (text === undefined) delete sections[tag];
		else sections[tag] = text;
		return;
	}
	// Pi Web's older SDK takes a complete prompt in the hook result.
	if (text !== undefined) return { systemPrompt: `${event.systemPrompt}\n\n<${tag}>\n${text}\n</${tag}>` };
}
