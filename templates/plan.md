---
allowed:            # files Codex may create/modify (QA fails anything else)
  - src/billing/invoice.ts
  - src/billing/invoice.test.ts
tests:              # optional: related tests run by CX_QA_TEST_RELATED (@PATHS@)
  - src/billing/invoice.test.ts
---

# Round invoice totals per line, not per invoice

## Goal
One or two sentences: what changes for the user and why.

## Facts (already verified by the orchestrator)
- `src/billing/invoice.ts:42` sums unrounded line totals, then rounds once → off-by-one-cent vs. the PDF.

## Do
1. Round each line total to 2 decimals before summing (`roundMoney`, same file line 10).
2. Add test cases: 3 lines of 0.005 → total 0.03; empty invoice → 0.

## Don't
- Don't touch the PDF renderer or currency formatting.

## Acceptance criteria
- [ ] New tests fail on the old code and pass on the new code
- [ ] Typecheck, lint, tests green
