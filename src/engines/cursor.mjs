import { authEnv, binary, checkHelp, jsonResult } from './common.mjs';

export async function cursor(cwd, { mode, model }) {
  const command = binary(cwd, 'CURSOR_BIN', 'cursor-agent', 'cursor');
  const flags = ['--print', '--output-format', '--sandbox', '--trust'];
  if (mode !== 'fix') flags.push('--mode');
  if (model) flags.push('--model');
  const help = await checkHelp(cwd, command, [], flags);
  if (!/\benabled\b/.test(help) || (mode !== 'fix' && !/\bask\b/.test(help))) {
    throw new Error('Cursor help does not advertise sandbox enabled and ask mode.');
  }
  const args = ['--print', '--output-format', 'json', '--sandbox', 'enabled', '--trust'];
  if (mode !== 'fix') args.push('--mode', 'ask');
  if (model) args.push('--model', model);
  return { command, args, env: authEnv(['CURSOR_API_KEY']), decode: jsonResult };
}
