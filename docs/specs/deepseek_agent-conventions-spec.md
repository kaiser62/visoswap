# DeepSeek agent conventions — file prefixes and commit tags

Status: convention in force. Recorded here because it was previously oral. No code or config changes.

## 0. Applies to

Work done by a DeepSeek agent in this repo and its worktrees (`visoswap`, `visoswap-likeness-remote`,
`visoswap-likeness`, `visoswap-likeness-ios`, `visoswap-launchers`, `visoswap-master-fixes`,
`visoswap-reels`, `visoswap-likeness-bench`, `visoswap-artifacts`).

## 1. Files: `deepseek_` prefix

Every file a DeepSeek agent creates for a task carries a `deepseek_` prefix, so provenance is visible
from the path alone:

- Specs and briefs: `docs/specs/deepseek_<topic>-spec.md`, `docs/deepseek_<topic>-brief.md`.
- Throwaway investigation output: `deepseek_<topic>.py`, `deepseek_<topic>.md`, or a `deepseek_`
  prefixed directory.
- Never rename a file that existed before the task, and never add the prefix to a tracked file the
  task only edits. The prefix marks authorship of new work, not ownership of the tree.

Pre-existing names in this repo use a hyphen (`docs/deepseek-256-restorer-plan.md`,
`docs/deepseek-step2b-brief.md`, `docs/specs/deepseek-webui-off-plan.md`). Those stay as they are;
new files use the underscore. Do not mass-rename.

## 2. Commits: `[DSH]` tag

Every commit a DeepSeek agent makes starts with `[DSH] `, then a conventional commit:

```
[DSH] fix(launchers): read VISOSWAP_EXTRA_MODELS from the colab env file
[DSH] docs(specs): record the Colab restorer model change
[DSH] test(launchers): extra models reach the models and start steps
```

- Scope after the tag: `backend`, `launchers`, `webui`, `ios`, `models`, `docs`, `test`.
- 25+ commits already follow it, for example `1d4071b [DSH] fix(ios): keep an unknown playhead from
  becoming NaN` and `354c12a [DSH] feat(launchers): make the access-key gate available on Kaggle too`.
- Human commits in this repo carry no tag. Do not add `[DSH]` to a commit you did not author, and do
  not rewrite history to add it.
- Never commit `~/.visoswap/*`, `.env`, tokens, keys or model weights.

## 3. Reporting

- Every factual claim in a spec or report is labelled `MEASURED` (command run, file read) or
  `INFERRED` (reading, not executed). Mixing the two silently is the failure mode this prevents.
- A spec states what is already done versus what needs approval. Applied local changes are listed by
  path and key name only, never by value when the file holds a secret.
