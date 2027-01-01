# Rename Web UI Password Env Var Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use sub-agents (recommended) to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Rename the web UI password toggle to `ENABLE_WEBUI_PASSWORD` everywhere operational, keeping its behaviour identical and dropping the old variable name before the feature ships.

**Architecture:** Mechanical rename in three runtime files (`webui_password.py`, `start.sh`, `install.sh`) plus their existing bash tests, then rename all operational docs and verify by grep that the old literal survives only in ADR 0005 and ADR 0007.

**Tech Stack:** python3 (stdlib only), bash, Docker image build, shellcheck, shfmt, `uvx ruff`, `uvx mypy`.

**Spec:** `docs/agent/specs/2026-12-31-enable-webui-password-rename-design.md` - read it in full alongside this plan. Terms are from `docs/agent/glossary.md` (*Passwordless web UI*). ADR 0007 in `docs/agent/decisions/` is the settled decision; ADR 0005 is superseded history.

## Global Constraints

- Branch `master` only; do not touch the `libtorrentv1` branch (ADR 0003), `arch-delugevpn`, or the Gluetun loop.
- Variable name is `ENABLE_WEBUI_PASSWORD`; default `yes`; only `no` (case-insensitive, surrounding whitespace trimmed) disables; an unrecognised non-empty value warns with the new name and leaves the password enabled.
- Rename only: no parsing, default or failure-behaviour change; the old variable name is not read and causes no warning.
- The old literal may appear only in `docs/agent/decisions/0005-webui-password-var-name-default.md` and `docs/agent/decisions/0007-enable-webui-password-name.md`; it must not appear in code, tests, README, specs, plans, glossary or ADRs 0004/0006.
- Python style: stdlib only, type hints, docstrings on module and non-`_` functions, ASCII, max 50 non-blank lines per function, ruff `line-length = 120`, mypy `python_version = "3.11"`.
- Bash style: 2-space indent, `set -euo pipefail` in suites, `shellcheck` and `shfmt -d -i 2 -ci` clean.
- Suites: `tests/webui-password-test.sh` **42 tests**, `tests/webui-autoconnect-test.sh` **55**, `tests/geoip-refresh-test.sh` **31**; no new tests in this change.
- No commit steps; the chain commits in `finalising`.

## Review Focus

1. **Old-name literal surviving in an operational file** (code, tests, README, old spec/plan, ADR 0004/0006, or this rename spec) — the grep check must find it only in ADR 0005 and ADR 0007 (Task 4/5).
2. **Historical arch-delugevpn prose falsely rewritten** — the old spec's historical mentions of the archived image must be reworded to "the archived image supported a passwordless Web UI option", not turned into a true-sounding claim that arch-delugevpn used `ENABLE_WEBUI_PASSWORD` (Task 4).
3. **Log/warning strings still naming the old variable** — both helper exposure warning and `start.sh` unrecognised-value warning must name `ENABLE_WEBUI_PASSWORD`; the existing tests assert the exact strings (Task 1/2).
4. **Env var plumbing mismatch** — helper, `start.sh` selector, `install.sh` `env_vars` default and README/usage must all use the same new name; existing tests pin each layer (Task 1/2/3).
5. **Old-name-only environment** — no code/test references remain, and `install.sh` no longer registers the old var, so neither helper nor selector reads or warns about it; pinned by the grep check (Task 4/5).

---

### Task 1: Rename the variable in the helper and its tests

**Files:**
- Modify: `run/nobody/webui_password.py`
- Test: `tests/webui-password-test.sh`

**Interfaces:**
- Consumes: existing `ENV_VAR`, `log_exposure_warning()`, helper CLI and test harness in `tests/webui-password-test.sh`.
- Produces: `ENV_VAR = "ENABLE_WEBUI_PASSWORD"` in `run/nobody/webui_password.py`; helper tests set/unset `ENABLE_WEBUI_PASSWORD` and expect the new exposure warning text.

- [ ] **Step 1: Update helper-related tests to the new name (failing tests first)**

In `tests/webui-password-test.sh` change every helper-side use of the old variable to `ENABLE_WEBUI_PASSWORD`:

- `run_helper()` lines: `ENABLE_WEBUI_PASSWORD="${1}" ...` and `env -u ENABLE_WEBUI_PASSWORD ...`
- direct helper invocations in `test_exposure_warning_is_flushed_before_start_blocks`, `test_session_cookie_write_failure_warns`, `test_session_cookie_read_failure_warns`, `test_helper_propagates_start_exit_code`, `test_passwordless_login_drops_sessions_list_format`: `ENABLE_WEBUI_PASSWORD=no ...`
- expected exposure warning strings in `test_passwordless_hook_grants_admin_and_session` and `test_apply_hook_rollback_error_does_not_mask_cause`:
  `'[warn] Web UI password disabled (ENABLE_WEBUI_PASSWORD=no): anyone who can reach the web port has admin access'`

Leave selector tests (`run_start_sh_selector*`, `test_start_sh_warns_on_unrecognised_value`), install/README tests and their fixtures untouched in this task so they still match the unchanged `start.sh`, `install.sh` and README.

- [ ] **Step 2: Run the helper tests to verify they fail**

Run: `bash tests/webui-password-test.sh passwordless_hook_grants_admin_and_session`
Expected: FAIL — helper still reads the old variable (auth stays unpatched) and prints the old warning.

Run: `bash tests/webui-password-test.sh exposure_warning_is_flushed_before_start_blocks`
Expected: FAIL — the warning string still names the old variable.

- [ ] **Step 3: Rename in `run/nobody/webui_password.py`**

- Module docstring line: `ENABLE_WEBUI_PASSWORD=no`
- `ENV_VAR = "ENABLE_WEBUI_PASSWORD"`
- `log_exposure_warning()` message: `"Web UI password disabled (ENABLE_WEBUI_PASSWORD=no): anyone who can reach the web port has admin access"`

No logic changes.

- [ ] **Step 4: Run the helper tests and the full password suite**

Run: `bash tests/webui-password-test.sh`
Expected: `42 tests, 0 failures`. (The remaining selector/install/README tests still pass against unchanged `start.sh`/`install.sh`/README.)

---

### Task 2: Rename the variable in `start.sh` selector and selector tests

**Files:**
- Modify: `run/nobody/start.sh`
- Test: `tests/webui-password-test.sh`

**Interfaces:**
- Consumes: Task 1's renamed helper env contract (`ENABLE_WEBUI_PASSWORD`).
- Produces: `webui_auth_parameters()` reads `${ENABLE_WEBUI_PASSWORD:-}` and emits `[warn] Unrecognised ENABLE_WEBUI_PASSWORD value '${value}', Web UI password stays enabled`.

- [ ] **Step 1: Update selector tests to the new name**

In `tests/webui-password-test.sh`:

- `run_start_sh_selector()`: replace the old variable in `env -u ...` and `ENABLE_WEBUI_PASSWORD="${value}" ...` with `ENABLE_WEBUI_PASSWORD`.
- `run_start_sh_selector_split()`: same two replacements.
- `test_start_sh_warns_on_unrecognised_value`: expected warning string becomes
  `"[warn] Unrecognised ENABLE_WEBUI_PASSWORD value '${value}'"`.

- [ ] **Step 2: Run the selector tests to verify they fail**

Run: `bash tests/webui-password-test.sh start_sh_selects_helper_only_when_disabled`
Expected: FAIL — `start.sh` still reads the old variable, so `no` selects `/usr/bin/deluge-web` instead of the wrapper.

Run: `bash tests/webui-password-test.sh start_sh_warns_on_unrecognised_value`
Expected: FAIL — warning still contains the old variable name.

- [ ] **Step 3: Rename in `run/nobody/start.sh`**

In `webui_auth_parameters()`:

- `local value="${ENABLE_WEBUI_PASSWORD:-}"`
- warning: `echo "[warn] Unrecognised ENABLE_WEBUI_PASSWORD value '${value}', Web UI password stays enabled" >&2`

No logic changes.

- [ ] **Step 4: Run the selector tests and the full password suite**

Run: `bash tests/webui-password-test.sh`
Expected: `42 tests, 0 failures`.

---

### Task 3: Rename in `install.sh`, README and their tests

**Files:**
- Modify: `build/root/install.sh`
- Modify: `README.md`
- Test: `tests/webui-password-test.sh`

**Interfaces:**
- Consumes: Task 2's env var name.
- Produces: `env_vars` entry `"ENABLE_WEBUI_PASSWORD:yes:false:false"`; README usage line `-e ENABLE_WEBUI_PASSWORD=<yes|no> \` and Notes paragraph naming `ENABLE_WEBUI_PASSWORD`.

- [ ] **Step 1: Update install/README tests to the new name**

In `tests/webui-password-test.sh`:

- `test_install_sh_has_env_var_default`: grep for `"ENABLE_WEBUI_PASSWORD:yes:false:false"`.
- `test_readme_documents_webui_password`:
  - grep for `-e ENABLE_WEBUI_PASSWORD=<yes|no>`
  - expect string `` `ENABLE_WEBUI_PASSWORD` when set to `no` (default `yes`) ``

- [ ] **Step 2: Run the install/README tests to verify they fail**

Run: `bash tests/webui-password-test.sh install_sh_has_env_var_default`
Expected: FAIL — `install.sh` still registers the old variable name.

Run: `bash tests/webui-password-test.sh readme_documents_webui_password`
Expected: FAIL — README still names the old variable.

- [ ] **Step 3: Rename in `build/root/install.sh` and `README.md`**

- `build/root/install.sh` `env_vars` entry: `"ENABLE_WEBUI_PASSWORD:yes:false:false"`
- `README.md` usage line: `    -e ENABLE_WEBUI_PASSWORD=<yes|no> \`
- `README.md` Notes paragraph: starts `` `ENABLE_WEBUI_PASSWORD` when set to `no` (default `yes`) disables ...``; keep the rest of the wording and the stored-password note unchanged.

- [ ] **Step 4: Run the tests and full password suite**

Run: `bash tests/webui-password-test.sh`
Expected: `42 tests, 0 failures`.

---

### Task 4: Rename operational docs and fix historical prose

**Files:**
- Modify: `docs/agent/specs/2026-12-31-webui-password-disable-design.md`
- Modify: `docs/agent/plans/2026-12-31-webui-password-disable.md`
- Modify: `docs/agent/decisions/0004-runtime-auth-hook-for-passwordless-webui.md`
- Modify: `docs/agent/decisions/0006-hook-grants-admin-in-memory.md`
- Leave unchanged (history): `docs/agent/decisions/0005-webui-password-var-name-default.md`, `docs/agent/decisions/0007-enable-webui-password-name.md`

**Interfaces:**
- Consumes: nothing (docs only)
- Produces: grep rule satisfied — old literal only in ADR 0005 and ADR 0007.

- [ ] **Step 1: Reproduce the doc leak (RED)**

Run:
`OLD=$(grep -oE 'DELUGE_[A-Z_]*PASSWORD' docs/agent/decisions/0005-webui-password-var-name-default.md | sort -u); grep -rln -- "$OLD" --exclude-dir=.git --exclude-dir=.mypy_cache --exclude-dir=.ruff_cache --exclude-dir=__pycache__ .`
Expected before edits: matches include code/tests/README, the issue #18 spec and plan, ADRs 0004/0006, ADR 0005, ADR 0007, and the rename spec.

- [ ] **Step 2: Update the issue #18 spec and plan**

- `docs/agent/specs/2026-12-31-webui-password-disable-design.md`: replace every occurrence of the previous variable name with `ENABLE_WEBUI_PASSWORD`, except rewrite the two historical arch-delugevpn mentions:
  - the "Reported by" entry becomes "an `arch-delugevpn` migration wants a passwordless Web UI option (now `ENABLE_WEBUI_PASSWORD=no`) parity (or a documented supported way to disable web UI auth)".
  - the Problem sentence becomes "The archived `arch-delugevpn` image supported a passwordless Web UI option, which removed the Deluge Web UI Login window."
  - Decision row 3 becomes: `| 3 | ENABLE_WEBUI_PASSWORD, default yes | Keep the previous arch-delugevpn-derived name (ADR 0005, superseded by ADR 0007); default no; both names as aliases | ADR 0007, *Web UI password* |` (with the value cells in backticks as in the other rows).
- `docs/agent/plans/2026-12-31-webui-password-disable.md`: replace every occurrence of the previous variable name with `ENABLE_WEBUI_PASSWORD`; leave the historical banner's `42/55/31` counts unchanged.

- [ ] **Step 3: Update ADRs 0004/0006 and the rename spec's remaining literal**

- `0004-runtime-auth-hook-for-passwordless-webui.md`: replace the old variable with `ENABLE_WEBUI_PASSWORD`; change the consequence bullet "The name and the stored web UI password in `web.conf` are kept: re-enabling the password needs no repair, and existing `arch-delugevpn` migrations keep their environment variable." to "The stored web UI password in `web.conf` is kept: re-enabling the password needs no repair."; change "(see ADR 0005)" to "(see ADR 0007)".
- `0006-hook-grants-admin-in-memory.md`: replace the two old-name occurrences with `ENABLE_WEBUI_PASSWORD`; change the final "(ADR 0005)" to "(ADR 0007)".
- [ ] **Step 4: Verify the grep check passes (GREEN)**

Run:
`OLD=$(grep -oE 'DELUGE_[A-Z_]*PASSWORD' docs/agent/decisions/0005-webui-password-var-name-default.md | sort -u); grep -rln -- "$OLD" --exclude-dir=.git --exclude-dir=.mypy_cache --exclude-dir=.ruff_cache --exclude-dir=__pycache__ .`
Expected: only
`docs/agent/decisions/0005-webui-password-var-name-default.md` and
`docs/agent/decisions/0007-enable-webui-password-name.md`.

---

### Task 5: Final full verification

**Files:** none (verification only)

**Interfaces:**
- Consumes: all earlier tasks.

- [ ] **Step 1: Run all three suites**

Run: `bash tests/webui-password-test.sh && bash tests/webui-autoconnect-test.sh && bash tests/geoip-refresh-test.sh`
Expected: `42 tests, 0 failures`; `55 tests, 0 failures`; `31 tests, 0 failures`.

- [ ] **Step 2: Run static gates**

Run: `shellcheck run/nobody/start.sh build/root/install.sh tests/webui-password-test.sh`
Run: `shfmt -d -i 2 -ci run/nobody/start.sh build/root/install.sh tests/webui-password-test.sh`
Run: `uvx ruff check . && uvx ruff format --check . && uvx mypy .`
Expected: all exit 0, no diffs/errors.

- [ ] **Step 3: Confirm no old-name leak and new-name usage**

Run: `grep -rn "ENABLE_WEBUI_PASSWORD" run/nobody/webui_password.py run/nobody/start.sh build/root/install.sh README.md | head -30`
Expected: every runtime/doc occurrence names `ENABLE_WEBUI_PASSWORD` (no old name).
Run the Task 4 derived-name grep again and confirm only ADR 0005 and ADR 0007 match.
