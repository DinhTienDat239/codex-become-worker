#!/usr/bin/env bash
# Stand-in for `codex` so the whole pipeline can be tested offline and for free.
# Behaviour is driven by the prompt text:
#   read-only + "strict code reviewer"  → "NO ISSUES FOUND"
#   read-only + "Mode: PLAN ONLY"       → a plan with allowed: front matter (echoes the task)
#   read-only (ask)                     → a canned answer
#   workspace-write, prompt contains SMOKE_FAIL_FIRST and is not a QA follow-up
#                                       → writes a file OUTSIDE scope (QA must FAIL)
#   workspace-write otherwise           → fixes src/greet.sh properly and removes the out-of-scope file
# Every call is appended to $FAKE_CODEX_LOG (if set): "<exec|resume> <sandbox> <model>".
set -euo pipefail
[ "${1:-}" = --version ] && { echo "codex-cli 0.0.0-fake"; exit 0; }
DIR=$PWD OUT=/dev/null SANDBOX=read-only KIND=exec MODEL=?
while [ $# -gt 0 ]; do
  case "$1" in
    resume) KIND=resume; shift ;;
    -C) DIR=$2; shift 2 ;;
    -o) OUT=$2; shift 2 ;;
    -s) SANDBOX=$2; shift 2 ;;
    -m) MODEL=$2; shift 2 ;;
    -c) case "$2" in sandbox_mode=*) SANDBOX=${2#sandbox_mode=}; SANDBOX=${SANDBOX//\"/} ;; esac; shift 2 ;;
    *) shift ;;
  esac
done
[ -n "${FAKE_CODEX_LOG:-}" ] && echo "$KIND $SANDBOX $MODEL" >> "$FAKE_CODEX_LOG"
PROMPT=$(cat)
echo "{\"type\":\"thread.started\",\"thread_id\":\"fake-$$\"}"
echo '{"type":"item.completed","item":{"id":"item_1","type":"command_execution","command":"rg -n greet","exit_code":0}}'
echo '{"type":"turn.completed","usage":{"input_tokens":1200,"cached_input_tokens":800,"output_tokens":90}}'
if [ "$SANDBOX" = read-only ]; then
  if grep -q 'strict code reviewer' <<< "$PROMPT"; then echo "NO ISSUES FOUND" > "$OUT"
  elif grep -q 'Mode: PLAN ONLY' <<< "$PROMPT"; then
    { printf 'Here is the plan:\n```\n---\nallowed:\n  - src/greet.sh\n  - tests/**\ntests:\n  - tests/test.sh\n---\n# greet accepts a name\n'
      printf '## Steps\n1. src/greet.sh:2 use ${1:-world}\n## Task\n'; sed -n '/## Task from the human/,$p' <<< "$PROMPT"; printf '```\n'; } > "$OUT"
  elif grep -q 'Reply with exactly: OK' <<< "$PROMPT"; then echo "OK" > "$OUT"
  else printf '## Result: DONE\nConclusion: greet() lives in src/greet.sh:2 (fake answer).\n' > "$OUT"; fi
  exit 0
fi
cd "$DIR"
if [ -n "${FAKE_CODEX_QUOTA:-}" ]; then   # simulate the ChatGPT plan limit hitting mid-task
  echo "partial work" > src/partial.txt
  echo '{"type":"turn.failed","error":{"message":"You have hit your usage limit. Try again at 3:05 PM."}}'
  exit 1
fi
[ -n "${FAKE_CODEX_CHANGELOG:-}" ] && echo "- greet change" >> CHANGELOG.md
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
