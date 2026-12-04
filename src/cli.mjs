import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { init, validateConfig, configName } from './config.mjs';
import { cleanDatabase, createDatabase } from './database.mjs';
import { engines } from './engines/index.mjs';
import { fileInfo, git, locked, readJson, redact } from './system.mjs';
import { accept, approve, cleanup, context, diff, fix, qa, readonly, requireTask, review, ship, sync,
  taskPath, version } from './workflow.mjs';

const help = `your-ai-become-boss ${version}
  boss init [--preset NAME] [--dry-run]
  boss validate
  boss doctor [--engine ENGINE] [--model MODEL] [--allow-claude]
  boss plan|plan-review|ask|verify|fix NAME FILE|- [--engine ENGINE] [--model MODEL] [--allow-claude]
  boss sync|qa|diff|clean|where|worktree|status NAME
  boss review NAME [--engine ENGINE] [--model MODEL] [--allow-claude]
  boss accept NAME --reason TEXT
  boss approve NAME --reason TEXT [--accept-skips]
  boss ship NAME [--dry-run] [--deploy]
  boss db-create|db-clean NAME
  boss version

Engines: codex (default), cursor, claude, router.
Presets: node-next, python, unity, playable-ads, static-web, generic.
`;

const workerOptions = { '--engine': 'engine', '--model': 'model', '--allow-claude': true };
const commands = {
  init: [0, { '--preset': 'preset', '--dry-run': true }],
  validate: [0], doctor: [0, workerOptions],
  fix: [2, workerOptions], ask: [2, workerOptions], verify: [2, workerOptions],
  plan: [2, workerOptions], 'plan-review': [2, workerOptions],
  review: [1, workerOptions],
  approve: [1, { '--reason': 'reason', '--accept-skips': true }],
  accept: [1, { '--reason': 'reason' }],
  ship: [1, { '--dry-run': true, '--deploy': true }],
  sync: [1], qa: [1], diff: [1], clean: [1], status: [1], where: [1], worktree: [1],
  'db-create': [1], 'db-clean': [1]
};

function parse(args, count, flags = {}) {
  const values = [];
  const options = { engine: 'codex' };
  const seen = new Set();
  let positional = false;
  for (let index = 0; index < args.length; index++) {
    const arg = args[index];
    if (arg === '--' && !positional) { positional = true; continue; }
    if (!positional && arg.startsWith('--')) {
      if (!Object.hasOwn(flags, arg) || seen.has(arg)) throw new Error(`Unexpected option ${arg}`);
      seen.add(arg);
      if (flags[arg] === true) {
        const key = arg.slice(2).replace(/-([a-z])/g, (_, letter) => letter.toUpperCase());
        options[key] = true;
      } else {
        const value = args[++index];
        if (!value?.trim() || value.startsWith('--')) throw new Error(`Missing value for ${arg}`);
        options[flags[arg]] = value;
      }
    } else values.push(arg);
  }
  if (values.length !== count) throw new Error('Unexpected arguments. Run boss --help.');
  if (!Object.hasOwn(engines, options.engine)) throw new Error('Unknown engine');
  return { values, options };
}

function input(file) {
  const data = readFileSync(file === '-' ? 0 : resolve(file), 'utf8');
  if (!data.trim() || Buffer.byteLength(data) > 60 * 1024) throw new Error('Input must contain text and fit in 60 KiB');
  if (redact(data) !== data) throw new Error('Remove credentials from the input before dispatching');
  return data;
}

async function main([command = 'help', ...args]) {
  if (['help', '-h', '--help'].includes(command)) { console.log(help.trimEnd()); return 0; }
  if (['version', '--version'].includes(command)) { console.log(version); return 0; }
  if (!Object.hasOwn(commands, command)) throw new Error('Unknown command. Run boss --help.');
  const { values, options } = parse(args, ...commands[command]);
  const root = git(process.cwd(), 'rev-parse', '--show-toplevel').trim();
  if (command === 'init') {
    init(root, options.preset, options);
    return 0;
  }
  if (command === 'validate') {
    validateConfig(readJson(resolve(root, configName)), root);
    console.log('Configuration OK');
    return 0;
  }
  if (command === 'doctor') {
    for (const mode of ['ask', 'fix']) await engines[options.engine](root, { ...options, mode });
    console.log(`${options.engine} CLI help OK (ask and fix)`);
    return 0;
  }
  const ctx = context(root);
  const task = taskPath(ctx, values[0]);
  if (['accept', 'approve'].includes(command) && !options.reason) throw new Error('Pass --reason with the boss decision');
  if (command === 'fix') return fix(ctx, task, input(values[1]), options);
  if (['plan', 'plan-review', 'ask', 'verify'].includes(command)) return readonly(ctx, task, command, input(values[1]), options);
  if (command === 'review') return review(ctx, task, options);
  if (command === 'accept') return accept(ctx, task, options.reason);
  if (command === 'approve') return approve(ctx, task, options);
  if (command === 'qa') return qa(ctx, task);
  if (command === 'sync') return sync(ctx, task);
  if (command === 'diff') return diff(ctx, task);
  if (command === 'ship') return ship(ctx, task, options);
  if (command === 'clean') return cleanup(ctx, task);
  if (command === 'worktree') {
    requireTask(task);
    console.log(task.wt);
    return 0;
  }
  if (command === 'where') {
    if (!fileInfo(task.dir)?.isDirectory()) throw new Error('Unknown task');
    console.log(task.dir);
    return 0;
  }
  if (command === 'status') {
    if (!fileInfo(task.dir)?.isDirectory()) throw new Error('Unknown task');
    const status = {};
    for (const file of ['status', 'ask', 'verify', 'plan', 'plan-review', 'qa', 'ship']) {
      const path = resolve(task.dir, file + '.json');
      if (fileInfo(path)) status[file] = readJson(path);
    }
    console.log(JSON.stringify(status, null, 2));
    return 0;
  }
  return locked(task.lock, async () => {
    if (command === 'db-create') {
      requireTask(task);
      console.log(createDatabase(task));
    } else {
      cleanDatabase(task);
      console.log('Owned test database removed');
    }
    return 0;
  });
}

try { process.exitCode = await main(process.argv.slice(2)); }
catch (error) {
  console.error(`boss: ${redact(error instanceof SyntaxError ? 'Invalid JSON input or configuration' : error.message)}`);
  process.exitCode = 1;
}
