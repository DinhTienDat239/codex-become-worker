# codex-become-worker

Let **Claude Code orchestrate** and **Codex CLI do the coding** — on your ChatGPT plan, in parallel git
worktrees, with automated QA, retries, shipping and post-deploy checks. Usage is split between your Claude quota
and your ChatGPT quota, and you choose how much each side does.

```
 you ──► Claude Code (orchestrator) ──brief / plan──► cx ──► Codex CLI in .codex-worker/worktrees/<task>
                ▲                                         │      (sandboxed, can't commit or push)
                │                                         ▼
                └──── report.md + qa.md (PASS/WARN/FAIL) ◄── script commits → QA → retry on FAIL
                                                          │
                                         cx ship ─► merge base branch → push → deploy → health(SHA) → Codex verify
```

Extracted from a production project where it runs daily (macOS + Windows), then made project-agnostic: all
project specifics (QA commands, deploy, URLs, rules for Codex) live in one config file per project.

## Requirements

- git, bash (macOS' bash 3.2 is fine; Windows: Git Bash), perl (only when `timeout` is missing — macOS)
- Codex CLI logged in with **Sign in with ChatGPT** (`~/.codex/auth.json`). Found automatically:
  `CODEX_BIN` → `codex` on PATH → Windows Store Codex app (via `Get-AppxPackage OpenAI.Codex`) →
  `/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex` → `/Applications/Codex.app/...`
- Claude Code (optional but the point): the bundled skill teaches it to drive `cx`.

## Install into a project

```bash
git clone https://github.com/DinhTienDat239/codex-become-worker.git
bash codex-become-worker/install.sh /path/to/your-project --claude-md
```

The installer asks for a usage profile (or pass `--profile`), detects QA commands (Node/TS, Python, Go, Rust)
and the base branch, and creates:

| Path | What |
|---|---|
| `.codex-worker/bin/` | the `cx` scripts — commit them |
| `.codex-worker/config.sh` | per-project settings — review it |
| `.codex-worker/RULES.md` | what Codex must know about the project — fill it in |
| `.codex-worker/templates/` | `plan.md`, `brief.md`, `RULES.example.md` |
| `.claude/skills/codex-worker/SKILL.md` | Claude Code skill (skip with `--no-skill`) |
| `CLAUDE.md` | short "Codex is the worker" snippet (only with `--claude-md`) |
| `.gitignore` | `/.codex-worker/worktrees/`, `/.codex-worker/runs/` |

Then:

```bash
cd /path/to/your-project
bash .codex-worker/bin/cx doctor --live
```

Upgrade later with `bash install.sh <project> --update` (refreshes scripts + skill, keeps config and rules).

## Usage profiles — who does what

Set `CX_USAGE_PROFILE` in `.codex-worker/config.sh` (or per run: `CX_USAGE_PROFILE=claude-high cx run …`).

| | `claude-low` | `balanced` (default) | `claude-high` |
|---|---|---|---|
| **Claude's job** | write a short brief, read the final report | write the plan, review the diff, ship | plan, review diff, run the app, verify |
| **Codex's job** | plan + implement + test + retry + verify | implement + test + retry + verify | implement small scoped plans |
| Entry point | `cx fix brief.md name` | `cx run plan.md name` | `cx run plan.md name` |
| Plain brief accepted by `cx fix` | yes (scope = `CX_ALLOWED_DEFAULT`) | no — plan with `allowed:` required | no — plan required |
| Model (`CX_MODEL`) | `CX_MODEL_STRONG` | `CX_MODEL_STRONG` | `CX_MODEL_FAST` |
| Reasoning effort (`CX_EFFORT`) | high | medium | medium |
| Codex retries on QA FAIL (`CX_RETRY`) | 3 | 2 | 1 |
| Extra Codex pass on QA WARN | yes | no | no |
| Codex second-opinion review in QA (`CX_AI_REVIEW`) | yes | yes | no |
| `cx queue` ships automatically (`CX_AUTO_SHIP`) | yes | no — stops for review | no — stops for review |
| Codex checks the deployed build (`CX_AUTO_VERIFY`) | yes | yes | no |
| QA warns above N changed files (`CX_MAX_FILES`) | — | 25 | 8 |
| Timeout per Codex run (`CX_TIMEOUT`) | 60 min | 45 min | 30 min |

Every value can be overridden in `config.sh` or the environment. Model names are indirections
(`CX_MODEL_STRONG=gpt-6.2-sol`, `CX_MODEL_FAST=gpt-6-luna` by default) so a rename is a one-line change.

Rule of thumb: **claude-low** when Claude usage is the bottleneck and tasks are well understood;
**balanced** for everyday work; **claude-high** for risky areas (auth, money, migrations) or when the ChatGPT quota
is the scarce one.

## Commands

All commands: `bash .codex-worker/bin/cx <command>` from anywhere in the repo.

| Command | What it does | Output |
|---|---|---|
| `cx ask <brief\|-> <name>` | read-only investigation / question | `runs/<name>/answer.md` |
| `cx fix <brief\|-> <name>` | Codex owns the task (claude-low); a brief *with* `allowed:` front matter is treated as a plan; re-run with the same name = follow-up | `runs/<name>/report.md`, `qa.md` |
| `cx run <plan.md> <name> [base]` | Codex implements your plan in worktree `cx/<name>` | same |
| `cx verify <brief\|-> <name>` | Codex checks `CX_VERIFY_URL` (network on, writes only to its run dir) | `runs/<name>/verify/report.md` |
| `cx qa <name>` | re-run QA | `runs/<name>/qa.md` |
| `cx ship <name> [--dry-run] [--no-clean] [--no-verify]` | merge → precheck → push → deploy → health → verify → clean (no AI) | `runs/<name>/shipped` |
| `cx queue [-j N] [--dry-run] a=brief.md b=plan.md c=ship` | batch: sequential with auto-ship (claude-low), else parallel up to N and stop for review | `runs/queue.md` |
| `cx status` | table of tasks, verdicts, shipped SHAs | |
| `cx clean <name> [--force] [--purge]` | remove worktree + branch (reports kept unless `--purge`) | |
| `cx doctor [--live]` | find codex, check login/config; `--live` = one "Reply OK" call (~17k tokens, mostly cached) | |
| `cx profile` | effective profile settings | |

### Plans

```markdown
---
allowed:            # QA fails any changed file outside these globs (** any depth, * one segment)
  - src/billing/**
tests:              # optional, substituted for @PATHS@ in CX_QA_TEST_RELATED
  - src/billing/invoice.test.ts
---
# One-line title — becomes the commit subject
Goal · verified facts (file:line) · steps · don'ts · acceptance criteria
```

### What QA checks (`cx qa`, runs automatically after every Codex attempt)

1. Codex's changes were committed (by the script) and nothing is left dirty.
2. Every changed file is inside `allowed:`; files in `CX_FORBIDDEN` and deletions need an exact-path entry.
3. "Cheating" patterns in added lines — FAIL: lint/type-check suppressions, `.only/.skip`, `debugger`;
   WARN: `any`, debug prints, new TODOs (JS/TS/Python/Go/Rust defaults, override with `CX_BAD_PATTERNS`).
4. More test cases removed than added → WARN; source changed with no test change → WARN.
5. Project commands: `CX_QA_LINT` (`@FILES@` = changed files), `CX_QA_TYPECHECK`, `CX_QA_TEST_RELATED`
   (`@PATHS@`), `CX_QA_TEST`, `CX_QA_EXTRA`.
6. Optional second opinion: Codex reviews `git diff base..HEAD` read-only and tags `[CRITICAL|MAJOR|MINOR]`.

Verdict: **FAIL** (never shipped; Codex retried automatically), **WARN** (`cx ship` needs `CX_ACCEPT_WARN=1`),
**PASS**. QA runs one at a time by default (`CX_QA_PARALLEL=0`) so parallel workers don't exhaust RAM.

## Configuration reference (`.codex-worker/config.sh`)

| Variable | Default | Purpose |
|---|---|---|
| `CX_USAGE_PROFILE` | `balanced` | see profiles |
| `CX_MODEL_STRONG` / `CX_MODEL_FAST` | `gpt-6.2-sol` / `gpt-6-luna` | model names the profiles use |
| `CX_LANG` | `English` | language of Codex's reports |
| `CX_BASE_BRANCH`, `CX_REMOTE`, `CX_BRANCH_PREFIX` | detected, `origin`, `cx/` | git layout |
| `CX_SHARE_DIRS` | `node_modules` / `.venv` if found | shared into worktrees (macOS APFS clone, Linux symlink, Windows junction; `CX_SHARE_MODE`) |
| `CX_COPY_FILES` | | untracked files copied into worktrees (e.g. `.env.test`) |
| `CX_SETUP_CMD` | | run once in a new worktree (codegen…) |
| `CX_EXTRA_WRITABLE_DIRS` | | extra sandbox-writable dirs (test runner caches outside the worktree) |
| `CX_SANDBOX_NETWORK` | `0` | network inside Codex's sandbox (local DB tests…) |
| `CX_LOAD_AGENTS_MD` | `0` | also feed `AGENTS.md` (costs tokens; `RULES.md` is always sent) |
| `CX_ALLOWED_DEFAULT` | `src/** lib/** app/** test/** tests/** docs/**` | scope when Codex plans from a brief |
| `CX_FORBIDDEN` | `.codex-worker/** .github/** .env* lockfiles` | needs an exact-path `allowed:` entry |
| `CX_QA_*` | detected | QA commands (see above) |
| `CX_SHIP_PRECHECK` | | after merge, before push; failure undoes the merge (e.g. changelog/version check) |
| `CX_SHIP_PUSH` | `1` | push the base branch |
| `CX_SHIP_CMD` | | deploy command |
| `CX_HEALTH_URL`, `CX_HEALTH_WAIT` | , `180` | URL whose body must contain the new SHA |
| `CX_POST_SHIP_CMD` | | warn-only follow-up, gets `$SHA` `$NAME` (sync release notes, notify…) |
| `CX_VERIFY_URL`, `CX_VERIFY_HINT` | | what/how Codex verifies after deploy |

## Where things go

```
.codex-worker/
  worktrees/<name>/        git worktree on branch cx/<name>   (ignored)
  runs/<name>/             (ignored)
    plan.md  brief.*.md    input
    report.md              Codex's final report  ← the orchestrator reads this
    qa.md                  QA verdict + details  ← and this
    review.md              Codex second-opinion review
    codex.<n>.jsonl(.err)  raw logs per attempt (debug only)
    answer.md  verify/     ask / verify output
    shipped                SHA after cx ship
  runs/queue.md            queue journal
```

## Platform notes

- **macOS**: no `timeout` → `gtimeout` if installed, else a perl `alarm` shim. Codex is usually inside the ChatGPT
  app. Shared dirs use APFS clones (`cp -c`) so tools never see a symlink.
- **Windows (Git Bash)**: codex.exe found via the Store package; paths converted with `cygpath`;
  `windows.sandbox=elevated`; shared dirs are junctions (removed safely by `cx clean`).
- **Linux**: shared dirs are symlinks.
- Codex's sandbox keeps `.git` read-only: Codex never commits; the script commits after each attempt.
- Codex runs with `--ignore-user-config` (no desktop plugins/MCP → fewer tokens) and `--ephemeral`.
  Each run costs ~15–30k tokens of fixed overhead, mostly cached.
- Don't edit `.codex-worker/bin/*` while a run is in progress — bash reads scripts lazily.

## Tests

```bash
bash tests/smoke.sh          # offline & free: fake codex drives install → ask → FAIL → retry → PASS → ship → status
bash tests/smoke.sh --live   # plus one real codex call
```

The fake (`tests/fake-codex.sh`) deliberately writes an out-of-scope file on the first attempt, so the smoke test
proves QA catches it, the retry fixes it and nothing out of scope is shipped.

---

## Tóm tắt (tiếng Việt)

**codex-become-worker** để Claude Code điều phối còn Codex CLI (dùng quota gói ChatGPT) làm code: mỗi việc một
git worktree riêng, chạy song song, script tự commit, QA tự động (phạm vi file, mẫu gian lận, lint/typecheck/test,
Codex soát chéo), trượt thì Codex tự sửa lại, đạt thì `cx ship` merge → push → deploy → kiểm health → Codex kiểm
bản thật.

- **Cài vào dự án:** `bash install.sh <thư-mục-dự-án> --claude-md`, chọn profile, sửa `.codex-worker/config.sh`
  (lệnh QA, deploy, URL kiểm) và viết `.codex-worker/RULES.md` (luật dự án cho Codex), rồi `cx doctor --live`.
- **Chia usage** (`CX_USAGE_PROFILE`):
  - `claude-low` — Claude chỉ viết brief ngắn và đọc báo cáo cuối; Codex tự lập plan, sửa, test, sửa lại khi QA trượt (3 lần), tự kiểm sau deploy; hàng đợi tự ship.
  - `balanced` — Claude viết plan (có `allowed:`), Codex làm + sửa lại (2 lần), Claude xem diff rồi ship.
  - `claude-high` — Claude lập plan nhỏ, review, chạy app, tự kiểm; Codex chỉ làm phần được giao (model nhanh, 1 lần sửa lại, không AI soát).
- **Lệnh chính:** `cx fix`, `cx run`, `cx ask`, `cx queue -j 3 …`, `cx ship`, `cx status`.
- Chạy được trên macOS, Linux, Windows Git Bash. Kiểm nhanh: `bash tests/smoke.sh` (offline) hoặc `--live`.
