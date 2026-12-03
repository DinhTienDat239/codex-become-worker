#!/usr/bin/env bash
# Smoke test: install into a throw-away repo and drive the full pipeline.
#
#   bash tests/smoke.sh          offline, free: uses tests/fake-codex.sh
#   bash tests/smoke.sh --live   additionally one real `codex exec` ("Reply OK") through cx doctor --live
#
# Covers: install (profile + detection), doctor, queue --dry-run, ask, claude-low queue (QA FAIL → automatic
# retry → PASS → ship → push → deploy cmd → clean), balanced refusing a plain brief, cx run on a plan,
# ship --dry-run, ship, status.
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
LIVE=0; [ "${1:-}" = --live ] && LIVE=1
T=$(mktemp -d "${TMPDIR:-/tmp}/cx-smoke.XXXXXX")
[ "${CX_SMOKE_KEEP:-0}" = 1 ] || trap 'rm -rf "$T"' EXIT
PASSN=0
ok()   { PASSN=$((PASSN + 1)); echo "  ok  $*"; }
die()  { echo "  FAIL $*" >&2; exit 1; }
chk()  { local d=$1; shift; "$@" >/dev/null 2>&1 && ok "$d" || die "$d"; }

export GIT_AUTHOR_NAME=cx-smoke GIT_AUTHOR_EMAIL=cx-smoke@example.invalid
export GIT_COMMITTER_NAME=cx-smoke GIT_COMMITTER_EMAIL=cx-smoke@example.invalid
mkdir -p "$T/hooks"   # isolate from any global hooks

echo "== sample repo in $T"
git init -q --bare -b main "$T/remote.git"
git init -q -b main "$T/app"
cd "$T/app"
git config core.hooksPath "$T/hooks"
mkdir -p src tests
printf '#!/usr/bin/env bash\ngreet() { echo "Hello, world!"; }\n' > src/greet.sh
cat > tests/test.sh <<'EOF'
#!/usr/bin/env bash
. "$(dirname "$0")/../src/greet.sh"
[ "$(greet)" = "Hello, world!" ] && [ "$(greet Dat)" = "Hello, Dat!" ] || { echo "greet test failed"; exit 1; }
echo "1 test passed"
EOF
git add -A && git commit -q -m init
git remote add origin "$T/remote.git" && git push -q -u origin main

echo "== install"
bash "$HERE/install.sh" "$T/app" --profile claude-low --yes --claude-md > "$T/install.log"
chk "install wrote config, rules, skill, CLAUDE.md" test -f .codex-worker/config.sh -a -f .codex-worker/RULES.md -a -f .claude/skills/codex-worker/SKILL.md -a -f CLAUDE.md
chk "profile claude-low written" grep -q 'CX_USAGE_PROFILE:=claude-low' .codex-worker/config.sh
cat >> .codex-worker/config.sh <<EOF
CX_QA_TEST="bash tests/test.sh"
CX_ALLOWED_DEFAULT="src/** tests/**"
CX_SHIP_CMD="echo deployed > '$T/deployed.txt'"
EOF
git add -A && git commit -q -m "add codex-become-worker" && git push -q
export CODEX_BIN="$HERE/tests/fake-codex.sh"
export FAKE_CODEX_LOG="$T/codex-calls.log"
CX="bash .codex-worker/bin/cx"

echo "== doctor"
$CX doctor > "$T/doctor.log" 2>&1 || { cat "$T/doctor.log"; die "doctor"; }
ok "doctor finds codex + base branch"

echo "== briefs and plans"
cat > "$T/brief-a.md" <<'EOF'
# greet should accept a name
greet Dat must print "Hello, Dat!"; greet alone keeps "Hello, world!". SMOKE_FAIL_FIRST
EOF
cat > "$T/plan-b.md" <<'EOF'
---
allowed:
  - src/greet.sh
tests:
  - tests/test.sh
---
# greet takes an optional name
Change greet() in src/greet.sh to greet the given name, default "world".
EOF

echo "== queue --dry-run"
$CX queue --dry-run a="$T/brief-a.md" > "$T/dry.log"
chk "dry-run announces fix + ship" grep -q 'then cx ship a' "$T/dry.log"

echo "== ask (read-only)"
$CX ask - q1 <<< "Where is greet defined?" > "$T/ask.log"
chk "ask writes answer.md" grep -q 'src/greet.sh' .codex-worker/runs/q1/answer.md
chk "ask left the checkout clean" test -z "$(git status --porcelain)"

echo "== claude-low queue: fail → retry → pass → ship"
$CX queue a="$T/brief-a.md" > "$T/queue.log" 2>&1 || { cat "$T/queue.log" .codex-worker/runs/a/queue.log 2>/dev/null; die "queue"; }
chk "retry happened after QA FAIL" grep -q 'retry 1' .codex-worker/runs/a/queue.log
chk "planner ran read-only on the strong model" sh -c "grep -q '^exec read-only gpt-6.2-sol' '$T/codex-calls.log'"
chk "implementer ran on the cheap model" sh -c "grep -q '^exec workspace-write gpt-6-luna' '$T/codex-calls.log'"
chk "retry resumed the Codex session" sh -c "grep -q '^resume workspace-write gpt-6-luna' '$T/codex-calls.log'"
chk "token ledger has plan, implement, review rows" sh -c "grep -q plan .codex-worker/runs/a/tokens.tsv && grep -q implement-2 .codex-worker/runs/a/tokens.tsv && grep -q review .codex-worker/runs/a/tokens.tsv"
chk "final QA PASS" grep -q '— PASS' .codex-worker/runs/a/qa.md
chk "deploy command ran" test -f "$T/deployed.txt"
chk "remote main has the change" sh -c "git --git-dir='$T/remote.git' show main:src/greet.sh | grep -q '1:-world'"
chk "out-of-scope file never shipped" sh -c "! git --git-dir='$T/remote.git' cat-file -e main:notes/scratch.txt"
chk "worktree cleaned" test ! -d .codex-worker/worktrees/a
chk "branch deleted" sh -c "! git show-ref -q refs/heads/cx/a"

echo "== balanced: brief refused, plan accepted"
git reset -q --hard HEAD~1   # roll the local base back so plan-b has something to do
git push -q -f origin main
rm -f "$T/deployed.txt"
if CX_USAGE_PROFILE=balanced $CX fix "$T/brief-a.md" b0 > "$T/refuse.log" 2>&1; then die "balanced should refuse a plain brief"; fi
chk "refusal explains plan requirement" grep -q 'requires a plan' "$T/refuse.log"
CX_USAGE_PROFILE=balanced $CX run "$T/plan-b.md" b > "$T/run-b.log" 2>&1 || { cat "$T/run-b.log"; die "cx run"; }
chk "plan run QA PASS" grep -q '— PASS' .codex-worker/runs/b/qa.md
chk "test suite ran" sh -c "grep -q 'test suite' .codex-worker/runs/b/qa.md"
CX_USAGE_PROFILE=balanced $CX ship b --dry-run > "$T/shipdry.log"
chk "ship --dry-run merges nothing" sh -c "grep -q 'would merge cx/b' '$T/shipdry.log' && test ! -f '$T/deployed.txt'"
CX_USAGE_PROFILE=balanced $CX ship b > "$T/ship-b.log" 2>&1 || { cat "$T/ship-b.log"; die "ship b"; }
chk "ship b deployed" test -f "$T/deployed.txt"
$CX status > "$T/status.log"
chk "status lists both tasks" sh -c "grep -q '^a ' '$T/status.log' && grep -q '^b ' '$T/status.log'"

echo "== balanced queue: two tasks in parallel, stop for review"
CX_USAGE_PROFILE=balanced $CX queue -j 2 d="$T/plan-b.md" e="$T/plan-b.md" > "$T/pq.log" 2>&1 || { cat "$T/pq.log"; die "parallel queue"; }
chk "both parallel tasks PASS" sh -c "grep -q '— PASS' .codex-worker/runs/d/qa.md && grep -q '— PASS' .codex-worker/runs/e/qa.md"
chk "queue stopped for review (nothing shipped)" sh -c "grep -q 'waiting for orchestrator review' .codex-worker/runs/queue.md && test ! -f .codex-worker/runs/d/shipped"
CX_USAGE_PROFILE=balanced $CX sync d > "$T/sync.log" 2>&1 || { cat "$T/sync.log"; die "sync"; }
ok "cx sync merges base into a task branch"

echo "== budget: task budget stops retries"
printf -- '---\nallowed:\n  - src/greet.sh\n---\n# budget test SMOKE_FAIL_FIRST\n' > "$T/plan-f.md"
if CX_TASK_BUDGET=1 $CX run "$T/plan-f.md" f > "$T/f.log" 2>&1; then die "budget run should end with QA FAIL"; fi
chk "no retry after budget exceeded" sh -c "grep -q 'budget' '$T/f.log' && test \"\$(grep -c implement .codex-worker/runs/f/tokens.tsv)\" = 1"

if [ $LIVE = 1 ]; then
  echo "== live codex"
  unset CODEX_BIN
  $CX doctor --live || die "live codex call"
  ok "real codex answered"
fi
echo "SMOKE PASS ($PASSN checks)"
