import { spawn, spawnSync } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { accessSync, constants, lstatSync, mkdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { freemem } from 'node:os';
import { delimiter, dirname, isAbsolute, join, resolve } from 'node:path';

export const hash = value => createHash('sha256').update(value).digest('hex');
export const readJson = file => JSON.parse(readFileSync(file, 'utf8'));
export const secretName = /(?:token|password|secret|credential|api_?key|private_?key|database_url|auth_?key|^pg)/i;

export function fileInfo(path) {
  try { return lstatSync(path); } catch (error) {
    if (error.code !== 'ENOENT') throw error;
    return null;
  }
}

export function redact(text, env = process.env) {
  const secrets = Object.entries(env).filter(([key, value]) => secretName.test(key) && value.length >= 6)
    .map(([, value]) => value).sort((a, b) => b.length - a.length);
  for (const value of new Set(secrets)) {
    const escaped = JSON.stringify(value).slice(1, -1);
    text = text.replaceAll(value, '[REDACTED]').replaceAll(escaped, '[REDACTED]');
  }
  return text.replace(/\b(?:postgres(?:ql)?|mysql|mongodb(?:\+srv)?):\/\/[^\s"'\\]+/gi, '[REDACTED]')
    .replace(/\bBearer\s+[\w.~+/-]+=*/gi, 'Bearer [REDACTED]')
    .replace(/\b(?:sk-[\w-]{12,}|gh[pousr]_[\w-]{12,}|github_pat_[\w-]{12,})\b/g, '[REDACTED]')
    .replace(/(["']?[\w-]*(?:api[_-]?key|token|password|secret)["']?\s*[:=]\s*)("[^"\r\n]*"|'[^'\r\n]*'|[^\s,;]+)/gi, '$1[REDACTED]');
}

export function atomic(file, value, mode = 0o600) {
  const temporary = join(dirname(file), `.boss-${randomUUID()}`);
  try {
    writeFileSync(temporary, value, { mode, flag: 'wx' });
    renameSync(temporary, file);
  } finally { rmSync(temporary, { force: true }); }
}

export const writeJson = (file, value) => atomic(file, JSON.stringify(value, null, 2) + '\n');

export function git(cwd, ...args) {
  const result = spawnSync('git', args, { cwd, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024,
    env: { ...process.env, GIT_TERMINAL_PROMPT: '0', GIT_LITERAL_PATHSPECS: '1' } });
  if (result.status !== 0) throw new Error(`Git ${args[0]} failed. ${redact(result.stderr ?? '')}`.trim());
  return result.stdout;
}

export const lines = value => value.split('\0').filter(Boolean);
export const dirty = cwd => lines(git(cwd, 'status', '--porcelain=v1', '-z', '--no-renames', '--untracked-files=all'));
export const head = cwd => git(cwd, 'rev-parse', 'HEAD').trim();

export function executable(name, cwd) {
  const candidates = name.includes('/') || isAbsolute(name)
    ? [resolve(cwd, name)]
    : (process.env.PATH ?? '').split(delimiter).map(dir => resolve(cwd, dir, name));
  return candidates.find(path => {
    try { accessSync(path, constants.X_OK); return statSync(path).isFile(); } catch { return false; }
  });
}

function claim(path) {
  try { mkdirSync(path, { mode: 0o700 }); } catch (error) {
    if (error.code === 'EEXIST') return null;
    throw error;
  }
  try { writeJson(join(path, 'owner.json'), { pid: process.pid, since: new Date().toISOString() }); }
  catch (error) { rmSync(path, { recursive: true }); throw error; }
  return () => rmSync(path, { recursive: true });
}

export async function locked(path, operation) {
  const release = claim(path);
  if (!release) throw new Error(`Busy lock ${path}. Check its owner before recovering a stale lock.`);
  try { return await operation(); } finally { release(); }
}

export async function withSlot(state, limits, operation) {
  if (freemem() < (limits.minFreeMiB ?? 0) * 1024 * 1024) {
    throw new Error('Available RAM is below limits.minFreeMiB. Retry when memory is available.');
  }
  const capacity = Math.min(limits.parallel, Math.floor(limits.ramMiB / limits.jobMiB));
  for (let index = 0; index < capacity; index++) {
    const release = claim(join(state, `slot-${index}.lock`));
    if (!release) continue;
    try { return await operation(); } finally { release(); }
  }
  throw new Error('All worker/QA slots are busy. Retry when a slot opens.');
}

export function projectEnv(extra = {}) {
  return { ...Object.fromEntries(Object.entries(process.env).filter(([key]) =>
    !secretName.test(key) && !/^(?:BOSS_ROUTER_|BOSS_TEST_DB_PATH$|ANTHROPIC_|GIT_)/i.test(key))), ...extra };
}

export function run(cwd, command, args, { env = projectEnv(), timeout = 30, input = '' } = {}) {
  return new Promise(resolveResult => {
    const child = spawn(command, args, { cwd, env, detached: true, stdio: ['pipe', 'pipe', 'pipe'] });
    const output = { stdout: [], stderr: [] };
    let bytes = 0;
    let reason;
    let escalation;
    function kill(signal) {
      if (!child.pid) return;
      try { process.kill(-child.pid, signal); } catch (error) { if (error.code !== 'ESRCH') child.kill(signal); }
    }
    function stop(code) {
      if (reason !== undefined) return;
      reason = code;
      kill('SIGTERM');
      escalation = setTimeout(() => kill('SIGKILL'), 750);
    }
    const interrupt = () => stop(130);
    const terminate = () => stop(143);
    const timer = setTimeout(() => stop(124), timeout * 1000);
    process.on('SIGINT', interrupt);
    process.on('SIGTERM', terminate);
    for (const stream of ['stdout', 'stderr']) child[stream].on('data', chunk => {
      bytes += chunk.length;
      if (bytes <= 8 * 1024 * 1024) output[stream].push(chunk);
      else stop(125);
    });
    child.stdin.on('error', () => {});
    child.stdin.end(input);
    child.on('error', () => { reason ??= 127; });
    child.on('exit', () => { if (reason !== undefined) kill('SIGKILL'); });
    child.on('close', (code, signal) => {
      kill('SIGKILL');
      clearTimeout(timer);
      clearTimeout(escalation);
      process.off('SIGINT', interrupt);
      process.off('SIGTERM', terminate);
      resolveResult({ code: reason ?? code ?? 1, signal,
        stdout: Buffer.concat(output.stdout).toString(), stderr: Buffer.concat(output.stderr).toString() });
    });
  });
}

export async function shell(cwd, command, timeout, env) {
  return run(cwd, 'bash', ['-c', command], { timeout, env });
}
