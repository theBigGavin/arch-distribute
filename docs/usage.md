# Usage

## Minimal workflow (dispatch into the same repo)

```yaml
on:
  push:
    branches: [main]
permissions:
  contents: read
  issues: write
jobs:
  distribute:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: theBigGavin/arch-distribute@main
        with:
          token: ${{ secrets.GITHUB_TOKEN }}
```

## Rules file

Create `.arch-distribute/rules.json` (path configurable via `rules_file`):

```json
[
  {
    "pattern": "docs/**",
    "title_prefix": "[docs]",
    "labels": ["documentation"],
    "body_template": "New documentation landed:\n\n{{files}}\n\nCommits:\n\n{{commits}}"
  },
  {
    "pattern": ["commit:feat", "commit:fix"],
    "title_prefix": "[feat]",
    "labels": ["enhancement"],
    "body_template": "Feature work pushed:\n\n{{commits}}"
  }
]
```

## Pattern reference

- `docs/**` / `*.md` — glob over files changed by the push (subtree and basename forms supported; `**/name.ext` matches at any depth)
- `commit:feat` — any commit in the push uses that conventional-commit type; `commit:*` matches any commit
- A rule fires only when **all** of its patterns match; multiple rules can fire on one push

## Body placeholders

`{{files}}` changed files · `{{commits}}` commit list · `{{sha}}` head SHA · `{{ref}}` ref · `{{pattern}}` matched patterns

## Idempotency

Each rule embeds an idempotency key in the Issue body (`<!-- arch-distribute: sha256 -->`).
A later push matching the same rule updates the same open Issue instead of opening a duplicate,
and posts a refresh comment. Close the Issue to start a new cycle for that rule.

## Cross-repo dispatch

Set `target_repo: owner/other-repo` and pass a PAT with `repo` + `issues: write` scope as `token`.
- full usage guide: docs/usage.md

## FAQ

Q: Can one push open several Issues? A: Yes — every matching rule fires.
