/**
 * Sleep Inhibit Extension
 *
 * Takes a systemd sleep inhibitor while pi is actively working
 * (from before_agent_start to agent_settled) or while background
 * subagents or workflows run, releases it when all are done.
 * Protects long-running work from systemd suspend.
 */

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { spawn, type ChildProcess } from "node:child_process";

export default function sleepInhibitExtension(pi: ExtensionAPI): void {
  // Host-gated via PI_SLEEP_INHIBIT from the managed pi wrapper.
  // No spawn / handlers when unset — avoids Polkit prompts on hosts that never sleep.
  if (process.env.PI_SLEEP_INHIBIT !== "1") return;

  let inhibitor: ChildProcess | null = null;
  let agentActive = false;
  // Background subagents and workflows outlive the main turn.
  const background = new Set<string>();

  function takeInhibitor(): void {
    if (inhibitor) return;
    const child = spawn(
      "systemd-inhibit",
      [
        "--what=sleep",
        "--who=pi",
        "--why=pi coding agent actively working",
        "--mode=block",
        "sleep",
        "infinity",
      ],
      { stdio: "ignore" },
    );
    inhibitor = child;
    child.unref();
    child.on("exit", () => {
      if (inhibitor === child) inhibitor = null;
    });
  }

  function releaseInhibitor(): void {
    if (!inhibitor) return;
    inhibitor.kill("SIGTERM");
    inhibitor = null;
  }

  function update(): void {
    if (agentActive || background.size > 0) takeInhibitor();
    else releaseInhibitor();
  }

  // Clean up on shutdown so a crashed/force-killed pi doesn't
  // leak an orphaned inhibitor.
  const cleanup = () => releaseInhibitor();
  process.on("SIGTERM", cleanup);
  process.on("SIGINT", cleanup);
  process.on("SIGHUP", cleanup);
  process.on("beforeExit", cleanup);

  pi.on("before_agent_start", async () => {
    agentActive = true;
    update();
  });

  // Not agent_end: pi can still retry or compact after that.
  pi.on("agent_settled", async () => {
    agentActive = false;
    update();
  });

  for (const channel of ["subagents:started", "subagents:workflow_started"]) {
    pi.events.on(channel, (info: any) => {
      if (!info?.id) return;
      background.add(info.id);
      update();
    });
  }
  for (const channel of [
    "subagents:completed",
    "subagents:failed",
    "subagents:workflow_settled",
  ]) {
    pi.events.on(channel, (info: any) => {
      if (!info?.id) return;
      background.delete(info.id);
      update();
    });
  }

  pi.on("session_shutdown", async () => {
    agentActive = false;
    background.clear();
    cleanup();
    process.off("SIGTERM", cleanup);
    process.off("SIGINT", cleanup);
    process.off("SIGHUP", cleanup);
    process.off("beforeExit", cleanup);
  });
}
