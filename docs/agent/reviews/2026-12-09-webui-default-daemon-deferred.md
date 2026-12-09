# WebUI default daemon provisioning: deferred review findings

- **Branch:** `master` (`/data/arch-deluge`), `BASE_REF` = `origin/master`
- **Round reached:** 1 (the finding was raised in round 1 and put to the Scope Gate then)
- **Reviewers:** `opencode-go/deepseek-v4.1-flash:max` (A), `opencode-go/glm-5.3-flash:max` (B)
- **Why deferred:** the fix would create a file the change never touched; the user chose "Defer to
  ledger" at the Scope Gate rather than widening the diff.

| Severity | Location | Finding | Status |
| --- | --- | --- | --- |
| LOW | `.gitignore` (missing, repo root) | The repo has no `.gitignore`, so the `python3 -m py_compile` gate leaves `run/nobody/__pycache__/*.pyc` as untracked noise and `git add -A` would commit it | not fixed — outside this change |

The stray `run/nobody/__pycache__` produced during this review was deleted; it reappears whenever the
plan's `py_compile` gate runs.
