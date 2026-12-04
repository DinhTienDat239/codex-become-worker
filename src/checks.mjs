import { mkdtempSync, readFileSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { safeFile, unityBin } from './config.mjs';
import { executable, fileInfo, hash, readJson, run, shell, writeJson } from './system.mjs';

const skip = reason => ({ status: 'SKIPPED', reason });
const fail = reason => ({ status: 'FAIL', reason });
const pass = reason => ({ status: 'PASS', reason });

async function unity(cwd, step, timeout) {
  const bin = unityBin(cwd);
  if (!bin) return step.missing === 'skip' ? skip('Unity editor unavailable') : fail('Unity editor unavailable');
  const scratch = mkdtempSync(join(tmpdir(), 'boss-unity-'));
  try {
    const test = step.check === 'unity-tests';
    const resultFile = join(scratch, 'results.xml');
    const args = ['-batchmode', '-nographics', '-projectPath', cwd, '-logFile', join(scratch, 'editor.log')];
    if (test) args.push('-runTests', '-testPlatform', 'EditMode', '-testResults', resultFile);
    else args.push('-quit', '-executeMethod', step.method);
    const result = await run(cwd, bin, args, { timeout });
    if (result.code) return fail(`Unity exit ${result.code}`);
    if (!test) return pass('Unity build method exited successfully');
    if (!fileInfo(resultFile)?.isFile()) return fail('Unity wrote no test results');
    const xml = readFileSync(resultFile, 'utf8');
    const summary = xml.match(/<test-run\b([^>]*)>/i)?.[1] ?? '';
    if (!/\bresult=["']Passed["']/i.test(summary) || !/\bpassed=["'][1-9]\d*["']/.test(summary)) {
      return fail('Unity results contain no passing run');
    }
    return pass('Unity EditMode tests passed');
  } finally {
    rmSync(scratch, { recursive: true, force: true });
  }
}

async function check(cwd, step, timeout, env) {
  const missing = step.requires?.find(tool => !executable(tool, cwd));
  if (missing) return step.missing === 'skip' ? skip('Required executable unavailable') : fail('Required executable unavailable');
  if (step.command) {
    const result = await shell(cwd, step.command, timeout, env);
    return result.code === 0 ? pass('Exit 0') : fail(`Exit ${result.code}`);
  }
  if (step.check.startsWith('unity-')) return unity(cwd, step, timeout);
  let path;
  try {
    path = safeFile(cwd, step.path);
    if (!statSync(path).isFile()) return fail('Expected a regular file');
  } catch { return fail('Expected a file within the worktree'); }
  const bytes = statSync(path).size;
  if (step.check === 'bytes') {
    return bytes <= step.maxBytes ? pass(`${bytes} / ${step.maxBytes} bytes`) :
      fail(`${bytes} bytes exceeds ${step.maxBytes}`);
  }
  const html = readFileSync(path, 'utf8');
  if (!/<html(?:\s|>)/i.test(html)) return fail('Missing HTML document element');
  if (step.check === 'playable') {
    const withReferences = html.replace(/<!--[^]*?-->/g, '');
    const urls = [
      ...withReferences.matchAll(/(?:\b(?:src|poster|href|data)\s*=|\burl\s*\()\s*(?:"([^"]*)"|'([^']*)'|([^\s>)]+))/gi),
      ...withReferences.matchAll(/@import\s+(?:"([^"]*)"|'([^']*)')/gi)
    ].map(([, double, single, bare]) => (double ?? single ?? bare).trim());
    for (const [, double, single, bare] of withReferences.matchAll(/\bsrcset\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/gi)) {
      let candidates = (double ?? single ?? bare).trim();
      while (candidates) {
        const [url] = candidates.match(/^\S+/);
        urls.push(url.replace(/,+$/, ''));
        candidates = candidates.slice(url.length).trimStart();
        if (url.endsWith(',')) continue;
        const next = candidates.indexOf(',');
        candidates = next < 0 ? '' : candidates.slice(next + 1).trimStart();
      }
    }
    if (urls.some(url => !/^(?:$|#|data:)/i.test(url))) {
      return fail('External or separate asset reference in single-file HTML');
    }
  }
  return pass('HTML check completed');
}

export async function runSteps(task, steps, timeout, env, prepare = false) {
  const results = [];
  for (const step of steps) {
    let marker = false;
    if (prepare && step.marker) {
      marker = markersPresent(task.wt, step);
    }
    const fingerprint = markerFingerprint(task.wt, step);
    const stamp = join(task.dir, `prepare-${step.name}.json`);
    if (marker && fileInfo(stamp) && readJson(stamp) === fingerprint) {
      results.push({ name: step.name, ...pass('Dependency marker and inputs match') });
      continue;
    }
    let result = await check(task.wt, step, timeout, env);
    if (prepare && step.marker && result.status === 'PASS') {
      try {
        if (!markersPresent(task.wt, step)) throw new Error('Missing marker');
        writeJson(stamp, fingerprint);
      } catch { result = fail('Preparation did not produce its worktree marker'); }
    }
    results.push({ name: step.name, ...result });
    if (prepare && result.status !== 'PASS') break;
  }
  return results;
}

function markersPresent(cwd, step) {
  try {
    safeFile(cwd, step.marker);
    return (step.markerChecks ?? []).every(path => statSync(join(cwd, path)).isFile());
  } catch { return false; }
}

function markerFingerprint(cwd, step) {
  const contents = (step.inputs ?? []).map(path => {
    try { return hash(readFileSync(safeFile(cwd, path))); } catch { return null; }
  });
  return hash(JSON.stringify([step, contents]));
}
