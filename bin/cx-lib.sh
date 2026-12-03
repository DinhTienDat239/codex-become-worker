# shellcheck shell=bash
# codex-become-worker — shared helpers, sourced by every cx-* script.
# Bash 3.2 compatible (macOS /bin/bash): no mapfile, no assoc arrays, guard empty arrays.
set -euo pipefail

CX_BIN_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
CX_VERSION=0.3.0

cx_die()  { echo "cx: $*" >&2; exit 2; }
cx_warn() { echo "cx: warning: $*" >&2; }
cx_info() { echo "cx: $*"; }

# ---------------------------------------------------------------------------
# Portability shims
# ---------------------------------------------------------------------------
# macOS ships no `timeout`: prefer coreutils gtimeout, else a perl alarm shim (perl is on macOS and Git Bash).
if ! command -v timeout >/dev/null 2>&1; then
  if command -v gtimeout >/dev/null 2>&1; then timeout() { gtimeout "$@"; }
  else timeout() { local s=$1; shift; perl -e 'alarm shift; exec @ARGV or die "exec: $!"' "$s" "$@"; }
  fi
fi
# Windows Git Bash: native tools (codex.exe) need Windows paths.
cx_win() { if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else printf '%s\n' "$1"; fi; }
cx_is_windows() { command -v cygpath >/dev/null 2>&1 && command -v powershell.exe >/dev/null 2>&1; }

# ---------------------------------------------------------------------------
# Paths: always the MAIN checkout, even when called from inside a worktree.
# ---------------------------------------------------------------------------
cx_main_root() {
  local common
  common=$(git rev-parse --git-common-dir 2>/dev/null) || cx_die "not inside a git repository"
  common=$(cd "$common" && pwd)
  case "$common" in
    */.git) dirname "$common" ;;
    *) git rev-parse --show-toplevel ;;  # bare/odd layouts: best effort
  esac
}
CX_ROOT=${CX_ROOT:-$(cd "$CX_BIN_DIR" && cx_main_root)}
CX_HOME=${CX_HOME:-$CX_ROOT/.codex-worker}
CX_CONFIG=${CX_CONFIG:-$CX_HOME/config.sh}

# ---------------------------------------------------------------------------
# Config: project file first (it only sets values that are still unset, so env vars win), then defaults.
# ---------------------------------------------------------------------------
# shellcheck disable=SC1090
[ -f "$CX_CONFIG" ] && . "$CX_CONFIG"

: "${CX_BASE_BRANCH:=main}"
: "${CX_REMOTE:=origin}"
: "${CX_BRANCH_PREFIX:=cx/}"
: "${CX_WORKTREES:=$CX_HOME/worktrees}"
: "${CX_RUNS:=$CX_HOME/runs}"
: "${CX_RULES_FILE:=$CX_HOME/RULES.md}"
: "${CX_LANG:=English}"
: "${CX_USAGE_PROFILE:=balanced}"
: "${CX_MODEL_STRONG:=gpt-6.2-sol}"
: "${CX_MODEL_FAST:=gpt-6-luna}"
: "${CX_LOAD_AGENTS_MD:=0}"
: "${CX_SANDBOX_NETWORK:=0}"
: "${CX_CODEX_FLAGS:=}"
: "${CX_EXTRA_WRITABLE_DIRS:=}"
: "${CX_SHARE_DIRS:=}"
: "${CX_SHARE_MODE:=auto}"
: "${CX_COPY_FILES:=}"
: "${CX_SETUP_CMD:=}"
: "${CX_ALLOWED_DEFAULT:=src/** lib/** app/** test/** tests/** docs/**}"
: "${CX_FORBIDDEN:=.codex-worker/** .github/** .env* package-lock.json yarn.lock pnpm-lock.yaml}"
: "${CX_QA_TYPECHECK:=}"
: "${CX_QA_LINT:=}"
: "${CX_LINT_FILES_RE:=\\.(ts|tsx|js|jsx|mjs|cjs|py|go|rs|rb|php|java|kt|swift|cs)$}"
: "${CX_QA_TEST_RELATED:=}"
: "${CX_QA_TEST:=}"
: "${CX_QA_EXTRA:=}"
: "${CX_TEST_FILE_RE:=(\\.|_)(test|spec)\\.[a-z]+$|(^|/)tests?/}"
: "${CX_SOURCE_FILE_RE:=\\.(ts|tsx|js|jsx|py|go|rs|rb|php|java|kt|swift|cs)$}"
: "${CX_QA_PARALLEL:=0}"
: "${CX_SHIP_PRECHECK:=}"
: "${CX_SHIP_PUSH:=1}"
: "${CX_SHIP_CMD:=}"
: "${CX_POST_SHIP_CMD:=}"
: "${CX_HEALTH_URL:=}"
: "${CX_HEALTH_WAIT:=180}"
: "${CX_VERIFY_URL:=}"
: "${CX_VERIFY_HINT:=}"
: "${CX_ALWAYS_ALLOWED:=}"          # globs allowed in every task on top of the plan (changelog, plan notes…)
: "${CX_REVIEW_CMD:=}"              # non-Codex reviewer: command reading the review prompt (with diff) on stdin
: "${CX_MIN_QUOTA:=0}"               # % of Codex quota that must be left to start a run (0 = no check)
CX_HANDOFF_EXIT=75

# Usage profile → defaults. Anything already set (config or env) wins.
cx_apply_profile() {
  local pm pe r w ai ship ver plan maxf t
  # Cost lessons from real runs: one implement run ≈ 50–90 shell commands and ~2M input tokens (mostly cached) because
  # the whole context is re-sent on every tool call. So: the cheap model implements in EVERY profile; the expensive
  # model only writes the plan (claude-low), and a file:line plan halves the exploring.
  #             planner(model effort)              retry warn ai ship ver plan maxf  time
  case "$CX_USAGE_PROFILE" in
    claude-low)  pm=$CX_MODEL_STRONG pe=high;   r=2 w=1 ai=1 ship=1 ver=1 plan=0 maxf=0  t=3600 ;;
    balanced)    pm=$CX_MODEL_STRONG pe=medium; r=2 w=0 ai=1 ship=0 ver=1 plan=1 maxf=25 t=2700 ;;
    claude-high) pm=$CX_MODEL_STRONG pe=medium; r=1 w=0 ai=0 ship=0 ver=0 plan=1 maxf=8  t=1800 ;;
    *) cx_die "unknown CX_USAGE_PROFILE '$CX_USAGE_PROFILE' (claude-low | balanced | claude-high)" ;;
  esac
  : "${CX_MODEL:=$CX_MODEL_FAST}" "${CX_EFFORT:=low}"
  : "${CX_PLAN_MODEL:=$pm}" "${CX_PLAN_EFFORT:=$pe}"
  : "${CX_REVIEW_MODEL:=$CX_MODEL_FAST}" "${CX_REVIEW_EFFORT:=low}"
  : "${CX_RETRY:=$r}" "${CX_RETRY_ON_WARN:=$w}"
  : "${CX_AI_REVIEW:=$ai}" "${CX_AUTO_SHIP:=$ship}" "${CX_AUTO_VERIFY:=$ver}" "${CX_REQUIRE_PLAN:=$plan}"
  : "${CX_MAX_FILES:=$maxf}" "${CX_TIMEOUT:=$t}"
  # Retries resume the same Codex session (keeps what it already learned) instead of re-exploring from scratch.
  : "${CX_RESUME:=1}"
  # Token budgets (input+output tokens as reported by codex, cached included; 0 = off).
  : "${CX_TASK_BUDGET:=0}" "${CX_QUEUE_BUDGET:=0}"
}
cx_apply_profile

cx_profile_summary() {
  echo "profile=$CX_USAGE_PROFILE implement=$CX_MODEL/$CX_EFFORT plan=$CX_PLAN_MODEL/$CX_PLAN_EFFORT review=$CX_REVIEW_MODEL/$CX_REVIEW_EFFORT retry=$CX_RETRY(resume=$CX_RESUME) retry_on_warn=$CX_RETRY_ON_WARN ai_review=$CX_AI_REVIEW auto_ship=$CX_AUTO_SHIP auto_verify=$CX_AUTO_VERIFY require_plan=$CX_REQUIRE_PLAN max_files=$CX_MAX_FILES timeout=${CX_TIMEOUT}s budget=task:$CX_TASK_BUDGET,queue:$CX_QUEUE_BUDGET"
}

# ---------------------------------------------------------------------------
# Names and per-task paths
# ---------------------------------------------------------------------------
cx_check_name() { [[ "$1" =~ ^[a-z0-9][a-z0-9-]*$ ]] || cx_die "name '$1' must match [a-z0-9-]"; }
cx_paths() {  # sets WT BRANCH RUN for task name $1
  cx_check_name "$1"
  WT="$CX_WORKTREES/$1"
  BRANCH="$CX_BRANCH_PREFIX$1"
  RUN="$CX_RUNS/$1"
}

# ---------------------------------------------------------------------------
# Finding codex: CODEX_BIN → PATH → Windows Store app → macOS ChatGPT/Codex app
# ---------------------------------------------------------------------------
cx_find_codex() {
  local c=${CODEX_BIN:-} loc
  if [ -z "$c" ]; then
    if command -v codex >/dev/null 2>&1; then c=$(command -v codex)
    elif command -v powershell.exe >/dev/null 2>&1; then
      # WindowsApps can't be listed by glob — ask the package manager where the Codex app lives.
      loc=$(powershell.exe -NoProfile -Command "(Get-AppxPackage -Name OpenAI.Codex | Sort-Object Version | Select-Object -Last 1).InstallLocation" 2>/dev/null | tr -d '\r')
      [ -n "$loc" ] && c="$(cygpath -u "$loc")/app/resources/codex.exe"
    fi
    if [ -z "$c" ]; then
      for p in /Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex \
               /Applications/Codex.app/Contents/Resources/codex \
               "$HOME/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"; do
        [ -x "$p" ] && { c=$p; break; }
      done
    fi
  fi
  [ -n "$c" ] && [ -x "$c" ] || cx_die "codex not found — install Codex CLI / ChatGPT desktop app, log in with ChatGPT, or set CODEX_BIN"
  CODEX=$c
}

# cx_codex_exec <workdir> <sandbox: read-only|workspace-write> <last-message-file> <jsonl-log> [network 0|1]
# Prompt comes on stdin. Returns codex exit code.
#   CX_KEEP_SESSION=1  keep the session on disk (needed to resume it later); default ephemeral
#   CX_RESUME_ID=<id>  continue that session (`codex exec resume`) instead of starting a new one
cx_codex_exec() {
  local dir=$1 sandbox=$2 last=$3 log=$4 net=${5:-$CX_SANDBOX_NETWORK}
  cx_find_codex
  local docs=0; [ "$CX_LOAD_AGENTS_MD" = 1 ] && docs=65536
  local -a extra=() roots=() head=()
  if [ "$sandbox" = workspace-write ]; then
    [ "$net" = 1 ] && extra+=(-c sandbox_workspace_write.network_access=true)
    local d
    for d in $CX_EXTRA_WRITABLE_DIRS; do
      case "$d" in /*) ;; *) d="$CX_ROOT/$d" ;; esac
      mkdir -p "$d"; roots+=("$(cx_win "$d")")
    done
  fi
  # shellcheck disable=SC2206
  local -a user=($CX_CODEX_FLAGS)
  if [ -n "${CX_RESUME_ID:-}" ]; then
    # `exec resume` has no -s/-C/--add-dir: sandbox via config keys, cwd via cd.
    head=(exec resume -c "sandbox_mode=\"$sandbox\"")
    if [ ${#roots[@]} -gt 0 ]; then
      local toml="" r; for r in "${roots[@]}"; do toml="$toml'$r',"; done
      head+=(-c "sandbox_workspace_write.writable_roots=[${toml%,}]")
    fi
  else
    head=(exec -s "$sandbox" -C "$(cx_win "$dir")" --color never)
    local r; for r in ${roots[@]+"${roots[@]}"}; do head+=(--add-dir "$r"); done
  fi
  [ "${CX_KEEP_SESSION:-0}" = 1 ] || head+=(--ephemeral)
  rm -f "$last"
  set +e
  # --ignore-user-config: skip desktop-app plugins/MCP (fewer tokens, fewer failures); ChatGPT auth still comes from ~/.codex/auth.json.
  ( cd "$dir" && timeout "$CX_TIMEOUT" "$CODEX" "${head[@]}" \
    --ignore-user-config --skip-git-repo-check \
    -m "$CX_MODEL" \
    -c model_reasoning_effort="$CX_EFFORT" \
    -c project_doc_max_bytes=$docs \
    -c approval_policy=never \
    -c windows.sandbox=elevated \
    ${extra[@]+"${extra[@]}"} \
    ${user[@]+"${user[@]}"} \
    --json \
    -o "$(cx_win "$last")" \
    ${CX_RESUME_ID:+"$CX_RESUME_ID"} \
    - ) > "$log" 2> "$log.err"
  local code=$?
  set -e
  return $code
}
cx_thread_id() { grep -o '"thread_id":"[^"]*"' "$1" 2>/dev/null | head -1 | cut -d'"' -f4 || true; }

# Ledger: one TSV line per Codex call in runs/<name>/tokens.tsv
#   time  phase  model  input  cached  output  turns  commands
cx_ledger() {  # cx_ledger <run-dir> <phase> <jsonl-log>
  local f="$1/tokens.tsv"
  [ -f "$f" ] || printf 'time\tphase\tmodel\tinput\tcached\toutput\tturns\tcommands\n' > "$f"
  awk -v t="$(date '+%Y-%m-%dT%H:%M:%S')" -v p="$2" -v m="$CX_MODEL" '
    /"turn.completed"/ {
      n++
      if (match($0, /"input_tokens":[0-9]+/))        i += substr($0, RSTART+15, RLENGTH-15)
      if (match($0, /"cached_input_tokens":[0-9]+/)) c += substr($0, RSTART+22, RLENGTH-22)
      if (match($0, /"output_tokens":[0-9]+/))       o += substr($0, RSTART+16, RLENGTH-16)
    }
    /"item.completed"/ && /"command_execution"/ { k++ }
    END { printf "%s\t%s\t%s\t%d\t%d\t%d\t%d\t%d\n", t, p, m, i, c, o, n, k }' "$3" >> "$f"
}
cx_task_tokens() {  # total input+output of a task (all phases)
  awk -F'\t' 'NR>1 { s += $4 + $6 } END { print s+0 }' "$CX_RUNS/$1/tokens.tsv" 2>/dev/null || echo 0
}
cx_task_tokens_line() {
  awk -F'\t' 'NR>1 { i+=$4; c+=$5; o+=$6; k+=$8; n++ } END { printf "task tokens: in %d (cached %d) | out %d | %d codex call(s), %d shell commands\n", i, c, o, n, k }' "$CX_RUNS/$1/tokens.tsv" 2>/dev/null || true
}
cx_over_budget() {  # cx_over_budget <name> → 0 if the task budget is exceeded
  [ "$CX_TASK_BUDGET" -gt 0 ] 2>/dev/null || return 1
  [ "$(cx_task_tokens "$1")" -gt "$CX_TASK_BUDGET" ]
}

# ---------------------------------------------------------------------------
# Codex quota (ChatGPT plan rate-limit windows)
# Codex writes `rate_limits` (primary = 5 h window, secondary = weekly; used_percent, resets_at) into its session
# files (~/.codex/sessions/**/rollout-*.jsonl) — not into `exec --json` output. Non-ephemeral runs (CX_RESUME=1)
# keep these fresh. Prints "<left%> <detail>" or nothing when unknown.  CX_QUOTA_FILE overrides the source (tests).
# ---------------------------------------------------------------------------
cx_quota_left() {
  local f=${CX_QUOTA_FILE:-}
  if [ -z "$f" ]; then
    local dir="${CODEX_HOME:-$HOME/.codex}/sessions"
    [ -d "$dir" ] || return 0
    # shellcheck disable=SC2012
    f=$(find "$dir" -name 'rollout-*.jsonl' -mmin -10080 2>/dev/null | xargs ls -t 2>/dev/null | head -1 || true)
  fi
  [ -n "$f" ] && [ -f "$f" ] || return 0
  tail -c 400000 "$f" | grep -o '"rate_limits":{.*' | tail -1 | awk -v now="$(date +%s)" '
    function grab(s, key,   r) { if (match(s, "\"" key "\":[0-9.]+")) { r = substr(s, RSTART, RLENGTH); sub(/.*:/, "", r); return r } return "" }
    function win(name,   s, u, t) {
      if (!match($0, "\"" name "\":\\{[^}]*\\}")) return ""
      s = substr($0, RSTART, RLENGTH); u = grab(s, "used_percent"); t = grab(s, "resets_at")
      if (u == "") return ""
      if (t != "" && t + 0 < now) return 100          # window already reset
      return 100 - u
    }
    { p = win("primary"); w = win("secondary")
      if (p == "" && w == "") exit
      left = p; if (left == "" || (w != "" && w + 0 < left + 0)) left = w
      printf "%d 5h-window:%s%% weekly:%s%% left\n", left, (p == "" ? "?" : p), (w == "" ? "?" : w) }'
}
cx_quota_low() {  # 0 (true) when CX_MIN_QUOTA is set and the known remaining quota is below it
  [ "$CX_MIN_QUOTA" -gt 0 ] 2>/dev/null || return 1
  local q; q=$(cx_quota_left | awk '{print $1}')
  [ -n "$q" ] && [ "$q" -lt "$CX_MIN_QUOTA" ]
}

# Why did a Codex call stop without finishing? Prints a reason, or nothing if it finished.
#   cx_codex_failure <jsonl-log> <exit-code> <last-message-file>
cx_codex_failure() {
  local log=$1 code=$2 last=$3 hit
  hit=$( { grep -E '"type":"(error|turn\.failed)"' "$log" 2>/dev/null; cat "$log.err" 2>/dev/null; } \
    | grep -iE "usage.?limit|hit your limit|rate.?limit(ed| exceeded| reached)|quota|too many requests|\b429\b|insufficient_quota|try again (in|at) " \
    | grep -v '"rate_limits"' | head -1 | cut -c1-300 || true)
  if [ -n "$hit" ]; then echo "quota: $hit"; return 0; fi
  [ "$code" = 0 ] && return 0
  [ -s "$last" ] && return 0
  case "$code" in
    124|142) echo "timeout after ${CX_TIMEOUT}s" ;;
    *) echo "codex exited $code without a final message: $( { grep -E '"type":"(error|turn\.failed)"' "$log" 2>/dev/null; grep -v -iE 'rmcp|unrecognized configuration|is ignored' "$log.err" 2>/dev/null; } | tail -1 | cut -c1-300 )" ;;
  esac
}
cx_is_quota() { case "$1" in quota*|"quota below"*) return 0 ;; *) return 1 ;; esac; }

# Last agent message from a codex --json log (when -o wrote nothing).
cx_last_message() {
  grep '"type":"agent_message"' "$1" 2>/dev/null | tail -1 | sed -e 's/.*"text":"//' -e 's/"}.*$//' -e 's/\\n/\
/g' -e 's/\\"/"/g' || true
}

cx_wip_commit() {  # never lose Codex work: commit the worktree as WIP
  local msg
  [ -d "$WT" ] && [ -n "$(git -C "$WT" status --porcelain)" ] || return 0
  if cx_is_quota "$1"; then msg="wip($NAME): Codex hết quota"; else msg="wip($NAME): Codex stopped"; fi
  git -C "$WT" add -A
  git -C "$WT" commit -q -m "$msg" -m "Reason: $1. Unfinished — see .codex-worker/runs/$NAME/handoff.md"
}
# Commit whatever Codex left, write runs/<name>/handoff.md, exit CX_HANDOFF_EXIT (75).
#   cx_handoff <reason> [last-jsonl-log]      (needs NAME WT RUN BRANCH set; worktree may be missing)
cx_handoff() {
  local reason=$1 log=${2:-} base
  cx_wip_commit "$reason"
  base=$(cat "$RUN/base" 2>/dev/null || true)
  {
    echo "# Handoff: $NAME — Claude takes over"
    echo
    echo "- **Reason:** $reason"
    local ql; ql=$(cx_quota_left || true); echo "- **Codex quota:** ${ql:+${ql#* }}${ql:-unknown}"
    echo "- **Branch / worktree:** \`$BRANCH\` · \`$WT\`"
    echo "- **Base:** \`${base:-?}\` · base branch \`$CX_BASE_BRANCH\`"
    echo "- **Time:** $(date '+%Y-%m-%d %H:%M %Z')"
    echo
    echo "## How to finish"
    echo "1. Work in \`$WT\` (branch \`$BRANCH\`). Read the plan/brief and the WIP diff below; finish the remaining items."
    echo "2. Commit there: \`git -C $WT add -A && git -C $WT commit -m \"cx($NAME): finish (Claude)\"\`"
    echo "3. Same QA as Codex: \`bash .codex-worker/bin/cx qa $NAME\` (AI review is skipped automatically while Codex quota is low)."
    echo "4. QA PASS → \`bash .codex-worker/bin/cx ship $NAME\`. Don't start new Codex runs until the quota resets."
    echo
    echo "## Done so far (git)"
    echo '```'
    if [ -n "$base" ] && [ -d "$WT" ]; then git -C "$WT" log --oneline "$base..HEAD"; echo; git -C "$WT" diff --stat "$base..HEAD"; else echo "(no worktree yet — nothing done)"; fi
    echo '```'
    echo
    echo "## QA state"
    if [ -f "$RUN/qa.md" ]; then head -1 "$RUN/qa.md"; sed -n '/^## Blocking/,/^## Passed/p' "$RUN/qa.md" | sed '$d'; else echo "(QA not run)"; fi
    echo
    echo "## Last Codex message"
    if [ -s "$RUN/report.md" ]; then cat "$RUN/report.md"
    elif [ -n "$log" ] && [ -f "$log" ]; then cx_last_message "$log"
    else echo "(none)"; fi
    echo
    echo "## Remaining (from the plan — check each against the diff)"
    if [ -f "$RUN/plan.md" ]; then grep -E '^[[:space:]]*(- \[ \]|[0-9]+\.)' "$RUN/plan.md" || echo "(plan has no checklist — compare the plan text with the diff)"; else echo "(no plan)"; fi
    echo
    echo "## Plan / brief"
    cat "$RUN/plan.md" 2>/dev/null || cat "$RUN"/brief.*.md 2>/dev/null || true
  } > "$RUN/handoff.md"
  echo
  echo "=== $NAME: Codex stopped ($reason) ==="
  echo "Claude tiếp quản: đọc $RUN/handoff.md"
  exit "$CX_HANDOFF_EXIT"
}

# Token usage summary from a codex --json log (no node/python needed).
cx_tokens() {
  [ -f "$1" ] || return 0
  awk '/"turn.completed"/ {
      n++
      if (match($0, /"input_tokens":[0-9]+/))        i += substr($0, RSTART+15, RLENGTH-15)
      if (match($0, /"cached_input_tokens":[0-9]+/)) c += substr($0, RSTART+22, RLENGTH-22)
      if (match($0, /"output_tokens":[0-9]+/))       o += substr($0, RSTART+16, RLENGTH-16)
    } END { printf "tokens (ChatGPT quota): in %d (cached %d) | out %d | turns %d\n", i, c, o, n }' "$1"
}

# ---------------------------------------------------------------------------
# Plans: tiny YAML front matter reader (lists only)
#   ---
#   allowed:
#     - src/foo/**
#   tests:
#     - src/foo/foo.test.ts
#   ---
# ---------------------------------------------------------------------------
cx_plan_has_scope() { head -1 "$1" | grep -q '^---' && awk 'NR>1 && /^---/{exit} /^allowed:/{f=1} END{exit !f}' "$1"; }
cx_fm_list() {  # cx_fm_list <file> <key>
  awk -v key="$2" '
    NR==1 && !/^---/ { exit }
    NR>1 && /^---/   { exit }
    /^[A-Za-z_]+:/   { cur = $1; sub(/:.*/, "", cur); next }
    cur == key && /^[ \t]+-[ \t]+/ { sub(/^[ \t]+-[ \t]+/, ""); sub(/[ \t]+#.*$/, ""); gsub(/^["'\''`]|["'\''`]$/, ""); print }
  ' "$1"
}

# Glob → ERE.  ** = any depth, * = within one path segment, ? = one char.
cx_glob_re() {
  printf '%s' "$1" | awk '{
    out = "^"; n = length($0)
    for (i = 1; i <= n; i++) {
      ch = substr($0, i, 1)
      if (ch == "*") {
        if (substr($0, i + 1, 1) == "*") {
          i++
          if (substr($0, i + 1, 1) == "/") { i++; out = out "(.*/)?" } else out = out ".*"
        } else out = out "[^/]*"
      } else if (ch == "?") out = out "[^/]"
      else if (index(".+^$(){}|[]\\", ch)) out = out "\\" ch
      else out = out ch
    }
    print out "$"
  }'
}
cx_match_any() {  # cx_match_any <file> <glob>...
  local f=$1 g re; shift
  for g in "$@"; do re=$(cx_glob_re "$g"); [[ "$f" =~ $re ]] && return 0; done
  return 1
}

# ---------------------------------------------------------------------------
# Worktree creation (idempotent). Sets BASE_SHA.
# ---------------------------------------------------------------------------
cx_exclude() {  # add a path to .git/info/exclude (local, never committed)
  local ex; ex="$(git -C "$CX_ROOT" rev-parse --git-common-dir)"
  case "$ex" in /*) ;; *) ex="$CX_ROOT/$ex" ;; esac
  ex="$ex/info/exclude"; mkdir -p "$(dirname "$ex")"
  grep -qxF "$1" "$ex" 2>/dev/null || echo "$1" >> "$ex"
}
cx_worktree() {  # cx_worktree <name> [base-ref]
  cx_paths "$1"
  local base=${2:-$CX_BASE_BRANCH}
  mkdir -p "$CX_WORKTREES" "$RUN"
  cx_exclude "/.codex-worker/worktrees/"
  cx_exclude "/.codex-worker/runs/"
  if [ ! -d "$WT" ]; then
    BASE_SHA=$(git -C "$CX_ROOT" rev-parse --verify "$base^{commit}") || cx_die "base ref '$base' not found"
    if git -C "$CX_ROOT" show-ref -q "refs/heads/$BRANCH"; then
      git -C "$CX_ROOT" worktree add -q "$WT" "$BRANCH"
      BASE_SHA=$(git -C "$CX_ROOT" merge-base "$BRANCH" "$BASE_SHA")
    else
      git -C "$CX_ROOT" worktree add -q -b "$BRANCH" "$WT" "$BASE_SHA"
    fi
    echo "$BASE_SHA" > "$RUN/base"
    cx_setup_worktree
  else
    # Re-run on the same task: keep the original base so QA judges everything the worker did.
    BASE_SHA=$(cat "$RUN/base" 2>/dev/null || git -C "$CX_ROOT" merge-base "$BRANCH" "$CX_BASE_BRANCH")
  fi
}
cx_setup_worktree() {
  local d f mode
  for d in $CX_SHARE_DIRS; do
    [ -e "$CX_ROOT/$d" ] || { cx_warn "share dir $d missing in main checkout"; continue; }
    [ -e "$WT/$d" ] && continue
    cx_exclude "/$d"
    mode=$CX_SHARE_MODE
    if [ "$mode" = auto ]; then
      if cx_is_windows; then mode=junction
      elif [ "$(uname)" = Darwin ]; then mode=clone   # APFS clone: real files, near-zero space, tools see no symlink
      else mode=symlink; fi
    fi
    mkdir -p "$(dirname "$WT/$d")"
    case "$mode" in
      junction) powershell.exe -NoProfile -Command "New-Item -ItemType Junction -Path '$(cygpath -w "$WT/$d")' -Target '$(cygpath -w "$CX_ROOT/$d")' | Out-Null" ;;
      clone)    cp -cR "$CX_ROOT/$d" "$WT/$d" 2>/dev/null || ln -s "$CX_ROOT/$d" "$WT/$d" ;;
      copy)     cp -R "$CX_ROOT/$d" "$WT/$d" ;;
      *)        ln -s "$CX_ROOT/$d" "$WT/$d" ;;
    esac
  done
  for f in $CX_COPY_FILES; do
    if [ -f "$CX_ROOT/$f" ] && [ ! -f "$WT/$f" ]; then cx_exclude "/$f"; cp "$CX_ROOT/$f" "$WT/$f"; fi
  done
  if [ -n "$CX_SETUP_CMD" ]; then
    (cd "$WT" && bash -c "$CX_SETUP_CMD") > "$RUN/setup.log" 2>&1 || cx_warn "CX_SETUP_CMD failed in worktree (see $RUN/setup.log)"
  fi
}

# QA verdict of a task: PASS | WARN | FAIL | (empty)
cx_verdict() { [ -f "$CX_RUNS/$1/qa.md" ] || return 0; head -1 "$CX_RUNS/$1/qa.md" | sed 's/.*— *//' | awk '{print $1}'; }

# Rules text for a codex run: project rules + profile + mode section.
cx_rules() {  # cx_rules <mode: implement|fix|ask|verify>
  if [ -f "$CX_RULES_FILE" ]; then cat "$CX_RULES_FILE"; else cat "$CX_BIN_DIR/../templates/RULES.md" 2>/dev/null || true; fi
  echo
  echo "## Run settings (set by the orchestrator script)"
  echo "- Language for the final report: $CX_LANG."
  echo "- You run non-interactively. Never stop to ask: pick the safest option, note it in the report, continue."
  echo "- Git is READ-ONLY for you (the sandbox can't write the repository's git dir). Never run git add/commit/merge/rebase/stash/checkout/reset/push or change git config, and don't look for workarounds — the script commits after you finish and does any merge. If you need newer base code, say so in the report."
  echo "- Token economy (every shell command re-sends the whole conversation, so command count drives cost):"
  echo "  - Trust file:line facts in the plan; explore only what the plan doesn't tell you. Prefer one \`rg -n 'a|b|c' path\` over many reads; \`rg -l\` to list files; read ranges (\`sed -n '120,180p'\`), never whole large files."
  echo "  - Cap output of every command: \`| tail -40\` / \`| head -60\`."
  echo "  - Run only TARGETED tests for the files you changed (and typecheck once near the end). Never run the full test suite — automated QA runs it after you."
  echo "  - Batch edits per file; don't re-read a file you just wrote."
  case "$1" in
    plan)
      echo "- Mode: PLAN ONLY (read-only). Investigate just enough, then output ONLY the plan markdown, starting with this front matter:"
      echo '  ```'; echo '  ---'; echo '  allowed:        # every file the implementer may touch (exact paths preferred, globs ok)'; echo '    - path/to/file'; echo '  tests:          # targeted test files for the change'; echo '    - path/to/test'; echo '  ---'; echo '  # <one-line title>'; echo '  ```'
      echo "  Then: Goal · Facts (cause with file:line) · numbered Steps (what to change where, file:line) · Targeted test commands · Don'ts · Acceptance criteria · Open questions. A cheaper model implements it: be concrete so it doesn't have to explore."
      ;;
    implement)
      echo "- Mode: IMPLEMENT A PLAN written by the orchestrator. Do exactly the plan. Only touch files matching \`allowed:\`${CX_ALWAYS_ALLOWED:+ (also always allowed: $CX_ALWAYS_ALLOWED)}. If the plan is wrong or needs files outside scope, stop and explain in the report — do not widen scope."
      [ "$CX_MAX_FILES" -gt 0 ] 2>/dev/null && echo "- Keep the change small: at most $CX_MAX_FILES files."
      ;;
    fix)
      echo "- Mode: OWN THE WHOLE TASK. Read the code, make your own plan (put it under \`## Plan\` at the top of your report), implement, add tests, run the checks, self-review the diff like a strict reviewer, then report."
      echo "- Only touch files matching \`allowed:\` in the plan header${CX_ALWAYS_ALLOWED:+ (also always allowed: $CX_ALWAYS_ALLOWED)}; anything else fails automated QA."
      echo "- If the worktree already has commits for this task (\`git log --oneline -5\`), this brief is a follow-up: continue from there."
      ;;
    ask)
      echo "- Mode: READ ONLY. Do not create or modify any file. Answer as: Conclusion → Evidence (file:line; separate 'seen in code' from 'inferred') → Recommendation → Open questions for the human."
      ;;
    verify)
      echo "- Mode: POST-DEPLOY VERIFICATION. Do not modify project code. Write artifacts (screenshots, notes) only in the current working directory."
      [ -n "$CX_VERIFY_URL" ] && echo "- Target: $CX_VERIFY_URL"
      [ -n "$CX_VERIFY_HINT" ] && echo "- How to verify in this project: $CX_VERIFY_HINT"
      echo "- Check each acceptance criterion, mark PASS/FAIL with evidence (URL, screenshot path, command output). Never mark PASS for something you did not check."
      ;;
  esac
  [ "$1" = plan ] && return 0
  cat <<'EOF'

## Final report format (your last message)
```
## Result: DONE | PARTIAL | BLOCKED
### Criteria
- <criterion>: PASS/FAIL — evidence
### Changes
- <what/why> (file:line)
### Checks run
- <command>: PASS/FAIL (counts)
### Open questions / risks
- ...
```
Never report PASS for a command you did not run.
EOF
}
