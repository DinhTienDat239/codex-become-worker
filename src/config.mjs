import { readFileSync, realpathSync, writeFileSync } from 'node:fs';
import { join, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import { executable, fileInfo, git, readJson } from './system.mjs';

export const configName = 'boss.config.json';
export const presets = ['node-next', 'python', 'unity', 'playable-ads', 'static-web', 'generic'];
export const namePattern = /^[a-z0-9][a-z0-9-]{0,39}$/;
const defaultLimits = { parallel: 2, jobMiB: 1024, ramMiB: 2048, minFreeMiB: 0, timeoutSeconds: 1800 };
const requiredForbidden = ['.env*', '**/.env*', '.boss-worktrees/**', '.agents/skills/your-ai-become-boss/**', '.claude/skills/your-ai-become-boss/**', configName];

function valid(condition, label) {
  if (!condition) throw new Error(`Invalid configuration field ${label}`);
}

const text = value => typeof value === 'string' && value.trim() && !value.includes('\0');
const number = (value, max = Number.MAX_SAFE_INTEGER) => Number.isSafeInteger(value) && value > 0 && value <= max;
export const relative = value => text(value) && !/^[/:~-]|[\\\x00-\x1f]/.test(value)
  && value.split('/').every(part => part && part !== '..' && part !== '.');
const object = (value, keys) => value && typeof value === 'object' && !Array.isArray(value)
  && Object.keys(value).every(key => keys.includes(key));

function validateSteps(steps, field) {
  valid(Array.isArray(steps), field);
  const names = new Set();
  for (const step of steps) {
    const prepare = field === 'prepare';
    valid(object(step, prepare ? ['name', 'command', 'marker', 'markerChecks', 'inputs', 'requires', 'missing'] :
      ['name', 'command', 'check', 'path', 'maxBytes', 'requires', 'missing', 'method']), field);
    valid(namePattern.test(step.name ?? '') && !names.has(step.name), `${field}.name`);
    names.add(step.name);
    valid(step.requires === undefined || (Array.isArray(step.requires) && step.requires.every(text)), `${field}.requires`);
    valid(step.missing === undefined || ['skip', 'fail'].includes(step.missing), `${field}.missing`);
    if (prepare || step.command !== undefined) {
      valid(text(step.command) && step.check === undefined && step.path === undefined &&
        step.maxBytes === undefined && step.method === undefined, `${field}.command`);
      valid(step.marker === undefined || relative(step.marker), `${field}.marker`);
      valid(step.markerChecks === undefined || (step.marker && Array.isArray(step.markerChecks) &&
        step.markerChecks.every(relative)), `${field}.markerChecks`);
      valid(step.inputs === undefined || (Array.isArray(step.inputs) && step.inputs.every(relative)), `${field}.inputs`);
      continue;
    }
    valid(['html', 'playable', 'bytes', 'unity-tests', 'unity-build'].includes(step.check), `${field}.check`);
    const usesPath = ['html', 'playable', 'bytes'].includes(step.check);
    valid(usesPath ? relative(step.path) : step.path === undefined, `${field}.path`);
    valid(step.check === 'bytes' ? number(step.maxBytes) : step.maxBytes === undefined, `${field}.maxBytes`);
    valid(step.check === 'unity-build' ? /^[\w]+(?:\.[\w]+)+$/.test(step.method ?? '') :
      step.method === undefined, `${field}.method`);
  }
}

export function validateConfig(config, cwd) {
  valid(object(config, ['version', 'preset', 'integrationBranch', 'prepare', 'qa', 'regenerate', 'deploy',
    'forbidden', 'limits']), 'root');
  valid(config.version === 1, 'version');
  valid(presets.includes(config.preset), 'preset');
  valid(text(config.integrationBranch) && !config.integrationBranch.startsWith('-'), 'integrationBranch');
  git(cwd, 'check-ref-format', `refs/heads/${config.integrationBranch}`);
  validateSteps(config.prepare, 'prepare');
  validateSteps(config.qa, 'qa');
  valid(Array.isArray(config.forbidden) && config.forbidden.every(relative), 'forbidden');
  for (const field of ['regenerate', 'deploy']) valid(config[field] === undefined || text(config[field]), field);
  valid(object(config.limits, Object.keys(defaultLimits)), 'limits');
  for (const [field, max] of Object.entries({ parallel: 64, jobMiB: 1000000, ramMiB: 1000000, timeoutSeconds: 86400 })) {
    valid(number(config.limits[field], max), `limits.${field}`);
  }
  valid(config.limits.minFreeMiB === undefined || config.limits.minFreeMiB === 0 ||
    number(config.limits.minFreeMiB, 1000000), 'limits.minFreeMiB');
  valid(config.limits.jobMiB <= config.limits.ramMiB, 'limits.ramMiB');
  return config;
}

export function detectPreset(cwd) {
  const exists = file => !!fileInfo(join(cwd, file));
  if (exists('ProjectSettings/ProjectVersion.txt')) return 'unity';
  if (exists('package.json')) return 'node-next';
  if (['pyproject.toml', 'requirements.txt', 'setup.py'].some(exists)) return 'python';
  if (exists('playable.config.json') || (exists('index.html') && /\bmraid\b/i.test(readFileSync(join(cwd, 'index.html'), 'utf8')))) return 'playable-ads';
  if (exists('index.html')) return 'static-web';
  return 'generic';
}

export function init(cwd, requested, { dryRun = false } = {}) {
  const file = join(cwd, configName);
  if (fileInfo(file)) {
    console.log(`Keeping existing ${configName}`);
    return false;
  }
  const preset = requested ?? detectPreset(cwd);
  valid(presets.includes(preset), 'preset');
  const fragment = readJson(fileURLToPath(new URL(`../presets/${preset}.json`, import.meta.url)));
  const branch = git(cwd, 'symbolic-ref', '--quiet', '--short', 'HEAD').trim();
  const config = { version: 1, preset, integrationBranch: branch, prepare: [], qa: [],
    forbidden: requiredForbidden, ...fragment, limits: { ...defaultLimits, ...fragment.limits } };
  if (preset === 'node-next') {
    const packageFile = join(cwd, 'package.json');
    const manifest = fileInfo(packageFile) ? readJson(packageFile) : {};
    const scripts = manifest.scripts ?? {};
    const dependencies = { ...manifest.dependencies, ...manifest.devDependencies };
    config.prepare[0].markerChecks = Object.keys(dependencies)
      .filter(name => /^(?:@[\w.-]+\/)?[\w.-]+$/.test(name) && !Object.hasOwn(manifest.optionalDependencies ?? {}, name))
      .map(name => `node_modules/${name}/package.json`).filter(relative);
    const manager = fileInfo(join(cwd, 'package-lock.json')) || fileInfo(join(cwd, 'npm-shrinkwrap.json'))
      ? 'npm' : fileInfo(join(cwd, 'pnpm-lock.yaml')) ? 'pnpm' : fileInfo(join(cwd, 'yarn.lock')) ? 'yarn' : 'npm';
    config.qa = ['typecheck', 'lint', 'test', 'test:integration', 'build']
      .filter(key => Object.hasOwn(scripts, key))
      .map(key => ({ name: key.replace(':', '-'), command: `${manager} run ${key}` }));
  }
  if (preset === 'python') {
    const tests = join(cwd, 'tests');
    if (fileInfo(tests)?.isDirectory()) config.qa.push({
      name: 'unittest', command: '.venv/bin/python -m unittest discover -s tests'
    });
  }
  validateConfig(config, cwd);
  if (!dryRun) writeFileSync(file, JSON.stringify(config, null, 2) + '\n', { flag: 'wx' });
  console.log(`${dryRun ? 'Would create' : 'Created'} ${configName} (${preset})`);
  return true;
}

export function safeFile(cwd, path) {
  const root = realpathSync(cwd);
  const physical = realpathSync(join(root, path));
  if (!physical.startsWith(root + sep)) throw new Error('File resolves outside the worktree');
  return physical;
}

export function patterns(paths) {
  return paths.map(path => {
    const regex = path.split(/(\*\*\/|\*\*|\*|\?)/).map(part => {
      if (part === '**/') return '(?:.*/)?';
      if (part === '**') return '.*';
      if (part === '*') return '[^/]*';
      if (part === '?') return '[^/]';
      return part.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    }).join('');
    return new RegExp(`^${regex}$`, 's');
  });
}

export function scopeErrors(plan, config, paths) {
  const permitted = patterns(plan.allowed);
  const forbidden = patterns([...requiredForbidden, ...config.forbidden]);
  return [...new Set(paths)].flatMap(path => {
    if (forbidden.some(regex => regex.test(path))) return [`Forbidden path ${path}`];
    if (!permitted.some(regex => regex.test(path))) return [`Outside plan scope ${path}`];
    return [];
  });
}

export function parsePlan(raw) {
  const block = raw.match(/^---\r?\n([\s\S]*?)\r?\n---[ \t]*(?:\r?\n|$)/);
  if (!block) throw new Error('Plan needs front matter with planner, plan_review and an allowed block list');
  const data = { allowed: [] };
  const seen = new Set();
  let field;
  for (const line of block[1].split(/\r?\n/)) {
    if (!line.trim() || line.trimStart().startsWith('#')) continue;
    const key = line.match(/^(planner|plan_review|allowed):[ \t]*(.*)$/);
    const entry = line.match(/^\s+-\s+(.+?)\s*$/);
    if (key && !seen.has(key[1])) {
      [, field] = key;
      seen.add(field);
      if (field === 'allowed' && key[2]) throw new Error('Use a block list for allowed');
      if (field !== 'allowed') data[field] = key[2].trim();
    } else if (entry && field === 'allowed') {
      const path = entry[1].replace(/^(["'])(.*)\1$/, '$2');
      if (!relative(path)) throw new Error('Invalid allowed path');
      data.allowed.push(path);
    } else throw new Error('Invalid plan front matter');
  }
  if (!['orchestrator', 'worker'].includes(data.planner) ||
      !/^(none|pending|codex|cursor|claude|router)$/.test(data.plan_review ?? '') || !data.allowed.length ||
      !raw.slice(block[0].length).trim()) throw new Error('Plan needs planner, plan_review, allowed paths and a task body');
  return data;
}

export function unityBin(cwd) {
  return process.env.UNITY_BIN ? executable(process.env.UNITY_BIN, cwd) :
    executable('unity', cwd) ?? executable('Unity', cwd);
}
