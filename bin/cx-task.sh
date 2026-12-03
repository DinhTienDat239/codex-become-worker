#!/usr/bin/env bash
# Hand Codex a task from a BRIEF (plain words) instead of a plan.
#
#   cx task ask    <brief.md|-> <name>   read-only investigation / question → runs/<name>/answer.md
#   cx task fix    <brief.md|-> <name>   implement in worktree cx/<name>, commit, QA, retry (re-run same name = follow-up)
#   cx task verify <brief.md|-> <name>   post-deploy check against CX_VERIFY_URL → runs/<name>/verify/report.md
#   brief "-" reads stdin.
#
# fix + brief WITH `allowed:` front matter → treated as a plan (same as `cx run`).
# fix + brief WITHOUT front matter → Codex owns planning, scope = CX_ALLOWED_DEFAULT.
#   Profiles that require a plan (balanced, claude-high) refuse this — the orchestrator writes the plan.
. "$(dirname "$0")/cx-lib.sh"

MODE=${1:?usage: cx task ask|fix|verify <brief.md|-> <name>}
BRIEF_IN=${2:?missing brief (file or -)}
NAME=${3:?missing name}
case "$MODE" in ask|fix|verify) ;; *) cx_die "mode must be ask, fix or verify" ;; esac
cx_paths "$NAME"
mkdir -p "$RUN"
BRIEF="$RUN/brief.$MODE.md"
if [ "$BRIEF_IN" = - ]; then cat > "$BRIEF"; else cp "$BRIEF_IN" "$BRIEF"; fi
[ -s "$BRIEF" ] || cx_die "empty brief"
cd "$CX_ROOT"

if [ "$MODE" = fix ]; then
  if cx_plan_has_scope "$BRIEF"; then
    CX_MODE=implement exec bash "$CX_BIN_DIR/cx-worker.sh" "$BRIEF" "$NAME"
  fi
  if [ "$CX_REQUIRE_PLAN" = 1 ] && [ ! -d "$WT" ]; then
    cx_die "profile '$CX_USAGE_PROFILE' requires a plan with an 'allowed:' list (templates/plan.md). Write one and use: cx run <plan.md> $NAME — or set CX_USAGE_PROFILE=claude-low."
  fi
  PLAN="$RUN/plan.md"
  if [ -d "$WT" ] && [ -f "$PLAN" ]; then
    # Follow-up on an existing task: keep the original scope, pass the new brief as a follow-up.
    CX_MODE=fix CX_FOLLOWUP="$(cat "$BRIEF")" exec bash "$CX_BIN_DIR/cx-worker.sh" "$PLAN" "$NAME"
  fi
  {
    echo "---"; echo "allowed:"
    for g in $CX_ALLOWED_DEFAULT; do echo "  - $g"; done
    echo "---"; echo
    echo "# $(grep -m1 -v '^[[:space:]]*$' "$BRIEF" | sed 's/^#* *//' | cut -c1-80)"
    echo; echo "## Brief from the human (verbatim)"; cat "$BRIEF"
  } > "$PLAN.new"
  mv "$PLAN.new" "$PLAN"
  CX_MODE=fix exec bash "$CX_BIN_DIR/cx-worker.sh" "$PLAN" "$NAME"
fi

# ask / verify: no worktree; codex runs read-only on the main checkout, or writes only into the verify dir.
if [ "$MODE" = ask ]; then
  DIR=$CX_ROOT; SANDBOX=read-only; NET=0; OUT="$RUN/answer.md"
else
  DIR="$RUN/verify"; mkdir -p "$DIR"; SANDBOX=workspace-write; NET=1; OUT="$DIR/report.md"
fi
LOG="$RUN/codex.$MODE.jsonl"
cx_info "Codex $CX_MODEL ($CX_EFFORT) mode $MODE…"
CODE=0
{
  cx_rules "$MODE"
  echo
  echo "Project root (read it as needed): $CX_ROOT"
  echo; echo "## Task from the human"; cat "$BRIEF"
} | cx_codex_exec "$DIR" "$SANDBOX" "$OUT" "$LOG" "$NET" || CODE=$?
cx_info "codex exit $CODE · $(cx_tokens "$LOG")"
echo "answer: $OUT"
echo "--- CODEX ---"
cat "$OUT" 2>/dev/null || { echo "(empty)"; tail -5 "$LOG.err" 2>/dev/null; }
exit $CODE
