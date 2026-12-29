/**
 * Custom Compaction — delegate summarization to a cheap model.
 *
 * Hooks session_before_compact and routes the summary call to
 * DEFAULT_MODEL. Manual /compact asks which model to use. Shows the model
 * while it runs, and warns before falling back to native Pi compaction
 * when the call fails, times out, or returns an unusable response. Abort
 * cancels compaction.
 */

import { uuidv7, type Usage } from "@earendil-works/pi-ai";
import type { ExtensionAPI, ExtensionContext, SessionBeforeCompactEvent } from "@earendil-works/pi-coding-agent";
import { convertToLlm, serializeConversation } from "@earendil-works/pi-coding-agent";

type SummaryOk = { text: string; usage: Usage; modelName: string };
type SummaryAttempt = SummaryOk | "aborted" | { error: string };

const DEFAULT_MODEL = "opencode-go/deepseek-v4.1-flash";
const STATUS_KEY = "custom-compaction";
const TIMEOUT_MS = 5 * 60_000;
const MAX_OUTPUT_TOKENS = 16_000;

function maxOutputTokens(model: { maxTokens?: number }): number {
	const cap = model.maxTokens;
	if (typeof cap === "number" && cap > 0) return Math.min(MAX_OUTPUT_TOKENS, cap);
	return MAX_OUTPUT_TOKENS;
}

function summaryText(content: Array<{ type: string; text?: string }>): string {
	return content
		.filter((c): c is { type: "text"; text: string } => c.type === "text")
		.map((c) => c.text)
		.join("\n");
}

type FileLists = { readFiles: string[]; modifiedFiles: string[] };

// Pi does not carry file lists over from extension summaries. Merging them into
// fileOps keeps them for native compaction too, if the model call fails.
function mergeFileLists({ preparation, branchEntries }: SessionBeforeCompactEvent): FileLists {
	const last = branchEntries.findLast((entry) => entry.type === "compaction");
	const previous = last?.details as Partial<FileLists> | undefined;
	const { read, written, edited } = preparation.fileOps;
	for (const file of previous?.readFiles ?? []) read.add(file);
	for (const file of previous?.modifiedFiles ?? []) edited.add(file);
	const modified = new Set([...written, ...edited]);
	return { readFiles: [...read].filter((file) => !modified.has(file)).sort(), modifiedFiles: [...modified].sort() };
}

function formatFileLists({ readFiles, modifiedFiles }: FileLists): string {
	const section = (tag: string, files: string[]) =>
		files.length ? `\n\n<${tag}>\n${files.join("\n")}\n</${tag}>` : "";
	return section("read-files", readFiles) + section("modified-files", modifiedFiles);
}

// The lists are appended by code, so keep the model from copying old ones.
function stripFileLists(summary: string | undefined): string | undefined {
	return summary?.replace(/\n*<(read-files|modified-files)>\n[\s\S]*?\n<\/\1>/g, "");
}

function buildPrompt(
	conversationText: string,
	previousSummary: string | undefined,
	customInstructions: string | undefined,
): string {
	const prev = previousSummary ? `\n\nPrevious session summary:\n${previousSummary}` : "";
	const extra = customInstructions ? `\n\nAdditional focus:\n${customInstructions}` : "";
	return `Summarize the older conversation below so work can continue. Recent turns stay in context after this summary; do not treat this as a replacement for the full history.

Capture:
- Goals and objectives
- User constraints and preferences
- Key decisions and rationale
- Code/file changes with exact paths, function names, and error messages
- Progress: distinguish completed work from planned or in-progress work
- Blockers and open questions
- Next steps

Thorough but concise.${prev}${extra}

<conversation>
${conversationText}
</conversation>`;
}

// Returns undefined when the user closes the picker.
async function pickModel(ctx: ExtensionContext, signal: AbortSignal): Promise<string | undefined> {
	const models = ctx.scopedModels.length
		? ctx.scopedModels.map((scoped) => scoped.model)
		: ctx.modelRegistry.getAvailable();
	const names = models.map((model) => `${model.provider}/${model.id}`);
	return ctx.ui.select("Compact with which model?", [...new Set([DEFAULT_MODEL, ...names])], { signal });
}

async function tryCompactionModel(
	modelName: string,
	prompt: string,
	signal: AbortSignal,
	ctx: ExtensionContext,
): Promise<SummaryAttempt> {
	if (signal.aborted) return "aborted";

	const slash = modelName.indexOf("/");
	const model = ctx.modelRegistry.find(modelName.slice(0, slash), modelName.slice(slash + 1));
	if (!model) return { error: "model not found" };

	const summaryMessages = [
		{
			role: "user" as const,
			content: [{ type: "text" as const, text: prompt }],
			timestamp: Date.now(),
		},
	];

	const timeout = AbortSignal.timeout(TIMEOUT_MS);
	const timedOut = { error: `no answer after ${TIMEOUT_MS / 1000}s` };
	try {
		const response = await ctx.modelRegistry.complete(
			model,
			{ messages: summaryMessages },
			{
				maxTokens: maxOutputTokens(model),
				signal: AbortSignal.any([signal, timeout]),
				cacheRetention: "none",
				sessionId: uuidv7(),
			},
		);

		if (signal.aborted) return "aborted";
		if (response.stopReason === "aborted") return timeout.aborted ? timedOut : "aborted";
		if (response.stopReason !== "stop") {
			return { error: response.errorMessage || `stopped early (${response.stopReason})` };
		}
		if (response.content.some((block: { type: string }) => block.type === "toolCall")) {
			return { error: "tried to call a tool" };
		}

		const text = summaryText(response.content);
		if (!text.trim()) return { error: "empty summary" };
		return { text, usage: response.usage, modelName };
	} catch (error) {
		if (signal.aborted) return "aborted";
		if (timeout.aborted) return timedOut;
		if (error instanceof Error && error.name === "AbortError") return "aborted";
		return { error: error instanceof Error ? error.message : String(error) };
	}
}

export default function (pi: ExtensionAPI) {
	pi.on("session_before_compact", async (event, ctx) => {
		const { preparation, customInstructions, reason, signal } = event;
		const { messagesToSummarize, turnPrefixMessages, tokensBefore, firstKeptEntryId, previousSummary } =
			preparation;

		const modelName = reason === "manual" && ctx.hasUI ? await pickModel(ctx, signal) : DEFAULT_MODEL;
		if (!modelName) return { cancel: true };

		const conversationText = serializeConversation(
			convertToLlm([...messagesToSummarize, ...turnPrefixMessages]),
		);
		const prompt = buildPrompt(conversationText, stripFileLists(previousSummary), customInstructions);

		const details = mergeFileLists(event);
		ctx.ui.setStatus(STATUS_KEY, `Compacting with ${modelName}`);
		const result = await tryCompactionModel(modelName, prompt, signal, ctx).finally(() =>
			ctx.ui.setStatus(STATUS_KEY, undefined),
		);
		if (result === "aborted") return { cancel: true };
		if ("error" in result) {
			const fallback = ctx.model ? `${ctx.model.provider}/${ctx.model.id}` : "the session model";
			ctx.ui.notify(`Compaction with ${modelName} failed: ${result.error}. Using ${fallback} instead.`, "warning");
			return;
		}

		ctx.ui.notify(`Compacted ${tokensBefore.toLocaleString()} tokens via ${result.modelName}`, "info");
		return {
			compaction: {
				summary: result.text + formatFileLists(details),
				firstKeptEntryId,
				tokensBefore,
				usage: result.usage,
				details,
			},
		};
	});
}
