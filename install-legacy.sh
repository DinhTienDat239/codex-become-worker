#!/usr/bin/env bash
# Install codex-become-worker into a project.
#
#   bash install.sh <target-repo> [--profile claude-low|balanced|claude-high] [--base <branch>]
#                   [--claude-md] [--no-skill] [--update] [--yes]
#
#   --profile    usage split (asked interactively when omitted on a TTY; default balanced)
#   --base       base branch (default: origin's HEAD, else current branch)
#   --claude-md  append the "Codex is the worker" snippet to <target>/CLAUDE.md
#   --no-skill   don't install the Claude Code skill into <target>/.claude/skills/codex-worker/
#   --update     refresh scripts + skill only; keep config.sh and RULES.md untouched
#   --yes        no prompts
#
# Creates:  .codex-worker/bin/*            scripts (commit them so the team shares one version)
#           .codex-worker/config.sh        per-project settings (QA, deploy, profile…) — edit it
#           .codex-worker/RULES.md         what Codex must know about this project — fill it in
#           .codex-worker/templates/       plan.md / brief.md examples
#           .claude/skills/codex-worker/   skill telling Claude how to drive Codex
#           .gitignore                     ignores .codex-worker/worktrees/ and runs/
set -euo pipefail
SRC=$(cd "$(dirname "$0")" && pwd)
TARGET=""; PROFILE=""; BASE=""; CLAUDE_MD=0; SKILL=1; UPDATE=0; YES=0
while [ $# -gt 0 ]; do
  case "$1" in
    --profile) PROFILE=${2:?}; shift 2 ;;
    --base) BASE=${2:?}; shift 2 ;;
    --claude-md) CLAUDE_MD=1; shift ;;
    --no-skill) SKILL=0; shift ;;
    --update) UPDATE=1; shift ;;
    --yes|-y) YES=1; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) TARGET=$1; shift ;;
  esac
done
[ -n "$TARGET" ] || { echo "usage: bash install.sh <target-repo> [options] (see --help)" >&2; exit 2; }
TARGET=$(cd "$TARGET" && pwd)
git -C "$TARGET" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "$TARGET is not a git repository" >&2; exit 2; }
TARGET=$(git -C "$TARGET" rev-parse --show-toplevel)
H="$TARGET/.codex-worker"

# ---- scripts (always refreshed) ----
mkdir -p "$H/bin" "$H/templates"
cp "$SRC"/bin/* "$H/bin/"
chmod +x "$H"/bin/*
cp "$SRC/templates/plan.md" "$SRC/templates/brief.md" "$H/templates/"
cp "$SRC/templates/RULES.md" "$H/templates/RULES.example.md"
if [ $SKILL = 1 ]; then
  mkdir -p "$TARGET/.claude/skills/codex-worker"
  cp "$SRC/skill/codex-worker/SKILL.md" "$TARGET/.claude/skills/codex-worker/SKILL.md"
fi
touch "$TARGET/.gitignore"
for p in /.codex-worker/worktrees/ /.codex-worker/runs/; do grep -qxF "$p" "$TARGET/.gitignore" || echo "$p" >> "$TARGET/.gitignore"; done

if [ $UPDATE = 1 ]; then
  echo "Updated scripts$([ $SKILL = 1 ] && echo ' + skill') in $H (config.sh and RULES.md untouched)."
  exit 0
fi

# ---- profile ----
if [ -z "$PROFILE" ] && [ $YES = 0 ] && [ -t 0 ]; then
  cat <<'EOF'
How should work be split between Claude (orchestrator) and Codex (worker, ChatGPT quota)?
  1) claude-low   Codex plans, implements, retries, verifies. Claude: short brief + read final report.
  2) balanced     Claude writes the plan, Codex implements + retries, Claude reviews the diff.  [default]
  3) claude-high  Claude plans, reviews and verifies. Codex implements small scoped plans only.
EOF
  printf 'Choose 1-3 [2]: '; read -r a
  case "$a" in 1) PROFILE=claude-low ;; 3) PROFILE=claude-high ;; *) PROFILE=balanced ;; esac
fi
PROFILE=${PROFILE:-balanced}
case "$PROFILE" in claude-low|balanced|claude-high) ;; *) echo "bad profile $PROFILE" >&2; exit 2 ;; esac

# ---- base branch ----
if [ -z "$BASE" ]; then
  BASE=$(git -C "$TARGET" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##' || true)
  [ -n "$BASE" ] || BASE=$(git -C "$TARGET" rev-parse --abbrev-ref HEAD 2>/dev/null || echo main)
fi

# ---- detect QA commands ----
TYPECHECK=""; LINT=""; TESTREL=""; TEST=""; SHARE=""; ALLOWED="src/** lib/** app/** test/** tests/** docs/**"
has() { [ -e "$TARGET/$1" ]; }
pkg() { grep -q "$1" "$TARGET/package.json" 2>/dev/null; }
if has package.json; then
  SHARE="node_modules"
  if pkg '"typecheck"'; then TYPECHECK="npm run -s typecheck"; elif has tsconfig.json; then TYPECHECK="npx tsc --noEmit"; fi
  pkg '"eslint"' && LINT="npx eslint @FILES@"
  pkg '"vitest"' && TESTREL="npx vitest run @PATHS@"
  [ -z "$TESTREL" ] && pkg '"jest"' && TESTREL="npx jest @PATHS@"
  pkg '"test"' && TEST="npm test --silent"
elif has pyproject.toml || has requirements.txt || has setup.py; then
  [ -d "$TARGET/.venv" ] && SHARE=".venv"
  grep -qs mypy "$TARGET/pyproject.toml" "$TARGET/requirements"*.txt && TYPECHECK="mypy ."
  grep -qs ruff "$TARGET/pyproject.toml" "$TARGET/requirements"*.txt && LINT="ruff check @FILES@"
  TESTREL="pytest -q @PATHS@"; TEST="pytest -q"
  ALLOWED="src/** tests/** docs/** $(basename "$TARGET" | tr '-' '_')/**"
elif has go.mod; then
  TYPECHECK="go vet ./..."; LINT="gofmt -l @FILES@ | (! grep .)"; TEST="go test ./..."
  ALLOWED="**/*.go docs/**"
elif has Cargo.toml; then
  TYPECHECK="cargo check --quiet"; TEST="cargo test --quiet"; ALLOWED="src/** tests/** docs/**"
fi

if [ -f "$H/config.sh" ]; then
  echo "Keeping existing $H/config.sh (delete it to regenerate)."
else
  P=$PROFILE B=$BASE S=$SHARE A=$ALLOWED T1=$TYPECHECK T2=$LINT T3=$TESTREL T4=$TEST perl -pe '
    s/__PROFILE__/$ENV{P}/g; s/__BASE__/$ENV{B}/g; s/__SHARE__/$ENV{S}/g; s/__ALLOWED__/$ENV{A}/g;
    s/__TYPECHECK__/$ENV{T1}/g; s/__LINT__/$ENV{T2}/g; s/__TESTREL__/$ENV{T3}/g; s/__TEST__/$ENV{T4}/g;
  ' "$SRC/templates/config.sh" > "$H/config.sh"
  echo "Wrote $H/config.sh (profile $PROFILE, base $BASE)."
fi
if [ -f "$H/RULES.md" ]; then echo "Keeping existing $H/RULES.md."
else
  sed "s#<PROJECT NAME>#$(basename "$TARGET")#" "$SRC/templates/RULES.md" > "$H/RULES.md"
  echo "Wrote $H/RULES.md — fill in sections 1, 4 and 6 (what Codex must know about this project)."
fi

if [ $CLAUDE_MD = 1 ]; then
  if grep -q 'codex-become-worker:start' "$TARGET/CLAUDE.md" 2>/dev/null; then echo "CLAUDE.md already has the snippet."
  else { [ -s "$TARGET/CLAUDE.md" ] && echo; cat "$SRC/snippets/CLAUDE.md"; } >> "$TARGET/CLAUDE.md"; echo "Appended snippet to CLAUDE.md."; fi
fi

cat <<EOF

Installed codex-become-worker into $TARGET
Next:
  1. Review .codex-worker/config.sh (QA commands, deploy, verify URL) and fill in .codex-worker/RULES.md
  2. bash .codex-worker/bin/cx doctor --live      # finds codex, checks login, one "Reply OK" call
  3. Commit .codex-worker/ (bin, config.sh, RULES.md, templates) and .claude/skills/codex-worker/
  4. In Claude Code: "use the codex-worker skill to fix <...>"
EOF
