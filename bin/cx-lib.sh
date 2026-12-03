# shellcheck shell=bash
# codex-become-worker — shared helpers, sourced by every cx-* script.
# Bash 3.2 compatible (macOS /bin/bash): no mapfile, no assoc arrays, guard empty arrays.
set -euo pipefail

CX_BIN_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
CX_VERSION=0.1.0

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

# Usage profile → defaults. Anything already set (config or env) wins.
cx_apply_profile() {
  local m e r w ai ship ver plan maxf t own
  case "$CX_USAGE_PROFILE" in
    claude-low)  m=$CX_MODEL_STRONG e=high   r=3 w=1 ai=1 ship=1 ver=1 plan=0 maxf=0  t=3600 own=codex ;;
    balanced)    m=$CX_MODEL_STRONG e=medium r=2 w=0 ai=1 ship=0 ver=1 plan=1 maxf=25 t=2700 own=shared ;;
    claude-high) m=$CX_MODEL_FAST   e=medium r=1 w=0 ai=0 ship=0 ver=0 plan=1 maxf=8  t=1800 own=claude ;;
    *) cx_die "unknown CX_USAGE_PROFILE '$CX_USAGE_PROFILE' (claude-low | balanced | claude-high)" ;;
  esac
  : "${CX_MODEL:=$m}" "${CX_EFFORT:=$e}" "${CX_RETRY:=$r}" "${CX_RETRY_ON_WARN:=$w}"
  : "${CX_AI_REVIEW:=$ai}" "${CX_AUTO_SHIP:=$ship}" "${CX_AUTO_VERIFY:=$ver}" "${CX_REQUIRE_PLAN:=$plan}"
  : "${CX_MAX_FILES:=$maxf}" "${CX_TIMEOUT:=$t}"
  CX_PLAN_OWNER=$own
}
cx_apply_profile

cx_profile_summary() {
  echo "profile=$CX_USAGE_PROFILE model=$CX_MODEL effort=$CX_EFFORT retry=$CX_RETRY retry_on_warn=$CX_RETRY_ON_WARN ai_review=$CX_AI_REVIEW auto_ship=$CX_AUTO_SHIP auto_verify=$CX_AUTO_VERIFY require_plan=$CX_REQUIRE_PLAN max_files=$CX_MAX_FILES timeout=${CX_TIMEOUT}s"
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
cx_codex_exec() {
  local dir=$1 sandbox=$2 last=$3 log=$4 net=${5:-$CX_SANDBOX_NETWORK}
  cx_find_codex
  local docs=0; [ "$CX_LOAD_AGENTS_MD" = 1 ] && docs=65536
  local -a extra=() add=()
  if [ "$sandbox" = workspace-write ]; then
    [ "$net" = 1 ] && extra+=(-c sandbox_workspace_write.network_access=true)
    local d
    for d in $CX_EXTRA_WRITABLE_DIRS; do
      case "$d" in /*) ;; *) d="$CX_ROOT/$d" ;; esac
      mkdir -p "$d"; add+=(--add-dir "$(cx_win "$d")")
    done
  fi
  # shellcheck disable=SC2206
  local -a user=($CX_CODEX_FLAGS)
  rm -f "$last"
  set +e
  # --ignore-user-config: skip desktop-app plugins/MCP (fewer tokens, fewer failures); ChatGPT auth still comes from ~/.codex/auth.json.
  timeout "$CX_TIMEOUT" "$CODEX" exec \
    --ignore-user-config --skip-git-repo-check \
    -m "$CX_MODEL" \
    -c model_reasoning_effort="$CX_EFFORT" \
    -c project_doc_max_bytes=$docs \
    -c approval_policy=never \
    -c windows.sandbox=elevated \
    -s "$sandbox" \
    ${extra[@]+"${extra[@]}"} \
    -C "$(cx_win "$dir")" \
    ${add[@]+"${add[@]}"} \
    ${user[@]+"${user[@]}"} \
    --ephemeral --color never --json \
    -o "$(cx_win "$last")" \
    - > "$log" 2> "$log.err"
  local code=$?
  set -e
  return $code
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
  echo "- Do NOT run git add/commit/push/merge/checkout/reset or change git config. The script commits your changes after you finish."
  case "$1" in
    implement)
      echo "- Mode: IMPLEMENT A PLAN written by the orchestrator. Do exactly the plan. Only touch files matching \`allowed:\`. If the plan is wrong or needs files outside scope, stop and explain in the report — do not widen scope."
      [ "$CX_MAX_FILES" -gt 0 ] 2>/dev/null && echo "- Keep the change small: at most $CX_MAX_FILES files."
      ;;
    fix)
      echo "- Mode: OWN THE WHOLE TASK. Read the code, make your own plan (put it under \`## Plan\` at the top of your report), implement, add tests, run the checks, self-review the diff like a strict reviewer, then report."
      echo "- Only touch files matching \`allowed:\` in the plan header; anything else fails automated QA."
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
