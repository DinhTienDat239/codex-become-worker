#!/usr/bin/env bash
# Ship a finished task — no AI involved:
#   QA verdict check → main checkout on base branch & clean → fast-forward → merge --no-ff cx/<name>
#   → CX_SHIP_PRECHECK (undo merge if it fails) → push → CX_SHIP_CMD (deploy) → health check (SHA)
#   → CX_POST_SHIP_CMD (warn only) → clean worktree.
#
#   cx ship <name> [--no-clean] [--dry-run] [--verify|--no-verify]
# With CX_AUTO_VERIFY=1 (profile default) and CX_VERIFY_URL set, Codex then checks the deployed build (cx task verify).
# Stops at the first anomaly (dirty checkout, conflict, QA FAIL, precheck/deploy error) — never improvises.
# WARN verdict needs CX_ACCEPT_WARN=1 (the orchestrator read the warnings and accepts them).
. "$(dirname "$0")/cx-lib.sh"

NAME=${1:?usage: cx ship <name> [--no-clean] [--dry-run] [--verify|--no-verify]}
shift
CLEAN=1; DRY=0; VERIFY=$CX_AUTO_VERIFY
for a in "$@"; do case "$a" in --no-clean) CLEAN=0 ;; --dry-run) DRY=1 ;; --no-verify) VERIFY=0 ;; --verify) VERIFY=1 ;; *) cx_die "unknown option $a" ;; esac; done
cx_paths "$NAME"
cd "$CX_ROOT"

V=$(cx_verdict "$NAME")
case "$V" in
  PASS) ;;
  WARN) [ "${CX_ACCEPT_WARN:-0}" = 1 ] || cx_die "QA = WARN: read $RUN/qa.md, then re-run with CX_ACCEPT_WARN=1" ;;
  *) cx_die "QA = ${V:-missing} — shipping refused" ;;
esac
git show-ref -q "refs/heads/$BRANCH" || cx_die "branch $BRANCH not found"
CUR=$(git rev-parse --abbrev-ref HEAD)
[ "$CUR" = "$CX_BASE_BRANCH" ] || cx_die "main checkout is on '$CUR', must be on '$CX_BASE_BRANCH'"
[ -z "$(git status --porcelain --untracked-files=no)" ] || { git status --short --untracked-files=no; cx_die "main checkout has uncommitted changes — stopping"; }

HAS_REMOTE=0; git remote get-url "$CX_REMOTE" >/dev/null 2>&1 && HAS_REMOTE=1
if [ $DRY = 1 ]; then
  echo "[dry-run] QA $V · would merge $BRANCH ($(git rev-list --count "$CX_BASE_BRANCH..$BRANCH") commit(s)) into $CX_BASE_BRANCH"
  [ -n "$CX_SHIP_PRECHECK" ] && echo "[dry-run] precheck: $CX_SHIP_PRECHECK"
  [ "$CX_SHIP_PUSH" = 1 ] && [ $HAS_REMOTE = 1 ] && echo "[dry-run] push $CX_REMOTE $CX_BASE_BRANCH"
  [ -n "$CX_SHIP_CMD" ] && echo "[dry-run] ship: $CX_SHIP_CMD"
  [ -n "$CX_HEALTH_URL" ] && echo "[dry-run] health: $CX_HEALTH_URL must contain the new SHA"
  [ -n "$CX_POST_SHIP_CMD" ] && echo "[dry-run] post-ship: $CX_POST_SHIP_CMD"
  exit 0
fi

if [ $HAS_REMOTE = 1 ]; then
  git fetch -q "$CX_REMOTE" "$CX_BASE_BRANCH" && git merge -q --ff-only "$CX_REMOTE/$CX_BASE_BRANCH" \
    || cx_die "cannot fast-forward $CX_BASE_BRANCH to $CX_REMOTE/$CX_BASE_BRANCH — stopping"
fi
PREV=$(git rev-parse HEAD)
if ! git merge --no-ff -q -m "merge($NAME): $(git log -1 --format=%s "$BRANCH" | cut -c1-80)" "$BRANCH"; then
  git merge --abort; cx_die "merge of $BRANCH conflicts — resolve by hand (or re-run the task on a fresh base)"
fi
if [ -n "$CX_SHIP_PRECHECK" ] && ! bash -c "$CX_SHIP_PRECHECK"; then
  git reset -q --hard "$PREV"; cx_die "CX_SHIP_PRECHECK failed — merge undone"
fi
SHA=$(git rev-parse HEAD)
if [ "$CX_SHIP_PUSH" = 1 ] && [ $HAS_REMOTE = 1 ]; then
  git push -q "$CX_REMOTE" "$CX_BASE_BRANCH" || cx_die "push failed (merge kept locally at $SHA)"
fi
if [ -n "$CX_SHIP_CMD" ]; then
  bash -c "$CX_SHIP_CMD" || cx_die "CX_SHIP_CMD failed — check the deploy log; not retrying another way"
fi
if [ -n "$CX_HEALTH_URL" ]; then
  waited=0; ok=0
  while [ $waited -le "$CX_HEALTH_WAIT" ]; do
    curl -fsS -m 20 "$CX_HEALTH_URL" 2>/dev/null | grep -q "${SHA:0:7}" && { ok=1; break; }
    sleep 10; waited=$((waited + 10))
  done
  [ $ok = 1 ] || cx_die "$CX_HEALTH_URL does not report $SHA after ${CX_HEALTH_WAIT}s"
  cx_info "health OK: $CX_HEALTH_URL reports ${SHA:0:7}"
fi
if [ -n "$CX_POST_SHIP_CMD" ]; then
  SHA=$SHA NAME=$NAME bash -c "$CX_POST_SHIP_CMD" || cx_warn "CX_POST_SHIP_CMD failed — run it by hand: $CX_POST_SHIP_CMD"
fi
echo "$SHA" > "$RUN/shipped"
[ $CLEAN = 1 ] && bash "$CX_BIN_DIR/cx-clean.sh" "$NAME"
echo "SHIPPED $NAME · $SHA${CX_VERIFY_URL:+ · $CX_VERIFY_URL}"
if [ "$VERIFY" = 1 ] && [ -n "$CX_VERIFY_URL" ]; then
  cx_info "post-deploy verification by Codex → $CX_RUNS/$NAME-verify/verify/report.md"
  { echo "Verify the deployed build $SHA on $CX_VERIFY_URL for task '$NAME'."
    echo "Acceptance criteria come from the brief/plan and the worker report below."
    echo; echo "### Plan / brief"; cat "$RUN/plan.md" 2>/dev/null
    echo; echo "### Worker report"; cat "$RUN/report.md" 2>/dev/null; } \
    | bash "$CX_BIN_DIR/cx-task.sh" verify - "$NAME-verify" > "$RUN/verify.log" 2>&1 \
    || cx_warn "verification run failed — see $RUN/verify.log"
  head -3 "$CX_RUNS/$NAME-verify/verify/report.md" 2>/dev/null || true
fi
