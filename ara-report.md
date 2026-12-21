# arch-rule-audit report

- rules file: `AGENTS.md` · rules found: 3 · changed files: 1
- base: `main~1` · head: `ab7a1dd`

| # | rule (file:line) | verdict | evidence |
|---|------------------|---------|----------|
| 4 | AGENTS.md:4 | violated | 8:+const model = { vendor: "deepseek-v4" }; |
| 5 | AGENTS.md:5 | violated | inner-circle file imports outer-circle module in diff |
| 6 | AGENTS.md:6 | undecidable | no deterministic probe for this rule kind |

**verdict: 2 violated / 3 rules audited**
