#!/usr/bin/env bash
# Run Codex on a PLAN in its own git worktree, commit the result, run QA, and retry on QA failure.
#
#   cx run <plan.md> <name> [base-ref]
#
# The plan must start with front matter listing the files Codex may touch:
#   ---
#   allowed:
#     - src/billing/**
#   tests:            # optional: related tests for CX_QA_TEST_RELATED
#     - src/billing/invoice.test.ts
#   ---
#   # Title of the change
#   ...
#
# Output (all under .codex-worker/):
#   worktrees/<name>          worktree on branch cx/<name>   (CX_BRANCH_PREFIX)
#   runs/<name>/report.md     Codex's final report (the only thing the orchestrator needs to read)
#   runs/<name>/qa.md         QA verdict (PASS | WARN | FAIL) + details
#   runs/<name>/codex*.jsonl  raw logs (don't read unless debugging)
# Exit code: 0 = QA PASS/WARN, 1 = QA FAIL, other = setup/codex error.
# Env: CX_SKIP_QA=1, CX_RETRY, CX_RETRY_ON_WARN, CX_MODE (implement|fix; set by `cx task fix`).
. "$(dirname "$0")/cx-lib.sh"

PLAN=${1:?usage: cx run <plan.md> <name> [base-ref]}
NAME=${2:?usage: cx run <plan.md> <name> [base-ref]}
BASE=${3:-$CX_BASE_BRANCH}
MODE=${CX_MODE:-implement}
[ -f "$PLAN" ] || cx_die "plan not found: $PLAN"
cx_plan_has_scope "$PLAN" || cx_die "plan has no front matter 'allowed:' list (see templates/plan.md) — not running Codex"
PLAN_ABS=$(cd "$(dirname "$PLAN")" && pwd)/$(basename "$PLAN")

cx_worktree "$NAME" "$BASE"
[ "$PLAN_ABS" = "$RUN/plan.md" ] || cp "$PLAN_ABS" "$RUN/plan.md"
cd "$CX_ROOT"

run_codex() {  # run_codex <attempt> <extra prompt text>
  local attempt=$1 extra=$2 log="$RUN/codex.$1.jsonl" sid="" code
  [ "$CX_RESUME" = 1 ] && [ -n "$extra" ] && sid=$(cat "$RUN/session" 2>/dev/null || true)
  set +e
  if [ -n "$sid" ]; then
    # Same Codex session: it already knows the code it explored — send only the follow-up.
    cx_info "Codex $CX_MODEL ($CX_EFFORT) attempt $attempt — resuming session $sid"
    printf '## Follow-up (attempt %s)\n%s\n\nKeep the token-economy rules: targeted tests only, capped output. End with the final report format.\n' "$attempt" "$extra" \
      | CX_KEEP_SESSION=1 CX_RESUME_ID=$sid cx_codex_exec "$WT" workspace-write "$RUN/report.md" "$log"
    code=$?
    if [ $code -ne 0 ] && [ ! -s "$RUN/report.md" ] && ! cx_is_quota "$(cx_codex_failure "$log" "$code" "$RUN/report.md")"; then
      cx_warn "resume failed (exit $code) — starting a fresh session"; sid=""
    fi
  fi
  if [ -z "$sid" ]; then
    cx_info "Codex $CX_MODEL ($CX_EFFORT, profile $CX_USAGE_PROFILE) attempt $attempt in $WT (branch $BRANCH)"
    { cx_rules "$MODE"; echo; echo "## Plan ($RUN/plan.md)"; echo; cat "$RUN/plan.md"; if [ -n "$extra" ]; then printf '\n## Follow-up for this attempt\n%s\n' "$extra"; fi; } \
      | CX_KEEP_SESSION=$CX_RESUME cx_codex_exec "$WT" workspace-write "$RUN/report.md" "$log"
    code=$?
    sid=$(cx_thread_id "$log"); [ -n "$sid" ] && echo "$sid" > "$RUN/session"
  fi
  set -e
  cx_ledger "$RUN" "implement-$attempt" "$log"
  cx_info "codex exit $code · $(cx_tokens "$log")"
  [ -s "$log.err" ] && grep -viE 'rmcp|unrecognized configuration|is ignored' "$log.err" | tail -5 >&2 || true
  local q; q=$(cx_quota_left || true); [ -n "$q" ] && cx_info "Codex quota: ${q#* }"
  STOP_REASON=$(cx_codex_failure "$log" "$code" "$RUN/report.md")
  STOP_LOG=$log
  if [ -n "$STOP_REASON" ]; then cx_wip_commit "$STOP_REASON"; return $code; fi
  # Commit on the worker's behalf (title = first "# " heading of the plan).
  if [ -n "$(git -C "$WT" status --porcelain)" ]; then
    local title
    title=$(grep -m1 '^# ' "$RUN/plan.md" | sed 's/^# *//' | cut -c1-90)
    git -C "$WT" add -A
    git -C "$WT" commit -q -m "cx($NAME): ${title:-plan} (attempt $attempt)" -m "Codex $CX_MODEL ($CX_EFFORT), profile $CX_USAGE_PROFILE."
  fi
  return $code
}

run_qa() {
  [ "${CX_SKIP_QA:-0}" = 1 ] && { cx_info "QA skipped (CX_SKIP_QA=1)"; return 0; }
  local lock="$CX_RUNS/.qa.lock" rc=0
  if [ "$CX_QA_PARALLEL" != 1 ]; then
    # QA is serialized by default (typecheck + full test suite on several worktrees at once can exhaust RAM).
    if [ -d "$lock" ] && [ -n "$(find "$lock" -maxdepth 0 -mmin +120 2>/dev/null)" ]; then rm -rf "$lock"; fi
    until mkdir "$lock" 2>/dev/null; do echo "waiting for QA of $(cat "$lock/owner" 2>/dev/null)…"; sleep 15; done
    echo "$NAME" > "$lock/owner"
  fi
  bash "$CX_BIN_DIR/cx-qa.sh" "$NAME" || rc=$?
  [ "$CX_QA_PARALLEL" != 1 ] && rm -rf "$lock"
  return $rc
}

# Codex stopped without finishing (quota/rate limit, timeout, crash) → keep the work, run QA without AI review
# so the handoff shows the real state, then hand over to the orchestrator (exit 75).
handoff_if_stopped() {
  [ -n "$STOP_REASON" ] || return 0
  CX_AI_REVIEW=0 run_qa || true
  cx_handoff "$STOP_REASON" "$STOP_LOG"
}
preflight() {
  if cx_quota_low; then
    STOP_REASON="quota below CX_MIN_QUOTA=$CX_MIN_QUOTA% ($(cx_quota_left)) — Codex not started"; STOP_LOG=""
    handoff_if_stopped
  fi
}

rm -f "$RUN/handoff.md"
STOP_REASON=""; STOP_LOG=""
PREV=$(grep -c '	implement-' "$RUN/tokens.tsv" 2>/dev/null || true)
ATTEMPT=$(( ${PREV:-0} + 1 ))   # follow-ups on the same task keep counting
TRIES=0
CODE=0
preflight
run_codex "$ATTEMPT" "${CX_FOLLOWUP:-}" || CODE=$?
handoff_if_stopped
QA=0; run_qa || QA=$?
V=$(cx_verdict "$NAME")
while [ "$V" = FAIL ] && [ "$TRIES" -lt "$CX_RETRY" ]; do
  if cx_over_budget "$NAME"; then cx_warn "task budget CX_TASK_BUDGET=$CX_TASK_BUDGET exceeded ($(cx_task_tokens "$NAME")) — no more retries"; break; fi
  preflight
  ATTEMPT=$((ATTEMPT + 1)); TRIES=$((TRIES + 1))
  cx_info "QA FAIL → Codex retry $TRIES/$CX_RETRY"
  run_codex "$ATTEMPT" "Automated QA FAILED. Fix every blocking item below at the root cause (never loosen/skip tests or silence linters), re-run the checks, update your report.

$(head -c 12000 "$RUN/qa.md")" || CODE=$?
  handoff_if_stopped
  QA=0; run_qa || QA=$?
  V=$(cx_verdict "$NAME")
done
if [ "$V" = WARN ] && [ "$CX_RETRY_ON_WARN" = 1 ] && ! cx_over_budget "$NAME" && ! cx_quota_low; then
  ATTEMPT=$((ATTEMPT + 1))
  cx_info "QA WARN → Codex reviews each warning"
  run_codex "$ATTEMPT" "Automated QA returned WARN. Go through every warning and AI-review remark: fix real problems; for false alarms explain why under 'Open questions / risks'.

$(head -c 12000 "$RUN/qa.md")" || CODE=$?
  handoff_if_stopped
  QA=0; run_qa || QA=$?
  V=$(cx_verdict "$NAME")
fi

echo
echo "=== $NAME: QA ${V:-not run} · branch $BRANCH ==="
git -C "$WT" log --oneline "$(cat "$RUN/base")..HEAD" || true
echo "report: $RUN/report.md"
echo "qa:     $RUN/qa.md"
cx_task_tokens_line "$NAME"
echo "--- REPORT ---"
cat "$RUN/report.md" 2>/dev/null || echo "(empty — see $RUN/codex.$ATTEMPT.jsonl.err)"
[ "$QA" -ne 0 ] && exit 1
exit $CODE
