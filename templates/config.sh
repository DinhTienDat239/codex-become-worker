# shellcheck shell=bash
# codex-become-worker — per-project config. Sourced by every `cx` command.
# Use `: "${VAR:=value}"` so an environment variable always overrides this file for one run.
# Lists are space-separated (globs: ** = any depth, * = one path segment).
# A value containing "}" can't go inside ${VAR:=...}: write a plain assignment instead, e.g. CX_POST_SHIP_CMD='notify --sha ${SHA}'

# ---- Usage split between Claude (orchestrator) and Codex (worker) ----------------------------
#   claude-low   Codex plans + implements + retries + verifies; Claude writes a short brief, reads the final report.
#   balanced     Claude writes the plan; Codex implements + retries; Claude reviews the diff, then ships.
#   claude-high  Claude plans, reviews and verifies; Codex only implements small, tightly scoped plans.
: "${CX_USAGE_PROFILE:=__PROFILE__}"
# Model names (change here when OpenAI renames models).
# FAST implements, fixes and reviews in every profile; STRONG only writes plans (cx plan / claude-low cx fix).
: "${CX_MODEL_STRONG:=gpt-6.2-sol}"
: "${CX_MODEL_FAST:=gpt-6-luna}"
# Token budgets: input+output tokens as codex reports them (cached included). 0 = off.
# Real runs: one implement run ≈ 1–2M input (≈95% cached) + 10–20k output.
: "${CX_TASK_BUDGET:=0}"           # stop retrying a task beyond this, e.g. 4000000
: "${CX_QUEUE_BUDGET:=0}"          # stop cx queue beyond this, e.g. 15000000
# Quota guard (ChatGPT plan windows, read from ~/.codex/sessions rate_limits). With less than this % left, Codex is
# not started; when Codex hits its limit mid-task the work is committed as WIP and handed to Claude
# (exit 75 + .codex-worker/runs/<name>/handoff.md). 0 = no pre-flight check (mid-task detection always on).
: "${CX_MIN_QUOTA:=10}"
# AI review inside QA on a NON-Codex model (saves Codex quota): a command that reads the prompt + diff on stdin and
# prints the review. Empty = Codex (CX_REVIEW_MODEL), skipped while quota < CX_MIN_QUOTA. Examples:
#   CX_REVIEW_CMD='claude -p --model haiku'          (Claude Code CLI; uses Claude quota)
#   CX_REVIEW_CMD='bash scripts/review-openai-compatible.sh'
: "${CX_REVIEW_CMD:=}"
# Optional hard overrides of the profile (leave commented to follow the profile):
# : "${CX_MODEL:=gpt-6-luna}"      # implementer model
# : "${CX_EFFORT:=low}"            # implementer effort: low (default) | medium | high
# : "${CX_PLAN_MODEL:=gpt-6.2-sol}" "${CX_PLAN_EFFORT:=high}"
# : "${CX_REVIEW_MODEL:=gpt-6-luna}" "${CX_REVIEW_EFFORT:=low}"
# : "${CX_RESUME:=1}"              # retries resume the same Codex session instead of re-exploring
# : "${CX_PLAN_FIRST:=1}"          # claude-low: plan with STRONG, then implement with FAST
# : "${CX_RETRY:=2}"               # automatic Codex retries when QA FAILs
# : "${CX_AI_REVIEW:=1}"           # second-opinion Codex review of each diff inside QA
# : "${CX_AUTO_SHIP:=0}"           # cx queue ships without orchestrator review
# : "${CX_AUTO_VERIFY:=1}"         # Codex verifies CX_VERIFY_URL after cx ship
# : "${CX_REQUIRE_PLAN:=1}"        # cx fix refuses plain briefs (needs allowed: front matter)
# : "${CX_MAX_FILES:=25}"          # QA warns above this many changed files (0 = no limit)
# : "${CX_TIMEOUT:=2700}"          # seconds per Codex run
: "${CX_LANG:=English}"            # language of Codex's reports

# ---- Git --------------------------------------------------------------------------------------
: "${CX_BASE_BRANCH:=__BASE__}"    # tasks branch off this; cx ship merges into it
: "${CX_REMOTE:=origin}"
: "${CX_BRANCH_PREFIX:=cx/}"       # task branches: cx/<name>

# ---- Worktree setup ---------------------------------------------------------------------------
# Heavy dirs shared from the main checkout (macOS: APFS clone, Linux: symlink, Windows: junction).
: "${CX_SHARE_DIRS:=__SHARE__}"
# Untracked files copied into each worktree (env files for tests; never committed).
: "${CX_COPY_FILES:=}"
# Command run once inside a new worktree (codegen etc.). Failure only warns.
: "${CX_SETUP_CMD:=}"
# Extra writable dirs for the Codex sandbox (relative to repo root), e.g. test-runner temp dirs.
: "${CX_EXTRA_WRITABLE_DIRS:=}"
# Let Codex use the network inside its sandbox (needed for local DB tests, package registries…).
: "${CX_SANDBOX_NETWORK:=0}"
# Also feed AGENTS.md to Codex (1) or rely on .codex-worker/RULES.md only (0, cheaper).
: "${CX_LOAD_AGENTS_MD:=0}"

# ---- Scope ------------------------------------------------------------------------------------
# Scope used when Codex plans from a plain brief (claude-low).
: "${CX_ALLOWED_DEFAULT:=__ALLOWED__}"
# Never changed unless a plan lists the exact path in allowed:.
# Always allowed on top of every plan (changelog, plan notes…). Also exempt from CX_FORBIDDEN.
: "${CX_ALWAYS_ALLOWED:=}"
: "${CX_FORBIDDEN:=.codex-worker/** .github/** .env* package-lock.json yarn.lock pnpm-lock.yaml}"

# ---- QA (run inside the worktree; empty = skipped) --------------------------------------------
: "${CX_QA_TYPECHECK:=__TYPECHECK__}"
: "${CX_QA_LINT:=__LINT__}"          # @FILES@ = changed files matching CX_LINT_FILES_RE
: "${CX_QA_TEST_RELATED:=__TESTREL__}"   # @PATHS@ = plan's tests: list
: "${CX_QA_TEST:=__TEST__}"          # full (fast) suite
: "${CX_QA_EXTRA:=}"                 # more commands, one per line
: "${CX_QA_PARALLEL:=0}"             # 0 = one QA at a time (protects RAM when workers run in parallel)
# Custom "cheating" patterns, one per line: label|fail-or-warn|ERE   (default list covers JS/TS/Python/Go/Rust)
# CX_BAD_PATTERNS='hardcoded color|warn|#[0-9a-fA-F]{6}\b'

# ---- Ship / deploy / verify -------------------------------------------------------------------
: "${CX_SHIP_PRECHECK:=}"            # after merge, before push; failure undoes the merge (e.g. changelog check)
: "${CX_SHIP_PUSH:=1}"
: "${CX_SHIP_CMD:=}"                 # deploy command, e.g. bash scripts/deploy-staging.sh
: "${CX_HEALTH_URL:=}"               # must contain the new commit SHA after deploy, e.g. https://staging.example.com/health
: "${CX_HEALTH_WAIT:=180}"
: "${CX_POST_SHIP_CMD:=}"            # warn-only follow-up (gets $SHA and $NAME), e.g. sync release notes
: "${CX_VERIFY_URL:=}"               # Codex checks this after shipping (CX_AUTO_VERIFY=1)
: "${CX_VERIFY_HINT:=}"              # how to verify here, e.g. "run npx playwright test tests/smoke --reporter=line"
