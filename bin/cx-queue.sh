#!/usr/bin/env bash
# Run several tasks through Codex without spending orchestrator (Claude) usage.
#
#   cx queue [-j N] [--dry-run] <name>=<brief-or-plan.md> [<name>=ship] ...
#
#   <name>=<file>  file with `allowed:` front matter = plan (cx run); otherwise a brief (cx task fix)
#   <name>=ship    ship a task that already finished earlier
#
# CX_AUTO_SHIP=1 (profile claude-low): strictly sequential — each task builds on the base branch after the
#   previous one shipped: fix → QA (+ automatic retries) → ship → verify → next. Stops the queue at the first failure.
# CX_AUTO_SHIP=0 (balanced / claude-high): runs the tasks (-j N in parallel, default 1) and stops at
#   "ready for review"; the orchestrator reviews each diff and runs `cx ship <name>` itself.
# Summary: .codex-worker/runs/queue.md
. "$(dirname "$0")/cx-lib.sh"

JOBS=1; DRY=0; ITEMS=()
while [ $# -gt 0 ]; do
  case "$1" in
    -j) JOBS=${2:?-j needs a number}; shift 2 ;;
    -j*) JOBS=${1#-j}; shift ;;
    --dry-run) DRY=1; shift ;;
    *=*) ITEMS+=("$1"); shift ;;
    *) cx_die "bad item '$1' (expected name=file or name=ship)" ;;
  esac
done
[ ${#ITEMS[@]} -gt 0 ] || cx_die "usage: cx queue [-j N] [--dry-run] name=brief.md [name=ship] ..."
cd "$CX_ROOT"
mkdir -p "$CX_RUNS"
SUM="$CX_RUNS/queue.md"
note() { echo "- $(date '+%Y-%m-%d %H:%M') $*" | tee -a "$SUM"; }
queue_tokens() { local s=0 it; for it in "${ITEMS[@]}"; do s=$((s + $(cx_task_tokens "${it%%=*}"))); done; echo $s; }
over_queue_budget() { [ "$CX_QUEUE_BUDGET" -gt 0 ] 2>/dev/null && [ "$(queue_tokens)" -gt "$CX_QUEUE_BUDGET" ]; }
handed_off() { local it; for it in "${ITEMS[@]}"; do [ -f "$CX_RUNS/${it%%=*}/handoff.md" ] && echo "${it%%=*}"; done; return 0; }
takeover() { local n; for n in $(handed_off); do note "$n: Codex stopped — Claude tiếp quản: đọc $CX_RUNS/$n/handoff.md"; done; }

kind_of() {  # kind_of <file-or-ship>
  if [ "$1" = ship ]; then echo ship
  elif [ ! -f "$1" ]; then echo missing
  elif cx_plan_has_scope "$1"; then echo plan
  else echo brief; fi
}
run_one() {  # run_one <name> <file>; logs to runs/<name>/queue.log
  local name=$1 file=$2 kind
  kind=$(kind_of "$file")
  mkdir -p "$CX_RUNS/$name"
  case "$kind" in
    plan)  bash "$CX_BIN_DIR/cx-worker.sh" "$file" "$name" ;;
    brief) bash "$CX_BIN_DIR/cx-task.sh" fix "$file" "$name" ;;
    *) return 0 ;;
  esac > "$CX_RUNS/$name/queue.log" 2>&1
}

# Validate everything up front (cheap) so a typo doesn't stop the queue after an hour.
for it in "${ITEMS[@]}"; do
  n=${it%%=*}; f=${it#*=}; cx_check_name "$n"
  k=$(kind_of "$f")
  [ "$k" = missing ] && cx_die "$n: file not found: $f"
  [ "$k" = brief ] && [ "$CX_REQUIRE_PLAN" = 1 ] && cx_die "$n: profile $CX_USAGE_PROFILE needs plans with allowed:, '$f' is a plain brief"
done

if [ $DRY = 1 ]; then
  echo "[dry-run] $(cx_profile_summary)"
  for it in "${ITEMS[@]}"; do
    n=${it%%=*}; f=${it#*=}; k=$(kind_of "$f")
    case "$k" in
      plan)  echo "[dry-run] $n: cx run $f $n  → worktree $CX_WORKTREES/$n, branch $CX_BRANCH_PREFIX$n, QA, up to $CX_RETRY retr(y/ies)" ;;
      brief) echo "[dry-run] $n: cx task fix $f $n  → Codex plans + implements, QA, up to $CX_RETRY retr(y/ies)" ;;
      ship)  echo "[dry-run] $n: ship only" ;;
    esac
    if [ "$CX_AUTO_SHIP" = 1 ]; then
      echo "[dry-run] $n: then cx ship $n (merge into $CX_BASE_BRANCH${CX_SHIP_CMD:+, deploy: $CX_SHIP_CMD})$([ "$CX_AUTO_VERIFY" = 1 ] && [ -n "$CX_VERIFY_URL" ] && echo ", verify on $CX_VERIFY_URL")"
    elif [ "$k" != ship ]; then
      echo "[dry-run] $n: then stop for orchestrator review (cx ship $n when approved)"
    else
      echo "[dry-run] $n: cx ship $n"
    fi
  done
  exit 0
fi

for it in "${ITEMS[@]}"; do [ "${it#*=}" = ship ] || rm -f "$CX_RUNS/${it%%=*}/handoff.md"; done   # stale handoffs from earlier runs
echo "# Codex queue — $(date '+%Y-%m-%d %H:%M') — $(cx_profile_summary)" >> "$SUM"

if [ "$CX_AUTO_SHIP" = 1 ]; then
  for it in "${ITEMS[@]}"; do
    n=${it%%=*}; f=${it#*=}
    if [ "$f" != ship ]; then
      if cx_quota_low; then note "Codex quota below CX_MIN_QUOTA=$CX_MIN_QUOTA% ($(cx_quota_left)) — QUEUE STOPPED before $n. Claude tiếp quản the remaining tasks."; exit "$CX_HANDOFF_EXIT"; fi
      note "$n: Codex starts ($f)"; rc=0; run_one "$n" "$f" || rc=$?
      if [ $rc = "$CX_HANDOFF_EXIT" ] || [ -n "$(handed_off)" ]; then takeover; note "QUEUE STOPPED — no new Codex runs."; exit "$CX_HANDOFF_EXIT"; fi
    fi
    V=$(cx_verdict "$n")
    case "$V" in PASS|WARN) ;; *) note "$n: QA ${V:-missing} after retries — QUEUE STOPPED. See $CX_RUNS/$n/qa.md"; exit 1 ;; esac
    note "$n: QA $V → ship"
    if ! CX_ACCEPT_WARN=1 bash "$CX_BIN_DIR/cx-ship.sh" "$n" > "$CX_RUNS/$n/ship.log" 2>&1; then
      note "$n: ship FAILED — QUEUE STOPPED. $(tail -3 "$CX_RUNS/$n/ship.log" | tr '\n' ' ')"; exit 1
    fi
    note "$n: shipped $(cat "$CX_RUNS/$n/shipped" 2>/dev/null) · $(cx_task_tokens_line "$n")"
    if over_queue_budget; then note "queue budget CX_QUEUE_BUDGET=$CX_QUEUE_BUDGET reached ($(queue_tokens) tokens) — QUEUE STOPPED before the next task"; exit 1; fi
  done
  note "queue done · $(queue_tokens) tokens in+out."
  exit 0
fi

# Review mode: run in parallel (bounded), stop before shipping.
STOPPED=0
PIDS=()
for it in "${ITEMS[@]}"; do
  n=${it%%=*}; f=${it#*=}
  if [ "$f" = ship ]; then
    note "$n: shipping (pre-approved)"
    bash "$CX_BIN_DIR/cx-ship.sh" "$n" > "$CX_RUNS/$n/ship.log" 2>&1 && note "$n: shipped" || note "$n: ship FAILED — see $CX_RUNS/$n/ship.log"
    continue
  fi
  while [ "$(jobs -rp | wc -l | tr -d ' ')" -ge "$JOBS" ]; do sleep 5; done
  if over_queue_budget; then note "queue budget CX_QUEUE_BUDGET=$CX_QUEUE_BUDGET reached ($(queue_tokens) tokens) — not starting $n or later tasks"; break; fi
  if [ -n "$(handed_off)" ]; then note "a task handed off (Codex stopped) — not starting $n or later tasks"; STOPPED=1; break; fi
  if cx_quota_low; then note "Codex quota below CX_MIN_QUOTA=$CX_MIN_QUOTA% ($(cx_quota_left)) — not starting $n or later tasks"; STOPPED=1; break; fi
  note "$n: Codex starts ($f)"
  run_one "$n" "$f" &
  PIDS+=($!)
done
wait
[ -n "$(handed_off)" ] && { takeover; STOPPED=1; }
for it in "${ITEMS[@]}"; do
  n=${it%%=*}; f=${it#*=}
  [ "$f" = ship ] && continue
  if [ ! -f "$CX_RUNS/$n/qa.md" ] && [ ! -f "$CX_RUNS/$n/handoff.md" ]; then note "$n: not started — Claude tiếp quản (brief/plan: $f)"; continue; fi
  note "$n: QA $(cx_verdict "$n") · $(cx_task_tokens_line "$n") — review: $CX_RUNS/$n/report.md, $CX_RUNS/$n/qa.md, git diff $CX_BASE_BRANCH...$CX_BRANCH_PREFIX$n"
done
[ "$STOPPED" = 1 ] || note "queue done · $(queue_tokens) tokens in+out — waiting for orchestrator review (cx ship <name>)."
[ "$STOPPED" = 1 ] && { note "QUEUE STOPPED early — Claude tiếp quản tasks with a handoff and any not started."; exit "$CX_HANDOFF_EXIT"; }
exit 0
