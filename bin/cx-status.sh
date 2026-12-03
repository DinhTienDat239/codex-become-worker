#!/usr/bin/env bash
# One line per task: QA verdict, commits ahead of base, worktree, shipped SHA, report headline.
#   cx status
. "$(dirname "$0")/cx-lib.sh"
cd "$CX_ROOT"
echo "$(cx_profile_summary)"
q=$(cx_quota_left || true); if [ -n "$q" ]; then echo "codex quota: ${q#* } · CX_MIN_QUOTA=$CX_MIN_QUOTA%"; else echo "codex quota: unknown (no recent non-ephemeral Codex session) · CX_MIN_QUOTA=$CX_MIN_QUOTA%"; fi
[ -d "$CX_RUNS" ] || { echo "(no runs yet)"; exit 0; }
printf '%-24s %-6s %-6s %-9s %-10s %-10s %s\n' TASK QA AHEAD WORKTREE TOKENS SHIPPED REPORT
for d in "$CX_RUNS"/*/; do
  [ -d "$d" ] || continue
  n=$(basename "$d"); cx_paths "$n"
  v=$(cx_verdict "$n"); v=${v:--}
  ahead=-; git show-ref -q "refs/heads/$BRANCH" && ahead=$(git rev-list --count "$CX_BASE_BRANCH..$BRANCH" 2>/dev/null || echo ?)
  wt=no; [ -d "$WT" ] && wt=yes
  sh=-; [ -f "$RUN/shipped" ] && sh=$(cut -c1-8 "$RUN/shipped")
  rep=$(grep -hm1 -E '^## Result' "$RUN/report.md" "$RUN/answer.md" "$RUN/verify/report.md" 2>/dev/null | head -1 | sed 's/.*## Result:* *//' || true)
  [ -f "$RUN/handoff.md" ] && rep="HANDOFF → $RUN/handoff.md"
  tk=$(cx_task_tokens "$n"); tk=$(awk -v t="$tk" 'BEGIN{ if (t>=1e6) printf "%.1fM", t/1e6; else if (t>=1e3) printf "%dk", t/1e3; else print t }')
  printf '%-24s %-6s %-6s %-9s %-10s %-10s %s\n' "$n" "$v" "$ahead" "$wt" "$tk" "$sh" "${rep:--}"
done
