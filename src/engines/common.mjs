import { executable, projectEnv, run } from '../system.mjs';

export const installLinks = {
  codex: 'https://developers.openai.com/codex/cli/',
  cursor: 'https://cursor.com/docs/cli/overview',
  claude: 'https://code.claude.com/docs/en/setup'
};

export function binary(cwd, variable, fallback, provider) {
  const command = executable(process.env[variable] ?? fallback, cwd);
  if (!command) throw new Error(`Missing ${fallback}. See ${installLinks[provider]} and set ${variable} or PATH.`);
  return command;
}

export async function checkHelp(cwd, command, prefix, flags) {
  const outcome = await run(cwd, command, [...prefix, '--help']);
  const help = `${outcome.stdout}\n${outcome.stderr}`;
  if (outcome.code !== 0 || flags.some(flag => !new RegExp(`(?:^|[\\s,])${flag}(?=[\\s,=]|$)`, 'm').test(help))) {
    throw new Error('CLI help does not advertise the required flags. Check the installed version.');
  }
  return help;
}

export function authEnv(keys) {
  return projectEnv(Object.fromEntries(keys.filter(key => process.env[key] !== undefined)
    .map(key => [key, process.env[key]])));
}

export function jsonResult(output) {
  try {
    const data = JSON.parse(output);
    if (!data || typeof data !== 'object' || Array.isArray(data)) return { completed: false };
    return {
      completed: !data.is_error && data.subtype === 'success',
      report: typeof data.result === 'string' ? data.result : '',
      error: data.is_error || data.subtype !== 'success' ? JSON.stringify(data) : ''
    };
  } catch { return { completed: false }; }
}

export function quotaFailure(outcome, error = '') {
  return outcome.code === 75 || ((outcome.code !== 0 || error) &&
    /(?:insufficient_quota|rate[_ -]?limit(?:ed| exceeded| reached|_error)|usage[_ -]?limit|quota (?:exceeded|exhausted)|hit your (?:usage )?limit|too many requests|(?:status(?: code)?|HTTP|API Error)[ :=]*429)/i
      .test(`${outcome.stderr}\n${error}`));
}
