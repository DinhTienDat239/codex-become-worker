import { authEnv, binary, checkHelp, jsonResult } from './common.mjs';

export async function claude(cwd, { mode, model, allowClaude }, routerEnv) {
  if (!allowClaude) throw new Error('Running Claude Code requires --allow-claude to consent to provider usage.');
  const command = binary(cwd, routerEnv && process.env.ROUTER_BIN ? 'ROUTER_BIN' : 'CLAUDE_BIN', 'claude', 'claude');
  const flags = ['--print', '--output-format', '--tools', '--permission-mode', '--strict-mcp-config',
    '--mcp-config', '--setting-sources', '--no-session-persistence'];
  if (model) flags.push('--model');
  const help = await checkHelp(cwd, command, [], flags);
  const permission = mode === 'fix' ? 'acceptEdits' : 'plan';
  if (!help.includes(permission)) throw new Error('Claude help does not advertise the requested permission mode.');
  const tools = mode === 'fix' ? 'Read,Glob,Grep,Edit,Write' : 'Read,Glob,Grep';
  const args = ['--print', '--output-format', 'json', '--permission-mode', permission, '--tools', tools,
    '--no-session-persistence', '--strict-mcp-config', '--mcp-config', '{"mcpServers":{}}', '--setting-sources', ''];
  if (help.includes('--permission-prompts')) args.push('--permission-prompts', 'none');
  if (model) args.push('--model', model);
  const env = routerEnv ? { ...authEnv([]), ...routerEnv } :
    authEnv(['ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN', 'CLAUDE_CODE_OAUTH_TOKEN']);
  return { command, args, env, viaStdin: true, decode: jsonResult };
}
