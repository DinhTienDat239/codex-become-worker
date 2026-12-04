#!/usr/bin/env node
import { readFileSync, writeFileSync, existsSync } from 'node:fs';

const args = process.argv.slice(2);
const codex = args.includes('--ask-for-approval') || args.includes('exec');
const claude = args.includes('--permission-mode');
if (args.includes('--help')) {
  console.log('--ask-for-approval --config --json --sandbox read-only workspace-write enabled --model --print --trust --output-format --mode ask --permission-mode acceptEdits plan --tools --strict-mcp-config --mcp-config --setting-sources --no-session-persistence --permission-prompts');
  process.exit(0);
}

const prompt = codex || claude ? readFileSync(0, 'utf8') : args.at(-1);
const action = process.env.BOSS_FAKE_ACTION;
const path = process.env.BOSS_FAKE_FILE ?? 'src.txt';
const completePlan = (planner, reviewer) => `---\nplanner: ${planner}\nplan_review: ${reviewer}\nallowed:\n  - ${path}\n---\n\nAdd a feature and verify it.\n`;
if (process.env.BOSS_FAKE_GATE) {
  writeFileSync(process.env.BOSS_FAKE_GATE + '.ready', '');
  while (!existsSync(process.env.BOSS_FAKE_GATE + '.release')) {
    await new Promise(resolve => setTimeout(resolve, 25));
  }
}

let report = 'Observed the requested behavior.';
if (prompt.includes('Review git diff')) {
  report = JSON.stringify([
    { severity: 'critical', location: 'src.txt:1', problem: 'Hypothesis' },
    { severity: 'major', location: 'src.txt:2', problem: 'Wrong value', steps: ['Compare the two lines'],
      expected: 'Different lines', actual: 'Equal lines' }
  ]);
} else if (prompt.includes('Write a complete implementation plan')) {
  report = completePlan('worker', 'none');
} else if (prompt.includes('Return only the full corrected Markdown plan')) {
  report = completePlan('orchestrator', 'pending');
} else if (prompt.includes('Implement the plan')) {
  if (codex && !args.includes('workspace-write')) process.exit(4);
  if (claude && !args.includes('acceptEdits')) process.exit(4);
  if (!codex && !claude && args.includes('--mode')) process.exit(4);
  if (action !== 'unchanged') writeFileSync(path, 'worker change\n');
  report = 'Status: COMPLETE\n\nImplemented and checked.';
} else {
  if (codex && !args.includes('read-only')) process.exit(4);
  if (claude && !args.includes('plan')) process.exit(4);
  if (!codex && !claude && !args.includes('ask')) process.exit(4);
}
if (action === 'quota') {
  writeFileSync('.env.local', 'pending outside scope\n');
  console.error('API Error 429');
  process.exit(1);
}
if (action === 'early') {
  console.error('Process stopped');
  process.exit(9);
}
if (action === 'real-quota') {
  console.log(JSON.stringify({ type: 'turn.failed', error: { message: 'Your usage limit was reached.' } }));
  process.exit(1);
}
if (action === 'timeout') await new Promise(resolve => setTimeout(resolve, 5000));
if (action === 'empty') report = '';
if (action === 'partial') report = 'Status: INCOMPLETE\n\nWork remains.';
if (action === 'echo-auth') report = `Credential output ${process.env.OPENAI_API_KEY}`;
if (action === 'write-readonly') writeFileSync('unwanted.txt', 'outside the snapshot contract');
if (action === 'response-router' && (!process.env.BOSS_ROUTER_API_KEY || !args.some(arg => arg.includes('wire_api="responses"')))) process.exit(4);
if (action === 'message-router' && (!process.env.ANTHROPIC_AUTH_TOKEN || !process.env.ANTHROPIC_BASE_URL || process.env.ANTHROPIC_API_KEY)) process.exit(4);
if (codex) {
  console.log(JSON.stringify({ type: 'item.completed', item: { type: 'agent_message', text: report } }));
  if (action !== 'no-completion') console.log(JSON.stringify({ type: 'turn.completed' }));
} else {
  console.log(JSON.stringify({ type: 'result', subtype: 'success', is_error: false, result: report }));
}
