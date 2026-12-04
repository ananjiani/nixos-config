/**
 * Mark a session as waiting on the user ("todo: send the email") so
 * Herdr shows the pane as blocked instead of plain idle.
 *
 * Set by `/todo <task>` or by the agent via the `needs_you` tool (shown once
 * its turn ends). Cleared by `/todo` with no task or by the next user message.
 */

import { execFile } from "node:child_process";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "@sinclair/typebox";

// Herdr never displays the blocked message, so relabel the sidebar state word instead.
function setHerdrLabel(task: string | undefined) {
	const pane = process.env.HERDR_PANE_ID;
	if (process.env.HERDR_ENV !== "1" || !pane) return;
	const label = task ? ["--state-label", `blocked=todo: ${task}`] : ["--clear-state-labels"];
	execFile(
		process.env.HERDR_BIN_PATH || "herdr",
		["pane", "report-metadata", pane, "--source", "user:needs-you", "--agent", "pi", ...label],
		{ timeout: 2000 },
		() => {},
	);
}

export default function (pi: ExtensionAPI) {
	// shortcut: in-memory only, so /reload or a restart drops the mark; persist via appendEntry if that bites.
	let shown: string | undefined;
	let pending: string | undefined;

	function show(task: string | undefined, ctx: any) {
		// herdr-agent-state counts active/inactive pairs, so close the old mark before opening a new one.
		if (shown) pi.events.emit("herdr:blocked", { active: false });
		shown = task;
		if (task) pi.events.emit("herdr:blocked", { active: true, label: `todo: ${task}` });
		setHerdrLabel(task);
		ctx?.ui?.setStatus?.("needs-you", task ? `TODO: ${task}` : undefined);
	}

	pi.registerCommand("todo", {
		description: "Mark this pane as waiting on you: /todo <task>. No task clears it.",
		handler: async (args, ctx) => {
			pending = undefined;
			show(args.trim() || undefined, ctx);
		},
	});

	pi.registerTool({
		name: "needs_you",
		label: "Needs you",
		description:
			"Flag that the user must do something outside this session before work can continue (send an email, run a test, fetch info). Herdr shows the pane as waiting on the user once your turn ends; it clears when they reply. Call it once, at the end of your turn, only when something is truly on the user.",
		promptGuidelines: [
			"When you end a turn and the next step is on the user outside this session (send an email, run a test or deploy, get info, decide something offline), call needs_you with a short imperative task before stopping. Not for ordinary questions you ask in chat.",
		],
		parameters: Type.Object({
			task: Type.String({ description: "Short imperative for the user, e.g. 'run nh home switch'" }),
		}),
		async execute(_toolCallId, params) {
			pending = params.task.trim() || undefined;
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
