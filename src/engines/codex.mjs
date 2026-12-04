import { authEnv, binary, checkHelp } from './common.mjs';

export async function codex(cwd, { mode, model }, provider) {
  const command = binary(cwd, provider && process.env.ROUTER_BIN ? 'ROUTER_BIN' : 'CODEX_BIN', 'codex', 'codex');
  await checkHelp(cwd, command, [], provider ? ['--ask-for-approval', '--config'] : ['--ask-for-approval']);
  const required = ['--json', '--sandbox'];
  if (model) required.push('--model');
  const help = await checkHelp(cwd, command, ['exec'], required);
  const sandbox = mode === 'fix' ? 'workspace-write' : 'read-only';
  if (!help.includes(sandbox)) throw new Error('Codex help does not advertise the requested sandbox mode.');
  const args = ['--ask-for-approval', 'never'];
  if (provider) {
    args.push('--config', 'model_provider="boss_router"',
      '--config', 'model_providers.boss_router.name="Boss Router"',
      '--config', `model_providers.boss_router.base_url=${JSON.stringify(provider.url)}`,
      '--config', 'model_providers.boss_router.wire_api="responses"',
      '--config', 'model_providers.boss_router.env_key="BOSS_ROUTER_API_KEY"');
  }
  args.push('exec', '--json', '--sandbox', sandbox);
  if (help.includes('--ephemeral')) args.push('--ephemeral');
  if (help.includes('--ignore-user-config')) args.push('--ignore-user-config');
  if (model) args.push('--model', model);
  return { command, args: [...args, '-'], env: authEnv(provider ? ['BOSS_ROUTER_API_KEY'] : ['CODEX_API_KEY', 'OPENAI_API_KEY']),
    viaStdin: true, decode };
}

function decode(output) {
  let ended = false;
  let report = '';
  const errors = [];
  try {
    for (const line of output.trim().split(/\r?\n/).filter(Boolean)) {
      const event = JSON.parse(line);
      if (!event || typeof event !== 'object') return { completed: false };
      if (event.type === 'turn.completed') ended = true;
      if (['turn.failed', 'error'].includes(event.type)) errors.push(JSON.stringify(event));
      if (event.type === 'item.completed' && event.item?.type === 'agent_message') report = event.item.text;
    }
  } catch { return { completed: false }; }
  return { completed: ended && !errors.length, error: errors.join('\n'), report };
}
