#!/usr/bin/env bash
# Hand Codex a task from a BRIEF (plain words) instead of a plan.
#
#   cx task ask    <brief.md|-> <name>   read-only investigation / question → runs/<name>/answer.md
#   cx task plan   <brief.md|-> <name>   read-only: planner model writes a file:line plan → runs/<name>/plan.md
#   cx task fix    <brief.md|-> <name>   plan (if needed) → implement in worktree cx/<name> → commit → QA → retry
#                                        re-run with the same name = follow-up (resumes the Codex session)
#   cx task verify <brief.md|-> <name>   post-deploy check against CX_VERIFY_URL → runs/<name>/verify/report.md
#   brief "-" reads stdin.
#
# fix + brief WITH `allowed:` front matter → it is a plan: implement directly (cheap model).
# fix + plain brief → profiles that require a plan (balanced, claude-high) refuse: the orchestrator writes the plan.
#   claude-low: two phases — the planner model (CX_PLAN_MODEL, read-only) writes a file:line plan, then the cheap
#   implementer (CX_MODEL) does it. Exploring once with a strong model is cheaper than a cheap model wandering.
. "$(dirname "$0")/cx-lib.sh"

MODE=${1:?usage: cx task ask|plan|fix|verify <brief.md|-> <name>}
BRIEF_IN=${2:?missing brief (file or -)}
NAME=${3:?missing name}
case "$MODE" in ask|plan|fix|verify) ;; *) cx_die "mode must be ask, plan, fix or verify" ;; esac
cx_paths "$NAME"
mkdir -p "$RUN"
BRIEF="$RUN/brief.$MODE.md"
if [ "$BRIEF_IN" = - ]; then cat > "$BRIEF"; else cp "$BRIEF_IN" "$BRIEF"; fi
[ -s "$BRIEF" ] || cx_die "empty brief"
cd "$CX_ROOT"
rm -f "$RUN/handoff.md"
if cx_quota_low; then
  [ "$MODE" = fix ] && cx_handoff "quota below CX_MIN_QUOTA=$CX_MIN_QUOTA% ($(cx_quota_left)) — Codex not started"
  echo "Codex quota below CX_MIN_QUOTA=$CX_MIN_QUOTA% ($(cx_quota_left)) — not starting $MODE. Claude: do it yourself." >&2; exit "$CX_HANDOFF_EXIT"
fi

make_plan() {  # planner run in the task worktree (read-only) → $RUN/plan.md; falls back to a wrapped brief
  cx_worktree "$NAME"
  local log="$RUN/codex.plan.jsonl" out="$RUN/plan.draft.md" code=0
  cx_info "Planner $CX_PLAN_MODEL ($CX_PLAN_EFFORT) writing the plan…"
  {
    cx_rules plan
    echo; echo "Scope the implementer may use at most (narrow it down): $CX_ALLOWED_DEFAULT"
    echo; echo "## Task from the human"; cat "$BRIEF"
  } | ( CX_MODEL=$CX_PLAN_MODEL CX_EFFORT=$CX_PLAN_EFFORT; cx_codex_exec "$WT" read-only "$out" "$log" 0; rc=$?; cx_ledger "$RUN" plan "$log"; exit $rc ) || code=$?
  cx_info "planner exit $code · $(cx_tokens "$log")"
  local why; why=$(cx_codex_failure "$log" "$code" "$out")
  cx_is_quota "$why" && cx_handoff "$why (during planning)" "$log"
  # Strip anything before the front matter (models sometimes add a preface or a code fence).
  if [ -s "$out" ]; then awk 'f || /^---[ \t]*$/ {f=1; print}' "$out" | sed '/^```/d' > "$out.clean"; fi
  if [ -s "$out.clean" ] && cx_plan_has_scope "$out.clean"; then
    { cat "$out.clean"; echo; echo "## Brief from the human (verbatim)"; cat "$BRIEF"; } > "$RUN/plan.md"
    cx_info "plan: $RUN/plan.md ($(cx_fm_list "$RUN/plan.md" allowed | wc -l | tr -d ' ') allowed entries)"
    return 0
  fi
  cx_warn "planner output had no allowed: front matter — falling back to CX_ALLOWED_DEFAULT; implementer plans itself"
  wrap_brief
  return 1
}
wrap_brief() {
  {
    echo "---"; echo "allowed:"
    for g in $CX_ALLOWED_DEFAULT; do echo "  - $g"; done
    echo "---"; echo
    echo "# $(grep -m1 -v '^[[:space:]]*$' "$BRIEF" | sed 's/^#* *//' | cut -c1-80)"
    echo; echo "## Brief from the human (verbatim)"; cat "$BRIEF"
  } > "$RUN/plan.md"
}

if [ "$MODE" = plan ]; then
  make_plan || true
  cat "$RUN/plan.md"
  exit 0
fi

if [ "$MODE" = fix ]; then
  if cx_plan_has_scope "$BRIEF"; then
    CX_MODE=implement exec bash "$CX_BIN_DIR/cx-worker.sh" "$BRIEF" "$NAME"
  fi
  if [ -d "$WT" ] && [ -f "$RUN/plan.md" ] && [ -f "$RUN/base" ]; then
    # Follow-up on an existing task: same scope, new brief passed as a follow-up (resumes the session).
    CX_MODE=implement CX_FOLLOWUP="$(cat "$BRIEF")" exec bash "$CX_BIN_DIR/cx-worker.sh" "$RUN/plan.md" "$NAME"
  fi
  if [ "$CX_REQUIRE_PLAN" = 1 ]; then
    cx_die "profile '$CX_USAGE_PROFILE' requires a plan with an 'allowed:' list (templates/plan.md). Write one and use: cx run <plan.md> $NAME — or let Codex draft it: cx plan <brief> $NAME"
  fi
  if [ "${CX_PLAN_FIRST:-1}" = 1 ] && make_plan; then
    CX_MODE=implement exec bash "$CX_BIN_DIR/cx-worker.sh" "$RUN/plan.md" "$NAME"
  fi
  [ -f "$RUN/plan.md" ] || wrap_brief
  CX_MODE=fix exec bash "$CX_BIN_DIR/cx-worker.sh" "$RUN/plan.md" "$NAME"
fi

# ask / verify: no worktree; codex runs read-only on the main checkout, or writes only into the verify dir.
if [ "$MODE" = ask ]; then
  DIR=$CX_ROOT; SANDBOX=read-only; NET=0; OUT="$RUN/answer.md"
else
  DIR="$RUN/verify"; mkdir -p "$DIR"; SANDBOX=workspace-write; NET=1; OUT="$DIR/report.md"
fi
LOG="$RUN/codex.$MODE.jsonl"
cx_info "Codex $CX_MODEL ($CX_EFFORT) mode ${MODE}…"
CODE=0
{
  cx_rules "$MODE"
  echo
  echo "Project root (read it as needed): $CX_ROOT"
  echo; echo "## Task from the human"; cat "$BRIEF"
} | cx_codex_exec "$DIR" "$SANDBOX" "$OUT" "$LOG" "$NET" || CODE=$?
cx_ledger "$RUN" "$MODE" "$LOG"
WHY=$(cx_codex_failure "$LOG" "$CODE" "$OUT")
if cx_is_quota "$WHY"; then echo "Codex stopped: $WHY — Claude: do this $MODE yourself." >&2; exit "$CX_HANDOFF_EXIT"; fi
cx_info "codex exit $CODE · $(cx_tokens "$LOG")"
echo "answer: $OUT"
echo "--- CODEX ---"
cat "$OUT" 2>/dev/null || { echo "(empty)"; tail -5 "$LOG.err" 2>/dev/null; }
exit $CODE
