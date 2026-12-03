<!-- codex-become-worker:start -->
## Codex is the worker

Coding work in this repo is delegated to Codex CLI (ChatGPT plan) with `bash .codex-worker/bin/cx`.
Follow the `codex-worker` skill (`.claude/skills/codex-worker/SKILL.md`). Usage split: `CX_USAGE_PROFILE`
in `.codex-worker/config.sh` — run `bash .codex-worker/bin/cx profile` to see it.
- Brief or plan → `cx fix` / `cx run` in the background → read `.codex-worker/runs/<name>/report.md` and `qa.md` → `cx ship`.
- QA FAIL is never shipped. Don't read Codex's `*.jsonl` logs. Rules Codex follows: `.codex-worker/RULES.md`.
<!-- codex-become-worker:end -->
