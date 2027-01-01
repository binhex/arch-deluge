# Disable the web UI password with a runtime auth hook

- **Status:** approved design (grilled 2026-12-31), implemented
- **Date:** 2026-12-31
- **Target:** `/data/arch-deluge`, branch `master` only (ADR 0003)
- **Reported by:** GitHub issue #18 - an `arch-delugevpn` migration wants a passwordless Web UI
  option (now `ENABLE_WEBUI_PASSWORD=no`) for parity with `arch-delugevpn`, or a documented
  supported way to disable web UI auth, and flags the old image's internal-file patching as
  brittle across Deluge updates.

## Problem

The archived `arch-delugevpn` image supported a passwordless Web UI option, which removed the
Deluge Web UI Login window. `arch-deluge` has no equivalent, so a user who moved to `arch-deluge` +
Gluetun loses the passwordless UI even when a reverse proxy already guards external access.

Facts verified in the Deluge 2.2.0 source (the version Arch packages, PKGBUILD `pkgver=2.2.0`):

1. **Deluge has no supported passwordless mode.** `web.conf` holds only the salted-hash login
   (`pwd_salt`, `pwd_sha1`, default password `deluge`); there is no environment variable, no
   `deluge-web` CLI flag (its options are `-i -p -b --ssl --no-ssl` plus the common process args),
   and no config key.
2. **The login is enforced in two places.** Server side, `Auth.check_password()` in
   `deluge/ui/web/auth.py` gates `Auth.login()`; every RPC and the `/upload` and `/tracker`
   resources call `Auth.check_request()`, and `Auth.check_session()` (exported at
   `AUTH_LEVEL_NONE`) tells the browser whether a session exists. Browser side,
   `LoginWindow.show()` calls `auth.check_session`; a false result shows the Login window, a true
   result fires the `login` event and the UI never asks.
3. **`Auth` mutates state the UI keys on.** `JSON._exec_local()` injects `__request__` for local
   methods and `check_request()` sets `request.auth_level` and `request.session_id`; `update_ui`
   grid state and the event queue are keyed by `session_id`.
4. **`first_login` is served from `WebApi.get_config()`.** `CONFIG_DEFAULTS` has
   `first_login: True`; the index page embeds it and `ConnectionManager.onLogin()` shows a "Change
   Default Password" dialog while it is true. `get_config()` returns a copy of the config with
   `sessions`, `pwd_salt`, `pwd_sha1` removed.
5. **`arch-delugevpn` patched files at container start.** Its `run/nobody/deluge.sh` ran `sed -i`
   on `deluge/ui/web/auth.py` (`check_password`) and on the minified `deluge-all.js` LoginWindow
   `onShow` hook, reversing both when the variable was not `no`. Both patterns fail silently if
   Deluge changes the text; in 2.2 the minified JavaScript is built from source at package build
   time (`setup.py` `BuildWebUI`), so the JS text is the most brittle part.
6. **Arch's Deluge package already patches one Deluge file in this image.** `build/root/install.sh`
   `sed`s `deluge/ui/web/pluginmanager.py` (plugin lookup fix); no verification follows it.

## Goal

With `ENABLE_WEBUI_PASSWORD=no`, browsing to the web UI port lands directly in the admin UI:
no Login window, no "Change Default Password" dialog, and all JSON RPC, upload and tracker-icon
endpoints work without a session cookie. With the default (`yes`) nothing changes - the Login window
and the stored `web.conf` password behave exactly as Deluge ships them. The mechanism is built to
survive Deluge updates: it hooks Python methods (not source text or minified JavaScript) and a
build-time gate fails the image build when a hook point disappears.

## Scope

**In scope (all on `master`):**

- `run/nobody/webui_password.py` - new python helper, the wrapper and the runtime auth hook, plus a
  `--check` mode used by the build gate and at container start
- `run/nobody/start.sh` - selects the helper as `portset.sh`'s `--app-parameters` only when
  `ENABLE_WEBUI_PASSWORD=no`, otherwise leaves `/usr/bin/deluge-web`; warns on an
  unrecognised non-empty value
- `build/root/install.sh` - add `ENABLE_WEBUI_PASSWORD:yes` to the `env_vars` array
  (`/usr/bin/init.sh`), and run `python3 /home/nobody/webui_password.py --check` as a build gate
  after the deluge package install and plugin-manager patch, exiting `[crit]` on failure
- `README.md` - env var in the usage block plus a Notes paragraph stating the exposure and default
- `tests/webui-password-test.sh` - new bash suite, same style as `tests/webui-autoconnect-test.sh`
- docs: module docstring and type hints per the repo's Python standards (`pyproject.toml` ruff
  `line-length=120`, mypy `python_version=3.11`)

**Out of scope:** `arch-delugevpn`; the `libtorrentv1` branch (ADR 0003); any reverse-proxy
integration; the Gluetun recovery loop; changing the default password or auth for the daemon
`localclient` account; a CI job for the bash suites (none exists for the current two either); the
2026-10-11 plugin-lookup spec.

## Settled decisions

Carried from the grill (2026-12-31). Each row names the rejected alternative and where it is
recorded.

| # | Decision | Rejected alternative | Record |
| --- | --- | --- | --- |
| 1 | Disable by a runtime auth hook in-process, no Deluge source or JS file edits | Build-time source patch + verify; runtime `sed` in `start.sh`; document only | ADR 0004 |
| 2 | Anyone who can reach the web port gets admin, no Login window (parity) | Loopback-only bypass; any-password-with-prompt; CIDR allow-list | ADR 0004 |
| 3 | `ENABLE_WEBUI_PASSWORD`, default `yes` | Keep the previous arch-delugevpn-derived name (ADR 0005, superseded by ADR 0007); default `no`; both names as aliases | ADR 0007, *Web UI password* |
| 4 | Missing hook point fails the image build; if it slips through, start logs `[warn]` and runs with the password prompt (fail-closed) | Warn-at-start only; refuse to start the container; silent no-op | ADR 0004 |
| 5 | Only `no` (case-insensitive) disables; any other value enables and an unrecognised non-empty value logs `[warn]` | `no/false/0` accepted; strict `yes`/`no` only | ADR 0005, ADR 0007 |
| 6 | Hook grants admin + a live session via `check_request`/`check_session` (the existing JS then skips the Login window) | Any-password + JS auto-submit patch; any-password only with prompt | ADR 0006 |
| 7 | `start.sh` routes `deluge-web` through the wrapper only when the variable is `no`; the default path stays `/usr/bin/deluge-web` | Always launch via wrapper; `PYTHONPATH` sitecustomize | ADR 0006 |
| 8 | Hook also accepts any password so a reached Login window is dismissible; `first_login` reads false in memory only; no `/config` writes | Leave Logout broken; persist `first_login: false` to `web.conf` | ADR 0006 |
| 9 | Build gate is `webui_password.py --check` run from `install.sh` | Inline python check in `install.sh`; CI-only check | ADR 0006 |
| 10 | Active mode logs a `[warn]` exposure line at start and README documents the variable + risk | `[info]` log; README only | ADR 0006 |
| 11 | New bash suite `tests/webui-password-test.sh` | Extend the autoconnect suite; manual container check only | n/a |

## Architecture

Two pieces and one build gate: the helper owns the hook and its validation; `start.sh` only decides
which program `portset.sh` starts; `install.sh` decides whether the image may ship.

```text
build time (install.sh)
  pacman -S deluge ... pluginmanager sed
  python3 /home/nobody/webui_password.py --check   # NEW: [crit] + exit 1 on failure

container start (start.sh main())
  ...
  webui_autoconnect                 # unchanged
  app_parameters = /usr/bin/deluge-web                 # ENABLE_WEBUI_PASSWORD != no
                 | /home/nobody/webui_password.py      # == no
  portset.sh ... --app-parameters "${app_parameters}" ...
```

`/usr/bin/deluge-web` is the console entry point `deluge.ui.web:start` (`Web().start()`), which
parses its process arguments from `sys.argv`. The helper has a `#!/usr/bin/env python3` shebang and
is executable in `/home/nobody/` (the existing `chmod -R 775 /home/nobody` in `install.sh` covers
it, and the Dockerfile `ADD run/nobody/*.sh run/nobody/*.py /home/nobody/` already ships `*.py`).
So `portset.sh` receives the same shape of program path it does today and the deluge-web arguments
pass through unchanged.

### Helper contract

`webui_password.py` - python 3 standard library only, with `from __future__ import annotations`;
type hints on every function, docstrings on the module and every non-`_` function, ASCII only,
max 50 non-blank lines per function. Deluge imports happen inside functions so `--check` and the
tests can run against a stub `deluge` package.

**Mode 1: `--check`** (first argument exactly `--check`)

- Imports Deluge's web modules and verifies every hook point exists and is callable with the
  expected shape: `deluge.common.AUTH_LEVEL_ADMIN`; `deluge.ui.web.auth.Auth` with
  `check_request`, `check_session`, `check_password`, `delete_session`, `login` and
  `change_password`; `deluge.ui.web.json_api.WebApi` with `get_config`; `deluge.ui.web.start`;
  `deluge.ui.web.server.DelugeWeb`.
  Signature checks: `check_request` accepts `(request, method=None, level=None)`, `check_session`
  accepts `(session_id=None)`, `check_password` accepts `(password)`, `delete_session` accepts no
  required arguments, `login` accepts `(password)`, `change_password` accepts
  `(old_password, new_password)`, `get_config` accepts `(self)`; the exact parameter names, order,
  defaults and positional-or-keyword kinds are enforced (reordered or variadic shapes fail).
  `twisted.web.http.Request` must expose callable `getCookie` and `addCookie`. The exported methods
  (`check_session`, `delete_session`, `login`, `change_password`, `get_config`) must carry
  `_json_export` and `_json_auth_level`.
- Exits `0` and prints a short `[info] Web UI auth hook points verified ...` line when all are
  present; exits `1` with a `[crit]` line naming the first missing/changed hook point otherwise.
- Never starts Deluge, never touches `/config`.

**Mode 2: normal invocation** (any other argv - the deluge-web arguments)

1. Read `ENABLE_WEBUI_PASSWORD` from the environment. If it is not `no`
   (case-insensitive), call `deluge.ui.web.start()` with `sys.argv` untouched and return; the
   helper is a pure passthrough.
2. `no`: run the same hook-point check as `--check`.
   - Check fails: print `[warn] Web UI password disable skipped: <reason>` and call
     `deluge.ui.web.start()` unpatched (fail-closed, container still starts).
   - Check passes: apply the hook, then print one
     `[warn] Web UI password disabled (ENABLE_WEBUI_PASSWORD=no): anyone who can reach the
     web port has admin access`, then call `deluge.ui.web.start()`.
   - Apply fails partway and a rollback restore also fails: the helper logs the `[crit]`
     `partially patched` and `Web UI password disable partially applied: <reason>` lines, prints
     the same exposure `[warn]`, and starts `deluge-web` with the remaining hooks active.
3. The helper exits with whatever `deluge.ui.web.start()` returns (0 for `None`); it never exits
   before starting deluge-web (except `--check`).

### Hook behaviour

Applied in-process before `DelugeWeb` is constructed (class-level overrides on `Auth` and
`WebApi`). Every override wraps the original with `functools.wraps` so Deluge's RPC registration
attributes (`_json_export`, `_json_auth_level`) survive - without them `JSON._exec_local` raises
`Not an exported method`. Required observable behaviour while the variable is `no`:

| Hook | Required behaviour |
| --- | --- |
| `Auth.check_request` | Never raises `NotAuthorizedError`; sets `request.auth_level = AUTH_LEVEL_ADMIN` and `request.session_id` from the hook-owned `webui_password_session` cookie, or a generated uuid4 hex stored in that cookie when absent, so per-client event-queue and `update_ui` grid-state keys do not collide and Deluge's `_session_id` login cookie does not disturb them |
| `Auth.check_session` | Returns true for an unauthenticated request, so the browser skips the Login window on page load |
| `Auth.check_password` | Returns true for any password, including empty, so `auth.login` succeeds and a Login window reached via Logout is dismissible |
| `Auth.delete_session` | Returns true without raising and clears stored sessions, so the Logout button's RPC succeeds, shows the Login window instead of an error, and no pre-existing session can survive re-enabling the password |
| `Auth.login` | Deluge's own login creates the session/cookie; the hook then removes any session it newly added from `config['sessions']`, so passwordless logins leave nothing behind to persist to `web.conf` and survive re-enabling the password |
| `Auth.change_password` | Returns false, so the Preferences "Change Password" action cannot rewrite the stored `web.conf` password while the password is disabled |
| `WebApi.get_config` | Returns the original copy with `first_login` set to false, so no "Change Default Password" dialog appears; the config object and `/config/web.conf` are untouched |

The hook writes no file and mutates no persisted config: `first_login` is changed only in the copy
`get_config()` returns, and the per-client session id is cookie-derived, not an entry in
`config['sessions']`. The stored `pwd_salt`/`pwd_sha1` in `web.conf` are left exactly as they are;
setting the variable back to `yes` restores Deluge's normal password prompt with the same password.

### `start.sh` selection

A small function (e.g. `webui_auth_params`) selects `--app-parameters`:

- variable is `no` (case-insensitive, including when exported by `init.sh`): the helper path.
- unset, empty, `yes` or any other value: `/usr/bin/deluge-web` (unchanged default).
- an unrecognised non-empty value (not `yes`/`no` case-insensitive): log
  `[warn] Unrecognised ENABLE_WEBUI_PASSWORD value '<value>', Web UI password stays enabled`.

The `portset.sh` invocation keeps its current argument order and line shape; only the
`--app-parameters` value comes from the variable. No other function or ordering changes.

## Failure modes

| Condition | Behaviour |
| --- | --- |
| `ENABLE_WEBUI_PASSWORD=no`, hook points present | Patching applied, `[warn]` exposure line on stdout, web UI passwordless |
| Variable unset, empty, `yes` or any other value | `/usr/bin/deluge-web` started unchanged; helper not used |
| Variable unrecognised non-empty (e.g. `flase`) | `[warn]` from `start.sh`, password stays enabled |
| Hook point missing at image build | `install.sh` prints `[crit]` naming the missing point and exits non-zero; no image is produced |
| Hook point missing at container start (image built before a Deluge update slipped in) | Helper prints `[warn]` and starts unpatched deluge-web; the Login window works normally, container stays up |
| Hook apply fails and a rollback restore fails too | Helper logs `[crit]` partially patched + partially applied + the exposure `[warn]` and starts deluge-web with the remaining hooks active |
| Deluge's `auth.login` called after Logout | `check_password` accepts any password, session created as usual; no error |
| `deluge-web` crashed/restarted by the container runtime | Restart goes through the same `start.sh` invocation path, so the wrapper or original is chosen again |
| `web.conf` absent or corrupt | Not touched by the hook; the existing `webui_autoconnect` helper's handling applies |

## Testing

`tests/webui-password-test.sh`, same plain-bash harness conventions as `tests/webui-autoconnect-test.sh`:
`set -euo pipefail`, `umask 000`, positional test-name filter, `expect_eq`/`expect_contains`,
`"N tests, M failures"` summary, non-zero exit on failure. Deluge is not installed on the dev host,
so fixtures supply a stub `deluge` package on `PYTHONPATH` (temp dir) with `Auth`, `WebApi`,
`WebApi.get_config`, `AUTH_LEVEL_ADMIN` and a `deluge.ui.web.start` that records its `sys.argv` and
exits 0, plus a request object carrying `auth_level`, `session_id`, `base`, `getCookie` and
`addCookie`.
The stub `Auth` keeps the real method shapes, `_json_export`/`_json_auth_level` markers on
`check_session` / `delete_session` / `login` / `change_password` (and `WebApi.get_config`), and
Deluge's original `check_password`/`check_request`/`login` logic so tests can assert the patch
changed behaviour.

Cases:

| # | Fixture | Expected |
| --- | --- | --- |
| 1 | `--check` with complete stub | exit 0, `[info]` verified line |
| 2 | `--check`, `check_request` renamed/removed | exit 1, `[crit]` names `check_request` |
| 3 | `--check`, `WebApi.get_config` missing | exit 1, `[crit]` names `get_config` |
| 4 | `--check`, `AUTH_LEVEL_ADMIN` missing | exit 1 |
| 5 | normal invocation, variable `no`, complete stub | stub `start()` called with argv passed through unchanged; `[warn]` exposure line printed; exit 0 |
| 6 | variable `no`, patched stub | `check_request` sets admin + non-empty session id and does not raise; `check_session` true; `check_password("")` and `check_password("x")` true; `delete_session()` true without raising; `get_config()["first_login"]` false and no `sessions`/`pwd_*` keys leaked |
| 7 | variable `no`, patched stub | `_json_export`/`_json_auth_level` attributes still present on `check_session`/`delete_session` |
| 8 | variable `yes`, unset, empty | stub `start()` called; original `Auth` behaviour intact (request without session is denied; wrong password fails); no exposure `[warn]` |
| 9 | variable `no`, broken stub (`check_request` missing) | `[warn]` skip line, stub `start()` still called unpatched, exit 0 |
| 10 | `start.sh` wiring | `no` selects `/home/nobody/webui_password.py`, `yes`/unset selects `/usr/bin/deluge-web`; `portset.sh` line keeps `--app-parameters` before the deluge-web args |
| 11 | `start.sh` wiring | unrecognised value logs the `[warn]` and still selects `/usr/bin/deluge-web` |
| 12 | `install.sh` | `env_vars` contains `ENABLE_WEBUI_PASSWORD:yes:false:false`; `--check` gate runs after the deluge package install and exits `[crit]` on failure |
| 13 | `README.md` | usage block lists the variable; Notes states the exposure and default |
| 14 | `--check` isolation | running `--check` with `--config`/`--port`-less argv, or `--check` from an arbitrary cwd, never starts the web server and reads no `/config` |
| 15 | variable `no`, patched stub | `Auth.login` drops created sessions on normal, list-format and raising logins; `change_password("deluge", ...)` refused and `pwd_salt`/`pwd_sha1` unchanged |
| 16 | variable `no`, patched stub | per-client session id stored in the hook-owned `webui_password_session` cookie, stable across Deluge login-cookie rewrite, invalid cookie replaced by a 32-hex id |
| 17 | variable `no`, cookie API failures | cookie read/write failures log `[warn]` and continue |
| 18 | variable `no`, apply/rollback failure | clean failure starts unpatched; failed restore logs `[crit]` partially patched/applied plus exposure `[warn]` |
| 19 | helper start exit code | helper exits with `deluge.ui.web.start()`'s integer status (0 for `None`) |
| 20 | `--check` hook points/markers | missing marker, signature, class, start, login or change_password fails the gate with `[crit]` naming it |

Mutation checks before hand-off, in the style of the previous suites: remove each hook override in
turn (`check_request`, `check_session`, `check_password`, `delete_session`, `change_password`,
`login`, `get_config`), remove each exported method's marker check, drop `functools.wraps`, swap the
`no` comparison for `yes`, and confirm the named test fails.

Run also: `bash tests/webui-autoconnect-test.sh` and `bash tests/geoip-refresh-test.sh` (no
regression), `shellcheck` and `shfmt -d -i 2 -ci` on `start.sh`, `install.sh` and the suite,
`uvx ruff check --fix . && uvx ruff format . && uvx mypy .` (the repo has `pyproject.toml` from the
previous change).

## Verification before release

In a built image, not just the bash suite:

1. `ENABLE_WEBUI_PASSWORD=no` with a fresh `/config`: `:8112` opens directly on the torrent
   UI - no Login window, no "Change Default Password" dialog; container log has the `[warn]`
   exposure line; the image built past the `--check` gate.
2. Same container, `docker restart`: still no prompt (the hook is reapplied on every start).
3. While passwordless: click Logout, then Login with an empty password - back in the UI.
4. While passwordless: upload a `.torrent` file through the UI (exercises the `/upload` resource's
   direct `check_request`) and confirm it works without a session cookie.
5. `ENABLE_WEBUI_PASSWORD=yes` (or unset) on the same `/config`: Login window appears and
   the previously stored web UI password (or default `deluge`) works; `web.conf` is unchanged by
   the hook.
6. `python3 /home/nobody/webui_password.py --check` inside the built image exits 0;
   `docker build` fails with `[crit]` if a hook name is removed from the check's expectations
   (verify by temporarily breaking the check in a scratch build, not by shipping it broken).
7. `ENABLE_WEBUI_PASSWORD=no` together with `ENABLE_WEBUI_AUTOCONNECT=yes`: both the
   passwordless UI and the auto-connected daemon work together.
8. In passwordless mode confirm the container healthcheck and process supervision behave as in
   default mode (the base-image `healthcheck.sh` and `portset.sh` match the wrapper's process
   command line), and that `--check` inside the image has no import-time side effects. The stub
   suite cannot exercise real Deluge, the base-image scripts or a container; these checks are the
   release gate for that gap.

## Risks

- The hook patches Deluge internals (`Auth`, `WebApi.get_config`, `JSON` export markers); a future
  Deluge release that changes them is caught by the build gate, and if somehow missed at build time
  the runtime check logs `[warn]` and falls back to the password prompt. The exposed name set is
  small and has existed across Deluge 1.x and 2.x.
- Passwordless mode opens the admin UI to everyone who can reach the web port, including LAN
  clients, not just a reverse proxy. The README and startup `[warn]` line state this; no source
  allow-list is added.
- No CI job runs the bash suites, so the safety net is `pre-commit`, the build gate and the reviewer.
- The `--check` gate runs at image build time against Arch's then-current deluge package; it cannot
  see a package downgrade/upgrade done by a user inside a running container (`ENABLE_STARTUP_SCRIPTS`).
  The runtime check is the backstop for that case.
- The tests run against a stub, not a real Deluge install; the container checks above are the only
  place the real `Auth`/`WebApi` interplay is exercised.

## Decisions made while writing the spec

Implementation-level gaps the grill did not settle, decided from the code:

| Question | Decision | Why |
| --- | --- | --- |
| Helper file name and form | `run/nobody/webui_password.py`, executable with `#!/usr/bin/env python3`, one file for wrapper and `--check` | `portset.sh --app-parameters` takes a program path; the Dockerfile already ships `run/nobody/*.py`; one file keeps the hook list in one place |
| How the wrapper starts deluge-web | import `deluge.ui.web` and call its `start()` in-process after patching, `sys.argv` untouched | the console entry point is `deluge.ui.web:start` (`Web().start()`), which reads `sys.argv`; subprocess would need its own process management |
| Patch timing | before `DelugeWeb()` is constructed (class-level overrides applied at run time in `main()` before `start()`) | `Auth` is instantiated in `DelugeWeb.__init__` and `JSON.register_object` inspects `_json_export` when components register |
| Why `functools.wraps` is mandatory | preserves `_json_export` and `_json_auth_level` on the overridden exported methods | `Auth.check_request` raises `Exception('Not an exported method')` if `_json_export` is missing |
| Suppressing first-login dialog | patch `WebApi.get_config` to set `first_login` false in the returned copy | the index page reads that copy; the config object and `web.conf` stay untouched |
| Logout handling | override `Auth.delete_session` to return true without raising | the toolbar always shows the Login window after a successful logout; with `check_password` accepting anything, an empty click logs back in |
| How `start.sh` decides | read `ENABLE_WEBUI_PASSWORD` at `portset.sh` call time with a default of `yes` | `init.sh` exports the default from the `env_vars` array, but `start.sh` may be run directly in tests |
| Tap into `env_vars` in `install.sh` | add `"ENABLE_WEBUI_PASSWORD:yes:false:false"` | the other documented variables use the same mechanism for defaults (`ENABLE_WEBUI_AUTOCONNECT` is read directly by its helper) |
| Build gate placement | right after the plugin-manager `sed` in `install.sh`, before the custom section | deluge and its Python deps are installed by then, and the `/home/nobody` copy already exists from the Dockerfile `ADD` |
| Test stub strategy | stub `deluge` package on `PYTHONPATH` under the suite's temp dir | Deluge is not installed on the dev host; stub methods mirror Deluge's shapes and export markers |
