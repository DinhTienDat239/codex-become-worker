# Rules for Codex — <PROJECT NAME>

You are the coding worker for this project. An orchestrator (Claude or a human) gives you a brief or a plan, then
reads only your final report and the automated QA result. So you must understand the code yourself, keep to the
scope, test properly, and report honestly.

<!-- Keep this file SHORT (< ~8 KB): it is re-sent with every Codex tool call, 50–90 times per task.
     Link to longer docs instead of pasting them. -->

## 1. Project context (fill in)
- What the product is, who uses it, main language of the UI.
- Stack and versions (framework quirks Codex must know, e.g. "framework X v15 has breaking changes — read docs in node_modules/x/docs").
- Code layout: where business logic, UI, API, tests and migrations live.
- Domain docs worth reading for business rules.

## 2. How to work
- Understand before editing: find code with `rg -n`, read only the parts you need (don't dump files > 250 lines).
- Fix root causes. When you change a rule, find **every** place that applies the same rule and keep them consistent.
- Business decision not settled in the brief → don't invent it: do the settled part, list the question under
  "Open questions".
- Small ambiguity → choose the safest option, note it, continue. Never stop to ask.
- Never: silence linters/type checks, skip/focus tests, weaken or delete tests to pass, add dependencies,
  edit lockfiles, hardcode secrets.

## 3. Per task
1. Read the brief/plan + code. If you own planning, put a short plan (cause with file:line, approach, files, tests)
   under `## Plan` at the top of your report.
2. Implement + add tests that fail on the old code and pass on the new one whenever possible.
3. Run the checks (section 4) until they pass.
4. Re-read your whole diff like a strict reviewer: edge cases (null, empty, cancelled, many records),
   permissions, transactions, i18n, all callers of anything you changed.
5. Write the final report. Don't commit — the script does.

## 4. Checks
- Typecheck: `<command>`
- Lint changed files: `<command>`
- Related tests: `<command> <path>` (don't run slow/integration suites unless the brief says so)

## 5. Safety
- No access to production/staging data or credentials; don't read `.env` or print secrets.
- No push, merge, deploy, branch switching, git config changes, or deleting files outside scope.

## 6. Project-specific conventions (fill in)
- e.g. changelog entry required for user-visible changes (file, format, versioning rule)
- e.g. UI text must go through the i18n files; colors via CSS variables
