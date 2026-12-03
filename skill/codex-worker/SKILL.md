---
name: codex-worker
description: Delegate coding work to Codex CLI (runs on the user's ChatGPT plan) with the `cx` toolkit in .codex-worker/ — brief or plan a task, run several Codex workers in parallel git worktrees, read their reports and QA verdicts, then ship. If a cx command exits 75 or a handoff.md exists, Codex is out of quota and Claude finishes the task. Use whenever the user asks to hand work to Codex, run "cx", run workers/a queue, save Claude usage, or when the project's CLAUDE.md says Codex is the worker.
---

# Codex as worker (`cx`)

You (Claude) orchestrate; Codex does the work on the ChatGPT quota. Every command is
`bash .codex-worker/bin/cx <command>` from the project root (call it `cx` below).
Codex runs take minutes: start them with the Bash tool's `run_in_background: true` and wait for the
notification — never poll, never `sleep`.

## 0. Know the profile first

Run `cx profile` once per session. `CX_USAGE_PROFILE` in `.codex-worker/config.sh` decides your share of the work:

| | claude-low | balanced | claude-high |
|---|---|---|---|
| Who plans | Codex: strong model, read-only plan pass | **you** write a plan with `allowed:` | **you**, small tight plans (≤ ~8 files) |
| Start with | `cx fix brief.md name` | `cx run plan.md name` | `cx run plan.md name` |
| Who implements | cheap model (`CX_MODEL_FAST`) | cheap model | cheap model |
| QA FAIL retries (resume same session) | 2 (+1 pass on WARN) | 2 | 1, then you fix the plan |
| AI second-opinion review in QA | yes | yes | no — you review |
| Diff review before ship | no (QA + report) | **you** read the diff | **you** read the diff + run the app |
| `cx queue` ships automatically | yes | no | no |
| Post-deploy check | Codex (`cx verify`) | Codex, you read its report | **you** |

Your job never includes reading Codex's raw logs (`*.jsonl`). Read only `report.md`, `qa.md`, and (balanced /
claude-high) the diff.

## 1. Brief (claude-low) — say what, not how

Write `brief.md` (or pipe with `-`):
- The user's words verbatim, then what is already decided.
- Concrete example data/IDs, docs worth reading, acceptance criteria as a checklist.
- Don't guess file:line — Codex finds them. Don't pre-decide open business questions; list them.

## 2. Plan (balanced, claude-high) — see `.codex-worker/templates/plan.md`

Front matter is mandatory — QA fails any file outside `allowed:`:
```
---
allowed:
  - src/billing/**
  - src/billing/invoice.test.ts
tests:
  - src/billing/invoice.test.ts
---
# One-line title (becomes the commit subject)
Goal · verified facts with file:line · numbered steps · don'ts · acceptance criteria
```
Keep one concern per plan. Bigger work = several plans run in parallel.

## 3. Run

| Need | Command |
|---|---|
| Question / investigation (read-only) | `cx ask brief.md name` → `.codex-worker/runs/name/answer.md` |
| Implement from brief (Codex plans) | `cx fix brief.md name` |
| Implement your plan | `cx run plan.md name` |
| Follow-up on the same task | `cx fix followup.md name` (same name reuses the worktree and scope) |
| Several at once | `cx queue -j 3 a=plan-a.md b=plan-b.md c=brief-c.md` |
| Check without spending tokens | `cx queue --dry-run …`, `cx ship name --dry-run` |
| Draft a plan with Codex (strong model, read-only) | `cx plan brief.md name` → edit `runs/name/plan.md` → `cx run` it |
| Task branch behind base | `cx sync name` (script merges; never ask Codex to merge) |
| Overview (verdicts, tokens) | `cx status` |

Parallel runs are safe: each task has its own worktree `.codex-worker/worktrees/<name>` and branch `cx/<name>`;
QA runs one at a time by default. Don't run two tasks that edit the same files — merge conflicts land on you.

## 4. Read the result

1. `cx` prints Codex's report at the end; it's also `.codex-worker/runs/<name>/report.md`.
2. QA verdict = first line of `.codex-worker/runs/<name>/qa.md`:
   - **FAIL** → never ship. Retries already ran. Read the blocking items; fix the plan or send `cx fix <followup> name`.
   - **WARN** → check every warning and AI-review remark yourself; ship only with `CX_ACCEPT_WARN=1`.
   - **PASS** → in balanced/claude-high still read `git diff <base>...cx/<name>`.
3. Never repeat Codex's PASS claims to the user without the QA verdict behind them.

## 4b. Codex ran out of quota → you take over (exit code 75)

Any `cx` command exits **75** when Codex can't continue: the ChatGPT plan limit hit mid-task (usage/rate limit,
429), a timeout, a crash without a final message, or the pre-flight check found less than `CX_MIN_QUOTA` % left.
The script has already committed Codex's partial work as `wip(<name>): Codex hết quota` (nothing is lost) and written
`.codex-worker/runs/<name>/handoff.md` (reason, quota left, git log + diff --stat, QA state, last Codex message,
remaining plan items, the plan/brief). `cx queue` stops starting Codex runs and prints
`Claude tiếp quản: đọc <handoff>`; tasks it never started are listed as "not started".

When you see exit 75 or a `handoff.md` (`cx status` shows HANDOFF):
1. Read `handoff.md` — not the logs. Tell the user in one line that Codex is out of quota and you are taking over.
2. Finish the task yourself in the worktree `.codex-worker/worktrees/<name>` (branch `cx/<name>`): same plan, same
   `allowed:` scope, same rules (`.codex-worker/RULES.md`). Remove junk the WIP commit may contain.
3. Commit there: `git -C .codex-worker/worktrees/<name> add -A && git -C … commit -m "cx(<name>): finish (Claude)"`.
4. Run the same QA: `cx qa <name>` (the Codex AI review is skipped while quota is low; review the diff yourself,
   or set `CX_REVIEW_CMD` to a non-Codex reviewer). FAIL → fix and re-run.
5. PASS → `cx ship <name>`. Tasks the queue never started: do them yourself too, or wait for the quota reset
   (`cx status` shows quota left and the reset is in `handoff.md`) and re-run the queue.
Never loop on Codex while it is out of quota, and never lower `CX_MIN_QUOTA` to force a run.

## 5. Ship

`cx ship name` (no AI): merges `cx/<name>` into the base branch, runs the project precheck, pushes, deploys
(`CX_SHIP_CMD`), waits for the health URL to report the new SHA, optionally lets Codex verify, cleans the worktree.
It stops on anything odd (dirty checkout, conflict, failed deploy) — report that to the user, don't improvise
another deploy route. Abandon a task with `cx clean name --force`.

## 6. Report to the user

Short: what was done (task name, QA verdict, shipped SHA / URL), what's blocked and why, open questions Codex
raised that need the user's decision.

## Token economy (measured: one implement run ≈ 2M input tokens, 55–90 shell commands)

- A file:line plan costs about half of a vague "explore and fix" brief. In balanced/claude-high, spend your tokens on precise plans; in claude-low, let `cx fix` do its plan pass.
- Don't tell Codex to run the full test suite or to "verify everything" — QA does that once. Name the targeted tests in `tests:`.
- Don't ask Codex to merge, rebase or commit. Use `cx sync` / `cx ship`.
- Keep `.codex-worker/RULES.md` short (< 8 KB): it is re-sent on every tool call.
- Per-task cost: `runs/<name>/tokens.tsv`; caps: `CX_TASK_BUDGET`, `CX_QUEUE_BUDGET`. Report token totals to the user with results.

## Pitfalls

- Don't edit `.codex-worker/bin/*` while a run is in progress (bash reads scripts lazily).
- Codex's sandbox makes `.git` read-only: Codex never commits; the script commits after it finishes.
- A plan bug (wrong assumption) passes QA. For UI changes, someone must look at the running app.
- Codex can't reach the network unless `CX_SANDBOX_NETWORK=1` (needed for e.g. local DB tests).
