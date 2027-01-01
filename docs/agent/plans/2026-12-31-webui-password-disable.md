# Disable the Web UI Password Implementation Plan

> **Superseded/historical plan:** the implementation diverged during review and tech-debt: session
> ids are per-client cookie-derived (`_client_session_id`) rather than a shared synthetic id,
> `Auth.login`/`Auth.change_password`/export-marker checks were added, and the suites now run
> 43/55/31 tests. See `docs/agent/specs/2026-12-31-webui-password-disable-design.md` and ADRs
> 0004-0007 (0005 superseded by 0007) for the settled behaviour.

> **For agentic workers:** REQUIRED SUB-SKILL: Use sub-agents (recommended) to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give the image `ENABLE_WEBUI_PASSWORD=no` parity so the Deluge Web UI opens without a Login window, using a runtime Python auth hook that fails the image build if Deluge's internals change.

**Architecture:** One stdlib-only helper `run/nobody/webui_password.py` is both the `deluge-web` wrapper (applies the hook in-process when the variable is `no`) and the `--check` validator (called from `install.sh` and at container start). `run/nobody/start.sh` selects the helper only when the variable is `no`; `build/root/install.sh` adds the env var default and the build gate; `README.md` documents the exposure; a stub-Deluge bash suite pins every case.

**Tech Stack:** python3 (stdlib only), bash, Docker image build, shellcheck, shfmt, `uvx ruff`, `uvx mypy`, markdownlint.

**Spec:** `docs/agent/specs/2026-12-31-webui-password-disable-design.md` - read it in full alongside this plan. Terms are from `docs/agent/glossary.md` (*Web UI password*, *Passwordless web UI*). ADRs 0004-0007 in `docs/agent/decisions/` are settled decisions, not options to reopen.

## Global Constraints

- Branch `master` only; do not touch `libtorrentv1`, `arch-delugevpn`, or the Gluetun loop.
- `ENABLE_WEBUI_PASSWORD` defaults to `yes`; only `no` (case-insensitive, surrounding whitespace trimmed) disables; an unrecognised non-empty value logs `[warn]` and leaves the password enabled.
- Helper is python 3 stdlib only, `from __future__ import annotations`, type hints on every function, docstrings on the module and every non-`_` function, ASCII only, max 50 non-blank lines per function, `pyproject.toml` ruff `line-length = 120`, mypy `python_version = "3.11"`.
- The hook writes no file and mutates no persisted config: `first_login` is false only in the copy `WebApi.get_config()` returns; `web.conf`'s `pwd_salt`/`pwd_sha1` are never touched; the synthetic session id is a request-local string (`webui-passwordless`), not an entry in `config['sessions']`.
- `start.sh` keeps `/usr/bin/deluge-web` unless the variable is `no`; the wrapper path is `/home/nobody/webui_password.py`; the `portset.sh` invocation keeps its argument order.
- Build gate is `python3 /home/nobody/webui_password.py --check` run from `install.sh` after the deluge install and plugin-manager `sed`; it exits `[crit]` + `1` on failure. At container start the same check warns (`Web UI password disable skipped: <reason>`) and starts deluge-web unpatched.
- Active mode prints exactly one `[warn]` line: `Web UI password disabled (ENABLE_WEBUI_PASSWORD=no): anyone who can reach the web port has admin access`.
- Log style `[info] ...`, `[warn] ...`, `[crit] ...`; the new bash suite follows `tests/webui-autoconnect-test.sh` conventions (`set -euo pipefail`, `umask 000`, `expect_eq`/`expect_contains`, per-test `WORK=$(mktemp -d)`, positional filter, `"N tests, M failures"` summary, non-zero exit on failure).
- Every override wraps the original with `functools.wraps` so `_json_export` / `_json_auth_level` survive.
- Do not commit; the chain commits once in `finalising`.

## Review Focus

1. **Hook point exists with a changed signature** (e.g. `check_request(self, request)` loses the `method`/`level` defaults) - the build gate must fail naming it, not silently patch a broken method.
2. **`deluge` cannot be imported at all** during `--check` - exits `1` with a `[crit]` line, no Python traceback.
3. **Env value with mixed case or surrounding whitespace** (` " NO " `) - disables in both the helper and `start.sh`'s path selection.
4. **Unset/empty env on a direct helper invocation** - passthrough unpatched deluge-web, no exposure `[warn]` line.
5. **`WebApi.get_config` wrapper keeps its RPC export markers** - `_json_export` / `_json_auth_level` survive, exactly as for the `Auth` methods.

---

### Task 1: Helper `--check` gate and passthrough, plus the bash suite harness

**Files:**
- Create: `run/nobody/webui_password.py`
- Test: `tests/webui-password-test.sh`

**Interfaces:**
- Consumes: nothing
- Produces: `python3 run/nobody/webui_password.py --check` (exit `0` `[info] Web UI auth hook points verified`, or exit `1` `[crit] Web UI auth hook check failed: <reason>`); normal invocation `python3 run/nobody/webui_password.py <deluge-web args...>` calls `deluge.ui.web.start()` with `sys.argv[1:]` untouched. Suite helpers other tasks use: `write_stub`, `break_stub <name>`, `run_helper [env_value]`, `run_check`, `field <key>`, `HELPER_OUTPUT`, `HELPER_STATUS`, `CHECK_OUTPUT`, `CHECK_STATUS`.

- [ ] **Step 1: Create `tests/webui-password-test.sh` harness**

Copy `expect_eq` and `expect_contains` from `tests/webui-autoconnect-test.sh`. Header:

```bash
#!/bin/bash

# Tests for run/nobody/webui_password.py.
#
# usage: bash tests/webui-password-test.sh [test_name]

set -euo pipefail

umask 000

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly ROOT
readonly HELPER="${ROOT}/run/nobody/webui_password.py"
readonly START_SH="${ROOT}/run/nobody/start.sh"
readonly INSTALL_SH="${ROOT}/build/root/install.sh"
readonly README="${ROOT}/README.md"
```

`write_stub` writes a stub Deluge package under `${WORK}/stub`:

- `deluge/__init__.py`, `deluge/ui/__init__.py` empty; `deluge/common.py` holds `AUTH_LEVEL_ADMIN = 10`.
- `deluge/ui/web/auth.py`:

```python
import sys


class Auth:
    def __init__(self, config):
        self.config = config

    def check_request(self, request, method=None, level=None):
        if getattr(request, "auth_level", 0) < 10:
            raise PermissionError("NotAuthorizedError")
        request.session_id = getattr(request, "session_id", None)

    def check_session(self, session_id=None):
        request = getattr(sys.modules[__name__], "__request__", None)
        return request is not None and request.session_id is not None

    def check_password(self, password):
        return password == "deluge"

    def delete_session(self):
        del self.config["sessions"][__request__.session_id]
        return True


Auth.check_session._json_export = True
Auth.check_session._json_auth_level = 0
Auth.delete_session._json_export = True
Auth.delete_session._json_auth_level = 10
```

- `deluge/ui/web/json_api.py`:

```python
class WebApi:
    def __init__(self):
        self.config = {
            "config": {
                "first_login": True,
                "sessions": {},
                "pwd_salt": "salt",
                "pwd_sha1": "hash",
                "theme": "gray",
            }
        }

    def get_config(self):
        config = self.config["config"].copy()
        del config["sessions"]
        del config["pwd_salt"]
        del config["pwd_sha1"]
        return config


WebApi.get_config._json_export = True
WebApi.get_config._json_auth_level = 10
```

- `deluge/ui/web/server.py`: `class DelugeWeb: pass`
- `deluge/ui/web/__init__.py`: `start()` builds `Auth({"sessions": {}, ...})` and `WebApi()`, exercises them and writes `key=value` lines to the file in env `STUB_START_LOG`:
  - `called_start=1`, `argv=<" ".join(sys.argv[1:])>`
  - request A (`auth_level=0, session_id=None`): `try: auth.check_request(request_a, None)` -> `check_request_ok=1` else `0`; `admin_level=<request_a.auth_level>`; `session_id_set=1` when `request_a.session_id` is a non-empty string
  - module global `__request__ = request_b` (`auth_level=0, session_id=None`): `check_session=<int(bool(auth.check_session()))>`, `delete_session_ok=<1|0 with try/except>`; `check_password_deluge`, `check_password_empty`, `check_password_wrong` each `<1|0>`
  - `config = WebApi().get_config()`: `first_login=<repr(config.get("first_login"))>`, `get_config_has_secrets=<1 if any of sessions/pwd_salt/pwd_sha1 in config else 0>`
  - export markers on `Auth.check_session`, `Auth.delete_session`, `WebApi.get_config`: `<label>_export=<0|1>` (from `_json_export`), `<label>_level=<value or "missing">`

`break_stub` variants used across tasks (sed edits inside `${WORK}/stub`):

| arg | edit |
| --- | --- |
| `check_request` | rename `def check_request` in `auth.py` to `def missing_check_request` |
| `get_config` | rename `def get_config` in `json_api.py` to `def missing_get_config` |
| `AUTH_LEVEL_ADMIN` | rename `AUTH_LEVEL_ADMIN = 10` in `common.py` to `AUTH_LEVEL_OTHER = 10` |
| `start` | rename `def start` in `deluge/ui/web/__init__.py` to `def missing_start` |
| `signature` | replace `def check_request(self, request, method=None, level=None):` with `def check_request(self, request):` in `auth.py` |

Runners:

```bash
# run_helper [value] - no argument unsets ENABLE_WEBUI_PASSWORD
function run_helper() {
  local out status=0
  if (($#)); then
    out=$(ENABLE_WEBUI_PASSWORD="${1}" PYTHONPATH="${WORK}/stub" \
      STUB_START_LOG="${WORK}/start.log" python3 "${HELPER}" --do-not-daemonize --port 8112 2>&1) || status=$?
  else
    out=$(env -u ENABLE_WEBUI_PASSWORD PYTHONPATH="${WORK}/stub" \
      STUB_START_LOG="${WORK}/start.log" python3 "${HELPER}" --do-not-daemonize --port 8112 2>&1) || status=$?
  fi
  HELPER_OUTPUT="${out}"
  HELPER_STATUS="${status}"
}

function run_check() {
  local out status=0
  out=$(PYTHONPATH="${1:-${WORK}/stub}" python3 "${HELPER}" --check 2>&1) || status=$?
  CHECK_OUTPUT="${out}"
  CHECK_STATUS="${status}"
}

function field() {
  grep -m1 "^${1}=" "${WORK}/start.log" | cut -d= -f2-
}
```

`run_check` takes an optional PYTHONPATH (default `${WORK}/stub`). Copy `run_suite` and the `WORK=''` trap from `tests/webui-autoconnect-test.sh`.

- [ ] **Step 2: Write the Task 1 failing tests**

```bash
function test_helper_has_a_shebang() {
  expect_eq '#!/usr/bin/env python3' "$(head -1 "${HELPER}")" "the helper must be executable as a program" || return 1
}

function test_check_passes_with_complete_stub() {
  write_stub
  run_check
  expect_eq '0' "${CHECK_STATUS}" "--check must pass on a complete Deluge" || return 1
  expect_contains "${CHECK_OUTPUT}" '[info] Web UI auth hook points verified' "success must be logged" || return 1
}

function test_check_fails_when_check_request_missing() {
  write_stub
  break_stub check_request
  run_check
  expect_eq '1' "${CHECK_STATUS}" "--check must fail on a missing hook point" || return 1
  expect_contains "${CHECK_OUTPUT}" '[crit]' "failure must be critical" || return 1
  expect_contains "${CHECK_OUTPUT}" 'check_request' "failure must name the hook point" || return 1
}

function test_check_fails_when_get_config_missing() {
  write_stub
  break_stub get_config
  run_check
  expect_eq '1' "${CHECK_STATUS}" "--check must fail on a missing get_config" || return 1
  expect_contains "${CHECK_OUTPUT}" 'get_config' "failure must name get_config" || return 1
}

function test_check_fails_when_auth_level_missing() {
  write_stub
  break_stub AUTH_LEVEL_ADMIN
  run_check
  expect_eq '1' "${CHECK_STATUS}" "--check must fail without AUTH_LEVEL_ADMIN" || return 1
  expect_contains "${CHECK_OUTPUT}" 'AUTH_LEVEL_ADMIN' "failure must name AUTH_LEVEL_ADMIN" || return 1
}

function test_check_fails_when_start_missing() {
  write_stub
  break_stub start
  run_check
  expect_eq '1' "${CHECK_STATUS}" "--check must fail without deluge.ui.web.start" || return 1
  expect_contains "${CHECK_OUTPUT}" 'start' "failure must name start" || return 1
}

function test_check_fails_when_hook_signature_changed() {
  write_stub
  break_stub signature
  run_check
  expect_eq '1' "${CHECK_STATUS}" "a changed check_request signature must fail the gate" || return 1
  expect_contains "${CHECK_OUTPUT}" 'check_request' "failure must name check_request" || return 1
}

function test_check_fails_when_deluge_is_not_importable() {
  mkdir -p "${WORK}/empty"
  run_check "${WORK}/empty"
  expect_eq '1' "${CHECK_STATUS}" "--check must fail when deluge cannot be imported" || return 1
  expect_contains "${CHECK_OUTPUT}" '[crit]' "import failure must be critical" || return 1
  expect_contains "${CHECK_OUTPUT}" 'import failed' "import failure must be named" || return 1
  if [[ "${CHECK_OUTPUT}" == *Traceback* ]]; then
    echo "    --check must not leak a traceback" >&2
    return 1
  fi
}

function test_check_never_starts_the_web_server() {
  write_stub
  run_check
  expect_eq '0' "$(test -e "${WORK}/start.log" && echo 1 || echo 0)" "--check must not call deluge.ui.web.start" || return 1
}

function test_helper_passthrough_when_var_unset() {
  write_stub
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "passthrough must succeed" || return 1
  expect_eq '1' "$(field called_start)" "deluge-web must still start" || return 1
  expect_eq '--do-not-daemonize --port 8112' "$(field argv)" "argv must pass through unchanged" || return 1
  expect_eq '0' "$(field check_request_ok)" "unset must leave auth unpatched" || return 1
  expect_eq '0' "$(field check_password_empty)" "unset must leave check_password unpatched" || return 1
  if [[ "${HELPER_OUTPUT}" == *'Web UI password disabled'* ]]; then
    echo "    unset must not print the exposure warning" >&2
    return 1
  fi
}

function test_helper_passthrough_when_var_enabled() {
  write_stub
  for value in yes ''; do
    run_helper "${value}"
    expect_eq '0' "${HELPER_STATUS}" "'${value}' must succeed" || return 1
    expect_eq '1' "$(field called_start)" "deluge-web must still start" || return 1
    expect_eq '0' "$(field check_request_ok)" "'${value}' must leave auth unpatched" || return 1
    if [[ "${HELPER_OUTPUT}" == *'Web UI password disabled'* ]]; then
      echo "    '${value}' must not print the exposure warning" >&2
      return 1
    fi
  done
}
```

- [ ] **Step 3: Run the suite to verify the tests fail**

Run: `bash tests/webui-password-test.sh`
Expected: every test FAILs because `run/nobody/webui_password.py` does not exist yet (runner shows `"N tests, M failures"` with `M = N`).

- [ ] **Step 4: Implement `run/nobody/webui_password.py` (Task 1 scope)**

Module docstring, `from __future__ import annotations`, imports `inspect`, `os`, `sys`, `typing.Any`. Signatures:

- `log_info(message: str) -> None`, `log_warn(message: str) -> None`, `log_crit(message: str) -> None` - `print(f"[level] {message}")` like `webui_autoconnect.py`.
- `ENV_VAR = "ENABLE_WEBUI_PASSWORD"` (module constant).
- `hook_point_problems() -> list[str]`: imports `deluge.common`, `deluge.ui.web.auth`, `deluge.ui.web.json_api`, `deluge.ui.web`, `deluge.ui.web.server` inside `try ... except Exception as ex: return [f"import failed: {type(ex).__name__}: {ex}"]`. Then checks, each returning a problem string containing the dotted name:
  - `deluge.common.AUTH_LEVEL_ADMIN` exists;
  - `deluge.ui.web.auth.Auth` has callable `check_request`, `check_session`, `check_password`, `delete_session`; `deluge.ui.web.json_api.WebApi` has callable `get_config`; `deluge.ui.web.start` callable; `deluge.ui.web.server.DelugeWeb` exists;
  - signatures via `inspect.signature`: `check_request` has parameters `request`, `method`, `level` with `method`/`level` defaulted; `check_session` accepts `session_id` defaulted; `check_password` accepts `password`; `delete_session` has no required parameters besides `self`; `get_config` has no required parameters besides `self`. On mismatch return `f"signature mismatch for <dotted name>"`. Return `[]` when all pass.
- `_run_deluge_web() -> None`: `import deluge.ui.web` and call `deluge.ui.web.start()`.
- `main(argv: list[str]) -> int`: if `len(argv) > 1 and argv[1] == "--check"`: run `hook_point_problems()`; on problems `log_crit(f"Web UI auth hook check failed: {problems[0]}")` and return `1`; else `log_info("Web UI auth hook points verified")` and return `0`. Otherwise call `_run_deluge_web()` and return `0`.
- `if __name__ == "__main__": raise SystemExit(main(sys.argv))`.

Start the file with `#!/usr/bin/env python3` and no other content before the shebang.

- [ ] **Step 5: Run the Task 1 tests to verify they pass**

Run: `bash tests/webui-password-test.sh`
Expected: `11 tests, 0 failures`, exit 0.

---

### Task 2: Runtime hook and `no` invocation

**Files:**
- Modify: `run/nobody/webui_password.py`
- Test: `tests/webui-password-test.sh`

**Interfaces:**
- Consumes: Task 1's `hook_point_problems()`, `log_info`/`log_warn`, `main(argv) -> int`, suite helpers.
- Produces: `SYNTHETIC_SESSION_ID = "webui-passwordless"`; `password_disabled(value: str | None) -> bool`; `apply_hook() -> None`; `main` applies the hook before `_run_deluge_web()` when the variable is `no`.

- [ ] **Step 1: Write the Task 2 failing tests**

```bash
function test_passwordless_hook_grants_admin_and_session() {
  write_stub
  run_helper no
  expect_eq '0' "${HELPER_STATUS}" "passwordless start must succeed" || return 1
  expect_eq '1' "$(field called_start)" "deluge-web must start" || return 1
  expect_eq '--do-not-daemonize --port 8112' "$(field argv)" "argv must pass through unchanged" || return 1
  expect_eq '1' "$(field check_request_ok)" "an unauthenticated request must be granted" || return 1
  expect_eq '10' "$(field admin_level)" "the request must be AUTH_LEVEL_ADMIN" || return 1
  expect_eq '1' "$(field session_id_set)" "a non-empty session id must be set" || return 1
  expect_eq '1' "$(field check_session)" "check_session must report a live session" || return 1
  expect_eq '1' "$(field check_password_empty)" "an empty password must be accepted" || return 1
  expect_eq '1' "$(field check_password_wrong)" "any password must be accepted" || return 1
  expect_eq '1' "$(field delete_session_ok)" "delete_session must succeed" || return 1
  expect_eq 'False' "$(field first_login)" "first_login must read false" || return 1
  expect_eq '0' "$(field get_config_has_secrets)" "get_config must still hide secrets" || return 1
  expect_contains "${HELPER_OUTPUT}" \
    '[warn] Web UI password disabled (ENABLE_WEBUI_PASSWORD=no): anyone who can reach the web port has admin access' \
    "the exposure warning must be printed" || return 1
  expect_eq '1' "$(grep -c 'Web UI password disabled' <<<"${HELPER_OUTPUT}")" "exactly one exposure warning" || return 1
}

function test_hook_preserves_export_markers() {
  write_stub
  run_helper no
  expect_eq '1' "$(field check_session_export)" "check_session must stay exported" || return 1
  expect_eq '0' "$(field check_session_level)" "check_session level must stay 0" || return 1
  expect_eq '1' "$(field delete_session_export)" "delete_session must stay exported" || return 1
  expect_eq '1' "$(field get_config_export)" "get_config must stay exported" || return 1
  expect_eq '10' "$(field get_config_level)" "get_config level must stay 10" || return 1
}

function test_passwordless_is_case_insensitive_and_trims() {
  write_stub
  run_helper ' NO '
  expect_eq '1' "$(field check_request_ok)" "' NO ' must disable the password" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Web UI password disabled' "trimmed uppercase must warn" || return 1
}

function test_broken_stub_falls_back_unpatched() {
  write_stub
  break_stub check_request
  run_helper no
  expect_eq '0' "${HELPER_STATUS}" "a broken hook must not stop the container" || return 1
  expect_eq '1' "$(field called_start)" "deluge-web must still start" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Web UI password disable skipped' "the skip must be warned" || return 1
  expect_eq '0' "$(field check_request_ok)" "auth must stay unpatched" || return 1
  expect_eq '0' "$(field check_password_empty)" "check_password must stay unpatched" || return 1
  if [[ "${HELPER_OUTPUT}" == *'Web UI password disabled'* ]]; then
    echo "    a skipped hook must not print the exposure warning" >&2
    return 1
  fi
}
```

- [ ] **Step 2: Run the Task 2 tests to verify they fail**

Run: `bash tests/webui-password-test.sh passwordless_hook_grants_admin_and_session`
Expected: FAIL - `check_request_ok=0` (helper currently passes through).

- [ ] **Step 3: Implement the hook in `run/nobody/webui_password.py`**

Add `import functools` and:

- `SYNTHETIC_SESSION_ID = "webui-passwordless"`.
- `password_disabled(value: str | None) -> bool`: `return value is not None and value.strip().lower() == "no"`.
- Replacement functions (module-level, `self: Any` first parameter):
  - `_replacement_check_request(self: Any, request: Any, method: Any = None, level: Any = None) -> None`: `from deluge.common import AUTH_LEVEL_ADMIN` inside the function; set `request.auth_level = AUTH_LEVEL_ADMIN`, `request.session_id = SYNTHETIC_SESSION_ID`.
  - `_replacement_check_session(self: Any, session_id: str | None = None) -> bool`: return `True`.
  - `_replacement_check_password(self: Any, password: str) -> bool`: return `True`.
  - `_replacement_delete_session(self: Any) -> bool`: return `True`.
- `_set_hook(target: type, name: str, replacement: Any) -> None`: `original = getattr(target, name)`; `setattr(target, name, functools.wraps(original)(replacement))`.
- `apply_hook() -> None`: import `Auth` from `deluge.ui.web.auth`, `WebApi` from `deluge.ui.web.json_api`; call `_set_hook(Auth, "check_request", _replacement_check_request)`, same for `check_session`, `check_password`, `delete_session`. For `WebApi.get_config`: capture `original = WebApi.get_config`, define a nested `wrapped_get_config(self: Any) -> dict[str, Any]` that calls `original(self)`, sets `config["first_login"] = False` and returns `config`; assign `WebApi.get_config = functools.wraps(original)(wrapped_get_config)`.
- Update `main(argv: list[str]) -> int` normal path (after the `--check` branch):

```python
    if password_disabled(os.environ.get(ENV_VAR)):
        problems = hook_point_problems()
        if problems:
            log_warn(f"Web UI password disable skipped: {problems[0]}")
        else:
            try:
                apply_hook()
            except Exception as ex:
                log_warn(f"Web UI password disable skipped: {type(ex).__name__}: {ex}")
            else:
                log_warn(
                    "Web UI password disabled (ENABLE_WEBUI_PASSWORD=no): "
                    "anyone who can reach the web port has admin access"
                )
    _run_deluge_web()
    return 0
```

Keep every function under the 50-non-blank-line limit (the `apply_hook` nested wrapper is ~10 lines).

- [ ] **Step 4: Run the Task 2 tests to verify they pass**

Run: `bash tests/webui-password-test.sh`
Expected: `15 tests, 0 failures`, exit 0.

---

### Task 3: `start.sh` selects the wrapper only when disabled

**Files:**
- Modify: `run/nobody/start.sh` (add `webui_auth_parameters` before `function main()`, replace the hardcoded `--app-parameters /usr/bin/deluge-web` in `main`)
- Test: `tests/webui-password-test.sh`

**Interfaces:**
- Consumes: `run/nobody/webui_password.py` exists at `/home/nobody/webui_password.py` in the image (Dockerfile `ADD run/nobody/*.sh run/nobody/*.py /home/nobody/`).
- Produces: `function webui_auth_parameters()` echoes the selected program path; `main()` captures it in `local app_parameters` and passes `--app-parameters "${app_parameters}"`.

- [ ] **Step 1: Write the Task 3 failing tests**

```bash
function run_start_sh_selector() {
  local value="$1"
  local fn
  fn=$(sed -n '/^function webui_auth_parameters() {/,/^}/p' "${START_SH}")
  if [[ -z "${fn}" ]]; then
    echo "webui_auth_parameters not found in start.sh" >&2
    return 1
  fi
  if [[ "${value}" == "__unset__" ]]; then
    env -u ENABLE_WEBUI_PASSWORD bash -c "set -euo pipefail"$'\n'"${fn}"$'\nwebui_auth_parameters' 2>&1
  else
    ENABLE_WEBUI_PASSWORD="${value}" bash -c "set -euo pipefail"$'\n'"${fn}"$'\nwebui_auth_parameters' 2>&1
  fi
}

function test_start_sh_selects_helper_only_when_disabled() {
  for value in no NO ' No '; do
    expect_eq '/home/nobody/webui_password.py' "$(run_start_sh_selector "${value}")" \
      "'${value}' must select the wrapper" || return 1
  done
  for value in yes YES __unset__ ''; do
    expect_eq '/usr/bin/deluge-web' "$(run_start_sh_selector "${value}")" \
      "'${value}' must keep deluge-web" || return 1
  done
}

function test_start_sh_warns_on_unrecognised_value() {
  local out
  out=$(run_start_sh_selector flase)
  expect_contains "${out}" '/usr/bin/deluge-web' "an unrecognised value must keep deluge-web" || return 1
  expect_contains "${out}" "[warn] Unrecognised ENABLE_WEBUI_PASSWORD value 'flase'" \
    "the unrecognised value must warn" || return 1
}

function test_start_sh_passes_selected_program_to_portset() {
  local body line_assign line_app line_daemon
  body=$(sed -n '/^function main() {/,/^}/p' "${START_SH}")
  line_assign=$(grep -n 'app_parameters=$(webui_auth_parameters)' <<<"${body}" | cut -d: -f1)
  line_app=$(grep -n -- '--app-parameters "${app_parameters}"' <<<"${body}" | cut -d: -f1)
  line_daemon=$(grep -n -- '--do-not-daemonize' <<<"${body}" | cut -d: -f1)
  expect_eq '1' "$(grep -cE '^[0-9]+$' <<<"${line_assign:-none}")" "main must resolve app_parameters" || return 1
  expect_eq '1' "$(grep -cE '^[0-9]+$' <<<"${line_app:-none}")" "main must pass app_parameters" || return 1
  if ! ((line_app < line_daemon)); then
    echo "    --app-parameters must stay before the deluge-web args" >&2
    return 1
  fi
  expect_eq '1' "$(grep -c 'echo "/home/nobody/webui_password.py"' "${START_SH}")" \
    "the selector must emit the wrapper path" || return 1
  expect_eq '1' "$(grep -c 'echo "/usr/bin/deluge-web"' "${START_SH}")" \
    "the selector must emit the default path" || return 1
}
```

- [ ] **Step 2: Run the Task 3 tests to verify they fail**

Run: `bash tests/webui-password-test.sh start_sh_selects_helper_only_when_disabled`
Expected: FAIL - `webui_auth_parameters not found in start.sh`.

- [ ] **Step 3: Implement in `run/nobody/start.sh`**

Add before `function main() {`:

```bash
function webui_auth_parameters() {

  local value="${ENABLE_WEBUI_PASSWORD:-}"
  local lower="${value,,}"

  # trim surrounding whitespace, matching the helper's value rule
  lower="${lower#"${lower%%[![:space:]]*}"}"
  lower="${lower%"${lower##*[![:space:]]}"}"

  case "${lower}" in
  no)
    echo "/home/nobody/webui_password.py"
    return 0
    ;;
  ""|yes)
    ;;
  *)
    echo "[warn] Unrecognised ENABLE_WEBUI_PASSWORD value '${value}', Web UI password stays enabled" >&2
    ;;
  esac

  echo "/usr/bin/deluge-web"

}
```

In `main()`, before `echo "[info] Starting ${APPNAME} Web UI..."`, add `local app_parameters` and `app_parameters=$(webui_auth_parameters)` (the command substitution captures stdout only; the warning goes to stderr). Replace `--app-parameters /usr/bin/deluge-web \` with `--app-parameters "${app_parameters}" \`. Keep every other `portset.sh` argument and its order unchanged.

- [ ] **Step 4: Run the Task 3 tests and shellcheck**

Run: `bash tests/webui-password-test.sh` -> `18 tests, 0 failures`; `shellcheck run/nobody/start.sh` -> exit 0; `shfmt -d -i 2 -ci run/nobody/start.sh` -> no diff.

---

### Task 4: `install.sh` env var default and build gate

**Files:**
- Modify: `build/root/install.sh` (the `env_vars` array around the `DELUGE_WEB_LOG_LEVEL` entry; add the gate block after the `sed -i ... pluginmanager.py` block and before `# custom`)
- Test: `tests/webui-password-test.sh`

**Interfaces:**
- Consumes: `python3 /home/nobody/webui_password.py --check` from Task 1.
- Produces: `ENABLE_WEBUI_PASSWORD` default `yes` exported by `/usr/bin/init.sh`; a failed build check exits `1` with `[crit]`.

- [ ] **Step 1: Write the Task 4 failing tests**

```bash
function test_install_sh_has_env_var_default() {
  expect_eq '1' "$(grep -c '"ENABLE_WEBUI_PASSWORD:yes:false:false"' "${INSTALL_SH}")" \
    "env_vars must process the variable with default yes" || return 1
}

function test_install_sh_runs_build_check_after_deluge_install() {
  local body line_pacman line_sed line_gate
  line_pacman=$(grep -n 'pacman -S --needed \$pacman_packages' "${INSTALL_SH}" | cut -d: -f1)
  line_sed=$(grep -n 'pluginmanager\.py' "${INSTALL_SH}" | head -1 | cut -d: -f1)
  line_gate=$(grep -n 'python3 /home/nobody/webui_password.py --check' "${INSTALL_SH}" | head -1 | cut -d: -f1)
  expect_eq '1' "$(grep -cE '^[0-9]+$' <<<"${line_gate:-none}")" "install.sh must run the build check" || return 1
  if ! ((line_pacman < line_gate && line_sed < line_gate)); then
    echo "    the gate must come after deluge and the pluginmanager patch" >&2
    return 1
  fi
  body=$(sed -n '/webui_password.py --check/,/^fi$/p' "${INSTALL_SH}")
  expect_contains "${body}" 'if ! python3 /home/nobody/webui_password.py --check; then' "gate must be guarded" || return 1
  expect_contains "${body}" '[crit]' "build failure must be critical" || return 1
  expect_contains "${body}" 'exit 1' "build failure must exit non-zero" || return 1
}
```

- [ ] **Step 2: Run the Task 4 tests to verify they fail**

Run: `bash tests/webui-password-test.sh install_sh_has_env_var_default`
Expected: FAIL - no matching `env_vars` entry.

- [ ] **Step 3: Implement in `build/root/install.sh`**

In the `env_vars` heredoc add, after `"DELUGE_WEB_LOG_LEVEL:info:false:false"`:

```text
	"ENABLE_WEBUI_PASSWORD:yes:false:false"
```

After the pluginmanager `sed -i` block (before `# custom`) add:

```bash
# verify the web ui auth hook points exist in the installed deluge, so a package update that
# changes them fails the image build instead of shipping a broken switch
if ! python3 /home/nobody/webui_password.py --check; then
  echo "[crit] Web UI auth hook points are missing from the installed deluge, exiting build process..."
  exit 1
fi
```

- [ ] **Step 4: Run the Task 4 tests and shellcheck**

Run: `bash tests/webui-password-test.sh` -> `20 tests, 0 failures`; `shellcheck build/root/install.sh` -> exit 0; `shfmt -d -i 2 -ci build/root/install.sh` -> no diff.

---

### Task 5: README documentation

**Files:**
- Modify: `README.md` (Usage block after `-e ENABLE_WEBUI_AUTOCONNECT=<yes|no> \`; Notes after the `ENABLE_WEBUI_AUTOCONNECT` paragraph)
- Test: `tests/webui-password-test.sh`

**Interfaces:**
- Consumes: nothing
- Produces: documented usage line and Notes paragraph.

- [ ] **Step 1: Write the Task 5 failing tests**

```bash
function test_readme_documents_webui_password() {
  expect_eq '1' "$(grep -c -- '-e ENABLE_WEBUI_PASSWORD=<yes|no>' "${README}")" \
    "the usage block must list the env var" || return 1
  expect_contains "$(cat "${README}")" '`ENABLE_WEBUI_PASSWORD` when set to `no` (default `yes`)' \
    "Notes must document the switch and default" || return 1
  expect_contains "$(cat "${README}")" 'anyone who can reach' \
    "Notes must state the exposure" || return 1
}
```

- [ ] **Step 2: Run the Task 5 test to verify it fails**

Run: `bash tests/webui-password-test.sh readme_documents_webui_password`
Expected: FAIL - the variable is not in README.

- [ ] **Step 3: Edit `README.md`**

Add to the Usage block after the `-e ENABLE_WEBUI_AUTOCONNECT=<yes|no> \` line:

```text
    -e ENABLE_WEBUI_PASSWORD=<yes|no> \
```

Add a Notes paragraph after the `ENABLE_WEBUI_AUTOCONNECT` paragraph:

```text
`ENABLE_WEBUI_PASSWORD` when set to `no` (default `yes`) disables the Deluge Web UI
Login prompt so the Web UI opens directly as an admin user. Anyone who can reach the Web UI port
then has admin access without a password - only use this when access is restricted by a reverse
proxy or firewall. The stored Web UI password is left untouched and works again when the variable
is set back to `yes`.
```

- [ ] **Step 4: Run the Task 5 test**

Run: `bash tests/webui-password-test.sh` -> `43 tests, 0 failures`.

---

### Task 6: Mutation checks and full verification

**Files:**
- No production edits; only temporary mutations reverted in place.

**Interfaces:**
- Consumes: all earlier tasks.

- [ ] **Step 1: Run all bash suites and the language gates**

Run:
- `bash tests/webui-password-test.sh` -> `43 tests, 0 failures`
- `bash tests/webui-autoconnect-test.sh` -> `55 tests, 0 failures`
- `bash tests/geoip-refresh-test.sh` -> `31 tests, 0 failures`
- `shellcheck run/nobody/start.sh build/root/install.sh tests/webui-password-test.sh` -> exit 0
- `shfmt -d -i 2 -ci run/nobody/start.sh build/root/install.sh tests/webui-password-test.sh` -> no diff
- `uvx ruff check .` / `uvx ruff format --check .` / `uvx mypy .` -> clean (if `uv` is unavailable, report it, do not skip silently)

- [ ] **Step 2: Run each mutation check**

Apply one mutation at a time, run the named filtered test expecting FAIL, then revert the edit before the next mutation:

| Mutation | Filtered test that must fail |
| --- | --- |
| Delete the `_set_hook(Auth, "check_request", ...)` call | `passwordless_hook_grants_admin_and_session` |
| Delete the `_set_hook(Auth, "check_session", ...)` call | `passwordless_hook_grants_admin_and_session` |
| Delete the `_set_hook(Auth, "check_password", ...)` call | `passwordless_hook_grants_admin_and_session` |
| Delete the `_set_hook(Auth, "delete_session", ...)` call | `passwordless_hook_grants_admin_and_session` |
| Delete the `WebApi.get_config` wrapper | `passwordless_hook_grants_admin_and_session` |
| Replace `functools.wraps(original)(replacement)` with `replacement` | `hook_preserves_export_markers` |
| Change `== "no"` to `== "yes"` in `password_disabled` | `passwordless_hook_grants_admin_and_session` |
| Remove `.strip()` in `password_disabled` | `passwordless_is_case_insensitive_and_trims` |
| Swap `no)` to `yes)` in `webui_auth_parameters` | `start_sh_selects_helper_only_when_disabled` |

Run: `bash tests/webui-password-test.sh <filter>` per row.
Expected: FAIL for each mutation, then PASS again after reverting.

- [ ] **Step 3: Confirm final clean state**

Run: `bash tests/webui-password-test.sh && bash tests/webui-autoconnect-test.sh && bash tests/geoip-refresh-test.sh`
Expected: `43 tests, 0 failures`; `55 tests, 0 failures`; `31 tests, 0 failures`.
