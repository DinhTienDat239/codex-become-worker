#!/usr/bin/env bash
# Stand-in for `codex` so the whole pipeline can be tested offline and for free.
# Behaviour is driven by the prompt text:
#   read-only + "strict code reviewer"  → "NO ISSUES FOUND"
#   read-only (ask)                     → a canned answer
#   workspace-write, first attempt with "SMOKE_FAIL_FIRST" in the plan → writes a file OUTSIDE scope (QA must FAIL)
#   workspace-write otherwise           → fixes src/greet.sh properly and removes the out-of-scope file
set -euo pipefail
[ "${1:-}" = --version ] && { echo "codex-cli 0.0.0-fake"; exit 0; }
DIR=. OUT=/dev/null SANDBOX=read-only
while [ $# -gt 0 ]; do
  case "$1" in
    -C) DIR=$2; shift 2 ;;
    -o) OUT=$2; shift 2 ;;
    -s) SANDBOX=$2; shift 2 ;;
    *) shift ;;
  esac
done
PROMPT=$(cat)
echo '{"type":"thread.started"}'
echo '{"type":"turn.completed","usage":{"input_tokens":1200,"cached_input_tokens":800,"output_tokens":90}}'
if [ "$SANDBOX" = read-only ]; then
  if grep -q 'strict code reviewer' <<< "$PROMPT"; then echo "NO ISSUES FOUND" > "$OUT"
  elif grep -q 'Reply with exactly: OK' <<< "$PROMPT"; then echo "OK" > "$OUT"
  else printf '## Result: DONE\nConclusion: greet() lives in src/greet.sh:2 (fake answer).\n' > "$OUT"; fi
  exit 0
fi
cd "$DIR"
if grep -q 'Automated QA FAILED' <<< "$PROMPT" || ! grep -q 'SMOKE_FAIL_FIRST' <<< "$PROMPT"; then
  rm -f notes/scratch.txt
  printf '#!/usr/bin/env bash\ngreet() { echo "Hello, ${1:-world}!"; }\n' > src/greet.sh
  echo "# edited by fake codex $$-$RANDOM" >> src/greet.sh
  printf '## Result: DONE\n### Changes\n- src/greet.sh:2 greet takes a name\n### Checks run\n- bash tests/test.sh: PASS\n' > "$OUT"
else
  mkdir -p notes; echo "scratch" > notes/scratch.txt
  printf '#!/usr/bin/env bash\ngreet() { echo "Hello, ${1:-world}!"; }\n' > src/greet.sh
  printf '## Result: DONE\n(first attempt, wrote a scratch file)\n' > "$OUT"
fi
