#!/usr/bin/env bash
# Remove a task's worktree and branch (after shipping, or to abandon it).
#   cx clean <name> [--force] [--purge]
#   --force  delete the branch even if not merged into the base branch
#   --purge  also delete .codex-worker/runs/<name> (reports are kept by default)
. "$(dirname "$0")/cx-lib.sh"

NAME=${1:?usage: cx clean <name> [--force] [--purge]}
shift
FORCE=0; PURGE=0
for a in "$@"; do case "$a" in --force) FORCE=1 ;; --purge) PURGE=1 ;; *) cx_die "unknown option $a" ;; esac; done
cx_paths "$NAME"
if [ -d "$WT" ]; then
  # Shared dirs are links: unlink first so we never recurse into the main checkout's copy.
  for d in $CX_SHARE_DIRS; do
    if [ -L "$WT/$d" ]; then rm "$WT/$d"
    elif cx_is_windows && [ -d "$WT/$d" ]; then cmd.exe //c rmdir "$(cygpath -w "$WT/$d")" 2>/dev/null || true
    fi
  done
  git -C "$CX_ROOT" worktree remove --force "$WT"
fi
git -C "$CX_ROOT" worktree prune
if git -C "$CX_ROOT" show-ref -q "refs/heads/$BRANCH"; then
  if [ $FORCE = 1 ]; then git -C "$CX_ROOT" branch -q -D "$BRANCH"
  elif ! git -C "$CX_ROOT" merge-base --is-ancestor "$BRANCH" "$CX_BASE_BRANCH"; then
    cx_die "branch $BRANCH is not merged into $CX_BASE_BRANCH — use --force to drop it"
  else git -C "$CX_ROOT" branch -q -D "$BRANCH"
  fi
fi
[ $PURGE = 1 ] && rm -rf "$RUN"
cx_info "cleaned $NAME"
