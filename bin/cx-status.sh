#!/usr/bin/env bash
# One line per task: QA verdict, commits ahead of base, worktree, shipped SHA, report headline.
#   cx status
. "$(dirname "$0")/cx-lib.sh"
cd "$CX_ROOT"
echo "$(cx_profile_summary)"
[ -d "$CX_RUNS" ] || { echo "(no runs yet)"; exit 0; }
printf '%-24s %-6s %-8s %-9s %-10s %s\n' TASK QA AHEAD WORKTREE SHIPPED REPORT
for d in "$CX_RUNS"/*/; do
  [ -d "$d" ] || continue
  n=$(basename "$d"); cx_paths "$n"
  v=$(cx_verdict "$n"); v=${v:--}
  ahead=-; git show-ref -q "refs/heads/$BRANCH" && ahead=$(git rev-list --count "$CX_BASE_BRANCH..$BRANCH" 2>/dev/null || echo ?)
  wt=no; [ -d "$WT" ] && wt=yes
  sh=-; [ -f "$RUN/shipped" ] && sh=$(cut -c1-8 "$RUN/shipped")
  rep=$(grep -hm1 -E '^## Result' "$RUN/report.md" "$RUN/answer.md" "$RUN/verify/report.md" 2>/dev/null | head -1 | sed 's/.*## Result:* *//' || true)
  printf '%-24s %-6s %-8s %-9s %-10s %s\n' "$n" "$v" "$ahead" "$wt" "$sh" "${rep:--}"
done
