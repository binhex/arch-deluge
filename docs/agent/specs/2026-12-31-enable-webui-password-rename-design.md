# Rename the web UI password toggle to ENABLE_WEBUI_PASSWORD

- **Status:** approved design (grilled 2026-12-31), implementation pending
- **Date:** 2026-12-31
- **Target:** `/data/arch-deluge`, branch `master` only (ADR 0003)
- **Follows:** issue #18 web UI password feature (spec
  `docs/agent/specs/2026-12-31-webui-password-disable-design.md`), which is implemented in the
  working tree but uncommitted and unreleased

## Problem

The uncommitted issue #18 feature names its opt-out variable after the archived `arch-delugevpn`
image (`DELUGE_ENABLE_WEBUI_PASSWORD`, settled in ADR 0005). That name differs from this image's
own convention (`ENABLE_WEBUI_AUTOCONNECT`). The operator wants `ENABLE_WEBUI_PASSWORD` instead.
The previous literal is recorded in ADR 0005 and in the superseding ADR 0007; it is not repeated
in this spec because it must survive only in ADR history.

Facts verified before design:

- The feature is **uncommitted and unreleased**: HEAD `18070a9`, latest tag `2.2.0-9-05` predates
  it; no user has either variable name from a published image.
- The name appears in code (`run/nobody/webui_password.py`, `run/nobody/start.sh`,
  `build/root/install.sh`), tests (`tests/webui-password-test.sh`), README, the issue #18 spec and
  plan, the glossary, and current ADRs 0004/0006.

## Goal

`ENABLE_WEBUI_PASSWORD` is the sole environment-variable name for disabling the Deluge Web UI
login. Its behaviour is byte-for-byte the behaviour designed for issue #18: default `yes`, only
`no` (case-insensitive, surrounding whitespace trimmed) disables, unrecognised non-empty values
warn and leave the password enabled. The old name is not read and causes no warning; it survives
only in ADR 0005 (superseded history) and ADR 0007 (the rename record).

## Scope

**In scope (all on `master`):**

- `run/nobody/webui_password.py` — `ENV_VAR = "ENABLE_WEBUI_PASSWORD"`, module docstring, and the
  exposure warning string
- `run/nobody/start.sh` — selector reads `ENABLE_WEBUI_PASSWORD` and warns with the new name
- `build/root/install.sh` — `env_vars` entry `"ENABLE_WEBUI_PASSWORD:yes:false:false"`
- `tests/webui-password-test.sh` — rename all env assignments/unsets/expected strings; add tests
  that the old name is ignored by both the helper and the `start.sh` selector
- `README.md` — usage line `-e ENABLE_WEBUI_PASSWORD=<yes|no> \` and the Notes paragraph
- `docs/agent/specs/2026-12-31-webui-password-disable-design.md` — rename every occurrence and
  update its settled-decision row 3
- `docs/agent/plans/2026-12-31-webui-password-disable.md` — rename every occurrence and update the
  counts in its historical banner
- `docs/agent/decisions/0004-runtime-auth-hook-for-passwordless-webui.md`,
  `docs/agent/decisions/0006-hook-grants-admin-in-memory.md` — rename occurrences
- glossary entry (*Passwordless web UI*) — already updated to `ENABLE_WEBUI_PASSWORD=no`
- ADR 0005 (superseded-by-0007 banner already added, body keeps the old name as history) and ADR
  0007 (rename record; already written)

**Out of scope:** accepting or warning about the old variable name; changing defaults, parsing or
failure behaviour; `arch-delugevpn`; the `libtorrentv1` branch (ADR 0003); base-image
healthcheck/`portset.sh`; rewriting ADR 0005's historical body; the historical review ledgers.

## Settled decisions

Carried from the 2026-12-31 grill. Each row names the rejected alternative and its record.

| # | Decision | Rejected alternative | Record |
| --- | --- | --- | --- |
| 1 | The variable is `ENABLE_WEBUI_PASSWORD` (default `yes`) | Keep the previous arch-delugevpn-derived name | ADR 0007 |
| 2 | The old name is dropped: neither read nor warned about | Old name as fallback; warn when old name is set | ADR 0007 |
| 3 | Rename only — default `yes`, only `no` disables, unrecognised values warn and stay enabled | Also flip the default to `no` | ADR 0007 |
| 4 | Rename all operational occurrences (code, tests, README, spec, plan, glossary, ADRs 0004/0006) | Rename current docs only, leave the plan on the old name | ADR 0007 |
| 5 | Old name remains only in ADR 0005 (superseded history) and ADR 0007 (rename record) | Rewrite ADR 0005's body to the new name | ADR 0007 |
| 6 | New ADR 0007 supersedes ADR 0005 | Edit ADR 0005 in place, erasing the original decision | ADR 0007, ADR 0005 banner |
| 7 | Glossary term *Passwordless web UI* uses `ENABLE_WEBUI_PASSWORD=no` | Leave glossary on old name | `docs/agent/glossary.md` |

## Changes

### Exact replacement map

| Location | New value |
| --- | --- |
| `build/root/install.sh` `env_vars` | `"ENABLE_WEBUI_PASSWORD:yes:false:false"` |
| `run/nobody/start.sh` selector | `local value="${ENABLE_WEBUI_PASSWORD:-}"`; warning `[warn] Unrecognised ENABLE_WEBUI_PASSWORD value '${value}', Web UI password stays enabled` on stderr |
| `run/nobody/webui_password.py` | `ENV_VAR = "ENABLE_WEBUI_PASSWORD"`; exposure `[warn]` line `Web UI password disabled (ENABLE_WEBUI_PASSWORD=no): anyone who can reach the web port has admin access`; module docstring names `ENABLE_WEBUI_PASSWORD=no` |
| `README.md` | `-e ENABLE_WEBUI_PASSWORD=<yes|no> \` in the usage block; Notes paragraph begins `` `ENABLE_WEBUI_PASSWORD` when set to `no` (default `yes`)`` |
| `tests/webui-password-test.sh` | every env assignment, `env -u`, selector call and expected string uses `ENABLE_WEBUI_PASSWORD` |
| issue #18 spec/plan and ADRs 0004/0006 | every variable occurrence uses `ENABLE_WEBUI_PASSWORD`; spec decision row 3 becomes the new name (rejected: old name, ADR 0005 superseded by ADR 0007) |

### Old-name behaviour

Setting only the old variable has no effect:

- Helper: with the old variable set to `no` and `ENABLE_WEBUI_PASSWORD` unset, the helper runs its
  normal passthrough (no hook applied, no exposure warning).
- `start.sh` selector: with the old variable set to `no` and `ENABLE_WEBUI_PASSWORD` unset, the
  selector emits `/usr/bin/deluge-web` with no warning on stderr.

No code path reads the old name; no compatibility branch is added.

## Failure modes

| Condition | Behaviour |
| --- | --- |
| `ENABLE_WEBUI_PASSWORD=no` | Passwordless mode as before, all messages naming `ENABLE_WEBUI_PASSWORD` |
| `ENABLE_WEBUI_PASSWORD` unset/empty/`yes`/other | Password stays enabled; unrecognised non-empty values warn with the new name |
| Only the old variable is set (no/yes) | Ignored silently: password stays enabled, no warning |
| Both variables set | Only `ENABLE_WEBUI_PASSWORD` is read |
| A stale reference to the old name survives in an operational file | Caught by the grep verification step below |

## Testing

Update `tests/webui-password-test.sh` (all env usage and expected messages) and add two tests so
the suite reaches **44 tests** (autoconnect **55**, geoip **31** unchanged):

| New test | Fixture | Expected |
| --- | --- | --- |
| `test_old_password_var_is_ignored_by_helper` | old variable `no`, `ENABLE_WEBUI_PASSWORD` unset | exit 0, `called_start=1`, `check_request_ok=0`, no exposure warning mentioning the new name |
| `test_old_password_var_is_ignored_by_selector` | `run_start_sh_selector` with old variable `no`, new unset | outputs `/usr/bin/deluge-web`, no warning on stderr |

Verification commands:

- `bash tests/webui-password-test.sh` -> `44 tests, 0 failures`
- `bash tests/webui-autoconnect-test.sh` -> `55 tests, 0 failures`
- `bash tests/geoip-refresh-test.sh` -> `31 tests, 0 failures`
- `shellcheck` + `shfmt -d -i 2 -ci` on `run/nobody/start.sh`, `build/root/install.sh`,
  `tests/webui-password-test.sh`
- `uvx ruff check .` / `uvx ruff format --check .` / `uvx mypy .` clean
- Grep check: the old variable name matches only `docs/agent/decisions/0005-webui-password-var-name-default.md`
  and `docs/agent/decisions/0007-enable-webui-password-name.md` (no occurrence in code, tests,
  README, spec, plan, glossary or ADRs 0004/0006).

## Verification before release

The issue #18 release checks (`docs/agent/specs/2026-12-31-webui-password-disable-design.md`
"Verification before release") are re-run in a built image with `ENABLE_WEBUI_PASSWORD=no` and
`ENABLE_WEBUI_PASSWORD=yes`; the old variable is expected to have no effect.

## Risks

- Users following `arch-delugevpn` documentation may expect the previous arch-delugevpn-derived
  name, but the feature has never shipped so there are no existing environment files or migrations
  to break; ADR 0007 records the rationale.
- Historical records intentionally keep the old name only in ADR 0005 and ADR 0007; any grep must
  allow those two files.

## Decisions made while writing the spec

Implementation-level gaps the grill did not settle, decided from the repo:

| Question | Decision | Why |
| --- | --- | --- |
| Spec filename | `docs/agent/specs/2026-12-31-enable-webui-password-rename-design.md` | mirrors the topic naming and sits beside the issue #18 spec |
| Old name in this spec | Not written literally; the spec points to ADR 0005/0007 | honours the grill decision that the old name appears only in ADR history |
| Old-name regression coverage | Two new tests in `tests/webui-password-test.sh` (helper + selector) | proves neither layer reads or warns about the old name; brings the password suite to 44 tests |
| Plan banner counts | Update `42/55/31` to `44/55/31` after the two new tests | keeps the historical plan banner accurate |
| Existing spec decision row 3 | Rewrite to the new name with rejected "keep previous name (ADR 0005, superseded by ADR 0007)" | the old row records the reversed decision; the successor ADR must show in the row |
