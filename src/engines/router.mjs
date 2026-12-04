import { claude } from './claude.mjs';
import { codex } from './codex.mjs';

export async function router(cwd, options) {
  const { BOSS_ROUTER_BASE_URL: endpoint, BOSS_ROUTER_API_KEY: key } = process.env;
  let url;
  try { url = new URL(endpoint); } catch { throw new Error('Set BOSS_ROUTER_BASE_URL to the gateway base URL.'); }
  if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password || url.search || url.hash) {
    throw new Error('Use a gateway base URL without embedded credentials or query parameters.');
  }
  if (!key || !options.model) throw new Error('Set BOSS_ROUTER_API_KEY and pass --model for the router.');
  const base = url.href.replace(/\/$/, '');
  const protocol = process.env.BOSS_ROUTER_PROTOCOL ?? 'messages';
  if (protocol === 'responses') return codex(cwd, options, { url: base });
  if (protocol !== 'messages') throw new Error('Set BOSS_ROUTER_PROTOCOL to messages or responses.');
  return claude(cwd, options, {
    ANTHROPIC_BASE_URL: base,
    ANTHROPIC_AUTH_TOKEN: key,
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: '1'
  });
}
