import { claude } from './claude.mjs';
import { codex } from './codex.mjs';
import { cursor } from './cursor.mjs';
import { router } from './router.mjs';
import { quotaFailure } from './common.mjs';
import { redact, run } from '../system.mjs';

export const engines = { codex, cursor, claude, router };

export async function invoke(cwd, adapter, prompt, timeout) {
  const args = adapter.viaStdin ? adapter.args : [...adapter.args, '--', prompt];
  const result = await run(cwd, adapter.command, args, {
    env: adapter.env, input: adapter.viaStdin ? prompt : '', timeout
  });
  const decoded = adapter.decode(result.stdout);
  const quota = quotaFailure(result, decoded.error || (result.code !== 0 ? result.stdout : ''));
  const status = quota ? 'HANDOFF' :
    result.code === 124 ? 'TIMEOUT' :
    [130, 143].includes(result.code) || result.signal ? 'INTERRUPTED' :
    result.code !== 0 || !decoded.completed ? 'WORKER_STOPPED' :
    !decoded.report?.trim() ? 'EMPTY_REPORT' : 'COMPLETE';
  return { status, code: result.code, report: status === 'COMPLETE' ? redact(decoded.report, {
    ...process.env, ...adapter.env
  }).trim() : '' };
}
