/**
 * Mark a session as waiting on the user so Herdr shows the pane as blocked
 * instead of plain idle: "todo: send the email" (work outside this session) or
 * "reply: which port?" (the agent asked something in chat).
 *
 * Set by `/todo <task>` or by the agent via the `needs_you` tool (shown once
 * its turn ends). Cleared by `/todo` with no task or by the next user message.
 */

import { execFile } from "node:child_process";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "@sinclair/typebox";

// Herdr never displays the blocked message, so relabel the sidebar state word instead.
function setHerdrLabel(label: string | undefined) {
	const pane = process.env.HERDR_PANE_ID;
	if (process.env.HERDR_ENV !== "1" || !pane) return;
	const args = label ? ["--state-label", `blocked=${label}`] : ["--clear-state-labels"];
	execFile(
		process.env.HERDR_BIN_PATH || "herdr",
		["pane", "report-metadata", pane, "--source", "user:needs-you", "--agent", "pi", ...args],
		{ timeout: 2000 },
		() => {},
	);
}

export default function (pi: ExtensionAPI) {
	// shortcut: in-memory only, so /reload or a restart drops the mark; persist via appendEntry if that bites.
	let shown: string | undefined;
	let pending: string | undefined;

	// label is "todo: <task>" or "reply: <question>".
	function show(label: string | undefined, ctx: any) {
		// herdr-agent-state counts active/inactive pairs, so close the old mark before opening a new one.
		if (shown) pi.events.emit("herdr:blocked", { active: false });
		shown = label;
		if (label) pi.events.emit("herdr:blocked", { active: true, label });
		setHerdrLabel(label);
		ctx?.ui?.setStatus?.("needs-you", label);
	}

	pi.registerCommand("todo", {
		description: "Mark this pane as waiting on you: /todo <task>. No task clears it.",
		handler: async (args, ctx) => {
			pending = undefined;
			const task = args.trim();
			show(task ? `todo: ${task}` : undefined, ctx);
		},
	});

	pi.registerTool({
		name: "needs_you",
		label: "Needs you",
		description:
			"Flag that work is waiting on the user. kind 'todo': they must do something outside this session (send an email, run a test, fetch info). kind 'reply': you asked them a question in chat and need their answer to continue. Herdr shows the pane as waiting on the user once your turn ends; it clears when they reply. Call it once, at the end of your turn.",
		promptGuidelines: [
			"When you end a turn and the next step is on the user outside this session (send an email, run a test or deploy, get info, decide something offline), call needs_you with kind 'todo' and a short imperative task before stopping.",
			"REQUIRED: if your turn ends with a question or decision the user must answer before you can continue (clarifying questions, 'which option?', missing info), call needs_you with kind 'reply' and the question in a few words BEFORE writing your final message. The user runs many sessions and loses track of unflagged questions. Skip it only for optional offers like 'want me to continue?' when the work is done.",
		],
		parameters: Type.Object({
			task: Type.String({
				description: "A few words: an imperative for 'todo' ('run nh home switch'), the question for 'reply' ('which port?')",
			}),
			kind: Type.Optional(
				Type.Union([Type.Literal("todo"), Type.Literal("reply")], { description: "Defaults to 'todo'" }),
			),
		}),
		async execute(_toolCallId, params) {
			const task = params.task.trim();
			pending = task ? `${params.kind ?? "todo"}: ${task}` : undefined;
			return {
				content: [{ type: "text", text: "Flagged. The pane will show this once your turn ends." }],
				details: {},
			};
		},
	});

	pi.on("agent_settled", (_event, ctx) => {
		if (!pending || ctx?.isIdle?.() !== true) return;
		show(pending, ctx);
		pending = undefined;
	});

	pi.on("input", (event, ctx) => {
		if (event.source !== "extension" && !event.text.trimStart().startsWith("/todo")) {
			pending = undefined;
			if (shown) show(undefined, ctx);
		}
		return { action: "continue" };
	});
}
