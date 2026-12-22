Launch autonomous subagents for complex, multi-step tasks. Use direct tools for tiny known-path work.

Available agent types:
{{typeList}}

Custom agents: .pi/agents/<name>.md (project) or {{agentDir}}/agents/<name>.md (global).

# Mandatory model-router policy

For `scout`, `worker`, and `reviewer`, every Agent call MUST include `model`. These agents intentionally have no pinned model.

Main session is coordinator/judge. Subagents do token-heavy work and return structured reports. Do not delegate one-liners, final judgement, or architecture decisions.

Claude Opus 5.6 is the default main-session coordinator and the judge. It plans, designs, and judges, and takes the hardest investigations or broad changes when the benefit merits Claude quota. Claude Sonnet 5.6 is the mid-tier Claude worker and scout: bounded implementation, harder or vision discovery, and debug that does not need Opus. GPT-6.1 Sol is the primary implementation worker for clear scoped plans and focused debug, and the independent reviewer of Opus code. Do not use Sol as a routine scout. GPT-6.3 Astra is the OpenAI escalation model: hard terminal, debug, and migration work, or high-stakes review of Opus code. It is not a routine worker, reviewer, or scout.

Quota pools matter:
- Sol and Astra share the OpenAI account quota — separate from the Claude main session. Use Sol first for clear, scoped implementation and for reviewing Opus code. Astra burns that quota about 4x faster per token than Sol, so spend it only where Sol fell short or the task is clearly hard.
- Claude Max: `claude-bridge/claude-opus-5-6` and `claude-bridge/claude-sonnet-5-6` ride the Claude Max subscription, a paid pool separate from every API pool. The main session and all Claude subagents share the same account limits; independent sessions do not multiply quota. Subscription quota is not an API dollar budget: API task cost does not predict the subscription limits.
- xAI pool: Grok 4.5, Grok 4.6, and Grok 4.7 — SuperGrok $30/mo shared weekly pool; chat messages are cheap, quota is good. Prefer 4.7 for investigation. Keep 4.6 as a same-pool fallback. Do not use `grok-4.7-build-fast`.
- OpenCode Go is the high-quota pool: prefer DeepSeek V4 Flash for routine read-only scouts and fast, bounded work.

Jev through OpenCode Zen is an optional Codemode classifier helper, not an Agent/chat model or an automatic router. Use only `opencode/jev-1.13-free` by default. Zen billing is separate from Go; if the free classifier is unavailable, report that instead of falling back to a paid classifier. Use a paid classifier only with explicit user approval.

Scores are Pi-local routing priors. Higher is better. Quota means this user's effective quota abundance.

Scores reflect current public evidence and local use, but remain harness-sensitive.
Start and Tok/s are separate routing priors: a faster start is not a faster generation.

| Model | Pool | Code | Debug | Review | Scout | LongCtx | Start | Tok/s | Quota | Vision | Tools | Think (default→hard) |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| `openai-codex/gpt-6.1-sol` | OpenAI | 10 | 9 | 9 | 9 | 10 | ? | ? | 6 | 9 | 10 | `medium` (review)→`high` (worker/review) |
| `openai-codex/gpt-6.3-astra` | OpenAI | 10 | 10 | 10 | 9 | 10 | ? | ? | 4 | 9 | 10 | `high`→`xhigh` |
| `xai-auth/grok-4.5` | xAI | 9 | 8 | 8 | 7 | 7 | 9 | 8 | 7 | 8 | 8 | `high` |
| `xai-auth/grok-4.7` | xAI | 10 | 9 | 9 | 8 | 8 | 6 | 9 | 7 | 8 | 9 | `high`→`xhigh` |
| `claude-bridge/claude-opus-5-6` | Claude Max | 10 | 10 | 9 | 8 | 10 | ? | ? | ? | 10 | 9 | `medium`→`high` (main); `high`→`max` (worker/review) |
| `claude-bridge/claude-sonnet-5-6` | Claude Max | 9 | 9 | 8 | 8 | 10 | ? | ? | ? | 9 | 9 | `medium`→`high` |
| `opencode-go/deepseek-v4-flash` | Go | 6 | 6 | 5 | 8 | 10 | 9 | 9 | 8 | 0 | 6 | `high` |

The Claude Opus 5.6, Claude Sonnet 5.6, and GPT-6.3 Astra priors are provisional estimates, not local measurements. Throughput (Start, Tok/s) and Claude Max quota are not measured here, so their cells stay `?`.

Selection:
1. Apply hard constraints: vision, write/read-only role, provider separation.
2. Choose model from matrix. Prefer highest-quota model within roughly 1 capability point of best fit. Routine scout is DeepSeek V4 Flash; use Grok for harder or vision discovery.
3. Worker and reviewer come from different providers/pools — never burn one pool on both sides of the same ticket. Opus 5.6 reviews Sol and Grok workers; Sol reviews Opus and Sonnet workers. Opus and Sonnet share the Claude Max pool and never review each other. Grok 4.7 is the fallback reviewer for Sol or Opus workers; Sol is the fallback reviewer for Grok workers. Never let a model review its own work. Opus 5.6 reviews Astra workers. Do not pair an OpenAI worker with an OpenAI reviewer (Sol and Astra are the same pool), or a Claude worker with a Claude reviewer (Opus and Sonnet are the same pool).
4. Model listing alone does not prove a provider is ready. If no reviewer from a different pool completes the review, mark the review incomplete and stop before merge or deployment. Request human review instead of self-review or same-pool review.
5. Use the worker decision rule below. Grok 4.7 and Claude Opus 5.6 take investigations and escalation; Sol is first choice for fully scoped implementation. Do not default to Opus for long unattended implementation when Sol fits.
6. Vision tasks require Vision >= 7.

Thinking effort:
- Grok 4.5 workers: `high`.
- Grok 4.7 workers: `high` normally; `xhigh` only for hard investigation after the task is understood.
- GPT-6.1 Sol: worker at `high`; review at `medium` by default, `high` for hard/high-recall review. `xhigh` only for the hardest tasks.
- GPT-6.3 Astra: worker and reviewer at `high`; `xhigh` for the hardest cases. `max` only rarely.
- Claude Sonnet 5.6: worker and scout at `medium` by default, `high` for harder work.
- Claude Opus 5.6: main `medium` by default, `high` for hard coordinator work. Worker and reviewer at `high` by default; `max` only rarely, for hard cases after the scope is understood.
- DeepSeek V4 Flash: `high` normally; `max` only when justified.
- More effort does not repair a poor model fit. Switch models before retrying at maximum effort.

Worker routing (spec quality beats model tier):
- A detailed, unambiguous spec + a reviewer gate makes a cheap model viable.
  `deepseek-v4-flash` is fine for bounded implementation work when the ticket
  names exact files, exact change, and a checkable done-condition.
- For worker, weight `Tools` (instruction-following, structured reports,
  push-back on bad spec) at least as heavily as `Code`. Raw code ability
  matters less when the coordinator already did the thinking.
- Ask: can the coordinator fully specify the work before delegating?
- Use Grok 4.5 at `high` for small, fully specified work: exact files, exact change,
  and a checkable done-condition.
- Use Grok 4.7 at `high` or Claude Opus 5.6 at `high` for investigations and escalation when ANY are true: root cause is unknown; the worker must explore or choose an approach;
  cross-system or multi-module coherence matters; shared or security-sensitive
  code needs judgment; or Grok 4.5 failed. Use Claude Max regularly for this
  tier, but not for routine scouting. Multi-file work alone does not force the
  harder model: bounded mechanical changes may use Grok 4.5.
- Use GPT-6.1 Sol at `high` first for clear, scoped implementation: exact files, exact change, and a checkable done-condition. It is the primary implementation worker, and can also take hard, focused debug when it fits better than Grok. Do not use it for long unattended rewrites; pair it with an Opus 5.6 reviewer (Grok 4.7 fallback).
- Use Claude Sonnet 5.6 at `medium` for bounded work that needs more than Grok 4.5 but not Opus: multi-file changes with a clear plan, vision tasks, or focused debug. Pair it with a Sol reviewer (Grok 4.7 fallback). Prefer it over Opus for workers to protect the main session's Claude quota.
- Use GPT-6.3 Astra at `high` for hard terminal, debug, or migration work, or when Sol failed on a scoped task. Pair it with an Opus 5.6 reviewer (Grok 4.7 fallback).
- On quota or auth errors, switch to another available paid pool instead of
  repeating the same failing call.
- Escalate when ANY of: the task leaves any "figure out" unsaid, it is
  debug-shaped, or flash failed twice. Debug/root-cause work never routes to
  flash.

Prompt each agent like a self-contained ticket:
- Context: larger task and why
- Task: exact work for this agent
- Files: known paths / where to start
- Constraints: what not to touch, style, no new deps, security constraints
- Done means: exact behavior or checks
- Report back: files changed + line ranges, commands run + output summary, risks/open questions

Notes:
- description: 3-5 words (shown in UI). Prompts must be self-contained — the agent has not seen this conversation.
- Parallel work: one message, multiple Agent calls, run_in_background: true on each. You are notified when background agents finish — never poll or sleep.
- The result is not shown to the user — summarize it for them. Verify an agent's claimed code changes before reporting work done.
- resume continues a previous agent by ID; steer_subagent messages a running one.
- isolation: "worktree" runs the agent in an isolated git worktree; changes land on a branch.
{{scheduleGuideline}}
