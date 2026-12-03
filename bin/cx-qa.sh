#!/usr/bin/env bash
# Mandatory QA on a worker's branch — never trust the worker's own report.
#
#   cx qa <name>
#
# Checks: worker committed something · no leftovers · every changed file inside the plan's `allowed:` ·
# no forbidden files · no "cheating" patterns in added lines · project commands (lint / typecheck / tests) ·
# optional second-opinion review by Codex (read-only).
# Writes .codex-worker/runs/<name>/qa.md whose first line ends with PASS | WARN | FAIL.
# Exit 1 = FAIL (never ship), 0 = PASS or WARN.
. "$(dirname "$0")/cx-lib.sh"

NAME=${1:?usage: cx qa <name>}
cx_paths "$NAME"
[ -d "$WT" ] || cx_die "no worktree $WT"
PLAN="$RUN/plan.md"
[ -f "$PLAN" ] || cx_die "no plan $PLAN"
BASE=$(cat "$RUN/base" 2>/dev/null || git -C "$WT" merge-base HEAD "$CX_BASE_BRANCH")
REPORT="$RUN/qa.md"
DETAILS="$RUN/qa.details.tmp"; : > "$DETAILS"
FAILS=""; WARNS=""; PASSES=""
fail() { FAILS="$FAILS- $*"$'\n'; }
warn() { WARNS="$WARNS- $*"$'\n'; }
pass() { PASSES="$PASSES- $*"$'\n'; }

# ---------- 1. commits and leftovers ----------
COMMITS=$(git -C "$WT" log --oneline "$BASE..HEAD")
if [ -z "$COMMITS" ]; then fail "worker committed nothing on top of base ${BASE:0:7}"
else pass "commits: $(echo "$COMMITS" | wc -l | tr -d ' ')"; fi
SKIP_RE='^$'
for d in $CX_SHARE_DIRS $CX_COPY_FILES; do SKIP_RE="$SKIP_RE|^$d/?\$"; done
DIRTY=$(git -C "$WT" status --porcelain --untracked-files=all | awk '{print $NF}' | grep -Ev "$SKIP_RE" || true)
[ -n "$DIRTY" ] && fail "uncommitted leftovers: $(echo "$DIRTY" | tr '\n' ' ')"

# ---------- 2. scope ----------
ALLOWED=()
while IFS= read -r g; do [ -n "$g" ] && ALLOWED+=("$g"); done < <(cx_fm_list "$PLAN" allowed)
TESTS=()
while IFS= read -r g; do [ -n "$g" ] && TESTS+=("$g"); done < <(cx_fm_list "$PLAN" tests)
[ ${#ALLOWED[@]} -eq 0 ] && fail "plan has no 'allowed:' list — scope cannot be checked"
# shellcheck disable=SC2206
FORBID=($CX_FORBIDDEN)
# shellcheck disable=SC2206
ALWAYS=($CX_ALWAYS_ALLOWED)
CHANGED=()
SCOPE_OK=1
while IFS=$'\t' read -r st a b; do
  [ -z "$st" ] && continue
  f=${b:-$a}; CHANGED+=("$f")
  listed=0; for g in ${ALLOWED[@]+"${ALLOWED[@]}"}; do [ "$g" = "$f" ] && listed=1; done
  [ ${#ALWAYS[@]} -gt 0 ] && cx_match_any "$f" "${ALWAYS[@]}" && listed=1   # project-wide allow-list (CX_ALWAYS_ALLOWED)
  if [ ${#ALLOWED[@]} -gt 0 ] && [ $listed = 0 ] && ! cx_match_any "$f" "${ALLOWED[@]}"; then fail "outside plan scope: $st $f"; SCOPE_OK=0
  elif [ $listed = 0 ] && cx_match_any "$f" ${FORBID[@]+"${FORBID[@]}"}; then fail "forbidden file (must be listed by exact path in allowed:): $f"; SCOPE_OK=0
  fi
  [ "${st:0:1}" = D ] && [ $listed = 0 ] && { fail "deleted file not listed by exact path in allowed: $f"; SCOPE_OK=0; }
done < <(git -C "$WT" diff --name-status "$BASE..HEAD")
NFILES=${#CHANGED[@]}
[ $SCOPE_OK = 1 ] && [ "$NFILES" -gt 0 ] && pass "scope: $NFILES file(s), all inside allowed:"
if [ "$CX_MAX_FILES" -gt 0 ] 2>/dev/null && [ "$NFILES" -gt "$CX_MAX_FILES" ]; then
  warn "changed $NFILES files (> CX_MAX_FILES=$CX_MAX_FILES for profile $CX_USAGE_PROFILE) — plan may be too big"
fi

# ---------- 3. bad patterns in added lines ----------
# label|severity|ERE   (override with CX_BAD_PATTERNS in config, one per line)
DEFAULT_BAD='lint disabled|fail|eslint-disable|# *noqa|#\[allow\(|//nolint|@SuppressWarnings
type check disabled|fail|@ts-ignore|@ts-nocheck|# *type: *ignore|# *pyright: *ignore
focused/skipped test|fail|\b(it|test|describe)\.(only|skip)\(|\bx(it|describe)\(|@pytest\.mark\.skip|\bt\.Skip\(|#\[ignore\]
debugger left in|fail|\bdebugger\b|\bbreakpoint\(\)|\bpdb\.set_trace\(
expect-error|warn|@ts-expect-error
any type|warn|\bas any\b|:[[:space:]]*any\b|<any>
debug print|warn|\bconsole\.(log|debug)\(|^[[:space:]]*print\(|\bfmt\.Print(ln|f)?\(|\bdbg!\(
new TODO|warn|\b(TODO|FIXME|HACK|XXX)\b'
BAD=${CX_BAD_PATTERNS:-$DEFAULT_BAD}
ADDED="$RUN/qa.added.tmp"
git -C "$WT" diff -U0 "$BASE..HEAD" | awk '
  /^\+\+\+ b\// { f = substr($0, 7); next }
  /^@@/ { match($0, /\+[0-9]+/); ln = substr($0, RSTART + 1, RLENGTH - 1); next }
  /^\+/ && !/^\+\+\+/ { print f ":" ln ":" substr($0, 2); ln++ }
' > "$ADDED"
while IFS='|' read -r label sev re; do
  [ -z "$label" ] && continue
  hits=$(grep -E -- "$re" "$ADDED" | grep -vE '^[^:]*(\.lock|\.min\.js|\.svg):' | head -5 || true)
  [ -z "$hits" ] && continue
  while IFS= read -r h; do
    if [ "$sev" = fail ]; then fail "$label: ${h:0:160}"; else warn "$label: ${h:0:160}"; fi
  done <<< "$hits"
done <<< "$BAD"
TEST_RE=$CX_TEST_FILE_RE
REMOVED_T=$(git -C "$WT" diff -U0 "$BASE..HEAD" | TEST_RE="$TEST_RE" awk 'BEGIN{re=ENVIRON["TEST_RE"]} /^\+\+\+ b\//{t = (substr($0,7) ~ re); next} t && /^-[^-]/ && /((^|[^A-Za-z_])(it|test)\(|def test_|func Test)/ {n++} END{print n+0}')
ADDED_T=$(git -C "$WT" diff -U0 "$BASE..HEAD" | TEST_RE="$TEST_RE" awk 'BEGIN{re=ENVIRON["TEST_RE"]} /^\+\+\+ b\//{t = (substr($0,7) ~ re); next} t && /^\+[^+]/ && /((^|[^A-Za-z_])(it|test)\(|def test_|func Test)/ {n++} END{print n+0}')
[ "$REMOVED_T" -gt "$ADDED_T" ] && warn "removed more test cases ($REMOVED_T) than added ($ADDED_T) — check tests were not deleted to pass"
SRC_CHANGED=0; TEST_CHANGED=0
for f in ${CHANGED[@]+"${CHANGED[@]}"}; do
  if [[ "$f" =~ $TEST_RE ]]; then TEST_CHANGED=1; elif [[ "$f" =~ $CX_SOURCE_FILE_RE ]]; then SRC_CHANGED=1; fi
done
[ $SRC_CHANGED = 1 ] && [ $TEST_CHANGED = 0 ] && warn "source code changed but no test added/changed"

# ---------- 4. project commands ----------
step() {  # step <label> <command>
  [ -z "$2" ] && return 0
  echo "… $1"
  local out rc=0
  out=$(cd "$WT" && bash -c "$2" 2>&1) || rc=$?
  { echo "### $1"; echo "\`$2\` → exit $rc"; echo; echo '```'; echo "$out" | tail -30; echo '```'; echo; } >> "$DETAILS"
  if [ $rc = 0 ]; then pass "$1"; else fail "$1 failed (exit $rc) — see details below"; fi
}
quote_list() { local q="" x; for x in "$@"; do q="$q \"$x\""; done; echo "${q# }"; }
LINT_FILES=()
for f in ${CHANGED[@]+"${CHANGED[@]}"}; do [[ "$f" =~ $CX_LINT_FILES_RE ]] && [ -f "$WT/$f" ] && LINT_FILES+=("$f"); done
if [ -n "$CX_QA_LINT" ] && [ ${#LINT_FILES[@]} -gt 0 ]; then
  step lint "${CX_QA_LINT//@FILES@/$(quote_list "${LINT_FILES[@]}")}"
fi
step typecheck "$CX_QA_TYPECHECK"
if [ -n "$CX_QA_TEST_RELATED" ] && [ ${#TESTS[@]} -gt 0 ]; then
  step "related tests" "${CX_QA_TEST_RELATED//@PATHS@/$(quote_list "${TESTS[@]}")}"
fi
step "test suite" "$CX_QA_TEST"
i=0
while IFS= read -r cmd; do [ -z "$cmd" ] && continue; i=$((i + 1)); step "extra check $i" "$cmd"; done <<< "$CX_QA_EXTRA"
[ -z "$CX_QA_TYPECHECK$CX_QA_TEST$CX_QA_LINT$CX_QA_EXTRA" ] && warn "no QA commands configured (CX_QA_* in .codex-worker/config.sh) — only scope/pattern checks ran"

# ---------- 5. second opinion: an AI reviews the diff read-only ----------
# Engine: CX_REVIEW_CMD (any non-Codex model; gets the prompt + diff on stdin, prints the review) if set,
# else Codex (CX_REVIEW_MODEL, read-only) unless Codex quota is below CX_MIN_QUOTA.
AI=""
review_prompt() {
  echo "You are a strict code reviewer. A worker AI implemented the PLAN below in a git worktree."
  echo "Find REAL defects only: plan not followed or incomplete; logic/edge-case/error-handling bugs; security/permission holes;"
  echo "stale state or missing deps in UI code; schema/migration mismatches; tests written just to pass (weak asserts, wrong mocks)."
  echo "No style comments. One line per defect: [CRITICAL|MAJOR|MINOR] file:line — problem — fix."
  echo "If there are none, reply exactly: NO ISSUES FOUND"
  echo; echo "=== PLAN ==="; head -c 12000 "$PLAN"
}
if [ "$CX_AI_REVIEW" = 1 ] && [ -n "$COMMITS" ]; then
  rm -f "$RUN/review.md"
  if [ -n "$CX_REVIEW_CMD" ]; then
    echo "… AI review ($CX_REVIEW_CMD)"
    { review_prompt; echo; echo "=== DIFF ($BASE..HEAD) ==="; git -C "$WT" diff "$BASE..HEAD" | head -c 60000; } \
      | (cd "$WT" && timeout 900 bash -c "$CX_REVIEW_CMD") > "$RUN/review.md" 2> "$RUN/review.err" || true
  elif cx_quota_low; then
    warn "AI review skipped: Codex quota below CX_MIN_QUOTA=$CX_MIN_QUOTA% — orchestrator must review the diff itself"
  else
    echo "… AI review (Codex $CX_REVIEW_MODEL, read-only)"
    REVIEW_LOG="$RUN/review.jsonl"
    { review_prompt; echo; echo "Inspect the change with: git diff $BASE..HEAD   (read surrounding code as needed). Do not modify anything."; } \
      | ( CX_EFFORT=$CX_REVIEW_EFFORT CX_MODEL=$CX_REVIEW_MODEL; cx_codex_exec "$WT" read-only "$RUN/review.md" "$REVIEW_LOG" 0; rc=$?; cx_ledger "$RUN" review "$REVIEW_LOG"; exit $rc ) || true
  fi
  AI=$(cat "$RUN/review.md" 2>/dev/null || true)
  if cx_quota_low && [ -z "$CX_REVIEW_CMD" ]; then :
  elif [ -z "$AI" ]; then warn "AI review did not run (see $RUN/review.err or review.jsonl.err) — orchestrator must review the diff itself"
  elif grep -q '\[CRITICAL\]' <<< "$AI"; then warn "AI review reports CRITICAL issues — check each before shipping"
  elif grep -qE '\[(MAJOR|MINOR)\]' <<< "$AI"; then warn "AI review has remarks — check each"
  else pass "AI review: no issues"; fi
fi

# ---------- report ----------
section() { if [ -n "$1" ]; then printf "%s" "$1"; else echo "- (none)"; fi; }
if [ -n "$FAILS" ]; then VERDICT=FAIL; elif [ -n "$WARNS" ]; then VERDICT=WARN; else VERDICT=PASS; fi
{
  echo "# QA $NAME — $VERDICT"
  echo
  echo "base \`${BASE:0:10}\` · branch \`$BRANCH\` · profile \`$CX_USAGE_PROFILE\` · $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  echo
  echo "FAIL = never ship. WARN = orchestrator checks each item. PASS still needs a diff review unless the profile delegates it."
  echo
  echo "## Blocking"; section "$FAILS"; echo
  echo "## Warnings"; section "$WARNS"; echo
  echo "## Passed"; section "$PASSES"; echo
  echo "## AI review"; echo "${AI:-(not run)}"; echo
  echo "## Command details"; cat "$DETAILS"
} > "$REPORT"
rm -f "$DETAILS" "$ADDED"
echo "QA $NAME: $VERDICT — $REPORT"
printf '%s' "$FAILS" | sed 's/^- /  ✗ /'
printf '%s' "$WARNS" | sed 's/^- /  ! /'
[ "$VERDICT" = FAIL ] && exit 1
exit 0
