---
name: your-ai-become-boss
description: Coordinate headless AI coding workers in Git worktrees. Use when the user wants you to delegate implementation or review to Codex, Cursor, Claude Code, or a compatible model gateway, then check the diff and integrate the result.
---

# Coordinate AI workers

Act as the boss. Confirm the task and keep ownership of scope, QA, diff review and shipping. Locate the installed `bin/boss` alongside this file, or use a separately installed `boss` on PATH. Run commands from the target Git checkout. Worktrees start from the committed integration branch. Commit the intended project setup before shipping and keep the plan outside the checkout or under an ignored path. If the project has no configuration, run `boss init`, review the generated `boss.config.json` with project conventions in mind, and run `boss validate`. Run `boss doctor --engine ENGINE` to check a worker's CLI flags without starting a model request.

## Decide who plans

Before dispatching a worker, ask the task owner which planning flow they want, unless they already chose in this task. A supplied plan can convey their choice.

1. **Boss plans.** Write the plan and use `planner: orchestrator` and `plan_review: none`.
2. **Worker plans from a brief.** Run `boss plan TASK brief.md --engine ENGINE`. Inspect the printed `draft-plan.md`, which records `planner: worker` and `plan_review: none`.
3. **Boss plans, then a stronger AI reviews.** Write `planner: orchestrator` and `plan_review: pending`, and run `boss plan-review TASK plan.md --engine ENGINE --model MODEL`. Inspect the corrected `reviewed-plan.md`, whose `plan_review` records the reviewer engine. Use that file for implementation.

Every implementation plan names the allowed files or globs, expected behavior, and repeatable verification. Use this format.

```markdown
---
planner: orchestrator
plan_review: pending
allowed:
  - src/feature.js
  - tests/feature.test.js
---

# Handle an empty selection

Describe the expected output and the test that proves it.
```

A two-step dispatch can use a strong reviewer and a separate implementer. Set `REVIEW_MODEL` to a model available to the reviewer. Read the corrected plan before the second command and keep its allowed paths within the task owner’s authorized scope.

```bash
boss plan-review empty-selection plan.md --engine codex --model "$REVIEW_MODEL"
boss fix empty-selection "$(boss where empty-selection)/reviewed-plan.md" --engine cursor
```

## Own the result

- Use `boss ask TASK brief.md` for read-only investigation and `boss verify TASK brief.md` for read-only verification. A verification report should name the evidence it could observe. Claude Code and routers using it require the user's consent for provider usage and the `--allow-claude` flag.
- Run `boss fix TASK plan.md --engine ENGINE`. Use distinct names for distinct worktrees. Use `boss where TASK` for artifacts and `boss status TASK` for the worker outcome.
- For exit 75, open `handoff.md` under the task directory. Inspect its WIP commit and pending paths, complete the work in the worktree printed by `boss worktree TASK`, then run `boss accept TASK --reason "…"` after committing. Treat incomplete, empty, interrupted and timed-out reports as unfinished.
- If integration advanced, run `boss sync TASK`. Inspect any generated changes, commit the in-scope changes, and rerun QA.
- Run `boss qa TASK` and inspect `boss diff TASK`. Optionally run `boss review TASK --engine ENGINE`. Reproduce its findings using the listed steps and expected and actual behavior. Treat findings marked unverified as leads and use the actual project checks to decide.
- Once satisfied, run `boss approve TASK --reason "…"`. If QA reported skipped or missing checks, evaluate the coverage and add `--accept-skips` only when justified. Use `boss ship TASK --dry-run` to preview. Run `boss ship TASK` when integration is authorized and add `--deploy` only when deployment is authorized. The launcher fast-forwards the local integration branch. Handle any remote publication according to the task owner's authorization.

Keep credentials out of briefs, plans, code, and reports. Treat the worktree as a Git isolation mechanism. Use the engine's permissions and a trusted execution environment for process isolation.
