# Invoice totals are off by one cent

What the user said (verbatim): "Tổng hóa đơn trên màn hình lệch 1 xu so với file PDF khi có nhiều dòng lẻ."

Already decided:
- The PDF is correct; the screen must match it.

Example: invoice INV-DEMO-001 with 3 lines of 0.005 shows 0.02, PDF shows 0.03.

Read first: docs/billing.md

Acceptance criteria:
- Screen total equals PDF total for the example above
- Regression test added
