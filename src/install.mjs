import { copyFileSync, mkdirSync, readFileSync, readdirSync, realpathSync, rmdirSync, rmSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join, relative, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import { configName, init, presets } from './config.mjs';
import { atomic, fileInfo, git, hash, locked, readJson, redact, writeJson } from './system.mjs';

const name = 'your-ai-become-boss';
const source = fileURLToPath(new URL('..', import.meta.url));
const canonical = `skills/${name}`;
const localSkill = `.agents/${canonical}`;
const claudeSkill = `.claude/${canonical}/SKILL.md`;
const manifestName = '.boss-install.json';
const start = '<!-- your-ai-become-boss:start -->';
const end = '<!-- your-ai-become-boss:end -->';
const agentsBlock = `\n\n${start}\nFor worker orchestration, read [the skill](${localSkill}/SKILL.md).\n${end}\n`;

function sourceFiles(path) {
  return readdirSync(join(source, path), { withFileTypes: true }).flatMap(entry => {
    const file = `${path}/${entry.name}`;
    return entry.isDirectory() ? sourceFiles(file) : entry.isFile() ? [file] : [];
  });
}

function checkPath(root, path) {
  if (path.startsWith('..' + sep) || path === '..') throw new Error('Install path must stay within its root');
  let current = root;
  const parts = path.split(sep);
  for (const [index, part] of parts.entries()) {
    current = join(current, part);
    const info = fileInfo(current);
    if (info && (info.isSymbolicLink() || (index < parts.length - 1 ? !info.isDirectory() : !info.isFile()))) {
      throw new Error(`Install path conflicts with an existing file or symlink: ${path}`);
    }
  }
  return current;
}

function options(args) {
  const settings = {};
  for (let index = 0; index < args.length; index++) {
    const arg = args[index];
    if (['--global', '--dry-run', '--uninstall', '--help', '-h'].includes(arg)) settings[arg] = true;
    else if (arg === '--preset' && presets.includes(args[index + 1])) settings.preset = args[++index];
    else if (!arg.startsWith('-') && !settings.target) settings.target = arg;
    else throw new Error(`Unknown installer argument ${arg}`);
  }
  if (settings['--global'] && (settings.target || settings.preset)) throw new Error('Global install takes neither a target nor a preset');
  return settings;
}

function report(action, path) { console.log(`${action} ${path}`); }

function backup(gitDir, file) {
  const data = readFileSync(file);
  const dir = join(gitDir, 'boss-installer-backups');
  mkdirSync(dir, { mode: 0o700, recursive: true });
  const path = join(dir, `AGENTS-${hash(data)}.md`);
  if (!fileInfo(path)) writeFileSync(path, data, { mode: 0o600, flag: 'wx' });
}

function pruneParents(root, path) {
  let parent = dirname(path);
  while (parent !== root) {
    if (['.agents', '.claude', '.codex', 'skills'].includes(relative(root, parent).split(sep).at(-1)) ||
        !fileInfo(parent)?.isDirectory() || readdirSync(parent).length) break;
    rmdirSync(parent);
    parent = dirname(parent);
  }
}

function pointer(path) {
  return `---\nname: ${name}\ndescription: Coordinate headless AI workers in Git worktrees.\n---\n\nRead and follow [the canonical skill](${path}) before dispatching workers.\n`;
}

function installPaths(root, skill, global) {
  const files = new Map();
  files.set(`${skill}/SKILL.md`, { data: readFileSync(join(source, 'skill', name, 'SKILL.md')), mode: 0o644 });
  for (const file of ['bin/boss', ...sourceFiles('src').filter(file => !file.endsWith('/install.mjs')), ...sourceFiles('presets')]) {
    files.set(`${skill}/${file}`, { data: readFileSync(join(source, file)), mode: file === 'bin/boss' ? 0o755 : 0o644 });
  }
  for (const stub of global ? [claudeSkill, `${localSkill}/SKILL.md`] : [claudeSkill]) {
    if (!files.has(stub)) files.set(stub, { data: Buffer.from(pointer(relative(dirname(stub), `${skill}/SKILL.md`))), mode: 0o644 });
  }
  const paths = new Map([...files].map(([path, value]) => [path, { ...value, target: checkPath(root, path) }]));
  return paths;
}

function updateAgents(root, gitDir, previous, uninstall, dryRun) {
  if (!gitDir) return false;
  const file = checkPath(root, 'AGENTS.md');
  if (!fileInfo(file)) return false;
  const raw = readFileSync(file, 'utf8');
  let next;
  if (uninstall) {
    if (!previous) return false;
    if (!raw.includes(agentsBlock)) {
      if (raw.includes(start)) { report('Keeping edited', 'AGENTS.md pointer'); return true; }
      return false;
    }
    next = raw.replace(agentsBlock, '');
  } else {
    if (raw.includes(start) || raw.includes(end)) return previous;
    next = raw + agentsBlock;
  }
  report(dryRun ? 'Would update' : 'Updating', 'AGENTS.md (backup in Git metadata)');
  if (!dryRun) {
    backup(gitDir, file);
    atomic(file, next, fileInfo(file).mode & 0o777);
  }
  return !uninstall;
}

async function main() {
  const opts = options(process.argv.slice(2));
  if (opts['--help'] || opts['-h']) {
    console.log('Usage: bash install.sh [TARGET | --global] [--preset PRESET] [--dry-run] [--uninstall]');
    return;
  }
  const global = !!opts['--global'];
  const uninstall = !!opts['--uninstall'];
  const dryRun = !!opts['--dry-run'];
  const root = realpathSync(global ? homedir() : git(resolve(opts.target ?? '.'), 'rev-parse', '--show-toplevel').trim());
  const gitDir = global ? null : git(root, 'rev-parse', '--path-format=absolute', '--git-common-dir').trim();
  const codexHome = global ? resolve(process.env.CODEX_HOME ?? join(root, '.codex')) : null;
  const skill = global ? relative(root, join(codexHome, canonical)) : localSkill;
  const files = installPaths(root, skill, global);
  const manifest = checkPath(root, `${skill}/${manifestName}`);
  const execute = () => {
    const previous = fileInfo(manifest) ? readJson(manifest) : { files: {}, agents: false };
    if (!previous.files || typeof previous.agents !== 'boolean') throw new Error('Invalid installation manifest');
    const entries = Object.entries(previous.files);
    const record = { files: {}, agents: false };
    for (const [path, digest] of entries) {
      if ((!files.has(path) && (global || path !== configName)) || !/^[a-f\d]{64}$/.test(digest)) {
        throw new Error('Invalid install manifest entry');
      }
    }

    if (!global) checkPath(root, 'AGENTS.md');
    if (uninstall) {
      if (!fileInfo(manifest)) { console.log('No managed installation found'); return; }
      for (const [path, digest] of entries) {
        const target = checkPath(root, path);
        if (!fileInfo(target)) continue;
        if (hash(readFileSync(target)) !== digest) {
          record.files[path] = digest;
          report('Keeping edited', path);
          continue;
        }
        report(dryRun ? 'Would remove' : 'Removing', path);
        if (!dryRun) { rmSync(target); pruneParents(root, target); }
      }
      record.agents = updateAgents(root, gitDir, previous.agents, true, dryRun);
      if (!dryRun) {
        if (Object.keys(record.files).length || record.agents) writeJson(manifest, record);
        else { rmSync(manifest); pruneParents(root, manifest); }
      }
      return;
    }

    if (!global) checkPath(root, configName);
    for (const [path, { target, data }] of files) {
      if (!fileInfo(target)) continue;
      const current = hash(readFileSync(target));
      if (!Object.hasOwn(previous.files, path) || (previous.files[path] !== current && hash(data) !== current)) {
        throw new Error(`Existing file preserved: ${path}`);
      }
    }
    if (!global) {
      const created = init(root, opts.preset, { dryRun });
      if (previous.files[configName]) record.files[configName] = previous.files[configName];
      if (created && !dryRun) record.files[configName] = hash(readFileSync(join(root, configName)));
    }
    for (const [path, { data, mode, target }] of files) {
      report(dryRun ? 'Would install' : 'Installing', path);
      if (dryRun) continue;
      mkdirSync(dirname(target), { recursive: true });
      if (fileInfo(target)) {
        const old = readFileSync(target);
        if (hash(old) !== hash(data)) {
          const directory = gitDir ? join(gitDir, 'boss-installer-backups') : join(root, skill, '.backups');
          mkdirSync(directory, { mode: 0o700, recursive: true });
          const copy = join(directory, hash(old));
          if (!fileInfo(copy)) copyFileSync(target, copy);
          atomic(target, data, mode);
        }
      } else writeFileSync(target, data, { flag: 'wx', mode });
      record.files[path] = hash(data);
    }
    record.agents = updateAgents(root, gitDir, previous.agents, false, dryRun);
    if (!dryRun) writeJson(manifest, record);
  };
  if (dryRun) await execute();
  else await locked(join(gitDir ?? root, '.your-ai-become-boss-install.lock'), execute);
}

try { await main(); } catch (error) {
  console.error(`install: ${redact(error instanceof SyntaxError ? 'Invalid JSON input' : error.message)}`);
  process.exitCode = 1;
}
