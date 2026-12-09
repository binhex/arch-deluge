# WebUI default daemon provisioning: code review residuals

- **Branch:** `master` (`/data/arch-deluge`), HEAD `bd59734` (change uncommitted; `BASE_REF` = `origin/master`)
- **Round reached:** 5 completed rounds reviewed; the loop stopped at the plateau after round 5
- **Cap:** `CIRCUIT_BREAKER_ROUNDS = 10` (not reached)
- **Reviewers:** `opencode-go/deepseek-v4.1-flash:max` (A), `opencode-go/glm-5.3-flash:max` (B), both
  dispatched every round
- **Stop reason:** user-consented plateau stop (fix-induced count 4 then 4; rounds 4 and 5)

## Findings from the stopping round (round 5)

All were fixed in the working tree; none was independently re-reviewed by a later round.

| Severity | Location | Finding | Status |
| --- | --- | --- | --- |
| MEDIUM | `tests/webui-autoconnect-test.sh` (new `test_two_field_auth_line_is_accepted`) | The documented two-field `localclient:<pw>` auth rule had no fixture, so mutating it to a three-field-only check left all 50 tests green | applied, not independently re-reviewed |
| MEDIUM | `docs/agent/specs/2026-12-09-webui-default-daemon-design.md` (loader rules) | The spec's "header followed by text that does not parse is a `ConfigError`" rule was broader than the code, which (like Deluge's own `find_json_objects`) salvages a nested fragment that still decodes | applied, not independently re-reviewed |
| LOW | `tests/webui-autoconnect-test.sh` (new `test_non_utf8_auth_is_reported_as_unreadable`) | The auth reader's `UnicodeDecodeError` branch was untested, unlike its config-side twin | applied, not independently re-reviewed |
| LOW | `run/nobody/webui_autoconnect.py` (`repair_hostlist`) | The loopback match ignored the port, so a user's second loopback entry naming another daemon's port had its password overwritten; credentials are now re-synced only on `DAEMON_PORT` | applied, not independently re-reviewed |
| LOW | `run/nobody/webui_autoconnect.py` (`save_config`) + spec decision row | A rewritten `hostlist.conf` kept a loose mode, so a *rotated* password could land in a 0644 file where Deluge writes 0600; `hostlist.conf` is now always 0600, `web.conf` still keeps the user's mode | applied, not independently re-reviewed |
| LOW | `tests/webui-autoconnect-test.sh` (exit trap) | The trap ran a bare `rm -rf` when no test matched the filter | applied, not independently re-reviewed |
| LOW | `run/nobody/start.sh` (`webui_autoconnect`) | It logged "Provisioning WebUI default daemon..." even with `ENABLE_WEBUI_AUTOCONNECT=no`, contradicting the documented opt-out; now "Checking..." | applied, not independently re-reviewed |
| LOW | `docs/agent/specs/2026-12-09-webui-default-daemon-design.md` (Testing) | The spec's how-to omitted the suite's non-root precondition | applied, not independently re-reviewed |
| LOW | `run/nobody/webui_autoconnect.py` (module header) | The PEP 604 union hints needed Python 3.10 at import, undeclared and invisible to `py_compile`; `from __future__ import annotations` now defers them | applied, not independently re-reviewed |

## Provenance

```text
Round 1: 0 high, 3 medium, 6 low - 9 new, 0 fix-induced
  fixes: tests: web.conf key preservation on fill/repoint; helper: rewrite keeps the file's mode,
         write-failure message carries the cause, duplicated fill/repoint branches merged, argparse
         SystemExit caught; tests: uppercase NO, ::1 loopback, empty env value, leftover-temp sweep,
         argv misuse, unused STUBBIN/FIXTURES removed
  evidence: 8 RED reproductions (mutation or pre-fix run) before each fix, suite 24 -> 32
  deferred: .gitignore for __pycache__ (Scope Gate: user chose Defer)

Round 2: 0 high, 2 medium, 4 low - 3 new, 3 fix-induced
  fixes: helper: empty config file treated as absent, temp file unlinked on a failed save; tests:
         remote-default + loopback-append interaction, umask pinned to 000
  evidence: 3 RED reproductions; suite 32 -> 39

Round 3: 0 high, 1 medium, 5 low - 4 new, 2 fix-induced
  fixes: helper: loader no longer promotes a version header from a truncated file, sweep reaches the
         symlink target's directory and runs on the disabled path, hostlist parse warning carries the
         cause, auth takes the last localclient line; spec: positional filter wording
  evidence: 6 RED reproductions; suite 39 -> 44

Round 4: 0 high, 3 medium, 5 low - 4 new, 4 fix-induced
  fixes: helper: trailing offset tracked from the last good decode, non-string host ids rejected,
         non-UTF-8 handled per file, auth field count matched to Deluge (2 or 3); spec + ADR 0001:
         sweep step, loader rules, opt-out clause, mode note; tests: truncated-at-EOF, whitespace-only,
         header-only hostlist, non-UTF-8, hostlist version header
  evidence: 7 RED reproductions; suite 44 -> 50

Round 5: 0 high, 2 medium, 7 low - 5 new, 4 fix-induced
  fixes: helper: two-field auth accepted, port guard on credential re-sync, hostlist always 0600,
         deferred annotations; start.sh: "Checking..." banner; spec: salvage rule, mode row, non-root
         note, python floor; tests: two-field auth, non-UTF-8 auth, port guard, hostlist mode, trap
  evidence: 4 RED reproductions (mutation) + a trap-noise check; suite 50 -> 53
```

## Verification gap

The stopping round's fixes were never re-reviewed. What has been verified since the last reviewer pass:

- `bash tests/webui-autoconnect-test.sh` -> 53 tests, 0 failures (non-root)
- `bash tests/geoip-refresh-test.sh` -> 31 tests, 0 failures
- `shellcheck` and `shfmt -d -i 2 -ci` clean on `run/nobody/start.sh` and the suite; `py_compile` clean
- `markdownlint` clean on `README.md`, the spec and the ADRs at the repo's 120-character allowance
- Each of the round's fixes was mutation-verified: reverting it makes the named test fail

Not verified: execution inside the built image, and the spec's five "Verification before release"
container checks.

## Out-of-scope notes (report-only, no fix attempted)

- `docs/agent/plans/2026-12-09-webui-default-daemon.md` still describes `read_localclient_password` as
  taking the *first* `localclient` line, and carries the original 24-test expectations. The code and
  the suite take the last line (Deluge keys accounts by username). The plan is a historical document.
- The repo has no `.gitignore`, so `python3 -m py_compile` leaves `run/nobody/__pycache__` untracked.
  Deferred by the Scope Gate (see the deferred ledger).
