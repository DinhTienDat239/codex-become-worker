# your-ai-become-boss

One AI coordinates the work. Headless AI workers implement or review tasks in separate Git worktrees. The boss decides who writes the plan, checks the actual diff and QA evidence, and integrates the result. The boss can be Claude Code, Codex, Cursor, Cline, another assistant with terminal access, or a human operator.

## Quick start

Run these commands from the target Git repository on its integration branch. The clone URL uses the release repository name.

```bash
git clone https://github.com/DinhTienDat239/your-ai-become-boss.git ../your-ai-become-boss
bash ../your-ai-become-boss/install.sh .
.agents/skills/your-ai-become-boss/bin/boss validate
```

Use Bash, Node.js 20 or later, and Git 2.40 or later. Install and authenticate a worker CLI separately. Start a chat in the target project and ask the assistant to read [the skill](skill/your-ai-become-boss/SKILL.md). For the commands below, put the installed CLI on the current shell's PATH.

```bash
export PATH="$PWD/.agents/skills/your-ai-become-boss/bin:$PATH"
```

Review `boss.config.json`, ignore generated project artifacts in Git, and commit the setup files you intend to keep. Worktrees start from the committed local integration branch. Save task plans outside the integration checkout or in an ignored directory so the checkout stays clean for ship.

### Installer

- `bash install.sh TARGET --preset unity` picks a preset. Omitting `--preset` detects one. The installer copies the canonical skill and runtime into `.agents/skills/your-ai-become-boss/`, writes a pointer for Claude Code, and adds a managed pointer to an existing `AGENTS.md`.
- `bash install.sh --global` installs the runtime and canonical skill under `~/.codex/skills/` or `$CODEX_HOME/skills/` within the home directory. It writes skill pointers under `~/.claude/skills/` and `~/.agents/skills/`. Put the canonical skill's `bin` directory on PATH and run `boss init` in each project.
- Add `--dry-run` to preview. Add `--uninstall` to remove managed files whose contents still match the installation. Existing configs and edited files stay in place. Changes to `AGENTS.md` and updates to managed runtime files are backed up in local Git metadata or the global installation's private backup directory. An unmanaged file at the same skill path blocks installation and is preserved.

## Workflow

```mermaid
flowchart LR
  U[Task owner chooses planner] --> B[Boss]
  B --> P[Plan with scoped paths]
  P -. Optional plan review .-> R[Stronger review worker]
  R --> P
  P --> W[Implementation worker in a task worktree]
  W --> Q[QA for commit, integration, plan and config]
  W -. Quota exit 75 .-> H[WIP handoff to boss]
  H --> Q
  Q --> D[Boss reviews diff and approves]
  D --> S[Local fast-forward and optional deployment]
```

Ask who should plan once per task. The boss can write it, ask a worker to draft it from a brief, or write it and send it to a stronger AI for review before implementation. Here is an implementation plan.

```markdown
---
planner: orchestrator
plan_review: none
allowed:
  - src/feature.js
  - tests/feature.test.js
---

# Handle an empty selection

Describe the change, the expected behavior and how to verify it.
```

Use `boss plan TASK BRIEF` to draft a plan with `planner: worker`. For the two-worker flow, set `plan_review: pending`, run `boss plan-review TASK PLAN --engine ENGINE --model MODEL`, and read `reviewed-plan.md` from the printed path. The launcher records the reviewer engine in `plan_review`. Pass the corrected file to `boss fix`. Commands that take a plan or brief accept `-` for stdin.

After implementation, run `boss qa TASK`, inspect `boss diff TASK`, and use `boss approve TASK --reason "Reviewed the diff"`. `boss review TASK --engine ENGINE` can supply a second opinion. Large diffs are marked as previews in the AI review evidence. Findings need repeatable steps and expected and actual behavior to keep their severity. The boss reproduces them and records the shipping decision. QA with no project checks or with skipped checks needs `--accept-skips` on approval.

`boss ship TASK --dry-run` previews the fast-forward. `boss ship TASK` integrates locally. Add `--deploy` to run the configured deploy command with `BOSS_SHIP_SHA`. That command should be idempotent so an interrupted deployment can be checked and retried. `boss clean TASK` removes the clean worktree after ship and retains the branch and evidence.

## Worker engines

| Engine | Binary override | Modes and permissions | Installation |
| --- | --- | --- | --- |
| `codex` | `CODEX_BIN`, then `codex` on PATH | Ask, plan, plan-review and verify use the read-only sandbox. Fix uses workspace-write without interactive approval. | [Codex CLI](https://developers.openai.com/codex/cli/) |
| `cursor` | `CURSOR_BIN`, then `cursor-agent` on PATH | Ask, plan, plan-review and verify use ask mode. Headless fix uses the enabled sandbox and honors tool allowlists. | [Cursor CLI](https://cursor.com/docs/cli/overview) |
| `claude` | `CLAUDE_BIN`, then `claude` on PATH | Read-only modes use plan permissions and read tools. Fix enables file editing. All modes require `--allow-claude` to consent to provider usage. | [Claude Code](https://code.claude.com/docs/en/setup) |
| `router` | `ROUTER_BIN`, then the selected harness binary | Gateways such as 9router or OpenRouter can use the Claude Code adapter over Anthropic Messages where supported. OpenAI Responses-compatible endpoints can use the Codex adapter. | [Claude gateways](https://code.claude.com/docs/en/llm-gateway), [Codex provider configuration](https://developers.openai.com/codex/config-reference) |

Run `boss doctor --engine ENGINE` to check the installed CLI's help without a model call. The launcher checks the flags it uses. Supply `--model MODEL` for a particular provider model. Verify is a read-only evidence pass, with the tools available to that engine.

For a router, set `BOSS_ROUTER_BASE_URL` and `BOSS_ROUTER_API_KEY` outside the repository. The `messages` protocol is the default and requires `--allow-claude`. For a gateway exposing OpenAI Responses with streaming and tool calls, set `BOSS_ROUTER_PROTOCOL=responses`. Use the base preceding the API's `/responses` route. Both modes require `--model`. The gateway and model must support the selected harness protocol.

## Presets

| Preset | Detection | Default preparation and QA |
| --- | --- | --- |
| `node-next` | `package.json` | Selects npm, pnpm, or Yarn via lockfile. Runs scripts present at init for typecheck, lint, test, integration test and build. Adjust the dependency marker for Yarn Plug'n'Play projects. |
| `python` | `pyproject.toml`, `requirements.txt`, or `setup.py` | Creates a virtual environment, installs requirements or the package, checks Python syntax, and runs unittest discovery when a `tests/` directory exists. Set the test command to match the project. |
| `unity` | `ProjectSettings/ProjectVersion.txt` | Runs Unity in batchmode for EditMode tests and a configured static build method. Reports skipped checks when Unity is unavailable. |
| `playable-ads` | `playable.config.json` or an `index.html` with an MRAID reference | Checks static inline asset references and the final HTML's size in bytes. Set the cap to the network's limit for the delivery format. |
| `static-web` | `index.html` | Checks that an HTML document is present. |
| `generic` | Fallback | Runs Git and plan scope checks. Reports that project checks were skipped until configured. |

Preset fragments are in [presets](presets/). Run `boss init --preset NAME` to select one explicitly. It preserves an existing configuration.

### Next.js

Install with `--preset node-next`. Check that the detected scripts match your expected coverage and that Git ignores `node_modules/` and generated build output such as `.next/`. Save an implementation plan as `../checkout-plan.md`.

```bash
boss fix checkout ../checkout-plan.md --engine cursor
boss qa checkout
boss diff checkout
```

Review the evidence, then approve and ship using the workflow above. A dependency marker plus hashes of the configured input files let the launcher rerun preparation when a marker disappears or a manifest changes.

### Unity

Install with `--preset unity`. Set `UNITY_BIN` to the editor executable, or put `unity` or `Unity` on PATH. In `boss.config.json`, set the unity-build step's `method` to the project's static build entry point. Keep `Library/` and generated build output ignored. If project-specific generated files need refreshing after integration, set `regenerate` to the project's generator command.

```bash
boss fix game-loop ../game-loop-plan.md --engine codex
boss qa game-loop
boss diff game-loop
```

QA runs `-batchmode -runTests -testPlatform EditMode` and checks the results XML. The build calls the project method via `-batchmode -executeMethod`. A missing editor yields explicit skipped results. [Unity Test Framework command-line reference](https://docs.unity3d.com/Packages/com.unity.test-framework@1.4/manual/reference-command-line.html)

### Playable ads

Install with `--preset playable-ads`. Set the QA paths to the final generated HTML, and set `maxBytes` for the ad network. The default is 2,000,000 bytes as an example. If a project needs bundling, add its build command before the single-file and size checks. Keep generated output ignored unless the plan explicitly includes it.

```bash
boss fix end-card ../end-card-plan.md --engine cursor
boss qa end-card
boss diff end-card
```

The static check catches common separate assets. Runtime loading and SDK policy require the project's own validation.

## Project configuration

`boss validate` checks the JSON schema implemented in [src/config.mjs](src/config.mjs). Unknown fields are rejected. Edit configuration from the boss checkout and keep secrets in environment-specific credentials.

| Field | Purpose |
| --- | --- |
| `version`, `preset` | Schema version `1` and the selected preset. |
| `integrationBranch` | Local target branch. If it moves, run `boss sync TASK`, resolve any conflicts and rerun QA. |
| `prepare` | Ordered shell steps with `name`, `command`, optional worktree-relative `marker`, required dependency files in `markerChecks`, and optional `inputs`. A marker and matching input hashes allow reuse. A trusted command can also copy a project cache into the worktree. |
| `qa` | Ordered steps with `name` and `command`, or a built-in `check` of `html`, `playable`, `bytes`, `unity-tests` or `unity-build`. File checks require `path`; bytes also requires integer `maxBytes`; Unity build requires `method`. Shell steps can list executable names in `requires` and use `missing: "skip"` where appropriate. |
| `forbidden` | Additional blocked paths and globs. Plan fields can use exact paths, `*`, `?`, and recursive `**`. Both sides of renames are checked. |
| `regenerate` | Optional shell command run after pulling the local integration commit into the task with `boss sync`. Inspect and commit any tracked output within plan scope before retesting. |
| `deploy` | Optional shell command run from integration with explicit `boss ship --deploy`. |
| `limits` | `parallel` caps simultaneous worker and QA jobs. `ramMiB / jobMiB` also limits slots using estimated RAM per job. Optional `minFreeMiB` checks the host's reported free memory at admission. `timeoutSeconds` applies per worker or project command. |

Use `boss worktree TASK` to locate the checkout and `boss where TASK` for evidence. Worktrees live in the primary checkout's locally excluded `.boss-worktrees/` directory. QA recomputes the merge-base against the configured integration branch and records the commit, target, plan hash and config hash. Ship serializes integration with a repository lock and rejects stale evidence. If a crash leaves a lock directory, check its `owner.json`, confirm the process has ended and remove only that stale lock.

Worker exit 75 records a quota handoff and commits pending in-scope WIP. Review `handoff.md`, finish or repair the work in the same worktree, then run `boss accept TASK --reason "Completed handoff"`. A successful exit with an empty report, a reported partial result, a stopped CLI, or a timeout each has its own status.

For file-backed tests, `boss db-create TASK` creates an owned SQLite file. Project steps can read `BOSS_TEST_DB_PATH`. `boss db-clean TASK` checks the marker and the file identity, and refuses cleanup with journal, WAL, or SHM files present. Server databases require a project-owned lifecycle.

## Security and limits

- Run workers and project hooks only against projects you trust. A worktree separates Git checkout state. Process access still depends on the engine, OS sandbox, repository hooks and local account permissions.
- Keep credentials out of plans, console output, changes and committed configuration. Boss stores result statuses and sanitized reports, with no raw CLI transcripts or command output. Worker CLI and gateway services can maintain their own logs. Redaction is best effort and cannot identify arbitrary unknown secrets.
- Codex and Cursor use their own sandbox policies. Cursor automatically marks the job workspace trusted, leaves forced tool approvals off, and may use locally configured permissions. Claude Code restricts allowed tools and MCP configuration for this invocation. Verify a deployed system with a separate project check when its records are unavailable to a read-only worker.
- The launcher is intended for macOS, Linux, or WSL. RAM slots are an admission limit based on estimates. Host memory limits need a host-level facility. npm and Python installation, Unity licensing, and actual deploy commands can require internet access.
- Boss works with a local integration branch and leaves remote sync and publishing to the operator. OpenAI-compatible endpoints serving only Chat Completions need a compatible Messages or Responses gateway for these adapters.

## Tests

```bash
node --test tests/boss.test.mjs
bash tests/smoke.sh
```

The suites use temporary Git repositories and stubbed worker CLIs. Unity is tested both with the editor missing and with a stub. The legacy smoke test runs without a remote.

See [migration from 0.3.0](MIGRATION.md) and the [changelog](CHANGELOG.md).

## Tóm tắt tiếng Việt

AI điều phối hỏi ai lên plan một lần. Có thể tự viết, giao worker viết từ brief, hoặc nhờ model mạnh QA plan trước. Worker chạy trong Git worktree riêng. Điều phối kiểm QA, đọc diff, phê duyệt rồi mới tích hợp cục bộ. Có preset cho Next.js/Node, Python, Unity, playable ads, web tĩnh và repo không có bộ test. Khi worker hết quota, mã thoát 75 và file bàn giao giúp tiếp tục từ phần WIP.
