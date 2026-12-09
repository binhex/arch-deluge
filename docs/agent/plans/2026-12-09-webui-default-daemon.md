# WebUI Default Daemon Provisioning Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use sub-agents (recommended) to implement this plan
> task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give the image a working *default daemon* again, so the Deluge web UI auto-connects after a
container restart instead of showing the connection manager.

**Architecture:** One stdlib-only python helper (`run/nobody/webui_autoconnect.py`) reads
`/config/auth`, then creates or repairs `hostlist.conf` and `web.conf` in `/config`, writing only when
a value is wrong. `start.sh` calls it once, after `deluged` has created `/config/auth` and before
`deluge-web` reads `default_daemon`. The Dockerfile ships the helper; a bash suite pins every case.

**Tech Stack:** python3 (stdlib only: `argparse`, `json`, `os`, `pathlib`, `sys`, `uuid`), bash,
Docker, `shellcheck`, `shfmt`, `markdownlint`.

**Spec:** `docs/agent/specs/2026-12-09-webui-default-daemon-design.md` — read it in full alongside this
plan. Terms are from `docs/agent/glossary.md` (*default daemon*, *host id*, *hostlist*, *connection
manager*, *auto-connect*, *orphaned default daemon*, *config volume*). ADRs 0001-0003 in
`docs/agent/decisions/` are settled decisions, not options to reopen.

## Global Constraints

- Branch `master` only; do not touch `libtorrentv1`, `arch-delugevpn`, or the gluetun recovery loop.
- The helper **always exits `0`**. Every failure is a `[warn]` line; the container must still start.
- The helper **never prints** the `localclient` password, in any log line or traceback.
- Write a config file **only when a value actually changes**; an unchanged `/config` keeps file
  content and mtimes.
- Writes are atomic: temp file in the target's directory, then `os.replace()`.
- Symlinked config files are followed via `os.path.realpath()`, as Deluge's own `save()` does.
- Config files are **two concatenated JSON objects** (version object, then config), written with
  `indent=4, sort_keys=True`. `hostlist.conf` is `file_version` 3, `web.conf` is `file_version` 2.
- Loopback hosts are exactly `127.0.0.1`, `localhost`, `::1`; a created hostlist entry uses port
  `58846`.
- `ENABLE_WEBUI_AUTOCONNECT` is disabled **only** when the value is `no` (case-insensitive); unset or
  any other value enables it, and an unrecognised non-empty value also logs a `[warn]`.
- Python: stdlib only, no new dependency; type hints on every function; docstrings on the module and
  on every function whose name does not start with `_`; f-strings; no bare `except:`; max 50
  non-blank lines per function; ASCII only. `X | None` syntax is fine: the image installs Arch's
  `python3` at build time and the host runs 3.14.9 (verified), both past the 3.10 floor.
- Bash: `set -euo pipefail`, `snake_case` locals, two-space indent, `[[ ]]`, max 120 characters;
  `shellcheck` and `shfmt -d -i 2 -ci` must be clean on every changed shell file.
- Markdown: `markdownlint` clean at this repo's 120-character allowance (tables exempt).
- No commit steps in this plan; the chain commits once in `finalising`.

## Review Focus

The five input classes most likely to bite a real user. Each is pinned by a test named below in the
task that owns the code.

1. **A `hostlist.conf` in Deluge's own *other* shapes** (a `hosts` list of dicts, or a `host:port`
   string from Deluge 1.x) - a reasonable user expects their file to be left alone, not rewritten or
   crashed on. `test_hostlist_with_dict_entries_is_left_alone` (Task 3).
2. **A `default_daemon` the user pointed at a remote daemon** (valid id, not loopback) - must survive
   untouched, because silently re-pointing it would disconnect them. `test_valid_default_daemon_is_untouched`
   (Task 5).
3. **Trailing garbage or a second document after the config object** - Deluge's own loader tolerates
   it, so the helper must not treat a working file as broken. `test_trailing_garbage_after_the_config_is_tolerated`
   (Task 5).
4. **A broken (dangling) symlink at either config path** - a user's symlink into another volume must
   not make the helper crash or silently skip. `test_dangling_symlinks_are_written_through` (Task 6).
5. **A read-only `/config` bind mount** - the container must still start and the failure must be
   visible. `test_read_only_config_dir_warns_and_exits_zero` (Task 3).

---

### Task 1: Helper entry point, env gate and warning contract

**Files:**

- Create: `run/nobody/webui_autoconnect.py`
- Test: `tests/webui-autoconnect-test.sh`

**Interfaces:**

- Consumes: nothing.
- Produces: module constants `CONFIG_DIR_DEFAULT = "/config"`, `LOOPBACK_HOSTS = ("127.0.0.1", "localhost", "::1")`,
  `DAEMON_PORT = 58846`, `HOSTLIST_FILE_VERSION = 3`, `WEB_CONF_FILE_VERSION = 2`;
  functions `log_info(message: str) -> None`, `log_warn(message: str) -> None`,
  `auto_connect_enabled(value: str | None) -> bool`, `parse_args(argv: list[str]) -> argparse.Namespace`
  (`namespace.config_dir: str`), `main(argv: list[str]) -> int`; module guard
  `if __name__ == "__main__": sys.exit(main(sys.argv[1:]))`.

- [ ] **Step 1: Write the failing tests**

Create `tests/webui-autoconnect-test.sh`. Copy the harness verbatim from `tests/geoip-refresh-test.sh`:
`expect_eq` (lines 21-33), `expect_contains` (lines 35-45), `run_suite` (lines 566-596) and the
`STUBBIN`/`FIXTURES`/`trap`/invocation block (lines 598-609), minus `build_fixtures`,
`build_stub_curl`, `load_subject` and the `PATH` export. Header, constants and runner:

```bash
#!/bin/bash

# Tests for run/nobody/webui_autoconnect.py.
#
# usage: bash tests/webui-autoconnect-test.sh [test_name]

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly ROOT
readonly HELPER="${ROOT}/run/nobody/webui_autoconnect.py"
readonly START_SH="${ROOT}/run/nobody/start.sh"

readonly AUTH_PASSWORD='p4ssw0rd-from-auth-file'
readonly HOST_ID='aaaabbbbccccddddeeeeffff00001111'
readonly REMOTE_ID='11112222333344445555666677778888'

# two fixtures assert on permission failures, which root ignores
if [[ "${EUID}" -eq 0 ]]; then
  echo "run this suite as a non-root user; root bypasses the permission fixtures" >&2
  exit 1
fi

FILTER="${1:-}"
FILTER="${FILTER#test_}"
readonly FILTER

# run_helper [env_value] - no argument unsets ENABLE_WEBUI_AUTOCONNECT
function run_helper() {
  local out status=0
  if (($#)); then
    out=$(ENABLE_WEBUI_AUTOCONNECT="${1}" python3 "${HELPER}" --config-dir "${WORK}" 2>&1) || status=$?
  else
    out=$(env -u ENABLE_WEBUI_AUTOCONNECT python3 "${HELPER}" --config-dir "${WORK}" 2>&1) || status=$?
  fi
  HELPER_OUTPUT="${out}"
  HELPER_STATUS="${status}"
  export HELPER_OUTPUT HELPER_STATUS
}

function write_auth() { printf 'localclient:%s:10\n' "${AUTH_PASSWORD}" >"${WORK}/auth"; }
```

Three tests (each is one `test_*` function appended to the file):

```bash
function test_env_no_writes_nothing() {
  write_auth
  run_helper no
  expect_eq '0' "${HELPER_STATUS}" "a disabled run must not fail" || return 1
  expect_contains "${HELPER_OUTPUT}" 'disabled' "the disabled state must be logged" || return 1
  expect_eq '' "$(ls -A "${WORK}" | grep -v '^auth$' || true)" \
    "a disabled run must create no config files" || return 1
}

function test_unrecognised_env_value_warns_and_proceeds() {
  write_auth
  run_helper maybe
  expect_eq '0' "${HELPER_STATUS}" "an unrecognised value must not fail the container" || return 1
  expect_contains "${HELPER_OUTPUT}" "Unrecognised ENABLE_WEBUI_AUTOCONNECT value 'maybe'" \
    "a typo must be reported" || return 1
}

function test_missing_config_dir_warns_and_exits_zero() {
  WORK="${WORK}/absent"
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a missing config dir must not fail the container" || return 1
  expect_contains "${HELPER_OUTPUT}" '[warn]' "a missing config dir must warn" || return 1
  expect_eq '0' "$(find "${WORK}" -type f 2>/dev/null | wc -l)" "nothing may be created" || return 1
}
```

Use `WORK` (created per test by `run_suite`) as the fixture config dir.

- [ ] **Step 2: Run the suite to verify it fails**

Run: `bash tests/webui-autoconnect-test.sh`
Expected: 3 tests, 3 failures, non-zero exit (the helper does not exist yet, so every run is status 2).

- [ ] **Step 3: Implement the helper skeleton**

`run/nobody/webui_autoconnect.py`: module docstring states that it provisions the *default daemon* at
container start and always exits 0. `main` derives the config directory from `parse_args`, computes
`enabled = auto_connect_enabled(os.environ.get("ENABLE_WEBUI_AUTOCONNECT"))`, logs
`"[info] WebUI auto-connect disabled (ENABLE_WEBUI_AUTOCONNECT=no)"` and returns `0` when disabled,
and otherwise returns `0` after a placeholder pass-through. Wrap the body in
`try: ... except Exception as error: log_warn(f"WebUI auto-connect failed: {error}")` and still
`return 0`. `main` must not create anything yet; the missing-directory warning comes from the first
step that reads a file (Task 2), so for this task add the explicit guard: when
`not os.path.isdir(config_dir)`, `log_warn(f"Config directory '{config_dir}' does not exist")` and
return `0`. `log_info`/`log_warn` print to stdout, prefixing each line with `[info]` or `[warn]`.

- [ ] **Step 4: Run the suite to verify it passes**

Run: `bash tests/webui-autoconnect-test.sh`
Expected: `3 tests, 0 failures`, exit 0.

---

### Task 2: Create `hostlist.conf` on a fresh config volume

**Files:**

- Modify: `run/nobody/webui_autoconnect.py`
- Test: `tests/webui-autoconnect-test.sh`

**Interfaces:**

- Consumes: Task 1's constants and `log_info` / `log_warn`.
- Produces: `read_localclient_password(config_dir: str) -> str | None`,
  `save_config(path: str, file_version: int, data: dict) -> None` (raises `OSError`),
  `repair_hostlist(config_dir: str, password: str) -> str` returning the loopback *host id*
  (create path only in this task).

- [ ] **Step 1: Write the failing tests**

```bash
function test_fresh_config_creates_hostlist_with_loopback_entry() {
  write_auth
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a first run must succeed" || return 1
  expect_eq '1' "$(grep -c "\"$AUTH_PASSWORD\"" "${WORK}/hostlist.conf")" \
    "the loopback entry must carry the localclient password from auth" || return 1
  expect_contains "$(cat "${WORK}/hostlist.conf")" '"file": 3' "the file must be version 3" || return 1
  expect_contains "$(cat "${WORK}/hostlist.conf")" '"format": 1' "the file must be format 1" || return 1
  expect_contains "$(cat "${WORK}/hostlist.conf")" '["' \
    "hosts must be written as a list of 5-field lists" || return 1
  expect_eq '1' "$(grep -c '127.0.0.1' "${WORK}/hostlist.conf")" "the entry must be the loopback" || return 1
  expect_eq '1' "$(grep -c '58846' "${WORK}/hostlist.conf")" "the entry must use the daemon port" || return 1
  expect_eq '1' "$(grep -cE '[0-9a-f]{32}' "${WORK}/hostlist.conf")" \
    "exactly one 32-character host id must be generated" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Created hostlist.conf' "the creation must be logged" || return 1
}

function test_missing_auth_warns_and_writes_nothing() {
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a missing auth file must not fail the container" || return 1
  expect_contains "${HELPER_OUTPUT}" '[warn]' "a missing auth file must warn" || return 1
  expect_eq '0' "$(ls -A "${WORK}" | wc -l)" "nothing may be written without auth" || return 1
}

function test_auth_without_localclient_line_warns_and_writes_nothing() {
  printf 'other:secret:10\n' >"${WORK}/auth"
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "an auth file without localclient must not fail" || return 1
  expect_contains "${HELPER_OUTPUT}" '[warn]' "an auth file without localclient must warn" || return 1
  expect_eq '0' "$(ls -A "${WORK}" | wc -l)" "nothing may be written without a localclient line" || return 1
}

function test_password_is_never_printed() {
  write_auth
  run_helper
  expect_eq '0' "$(grep -c "$AUTH_PASSWORD" <<<"${HELPER_OUTPUT}" || true)" \
    "the localclient password must never reach the log" || return 1
}
```

- [ ] **Step 2: Run the suite to verify it fails**

Run: `bash tests/webui-autoconnect-test.sh test_fresh_config_creates_hostlist_with_loopback_entry`
Expected: FAIL — `hostlist.conf` does not exist.

- [ ] **Step 3: Implement auth reading and the create path**

`read_localclient_password` reads `<config_dir>/auth` line by line, skips blank and `#` lines, splits
on `:`, and returns the password of the first line whose username is `localclient` (`None` when the
file is absent, unreadable, or has no such line). `save_config` serialises the version object
`{"format": 1, "file": file_version}` and the config as two `json.dump(..., indent=4, sort_keys=True)`
calls into a temp file created with `tempfile.NamedTemporaryFile` in `os.path.dirname(os.path.realpath(path))`,
then `os.replace()`s it onto `os.path.realpath(path)`. `repair_hostlist` creates the config
`{"hosts": [[uuid.uuid4().hex, "127.0.0.1", DAEMON_PORT, "localclient", password]]}`
when the file is absent and logs `"[info] Created hostlist.conf with loopback daemon entry"`. `main`
calls `read_localclient_password`, warns
`"[warn] Unable to read the localclient password from auth, skipping WebUI auto-connect"` and returns
when it is `None`, then calls `repair_hostlist`.

- [ ] **Step 4: Run the suite to verify it passes**

Run: `bash tests/webui-autoconnect-test.sh`
Expected: `7 tests, 0 failures`, exit 0.

---

### Task 3: Repair an existing `hostlist.conf`

**Files:**

- Modify: `run/nobody/webui_autoconnect.py`
- Test: `tests/webui-autoconnect-test.sh`

**Interfaces:**

- Consumes: `save_config`, `LOOPBACK_HOSTS`, `DAEMON_PORT`.
- Produces: `load_config(path: str) -> dict | None` (returns `None` when the path is absent; raises
  `ConfigError` when nothing parses — define `class ConfigError(Exception)` in this task),
  `find_loopback_entry(hosts: list) -> list | None` (the first 5-element list entry whose `[1]` is in
  `LOOPBACK_HOSTS`); `repair_hostlist` keeps its Task 2 signature and now also handles an existing
  file, returning the loopback host id in every path.

- [ ] **Step 1: Write the failing tests**

Fixture writer used by these tests, added next to `write_auth`:

```bash
function write_hostlist() {
  printf '%s\n' '{"file": 3, "format": 1}' "{\"hosts\": [${1}]}" >"${WORK}/hostlist.conf"
}
```

```bash
function test_loopback_entry_is_appended_to_a_remote_only_hostlist() {
  write_auth
  write_hostlist "[\"${REMOTE_ID}\", \"10.0.0.5\", 58846, \"localclient\", \"remote-pw\"]"
  run_helper
  expect_eq '1' "$(grep -c '127.0.0.1' "${WORK}/hostlist.conf")" "a loopback entry must be added" || return 1
  expect_eq '1' "$(grep -c "${REMOTE_ID}" "${WORK}/hostlist.conf")" "the remote entry must survive" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Added loopback daemon entry' "the addition must be logged" || return 1
}

function test_stale_localclient_password_is_resynced() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  run_helper
  expect_eq '0' "$(grep -c 'stale-pw' "${WORK}/hostlist.conf" || true)" "the stale password must be gone" || return 1
  expect_eq '1' "$(grep -c "$AUTH_PASSWORD" "${WORK}/hostlist.conf")" "the auth password must be written" || return 1
  expect_eq '1' "$(grep -c "${HOST_ID}" "${WORK}/hostlist.conf")" "the host id must not change" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Updated loopback daemon credentials' "the resync must be logged" || return 1
}

function test_non_localclient_loopback_account_is_left_alone() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"admin\", \"admin-pw\"]"
  local before
  before=$(md5sum "${WORK}/hostlist.conf" | cut -d' ' -f1)
  run_helper
  expect_eq "${before}" "$(md5sum "${WORK}/hostlist.conf" | cut -d' ' -f1)" \
    "a renamed account must not be rewritten" || return 1
  expect_contains "${HELPER_OUTPUT}" "Loopback daemon entry uses account 'admin'" \
    "the skipped account must be reported" || return 1
}

function test_multi_host_hostlist_uses_loopback() {
  write_auth
  local remote loopback
  remote="[\"${REMOTE_ID}\", \"10.0.0.5\", 58846, \"localclient\", \"remote-pw\"]"
  loopback="[\"${HOST_ID}\", \"localhost\", 58846, \"localclient\", \"old-pw\"]"
  write_hostlist "${remote}, ${loopback}"
  run_helper
  expect_eq '2' "$(grep -c '10.0.0.5\|localhost' "${WORK}/hostlist.conf")" "both entries must remain" || return 1
  expect_contains "${HELPER_OUTPUT}" "${HOST_ID}" "the loopback entry's id must be the one reported" || return 1
}

function test_hostlist_with_dict_entries_is_left_alone() {
  write_auth
  printf '%s\n' '{"file": 3, "format": 1}' \
    '{"hosts": [{"id": "x", "host": "127.0.0.1", "port": 58846, "username": "localclient", "password": "p"}]}' \
    >"${WORK}/hostlist.conf"
  local before
  before=$(md5sum "${WORK}/hostlist.conf" | cut -d' ' -f1)
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "an unknown hostlist shape must not fail the container" || return 1
  expect_eq "${before}" "$(md5sum "${WORK}/hostlist.conf" | cut -d' ' -f1)" \
    "an unknown hostlist shape must not be rewritten" || return 1
}

function test_malformed_hostlist_writes_nothing() {
  write_auth
  printf '{"file": 3, "format": 1}\nnot json at all\n' >"${WORK}/hostlist.conf"
  local before
  before=$(md5sum "${WORK}/hostlist.conf" | cut -d' ' -f1)
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a malformed hostlist must not fail the container" || return 1
  expect_eq "${before}" "$(md5sum "${WORK}/hostlist.conf" | cut -d' ' -f1)" \
    "a malformed hostlist must not be rewritten" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Unable to parse hostlist.conf' "the parse failure must be reported" || return 1
}

function test_read_only_config_dir_warns_and_exits_zero() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  chmod 555 "${WORK}"
  run_helper
  chmod 755 "${WORK}"
  expect_eq '0' "${HELPER_STATUS}" "a read-only config dir must not fail the container" || return 1
  expect_contains "${HELPER_OUTPUT}" '[warn]' "a read-only config dir must warn" || return 1
}
```

- [ ] **Step 2: Run the suite to verify it fails**

Run: `bash tests/webui-autoconnect-test.sh test_loopback_entry_is_appended_to_a_remote_only_hostlist`
Expected: FAIL — `127.0.0.1` count is 0, the entry is never appended.

- [ ] **Step 3: Implement the existing-file paths**

`repair_hostlist` branches on `load_config`, which raises `ConfigError` for the dict-shaped fixture
and for `not json at all`; catch that, log
`"[warn] Unable to parse hostlist.conf, skipping WebUI auto-connect"`, and return `""` so
`main` skips the `web.conf` step (a `default_daemon` naming an unreadable hostlist is unsafe).
Validate shape: `config.get("hosts")` must be a list and every element a list/tuple of exactly 5
items, otherwise treat it as `ConfigError`. Then: `find_loopback_entry` → if `None`, append
`[uuid.uuid4().hex, "127.0.0.1", DAEMON_PORT, "localclient", password]`, log
`"[info] Added loopback daemon entry to hostlist.conf"`, save; if found with username
`localclient` and a different password, replace element 4, log
`"[info] Updated loopback daemon credentials in hostlist.conf"`, save; if found with another
username, log
`"[warn] Loopback daemon entry uses account '<username>', leaving it unchanged"` and save nothing.
`save_config` failures are caught by `main`'s `except OSError` branch, which logs
`"[warn] Unable to write '<path>'"`.

- [ ] **Step 4: Run the suite to verify it passes**

Run: `bash tests/webui-autoconnect-test.sh`
Expected: `14 tests, 0 failures`, exit 0.

---

### Task 4: Create `web.conf` when it is absent

**Files:**

- Modify: `run/nobody/webui_autoconnect.py`
- Test: `tests/webui-autoconnect-test.sh`

**Interfaces:**

- Consumes: `repair_hostlist` (its returned host id), `save_config`, `WEB_CONF_FILE_VERSION`.
- Produces: `repair_web_conf(config_dir: str, host_id: str, host_ids: set[str]) -> None`. The
  `host_ids` parameter is unused until Task 5; it is in the signature from the start so Task 5 only
  changes the body.

- [ ] **Step 1: Write the failing test**

```bash
function test_missing_web_conf_is_created_with_the_loopback_id() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "creating web.conf must succeed" || return 1
  expect_contains "$(cat "${WORK}/web.conf")" '"file": 2' "the file must be version 2" || return 1
  expect_contains "$(cat "${WORK}/web.conf")" "\"default_daemon\": \"${HOST_ID}\"" \
    "the default daemon must be the loopback host id" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Created web.conf' "the creation must be logged" || return 1
}
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `bash tests/webui-autoconnect-test.sh test_missing_web_conf_is_created_with_the_loopback_id`
Expected: FAIL — no `web.conf`.

- [ ] **Step 3: Implement the create path**

`repair_web_conf` returns early when `load_config` returns a config (existing file); when the file is
absent it calls `save_config(path, WEB_CONF_FILE_VERSION, {"default_daemon": host_id})` and logs
`"[info] Created web.conf with default daemon <host_id>"`. `main` calls it with the id from
`repair_hostlist` and the set of every host id in the hostlist, and skips it when that id is empty.

- [ ] **Step 4: Run the suite to verify it passes**

Run: `bash tests/webui-autoconnect-test.sh`
Expected: `15 tests, 0 failures`, exit 0.

---

### Task 5: Repair an existing `web.conf`

**Files:**

- Modify: `run/nobody/webui_autoconnect.py`
- Test: `tests/webui-autoconnect-test.sh`

**Interfaces:**

- Consumes: `load_config` (raises `ConfigError`), `save_config`, `ConfigError`.
- Produces: `repair_web_conf` keeps its Task 4 signature and now also fills, repoints and leaves alone.

- [ ] **Step 1: Write the failing tests**

Fixture writer:

```bash
function write_web_conf() {
  printf '%s\n' '{"file": 2, "format": 1}' "{\"default_daemon\": \"${1}\"}" >"${WORK}/web.conf"
}
```

```bash
function test_empty_default_daemon_is_filled() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  write_web_conf ''
  run_helper
  expect_contains "$(cat "${WORK}/web.conf")" "\"default_daemon\": \"${HOST_ID}\"" \
    "an empty default daemon must be filled with the loopback id" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Set default daemon' "the fill must be logged" || return 1
}

function test_valid_default_daemon_is_untouched() {
  write_auth
  local remote loopback
  loopback="[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  remote="[\"${REMOTE_ID}\", \"10.0.0.5\", 58846, \"localclient\", \"remote-pw\"]"
  write_hostlist "${loopback}, ${remote}"
  write_web_conf "${REMOTE_ID}"
  local before_md5 before_mtime
  before_md5=$(md5sum "${WORK}/web.conf" | cut -d' ' -f1)
  before_mtime=$(stat -c %Y "${WORK}/web.conf")
  run_helper
  expect_eq "${before_md5}" "$(md5sum "${WORK}/web.conf" | cut -d' ' -f1)" \
    "a user's remote default daemon must not be rewritten" || return 1
  expect_eq "${before_mtime}" "$(stat -c %Y "${WORK}/web.conf")" \
    "an untouched web.conf must keep its mtime" || return 1
}

function test_orphaned_default_daemon_is_repointed() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  write_web_conf 'ffffffffffffffffffffffffffffffff'
  run_helper
  expect_contains "$(cat "${WORK}/web.conf")" "\"default_daemon\": \"${HOST_ID}\"" \
    "an orphaned id must be repointed at the loopback entry" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Repointed orphaned default daemon' "the repoint must be logged" || return 1
}

function test_malformed_web_conf_is_left_alone_but_hostlist_is_repaired() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  printf '{"file": 2, "format": 1}\nnothing here\n' >"${WORK}/web.conf"
  local before
  before=$(md5sum "${WORK}/web.conf" | cut -d' ' -f1)
  run_helper
  expect_eq "${before}" "$(md5sum "${WORK}/web.conf" | cut -d' ' -f1)" \
    "a malformed web.conf must be left alone" || return 1
  expect_eq '1' "$(grep -c "$AUTH_PASSWORD" "${WORK}/hostlist.conf")" \
    "the hostlist work must still happen" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Unable to parse web.conf' "the parse failure must be reported" || return 1
}

function test_trailing_garbage_after_the_config_is_tolerated() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  printf '%s\n' '{"file": 2, "format": 1}' '{"default_daemon": ""}' 'trailing junk {{{' >"${WORK}/web.conf"
  run_helper
  expect_contains "$(cat "${WORK}/web.conf")" "\"default_daemon\": \"${HOST_ID}\"" \
    "a working config with trailing junk must still be repaired" || return 1
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/webui-autoconnect-test.sh test_empty_default_daemon_is_filled`
Expected: FAIL — the value is never filled.

- [ ] **Step 3: Implement fill/repoint/leave-alone**

`repair_web_conf` reads `current = config.get("default_daemon", "")`, then: if it equals a host id
present in `host_ids`, return without saving; if it is empty, set it and log
`"[info] Set default daemon to <id> in web.conf"`; if it is non-empty and absent from `host_ids`,
set it and log `"[info] Repointed orphaned default daemon to <id> in web.conf"`. No signature change:
`host_ids` is already a parameter. A `ConfigError` from `load_config` is caught here, logged as
`"[warn] Unable to parse web.conf, leaving it unchanged"`, and does not abort the run.

- [ ] **Step 4: Run the suite to verify it passes**

Run: `bash tests/webui-autoconnect-test.sh`
Expected: `20 tests, 0 failures`, exit 0.

---

### Task 6: End-to-end, idempotency, symlinks and mutation checks

**Files:**

- Modify: `run/nobody/webui_autoconnect.py` (only if a check below exposes a gap)
- Test: `tests/webui-autoconnect-test.sh`

**Interfaces:**

- Consumes: everything from Tasks 1-5.
- Produces: no new symbols.

- [ ] **Step 1: Write the failing tests**

```bash
function test_fresh_config_lands_with_a_complete_daemon_link() {
  write_auth
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a first run must succeed" || return 1
  local id
  id=$(grep -oE '[0-9a-f]{32}' "${WORK}/hostlist.conf" | head -1)
  expect_eq '1' "$(grep -c "127.0.0.1" "${WORK}/hostlist.conf")" "a loopback entry must exist" || return 1
  expect_contains "$(cat "${WORK}/web.conf")" "\"default_daemon\": \"${id}\"" \
    "web.conf must point at the id just created" || return 1
}

function test_second_run_on_an_unchanged_config_writes_nothing() {
  write_auth
  run_helper
  local hostlist_mtime web_md5 web_mtime
  hostlist_mtime=$(stat -c %Y "${WORK}/hostlist.conf")
  web_md5=$(md5sum "${WORK}/web.conf" | cut -d' ' -f1)
  web_mtime=$(stat -c %Y "${WORK}/web.conf")
  sleep 1
  run_helper
  expect_eq "${hostlist_mtime}" "$(stat -c %Y "${WORK}/hostlist.conf")" \
    "a settled hostlist must not be rewritten" || return 1
  expect_eq "${web_mtime}" "$(stat -c %Y "${WORK}/web.conf")" \
    "a settled web.conf must not be rewritten" || return 1
  expect_eq "${web_md5}" "$(md5sum "${WORK}/web.conf" | cut -d' ' -f1)" \
    "a settled web.conf must keep its content" || return 1
}

function test_symlinked_configs_are_written_through() {
  write_auth
  mkdir -p "${WORK}/real"
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  mv "${WORK}/hostlist.conf" "${WORK}/real/hostlist.conf"
  ln -s "${WORK}/real/hostlist.conf" "${WORK}/hostlist.conf"
  ln -s "${WORK}/real/web.conf" "${WORK}/web.conf"
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a symlinked config must not fail the container" || return 1
  [[ -L "${WORK}/hostlist.conf" ]] || { echo "    hostlist symlink was replaced" >&2; return 1; }
  [[ -L "${WORK}/web.conf" ]] || { echo "    web.conf symlink was replaced" >&2; return 1; }
  expect_contains "$(cat "${WORK}/real/web.conf")" "\"default_daemon\": \"${HOST_ID}\"" \
    "the write must land on the symlink target" || return 1
}

function test_dangling_symlinks_are_written_through() {
  write_auth
  mkdir -p "${WORK}/real"
  ln -s "${WORK}/real/hostlist.conf" "${WORK}/hostlist.conf"
  ln -s "${WORK}/real/web.conf" "${WORK}/web.conf"
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a dangling symlink must not fail the container" || return 1
  expect_eq '1' "$(grep -c '127.0.0.1' "${WORK}/real/hostlist.conf")" \
    "the hostlist must be created at the symlink target" || return 1
  expect_eq '1' "$(grep -c 'default_daemon' "${WORK}/real/web.conf")" \
    "web.conf must be created at the symlink target" || return 1
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/webui-autoconnect-test.sh test_symlinked_configs_are_written_through`
Expected: FAIL — the symlink is replaced by a regular file (or the run errors).

- [ ] **Step 3: Fix the write path**

`save_config` must `os.path.realpath(path)` **before** creating the temp file, so the temp file and
the `os.replace()` target are the resolved path. A dangling symlink resolves to its target, which
`save_config` then creates. If a check above already passes, change nothing else.

- [ ] **Step 4: Run the suite to verify it passes**

Run: `bash tests/webui-autoconnect-test.sh`
Expected: `24 tests, 0 failures`, exit 0.

- [ ] **Step 5: Mutation-check the four decision points**

Copy the helper (`cp run/nobody/webui_autoconnect.py /tmp/wac-clean.py`), then for each mutation apply
it, run the named test, confirm it **fails**, and restore from `/tmp/wac-clean.py`:

| Mutation | Expect |
| --- | --- |
| make the empty-`default_daemon` branch unreachable (`if current:` → `if False:`) | `test_empty_default_daemon_is_filled` fails |
| make the orphan branch unreachable | `test_orphaned_default_daemon_is_repointed` fails |
| skip the password comparison (`if entry[4] != password:` → `if False:`) | `test_stale_localclient_password_is_resynced` fails |
| empty the loopback host tuple (`LOOPBACK_HOSTS = ()`) | `test_multi_host_hostlist_uses_loopback` fails |

Then delete `/tmp/wac-clean.py` and re-run the full suite: `24 tests, 0 failures`.

---

### Task 7: Call the helper from `start.sh`

**Files:**

- Modify: `run/nobody/start.sh` — new function after the `deluged` function (ends at line 229), and a
  call in `main()` after `deluged` (line 240)
- Test: `tests/webui-autoconnect-test.sh`

**Interfaces:**

- Consumes: `run/nobody/webui_autoconnect.py` at `/home/nobody/` in the image.
- Produces: shell function `webui_autoconnect()`.

- [ ] **Step 1: Write the failing tests**

```bash
function test_start_sh_calls_helper_between_deluged_and_web_ui() {
  local body line_deluged line_helper line_web
  body=$(sed -n '/^function main() {/,/^}/p' "${START_SH}")
  line_deluged=$(grep -n '^  deluged$' <<<"${body}" | cut -d: -f1)
  line_helper=$(grep -n '^  webui_autoconnect$' <<<"${body}" | cut -d: -f1)
  line_web=$(grep -n '^  portset\.sh ' <<<"${body}" | cut -d: -f1)
  expect_contains "${line_deluged:-none}" '[0-9]' "main must still call deluged" || return 1
  expect_contains "${line_helper:-none}" '[0-9]' "main must call webui_autoconnect" || return 1
  expect_contains "${line_web:-none}" '[0-9]' "main must still start the web UI" || return 1
  if ! ((line_deluged < line_helper && line_helper < line_web)); then
    echo "    order must be deluged < webui_autoconnect < portset.sh (got ${line_deluged}/${line_helper}/${line_web})" >&2
    return 1
  fi
}

function test_start_sh_warns_when_the_helper_fails() {
  local fn
  fn=$(sed -n '/^function webui_autoconnect() {/,/^}/p' "${START_SH}")
  expect_contains "${fn}" 'python3 /home/nobody/webui_autoconnect.py' "the helper must be invoked" || return 1
  expect_contains "${fn}" 'if ! python3' "the call must be guarded" || return 1
  expect_contains "${fn}" '[warn]' "a failed call must warn" || return 1
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/webui-autoconnect-test.sh test_start_sh_calls_helper_between_deluged_and_web_ui`
Expected: FAIL — no `webui_autoconnect` line in `main`.

- [ ] **Step 3: Add the function and the call**

Insert after the `deluged` function:

```bash
function webui_autoconnect() {

  echo "[info] Provisioning WebUI default daemon..."

  if ! python3 /home/nobody/webui_autoconnect.py; then
    echo "[warn] Unable to provision the WebUI default daemon, continuing"
  fi
}
```

and in `main`, after the `deluged` call and before the `WEBUI_PORT` block, add a line containing
only `webui_autoconnect`.

- [ ] **Step 4: Run the suite and the shell gates**

Run: `bash tests/webui-autoconnect-test.sh && bash tests/geoip-refresh-test.sh`
Expected: `26 tests, 0 failures` and `31 tests, 0 failures`.

Run: `shellcheck run/nobody/start.sh tests/webui-autoconnect-test.sh`
Expected: exit 0, no output.

Run: `shfmt -d -i 2 -ci run/nobody/start.sh tests/webui-autoconnect-test.sh`
Expected: exit 0, no output.

---

### Task 8: Ship the helper and document the switch

**Files:**

- Modify: `Dockerfile:24`
- Modify: `README.md` (usage env block near `-e WEBUI_PORT=<port>`, and the `## Notes` section)
- Test: `tests/webui-autoconnect-test.sh`

**Interfaces:**

- Consumes: nothing.
- Produces: the image contains `/home/nobody/webui_autoconnect.py`.

- [ ] **Step 1: Write the failing tests**

```bash
function test_dockerfile_ships_the_python_helper() {
  expect_eq '1' "$(grep -c '^ADD run/nobody/\*\.sh run/nobody/\*\.py /home/nobody/$' "${ROOT}/Dockerfile")" \
    "the runtime ADD must copy *.py into /home/nobody" || return 1
}

function test_readme_documents_the_env_var() {
  expect_eq '1' "$(grep -c -- '-e ENABLE_WEBUI_AUTOCONNECT=<yes|no>' "${ROOT}/README.md")" \
    "the usage block must list the env var" || return 1
  expect_eq '1' "$(grep -c 'ENABLE_WEBUI_AUTOCONNECT` when set to `no`' "${ROOT}/README.md")" \
    "Notes must explain the opt-out" || return 1
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/webui-autoconnect-test.sh test_dockerfile_ships_the_python_helper`
Expected: FAIL — the `ADD` line still matches only `*.sh`.

- [ ] **Step 3: Change the Dockerfile and README**

`Dockerfile` line 24 becomes:

```dockerfile
# add bash and python runtime scripts for deluge
ADD run/nobody/*.sh run/nobody/*.py /home/nobody/
```

`README.md`: add `-e ENABLE_WEBUI_AUTOCONNECT=<yes|no> \` (with the same four-space indent as its
neighbours) to the usage block immediately after the `-e WEBUI_PORT=<port> \` line. Add to `## Notes`:

```markdown
`ENABLE_WEBUI_AUTOCONNECT` when set to `no` (default `yes`) stops the container from provisioning the
Deluge Web UI's default daemon. With the default, the Web UI connects to the daemon inside this
container by itself after a restart, so it no longer stops on the connection manager; a default daemon
you set yourself is never overwritten.
```

- [ ] **Step 4: Run every gate**

Run: `bash tests/webui-autoconnect-test.sh && bash tests/geoip-refresh-test.sh`
Expected: `28 tests, 0 failures` and `31 tests, 0 failures`.

Run: `shellcheck run/nobody/start.sh tests/webui-autoconnect-test.sh`
Expected: exit 0, no output.

Run: `shfmt -d -i 2 -ci run/nobody/start.sh tests/webui-autoconnect-test.sh`
Expected: exit 0, no output.

Run: `bash -n run/nobody/start.sh tests/webui-autoconnect-test.sh`
Expected: exit 0, no output.

Run: `python3 -m py_compile run/nobody/webui_autoconnect.py`
Expected: exit 0, no output.

Run: `printf '{"MD013": {"line_length": 120, "tables": false}}\n' > /tmp/mdlint-arch-deluge.json`

Run: `markdownlint --config /tmp/mdlint-arch-deluge.json README.md`
Expected: exit 0, no output.

---

## Self-Review Notes

- **Spec coverage:** decisions 1-16 each map to a task: 1-3, 6-10, 13 to Tasks 2-6; 4 (master only) to
  Global Constraints; 5 to Task 2; 11 to Tasks 1, 7, 8; 12 to Tasks 1, 8; 14 (no backups) to Global
  Constraints; 15 to Tasks 1-8; 16 to Task 8. The spec's 15 test cases map to named tests: 1 →
  `test_fresh_config_lands_with_a_complete_daemon_link`, 2 → `test_missing_web_conf_is_created_with_the_loopback_id`,
  3 → `test_empty_default_daemon_is_filled`, 4 → `test_valid_default_daemon_is_untouched`, 5 →
  `test_orphaned_default_daemon_is_repointed`, 6 → `test_loopback_entry_is_appended_to_a_remote_only_hostlist`,
  7 → `test_stale_localclient_password_is_resynced`, 8 → `test_non_localclient_loopback_account_is_left_alone`,
  9 → `test_multi_host_hostlist_uses_loopback`, 10 → `test_env_no_writes_nothing`, 11 →
  `test_malformed_hostlist_writes_nothing`, 12 → `test_malformed_web_conf_is_left_alone_but_hostlist_is_repaired`,
  13 → `test_missing_auth_warns_and_writes_nothing`, 14 → `test_second_run_on_an_unchanged_config_writes_nothing`,
  15 → `test_symlinked_configs_are_written_through`. The spec's container-level "Verification before
  release" list is deliberately not a task: it needs a built image and belongs to the release step.
- **Review Focus:** each of the five lines names its test; those tests live in Tasks 3, 5, 5, 6, 3.
- **Proportion:** the plan's implementation code is confined to three signatures (`save_config`,
  `repair_hostlist`, `repair_web_conf`), one shell function and two config-file edits; the rest is
  test code, per the spec's own thin-helper design.
