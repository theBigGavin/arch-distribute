# arch-distribute

**Rules-as-a-file: one committed `rules.json` decides which push produces which Issue — unlike `actions-first-issues` / `automatic-issue-creation` and similar actions, where routing logic rots as scattered `if:` stanzas inside workflow YAML.**

A single-file GitHub Actions composite action that turns every `git push` into tracked, labeled Issues in any repository you point it at. Zero dependencies beyond `bash` + `jq` on the runner. It reads your product repo, never writes to it; it only writes Issues.

> Status: open-source beta, free during beta. A hosted edition is in preparation; nothing is promised to stay free forever.

## Why

Solo maintainers don't fail at tooling — they fail at distribution. Work lands in a repo and dies there: no one (including future-you) knows what a push actually produced. `arch-distribute` makes every push leave an auditable trace as an Issue, using one declarative rule table instead of bespoke glue in every workflow.

## How it works

```
git push (main)
  └─> workflow runs arch-distribute
        ├─ collects commit-message conventional prefixes + newly added file paths
        ├─ matches them against rules.json  ← the single source of truth
        └─ creates or updates an Issue in the target repo
             └─ idempotency: an unclosed Issue for the same pattern
                is updated (as a comment), never duplicated
                (key = pattern hash, stored as an HTML comment in the Issue body)
```

## Quick start

1. In your repo, create `.arch-distribute/rules.json`:

```json
[
  {
    "pattern": "docs/**",
    "title_prefix": "[docs]",
    "labels": ["documentation"],
    "body_template": "New documentation files landed:\n\n{{files}}\n\nLatest commits:\n\n{{commits}}"
  },
  {
    "pattern": "commit:feat",
    "title_prefix": "[feat]",
    "labels": ["enhancement"],
    "body_template": "Feature work pushed:\n\n{{commits}}"
  }
]
```

2. Add `.github/workflows/distribute.yml`:

```yaml
name: Distribute
on:
  push:
    branches: [main]
jobs:
  distribute:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with: { fetch-depth: 0 }
      - uses: theBigGavin/arch-distribute@main
        with:
          token: ${{ secrets.GITHUB_TOKEN }}  # optional; the action defaults to the built-in token
```

That's it. `GITHUB_TOKEN` can open Issues in the same repo; to open Issues in **another** repo, pass a PAT with `repo` scope as `token` and set `target_repo`.

## Inputs

| Input | Default | Meaning |
|---|---|---|
| `token` | `github_token` (sentinel → the workflow's `github.token`) | Token used to write Issues (`GITHUB_TOKEN` for same-repo, PAT for cross-repo) |
| `target_repo` | `self` (sentinel → `github.repository`) | `owner/repo` that receives the Issues |
| `rules_file` | `.arch-distribute/rules.json` | Path to the rules table inside the source repo |
| `base_ref` | push base SHA | Only this range of commits is analyzed |

## Pattern syntax

| Pattern | Matches |
|---|---|
| `commit:<type>` | any pushed commit whose message starts with a conventional-commit `<type>(...)?!?:` prefix (`feat`, `fix`, `docs`, `chore`, …) |
| `commit:*` | any pushed commit |
| `path:<glob>` | newly **added** files matching the glob, e.g. `path:docs/**`, `path:*.md` |
| `<bare glob>` | same as `path:<glob>` (shorthand) |

A rule fires if **all** its patterns match. `rules.json` is a JSON array; first matching rule wins per (rule × run), and each fired rule maps to exactly one tracked Issue.

## Idempotency

The action appends `<!-- arch-distribute: <sha256(rule-key)> -->` to each Issue body it manages. On the next run, any unclosed Issue carrying the same key is updated with a comment instead of a second Issue being opened. Close the Issue and the next matching push opens a fresh one.

## Design rules this project lives by

- **One source of truth.** `rules.json` is it. If you find yourself writing `if:` logic in the workflow YAML, you are using it wrong.
- **Composite action, single file.** `action.yml` + `bash` + `jq`. No Docker, no npm, no releases to chase.
- **Read-only on your code, write-only on Issues.** It never touches your files, branches, or production.

## Development

Edit `action.yml`, test locally with [act](https://github.com/nektos/act) or by pushing to a scratch repo; the `distribute.yml` workflow in this repo dogfoods the action on every push to `main`.

## License

MIT
