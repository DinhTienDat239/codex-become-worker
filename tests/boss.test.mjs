import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, renameSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import { setTimeout as delay } from 'node:timers/promises';

const repo = fileURLToPath(new URL('..', import.meta.url));
const cli = join(repo, 'bin', 'boss');
const installer = join(repo, 'install.sh');
const engine = join(repo, 'tests', 'fake-engine.mjs');
const email = ['fixture', 'example.invalid'].join('@');

function execute(cwd, env, command, args, input) {
  const result = spawnSync(command, args, { cwd, env, input, encoding: 'utf8', timeout: 15000 });
  assert.ifError(result.error);
  return { code: result.status, out: result.stdout + result.stderr, stdout: result.stdout.trim() };
}

function fixture(t, files = {}) {
  const root = mkdtempSync(join(tmpdir(), 'boss-test-'));
  t.after(() => rmSync(root, { force: true, recursive: true }));
  const project = join(root, 'project');
  const tools = join(root, 'tools');
  const home = join(root, 'home');
  for (const path of [project, tools, home]) mkdirSync(path);
  const env = { PATH: `${tools}:${process.env.PATH}`, HOME: home, LANG: 'C', GIT_CONFIG_NOSYSTEM: '1',
    GIT_AUTHOR_NAME: 'Fixture', GIT_COMMITTER_NAME: 'Fixture', GIT_AUTHOR_EMAIL: email, GIT_COMMITTER_EMAIL: email,
    CODEX_BIN: engine, CURSOR_BIN: engine, CLAUDE_BIN: engine, ROUTER_BIN: engine };
  const run = (command, args, options = {}) => execute(options.cwd ?? project, { ...env, ...options.env }, command, args, options.input);
  const git = (...args) => ok(run('git', args)).stdout;
  function write(path, data, mode) {
    const file = join(project, path);
    mkdirSync(dirname(file), { recursive: true });
    writeFileSync(file, data, { mode });
  }
  const boss = (...args) => run(cli, args);
  const init = (...args) => {
    const result = ok(boss('init', ...args));
    git('add', 'boss.config.json');
    git('commit', '-m', 'Add configuration');
    return result;
  };
  function config(change, commit = false) {
    const file = join(project, 'boss.config.json');
    const data = JSON.parse(readFileSync(file, 'utf8'));
    change(data);
    writeFileSync(file, JSON.stringify(data, null, 2));
    if (commit) { git('add', 'boss.config.json'); git('commit', '-m', 'Configure checks'); }
  }
  git('init', '-b', 'main');
  write('.gitignore', 'node_modules/\n.venv/\nLibrary/\n');
  write('src.txt', 'old\n');
  for (const [path, data] of Object.entries(files)) write(path, data);
  git('add', '.');
  git('commit', '-m', 'Initial fixture');
  const plan = join(root, 'plan.md');
  writeFileSync(plan, planText());
  return { boss, run, git, init, config, write, root, project, env, home, tools, plan,
    task(name) { return ok(boss('where', name)).stdout; },
    worktree(name) { return join(project, '.boss-worktrees', name); } };
}

function planText({ planner = 'orchestrator', review = 'none', allowed = 'src.txt' } = {}) {
  return `---\nplanner: ${planner}\nplan_review: ${review}\nallowed:\n  - ${allowed}\n---\n\nUpdate a feature.\n`;
}

function ok(result, pattern) {
  assert.equal(result.code, 0, result.out);
  if (pattern) assert.match(result.out, pattern);
  return result;
}

function rejects(result, pattern, code = 1) {
  assert.equal(result.code, code, result.out);
  if (pattern) assert.match(result.out, pattern);
}

function json(dir, file) { return JSON.parse(readFileSync(join(dir, file + '.json'), 'utf8')); }
function executable(path, content) { writeFileSync(path, content, { mode: 0o755 }); }
function unityStub(f) {
  executable(join(f.tools, 'fake-unity'), `#!/usr/bin/env bash
set -eu
test_run=0
build_run=0
result=
while [ "$#" -gt 0 ]; do
  case "$1" in
    -runTests) test_run=1 ;;
    -testPlatform) shift; [ "$1" = EditMode ] ;;
    -testResults) shift; result=$1 ;;
    -executeMethod) shift; [ "$1" = BuildScript.Build ]; build_run=1 ;;
  esac
  shift
done
if [ "$test_run" = 1 ]; then
  [ -n "$result" ]
  printf '<test-run result="%s" passed="1"></test-run>\\n' "\${BOSS_FAKE_UNITY_RESULT:-Passed}" > "$result"
else
  [ "$build_run" = 1 ]
fi
`);
}

const presetFixtures = [
  ['node-next', { 'package.json': '{"scripts":{"typecheck":"node check","lint":"node check","test":"node check","build":"node check"},"dependencies":{"fixture-dependency":"1.0.0"}}' }],
  ['python', { 'pyproject.toml': '[project]\nname = "fixture"\n', 'tests/test_sample.py': '' }],
  ['unity', { 'ProjectSettings/ProjectVersion.txt': 'm_EditorVersion: fixture\n' }],
  ['playable-ads', { 'playable.config.json': '{}', 'index.html': '<html><script>const ready = true;</script></html>' }],
  ['static-web', { 'index.html': '<!doctype html><html><body>Static fixture</body></html>' }],
  ['generic', {}]
];

for (const [preset, files] of presetFixtures) {
  test(`${preset} preset detects, checks, reviews and ships a Git fixture`, t => {
    const f = fixture(t, files);
    if (preset === 'node-next') executable(join(f.tools, 'npm'), `#!/usr/bin/env bash
set -eu
case "$1" in
  install) mkdir -p node_modules/fixture-dependency; printf '{}' > node_modules/fixture-dependency/package.json ;;
  run) [ -f node_modules/.boss-installed ] && [ -n "$2" ] ;;
  *) exit 4 ;;
esac
`);
    if (preset === 'python') executable(join(f.tools, 'python3'), `#!/usr/bin/env bash
set -eu
test "$1 $2 $3" = '-m venv .venv'
mkdir -p .venv/bin
touch .venv/pyvenv.cfg
printf '#!/usr/bin/env bash\\nexit 0\\n' > .venv/bin/python
chmod +x .venv/bin/python
`);
    ok(f.init(), new RegExp(`\\(${preset}\\)`));
    ok(f.boss('validate'), /Configuration OK/);
    ok(f.boss('fix', 'example', f.plan), /COMPLETE/);
    const task = f.task('example');
    let qa = preset === 'unity'
      ? ok(f.run(cli, ['qa', 'example'], { env: { UNITY_BIN: join(f.tools, 'missing-unity') } }), /SKIPPED  Unity editor unavailable/)
      : ok(f.boss('qa', 'example'));
    if (preset === 'node-next') {
      assert.match(qa.out, /typecheck PASS[\s\S]*lint PASS[\s\S]*test PASS[\s\S]*build PASS/);
      rmSync(join(f.worktree('example'), 'node_modules/fixture-dependency/package.json'));
      qa = ok(f.boss('qa', 'example'), /dependencies PASS  Exit 0/);
    }
    if (preset === 'python') assert.match(qa.out, /syntax PASS[\s\S]*unittest PASS/);
    if (preset === 'playable-ads') assert.match(qa.out, /bundle-bytes PASS/);
    if (preset === 'unity') {
      unityStub(f);
      const env = { UNITY_BIN: join(f.tools, 'fake-unity') };
      rejects(f.run(cli, ['qa', 'example'], { env: { ...env, BOSS_FAKE_UNITY_RESULT: 'Failed' } }), /editmode FAIL/);
      qa = ok(f.run(cli, ['qa', 'example'], { env }), /editmode PASS[\s\S]*build PASS/);
    }
    const flags = preset === 'generic' ? ['--accept-skips'] : [];
    if (preset === 'generic') rejects(f.boss('approve', 'example', '--reason', 'Reviewed'), /accept-skips/);
    assert.equal(json(task, 'qa').verdict, flags.length ? 'WARN' : 'PASS');
    ok(f.boss('diff', 'example'), /worker change/);
    rejects(f.boss('ship', 'example'), /explicit boss approval/);
    ok(f.boss('approve', 'example', '--reason', 'Reviewed fixture diff', ...flags));
    ok(f.boss('ship', 'example', '--dry-run'), /Would fast-forward/);
    assert.equal(f.git('show', 'main:src.txt'), 'old');
    ok(f.boss('ship', 'example'), /merged/);
    assert.equal(f.git('show', 'main:src.txt'), 'worker change');
    ok(f.boss('clean', 'example'));
    assert.equal(existsSync(f.worktree('example')), false);
    assert.equal(f.git('status', '--porcelain'), '');
  });
}

test('four adapters exercise ask, verify, plan/plan-review and fix with consent and CLI gates', t => {
  const f = fixture(t);
  f.init();
  const pending = join(f.root, 'pending.md');
  writeFileSync(pending, planText({ review: 'pending' }));
  rejects(f.boss('fix', 'pending', pending), /Run plan-review first/);
  rejects(f.boss('ask', 'no-consent', f.plan, '--engine', 'claude'), /requires --allow-claude/);
  rejects(f.run(cli, ['doctor', '--engine', 'codex'], { env: { CODEX_BIN: join(f.root, 'absent') } }), /Missing codex.*CODEX_BIN/);
  for (const name of ['codex', 'cursor', 'claude', 'router']) {
    const env = name === 'router' ? { BOSS_ROUTER_BASE_URL: 'https://example.invalid', BOSS_ROUTER_API_KEY: 'fixture-auth-value',
      ANTHROPIC_API_KEY: 'unused-provider-fixture' } : {};
    const args = ['--engine', name, '--model', 'fixture-model', ...(name === 'router' || name === 'claude' ? ['--allow-claude'] : [])];
    const boss = (...command) => f.run(cli, [...command, ...args], { env });
    ok(boss('doctor'), /CLI help OK/);
    ok(boss('ask', name, f.plan), /ask COMPLETE/);
    ok(boss('verify', name, f.plan), /verify COMPLETE/);
    ok(boss('plan', name, f.plan), /plan COMPLETE/);
    const task = f.task(name);
    assert.match(readFileSync(join(task, 'draft-plan.md'), 'utf8'), /planner: worker/);
    ok(boss('plan-review', name, pending), /plan-review COMPLETE/);
    const reviewed = join(task, 'reviewed-plan.md');
    assert.match(readFileSync(reviewed, 'utf8'), new RegExp(`plan_review: ${name}`));
    ok(boss('fix', name, reviewed), /COMPLETE/);
  }
  const router = { BOSS_ROUTER_BASE_URL: 'https://example.invalid', BOSS_ROUTER_API_KEY: 'fixture-auth-value' };
  ok(f.run(cli, ['ask', 'messages', f.plan, '--engine', 'router', '--allow-claude', '--model', 'fixture'], { env: {
    ...router, BOSS_FAKE_ACTION: 'message-router'
  }}), /ask COMPLETE/);
  ok(f.run(cli, ['ask', 'responses', f.plan, '--engine', 'router', '--model', 'fixture'], { env: {
    ...router, BOSS_ROUTER_PROTOCOL: 'responses', BOSS_FAKE_ACTION: 'response-router'
  }}), /ask COMPLETE/);
  rejects(f.run(cli, ['ask', 'isolated', f.plan], { env: { BOSS_FAKE_ACTION: 'write-readonly' } }), /changed its snapshot/);
  assert.equal(existsSync(join(f.project, 'unwanted.txt')), false);
  assert.doesNotMatch(f.git('worktree', 'list'), /snapshot-/);
  assert.equal(f.git('status', '--porcelain'), '');
});

test('quota preserves scoped WIP, redacts output and distinguishes stopped or empty reports', t => {
  const f = fixture(t);
  f.init();
  const fake = (action, ...args) => f.run(cli, args, { env: { BOSS_FAKE_ACTION: action } });
  rejects(fake('quota', 'fix', 'quota', f.plan), /HANDOFF/, 75);
  rejects(fake('real-quota', 'fix', 'real-quota', f.plan), /HANDOFF/, 75);
  const task = f.task('quota');
  assert.match(f.git('log', '-1', '--format=%s', 'boss/quota'), /^wip/);
  assert.equal(f.git('show', 'boss/quota:src.txt'), 'worker change');
  assert.equal(existsSync(join(f.worktree('quota'), '.env.local')), true);
  assert.match(readFileSync(join(task, 'handoff.md'), 'utf8'), /left unstaged: 1/);
  rejects(f.boss('qa', 'quota'), /accept the completed handoff/);
  rmSync(join(f.worktree('quota'), '.env.local'));
  ok(f.boss('accept', 'quota', '--reason', 'Reviewed and completed WIP'), /ACCEPTED/);
  ok(f.boss('qa', 'quota'), /QA WARN/);
  const quote = 'fixture-credential-' + process.pid;
  ok(f.run(cli, ['ask', 'redact', f.plan], { env: { BOSS_FAKE_ACTION: 'echo-auth', OPENAI_API_KEY: quote } }));
  const answer = readFileSync(join(f.task('redact'), 'answer.md'), 'utf8');
  assert.match(answer, /\[REDACTED\]/);
  assert.equal(answer.includes(quote), false);
  rejects(f.run(cli, ['ask', 'redact-input', '-'], { input: quote, env: { OPENAI_API_KEY: quote } }), /Remove credentials/);
  for (const [action, status] of [['empty', 'EMPTY_REPORT'], ['early', 'WORKER_STOPPED'],
    ['no-completion', 'WORKER_STOPPED'], ['partial', 'INCOMPLETE'], ['unchanged', 'NO_CHANGES']]) {
    rejects(fake(action, 'fix', action, f.plan), new RegExp(status));
  }
  f.config(data => { data.limits.timeoutSeconds = 1; });
  rejects(fake('timeout', 'fix', 'timeout', f.plan), /TIMEOUT/, 124);
});

test('current QA is bound to merge-base, plan, configuration and SHA with regenerate and deploy retry', t => {
  const f = fixture(t);
  f.init();
  f.config(data => {
    data.regenerate = 'printf regenerated > .generated';
    data.qa = [{ name: 'check', command: 'test -f src.txt' }];
    data.deploy = 'test "$BOSS_SHIP_SHA" = "$(git rev-parse HEAD)" && test -n "$BOSS_FAKE_DEPLOY"';
  }, true);
  ok(f.boss('fix', 'stale', f.plan));
  ok(f.boss('qa', 'stale'));
  ok(f.boss('approve', 'stale', '--reason', 'Reviewed'));
  const task = f.task('stale');
  const previous = json(task, 'qa');
  f.config(data => { data.qa[0].command = 'true'; });
  rejects(f.boss('ship', 'stale'), /clean checkout/);
  rejects(f.boss('approve', 'stale', '--reason', 'Reviewed'), /stale/);
  f.git('restore', 'boss.config.json');
  const planFile = join(task, 'plan.md');
  const source = readFileSync(planFile, 'utf8');
  writeFileSync(planFile, source + 'Extra line\n');
  rejects(f.boss('approve', 'stale', '--reason', 'Reviewed'), /stale/);
  writeFileSync(planFile, source);
  f.write('.gitignore', readFileSync(join(f.project, '.gitignore'), 'utf8') + '.generated\n');
  f.write('integration.txt', 'updated');
  f.git('add', '.');
  f.git('commit', '-m', 'Advance integration');
  rejects(f.boss('ship', 'stale'), /stale/);
  rejects(f.boss('qa', 'stale'), /Integration moved/);
  ok(f.boss('sync', 'stale'), /Synced/);
  assert.equal(readFileSync(join(f.worktree('stale'), '.generated'), 'utf8'), 'regenerated');
  ok(f.boss('qa', 'stale'), /QA PASS/);
  const current = json(task, 'qa');
  assert.notEqual(current.base, previous.base);
  assert.notEqual(current.sha, previous.sha);
  assert.equal(current.base, f.git('rev-parse', 'main'));
  ok(f.boss('review', 'stale'), /2 finding/);
  assert.deepEqual(json(task, 'review').findings.map(item => item.severity), ['unverified', 'major']);
  ok(f.boss('approve', 'stale', '--reason', 'Reproduced review findings'));
  const shipLock = join(f.project, '.git/boss-v1/ship.lock');
  mkdirSync(shipLock);
  rejects(f.boss('ship', 'stale'), /Busy lock/);
  rmSync(shipLock, { recursive: true });
  rejects(f.boss('ship', 'stale', '--deploy'), /Integration is merged/);
  assert.equal(f.git('rev-parse', 'main'), current.sha);
  ok(f.run(cli, ['ship', 'stale', '--deploy'], { env: { BOSS_FAKE_DEPLOY: '1' } }), /deployed/);
});

test('worktree scope checks both rename paths, rejects forbidden paths and blocks stale SHA', t => {
  const f = fixture(t, { 'retired.txt': 'old name' });
  f.init();
  const runtime = (cwd, ...args) => ok(f.run('git', args, { cwd }));
  rejects(f.run(cli, ['fix', 'outside', f.plan], { env: { BOSS_FAKE_FILE: 'retired.txt' } }), /Outside plan scope/);
  const broad = join(f.root, 'broad.md');
  writeFileSync(broad, planText({ allowed: '**' }));
  rejects(f.run(cli, ['fix', 'forbidden', broad], { env: { BOSS_FAKE_FILE: '.env.local' } }), /Forbidden path/);
  ok(f.boss('fix', 'rename', f.plan));
  ok(f.boss('qa', 'rename'));
  ok(f.boss('approve', 'rename', '--accept-skips', '--reason', 'Reviewed'));
  const cwd = f.worktree('rename');
  runtime(cwd, 'mv', 'retired.txt', 'new path.txt');
  runtime(cwd, 'commit', '-m', 'Rename out of scope');
  rejects(f.boss('ship', 'rename'), /stale/);
  rejects(f.boss('qa', 'rename'), /Outside plan scope/);
  assert.match(json(f.task('rename'), 'qa').failures.join('\n'), /new path.txt[\s\S]*retired.txt/);
});

test('playable fixture rejects oversized bundle and separate assets', t => {
  const f = fixture(t, { 'index.html': '<html><img srcset="data:image/png;base64,AAAA 1x, asset.png 2x"></html>' });
  f.init('--preset', 'playable-ads');
  f.config(data => { data.qa[1].maxBytes = 10; }, true);
  ok(f.boss('fix', 'over-budget', f.plan));
  rejects(f.boss('qa', 'over-budget'), /single-file-html FAIL[\s\S]*bundle-bytes FAIL/);
});

test('slot and task locks enforce resource budget while another worker owns a slot', async t => {
  const f = fixture(t);
  f.init();
  f.config(data => { data.limits.parallel = 4; data.limits.ramMiB = data.limits.jobMiB; });
  const gate = join(f.root, 'gate');
  const runner = spawn(cli, ['fix', 'first', f.plan], {
    cwd: f.project, env: { ...f.env, BOSS_FAKE_GATE: gate }, stdio: 'ignore'
  });
  const completed = new Promise(resolve => runner.on('close', resolve));
  try {
    for (let attempt = 0; attempt < 200 && !existsSync(gate + '.ready'); attempt++) await delay(20);
    assert.equal(existsSync(gate + '.ready'), true);
    rejects(f.boss('fix', 'first', f.plan), /Busy lock/);
    rejects(f.boss('fix', 'second', f.plan), /All worker\/QA slots are busy/);
  } finally {
    writeFileSync(gate + '.release', '');
    assert.equal(await completed, 0);
  }
  ok(f.boss('fix', 'second', f.plan), /COMPLETE/);
  f.config(data => { data.limits.minFreeMiB = 1000000; });
  rejects(f.boss('fix', 'memory', f.plan), /Available RAM is below/);
});

test('SQLite cleanup requires an unchanged owned file and refuses WAL data', t => {
  const f = fixture(t);
  f.init();
  ok(f.boss('fix', 'db', f.plan));
  rejects(f.boss('db-clean', 'db'), /no ownership/);
  const database = ok(f.boss('db-create', 'db')).stdout;
  assert.equal(ok(f.boss('db-create', 'db')).stdout, database);
  writeFileSync(database + '-wal', 'pending');
  rejects(f.boss('db-clean', 'db'), /checkpoint/);
  rmSync(database + '-wal');
  renameSync(database, database + '.owned');
  writeFileSync(database, 'replacement');
  rejects(f.boss('db-clean', 'db'), /identity changed/);
  assert.equal(readFileSync(database, 'utf8'), 'replacement');
  renameSync(database + '.owned', database);
  ok(f.boss('db-clean', 'db'), /Owned test database removed/);
  assert.equal(existsSync(database), false);
});

test('install and uninstall preserve user changes, support dry-run and global pointers', t => {
  const f = fixture(t, { 'AGENTS.md': 'Project instructions\n' });
  const source = join(f.project, 'AGENTS.md');
  const install = (...args) => f.run('bash', [installer, ...args]);
  const local = join(f.project, '.agents/skills/your-ai-become-boss');
  const claude = '.claude/skills/your-ai-become-boss/SKILL.md';
  chmodSync(source, 0o644);
  ok(install('--dry-run'), /Would install/);
  assert.equal(existsSync(local), false);
  assert.equal(existsSync(join(f.project, 'boss.config.json')), false);
  ok(install());
  ok(f.run(join(local, 'bin/boss'), ['version']), /1\.0\.0/);
  const backups = join(f.project, '.git/boss-installer-backups');
  assert.equal(readFileSync(join(backups, readdirSync(backups)[0]), 'utf8'), 'Project instructions\n');
  assert.match(readFileSync(join(f.project, claude), 'utf8'), /\.agents\/skills\/your-ai-become-boss\/SKILL.md/);
  ok(install(), /Keeping existing boss.config.json/);
  writeFileSync(source, readFileSync(source, 'utf8') + 'Additional instructions\n');
  f.config(data => { data.qa = [{ name: 'local', command: 'true' }]; });
  ok(install('--uninstall', '--dry-run'), /Would remove/);
  assert.equal(existsSync(join(local, 'SKILL.md')), true);
  ok(install('--uninstall'), /Keeping edited boss.config.json/);
  assert.equal(readFileSync(source, 'utf8'), 'Project instructions\nAdditional instructions\n');
  assert.equal(existsSync(join(local, 'SKILL.md')), false);
  assert.equal(existsSync(join(f.project, 'boss.config.json')), true);
  ok(install('--global', '--dry-run'), /Would install/);
  assert.equal(existsSync(join(f.home, '.codex')), false);
  ok(install('--global'));
  const global = join(f.home, '.codex/skills/your-ai-become-boss');
  ok(f.run(join(global, 'bin/boss'), ['version']), /1\.0\.0/);
  assert.match(readFileSync(join(f.home, claude), 'utf8'), /\.codex\/skills/);
  ok(install('--global', '--uninstall'));
  assert.equal(existsSync(join(global, 'SKILL.md')), false);
});

test('installer refuses an unmanaged skill or symlink without replacing it', t => {
  const f = fixture(t, { '.agents/skills/your-ai-become-boss/SKILL.md': 'User skill' });
  rejects(f.run('bash', [installer]), /Existing file preserved/);
  assert.equal(readFileSync(join(f.project, '.agents/skills/your-ai-become-boss/SKILL.md'), 'utf8'), 'User skill');
  assert.equal(existsSync(join(f.project, 'boss.config.json')), false);
  rmSync(join(f.project, '.agents'), { recursive: true });
  symlinkSync(f.home, join(f.project, '.agents'));
  rejects(f.run('bash', [installer]), /existing file or symlink/);
  assert.equal(readdirSync(f.home).length, 0);
});
