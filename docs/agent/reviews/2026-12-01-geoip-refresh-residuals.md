# GeoIP refresh rewrite: code review residuals

- **Branch:** `master` (`/data/arch-deluge`), HEAD `c848015 remove libtorrentv1`
- **Round reached:** 4 completed rounds reviewed; the loop stopped at the plateau after round 5
- **Cap:** `CIRCUIT_BREAKER_ROUNDS = 10` (not reached)
- **Reviewers:** `opencode-go/deepseek-v4.1-flash:max` (A), `opencode-go/glm-5.3-flash:max` (B), both
  dispatched every round
- **Stop reason:** user-consented plateau stop (fix-induced count 4 then 4; rounds 4 and 5)

## Findings from the stopping round (round 5)

All were fixed in the working tree; none was independently re-reviewed by a later round.

| Severity | Location | Finding | Status |
| --- | --- | --- | --- |
| MEDIUM | `tests/geoip-refresh-test.sh` (`test_paths_reports_a_failed_link`) | The failed-link test took the up-to-date branch, so the after-refresh link-failure path (`start.sh` `geoip_link ... \|\| refresh_status=1`) was untested | applied, not independently re-reviewed |
| MEDIUM | `run/nobody/start.sh` (stale sweep) | `rm -rf <dir>/.geoip.*` destroyed any user file sharing the prefix | applied, not independently re-reviewed |
| LOW | `run/nobody/start.sh` (symlink guard) | A dangling symlink at `dat_path` was refused forever, so the database was never downloaded | applied, not independently re-reviewed |
| LOW | `run/nobody/start.sh` (`geoip_link`) | `ln -sfn` onto a real directory created `GeoIP.dat/GeoIP.dat` and returned success | applied, not independently re-reviewed |
| LOW | `tests/geoip-refresh-test.sh` (trap) | Trap ran `rm -rf ""` and printed an error when `WORK` was empty | applied, not independently re-reviewed |
| LOW | `tests/geoip-refresh-test.sh` (comment) | Comment claimed a 2 MiB fixture was above the size floor; it is below it | applied, not independently re-reviewed |
| LOW | `run/nobody/start.sh` (`GEOIP_MIN_DAT_BYTES`) | A partial download larger than the 3 MiB floor, left by an image predating this fix, is treated as fresh for up to seven days; a size gate alone cannot distinguish it from a complete database | not fixed; limitation documented in the code comment |

## Provenance

```text
Round 1: 0 high, 3 medium, 4 low - 7 new, 0 fix-induced
  fixes: start.sh freshness gate uses the size floor first; per-attempt cap --max-time 120 --retry 0;
         fresh-path link assertion; link-failure warn + status; first-run message wording;
         stale temp-dir sweep; dead expect_empty helper deleted
  evidence: 8 RED tests first (exit 127 undefined), then per-fix RED -> GREEN, mutation check for the
            fresh-path link (mutant survived 15/15 before the assertion, fails 1/15 after)

Round 2: 0 high, 1 medium, 4 low - 2 new, 3 fix-induced
  fixes: age-branch test uses a real-sized fixture; first-run message branches on existence;
         permission-based link-failure test replaced with a regular-file parent;
         dead utils.sh stub removed; test filter accepts a full name and fails when nothing ran
  evidence: RED "expected output to contain: outdated"; RED "0 tests, 0 failures" exit 0 for a full
            test name; RED for the missing "no database is available" message

Round 3: 0 high, 2 medium, 6 low - 3 new, 5 fix-induced
  fixes: harness strips any main invocation and refuses to source otherwise; first-run success test;
         three-way freshness message; link status on the up-to-date path; exact --max-time 120;
         exact mirror URLs and geoip() arguments; sweep hoisted to geoip_paths; symlink refusal
  evidence: mutants for each (indented main -> harness refuses; message renamed -> caught; 120 -> 9999
            -> caught; sweep removed -> caught; symlink guard removed -> caught)

Round 4: 0 high, 1 medium, 5 low - 2 new, 4 fix-induced
  fixes: keep-claim predicate requires a usable file; floor raised to 3 MiB with a 4 MiB fixture and a
         2 MiB partial test; exact mirror URLs + geoip() argument capture; age + failed-refresh fixture;
         up-to-date link-failure test; gunzip/mv failure tests via PATH stubs
  evidence: 2 RED tests, then 8 mutants each caught exactly once

Round 5: 0 high, 2 medium, 5 low - 3 new, 4 fix-induced
  fixes: failed-link test now exercises the after-refresh path; sweep restricted to the
         .geoip-refresh.* directory template; dangling symlink cleared; directory-at-link-path refused;
         trap no longer passes an empty path; 2 MiB comment corrected; floor residual documented
  evidence: 3 RED tests, then 4 mutants caught (after the user-file assertion was corrected to share
            the reserved prefix), trap noise verified absent
```

## Verification gap

The stopping round's fixes were never re-reviewed. What has been verified since the last reviewer pass:

- `bash tests/geoip-refresh-test.sh` -> 31 tests, 0 failures, exit 0 (uid 99)
- `bash -n` clean on both files; `shellcheck -S warning` clean on both (the `SC1008` shebang finding was
  cleared in round 1 with `# shellcheck shell=bash`)
- 19 mutation tests, each caught by at least one test
- diff size 216 lines against a 166-line original (growth 50, budget 166); no file outside the change

Not verified: execution inside the built image, and the three mirrors' live behaviour per round.

## Out-of-scope notes (report-only, no fix attempted)

- `.github/workflows/*` contains no test or shellcheck job, so this 31-test suite is not run in CI.
- `rcurl.sh` decides whether to add its own `--max-time`/`--retry` defaults before appending caller
  options, so the 120 s cap depends on positional order in that external script; a reorder there would
  silently restore the 600 s / 12-retry behaviour. Pinned only by argument-assertion tests.
- `rcurl.sh` has no `--fail`, so 4xx/5xx bodies arrive with exit 0; `gzip -t` plus the size floor are
  what reject them.
