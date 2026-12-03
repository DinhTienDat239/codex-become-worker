#!/usr/bin/env bash
# Environment check.  cx doctor [--live]
#   --live  one real Codex call ("Reply OK") — costs a few thousand tokens of ChatGPT quota.
. "$(dirname "$0")/cx-lib.sh"
LIVE=0; [ "${1:-}" = --live ] && LIVE=1
ok()  { echo "  ok    $*"; }
bad() { echo "  FAIL  $*"; BAD=1; }
BAD=0
echo "codex-become-worker $CX_VERSION"
echo "project:  $CX_ROOT"
echo "config:   $CX_CONFIG $([ -f "$CX_CONFIG" ] && echo '(found)' || echo '(missing — using defaults)')"
echo "rules:    $CX_RULES_FILE $([ -f "$CX_RULES_FILE" ] && echo '(found)' || echo '(missing — built-in template)')"
echo "$(cx_profile_summary)"
q=$(cx_quota_left || true); if [ -n "$q" ]; then echo "codex quota: ${q#* } · CX_MIN_QUOTA=$CX_MIN_QUOTA%"; else echo "codex quota: unknown (no recent non-ephemeral Codex session) · CX_MIN_QUOTA=$CX_MIN_QUOTA%"; fi
echo
( cx_find_codex; echo "$CODEX" ) > /dev/null 2>&1 && { cx_find_codex; ok "codex: $CODEX ($("$CODEX" --version 2>/dev/null | head -1))"; } || bad "codex not found (set CODEX_BIN)"
[ -f "${CODEX_HOME:-$HOME/.codex}/auth.json" ] && ok "codex auth file present (${CODEX_HOME:-~/.codex}/auth.json)" || bad "no codex login — run: codex login  (choose 'Sign in with ChatGPT')"
command -v git >/dev/null && ok "git $(git --version | awk '{print $3}')" || bad "git missing"
if [ "$(type -t timeout)" = function ]; then command -v gtimeout >/dev/null && ok "gtimeout" || { command -v perl >/dev/null && ok "perl timeout shim (no native timeout)" || bad "no timeout, gtimeout or perl"; }; else ok "timeout"; fi
git -C "$CX_ROOT" rev-parse --verify -q "$CX_BASE_BRANCH" >/dev/null && ok "base branch $CX_BASE_BRANCH" || bad "base branch '$CX_BASE_BRANCH' not found (CX_BASE_BRANCH)"
if [ -f "$CX_RULES_FILE" ] && [ "$(wc -c < "$CX_RULES_FILE")" -gt 8000 ]; then echo "  warn  RULES.md is $(wc -c < "$CX_RULES_FILE" | tr -d " ") bytes — it is re-sent with every Codex tool call; keep it under ~8 KB"; fi
[ "$CX_LOAD_AGENTS_MD" = 1 ] && [ -f "$CX_ROOT/AGENTS.md" ] && echo "  warn  CX_LOAD_AGENTS_MD=1 adds AGENTS.md ($(wc -c < "$CX_ROOT/AGENTS.md" | tr -d " ") bytes) to every call — costly"
for v in CX_QA_TYPECHECK CX_QA_LINT CX_QA_TEST CX_SHIP_CMD CX_VERIFY_URL; do
  eval "val=\${$v}"; [ -n "$val" ] && ok "$v=$val" || echo "  --    $v not set"
done
if [ $LIVE = 1 ] && [ $BAD = 0 ]; then
  T=$(mktemp -d)
  echo "Reply with exactly: OK" | CX_TIMEOUT=300 CX_EFFORT=low cx_codex_exec "$T" read-only "$T/last.md" "$T/log.jsonl" 0 || true
  if grep -q OK "$T/last.md" 2>/dev/null; then ok "live call: $(cat "$T/last.md") · $(cx_tokens "$T/log.jsonl")"
  else bad "live call failed: $(tail -3 "$T/log.jsonl.err" 2>/dev/null)"; fi
  rm -rf "$T"
fi
exit $BAD
