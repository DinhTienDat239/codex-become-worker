#!/usr/bin/env bash
# Bring a task branch up to date with the base branch — done by the script, never by Codex
# (Codex's sandbox can't write the git dir and burns many turns trying).
#   cx sync <name>
# Merges the latest base (remote if present) into cx/<name> inside its worktree. Conflict → abort and stop.
. "$(dirname "$0")/cx-lib.sh"
NAME=${1:?usage: cx sync <name>}
cx_paths "$NAME"
[ -d "$WT" ] || cx_die "no worktree $WT"
[ -z "$(git -C "$WT" status --porcelain --untracked-files=no)" ] || cx_die "worktree has uncommitted changes"
SRC=$CX_BASE_BRANCH
if git -C "$CX_ROOT" remote get-url "$CX_REMOTE" >/dev/null 2>&1; then
  git -C "$CX_ROOT" fetch -q "$CX_REMOTE" "$CX_BASE_BRANCH" && SRC="$CX_REMOTE/$CX_BASE_BRANCH"
fi
if ! git -C "$WT" merge -q --no-edit "$SRC"; then
  git -C "$WT" merge --abort
  cx_die "merging $SRC into $BRANCH conflicts — resolve by hand or restart the task on the new base"
fi
cx_info "$BRANCH now includes $SRC ($(git -C "$WT" rev-parse --short HEAD)). QA still compares against the original base."
