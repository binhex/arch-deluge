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

FILTER="${1:-}"
FILTER="${FILTER#test_}"
readonly FILTER

function expect_eq() {

  local expected="${1}"
  local actual="${2}"
  local message="${3}"

  if [[ "${expected}" != "${actual}" ]]; then
    echo "    expected: ${expected}" >&2
    echo "    actual:   ${actual}" >&2
    echo "    ${message}" >&2
    return 1
  fi
}

function expect_contains() {

  local haystack="${1}"
  local needle="${2}"
  local message="${3}"

  if [[ "${haystack}" != *"${needle}"* ]]; then
    echo "    expected output to contain: ${needle}" >&2
    echo "    actual output: ${haystack}" >&2
    echo "    ${message}" >&2
    return 1
  fi
}

function write_stub() {
  local stub="${WORK}/stub"
  mkdir -p "${stub}/deluge/ui/web" "${stub}/twisted/web"
  : >"${stub}/twisted/__init__.py"
  : >"${stub}/twisted/web/__init__.py"
  cat >"${stub}/twisted/web/http.py" <<'EOF'
class Request:
    def getCookie(self, key):
        return None

    def addCookie(self, k, v, expires=None, domain=None, path=None):
        return None
EOF
  : >"${stub}/deluge/__init__.py"
  : >"${stub}/deluge/ui/__init__.py"
  printf 'AUTH_LEVEL_ADMIN = 10\n' >"${stub}/deluge/common.py"
  cat >"${stub}/deluge/ui/web/auth.py" <<'EOF'
import os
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

    def login(self, password):
        request = __request__
        if not self.check_password(password):
            return False
        sessions = self.config["sessions"]
        if isinstance(sessions, list):
            sessions = {}
            self.config["sessions"] = sessions
        session_id = f"session-{len(sessions) + 1}"
        sessions[session_id] = {"login": "admin", "level": 10, "expires": 9999999999}
        request.addCookie("_session_id", session_id)
        if os.environ.get("STUB_LOGIN_RAISE") == "1":
            raise RuntimeError("login failed")
        return True

    def change_password(self, old_password, new_password):
        if not self.check_password(old_password):
            return False
        self.config["pwd_salt"] = "new-salt"
        self.config["pwd_sha1"] = "new-hash"
        return True


Auth.check_session._json_export = True
Auth.check_session._json_auth_level = 0
Auth.delete_session._json_export = True
Auth.delete_session._json_auth_level = 10
Auth.login._json_export = True
Auth.login._json_auth_level = 0
Auth.change_password._json_export = True
Auth.change_password._json_auth_level = 5
EOF
  cat >"${stub}/deluge/ui/web/json_api.py" <<'EOF'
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
EOF
  cat >"${stub}/deluge/ui/web/server.py" <<'EOF'
class DelugeWeb:
    pass
EOF
  cat >"${stub}/deluge/ui/web/__init__.py" <<'EOF'
import os
import sys
import time

from . import auth as auth_module
from .auth import Auth
from .json_api import WebApi


class _Request:
    def __init__(self, received=None):
        self.auth_level = 0
        self.session_id = None
        self.base = "/"
        self.received_cookies = dict(received or {})
        self.sent_cookies = {}
        self.sent_paths = {}

    def getCookie(self, name):
        if not isinstance(name, bytes):
            raise TypeError("cookie name must be bytes")
        if os.environ.get("STUB_GET_COOKIE_FAIL") == "1":
            raise RuntimeError("cookie locked")
        key = name.decode()
        value = self.received_cookies.get(key)
        if value is None:
            return None
        return value.encode("utf-8")

    def addCookie(self, name, value, path=None, expires=None):
        if os.environ.get("STUB_ADD_COOKIE_FAIL") == "1":
            raise RuntimeError("cookie locked")
        key = name.decode() if isinstance(name, bytes) else name
        self.sent_cookies[key] = value
        self.sent_paths[key] = path


def start():
    time.sleep(float(os.environ.get("STUB_START_SLEEP", "0")))
    sessions = [] if os.environ.get("STUB_SESSIONS_LIST") == "1" else {}
    auth = Auth({"sessions": sessions, "pwd_salt": "salt", "pwd_sha1": "hash"})
    api = WebApi()
    request_a = _Request()
    try:
        auth.check_request(request_a, None)
        check_request_ok = 1
    except Exception:
        check_request_ok = 0

    client_one = _Request()
    client_two = _Request()
    session_first = ""
    session_repeat = ""
    session_second_client = ""
    session_cookie_set = 0
    try:
        auth.check_request(client_one, None)
        session_first = client_one.session_id or ""
        sent_cookie = client_one.sent_cookies.get("webui_password_session", "")
        session_cookie_set = int(bool(sent_cookie))
        follow_up = _Request({"webui_password_session": sent_cookie} if sent_cookie else None)
        auth.check_request(follow_up, None)
        session_repeat = follow_up.session_id or ""
        auth.check_request(client_two, None)
        session_second_client = client_two.session_id or ""
    except Exception:
        pass
    change_password_result = int(bool(auth.change_password("deluge", "newpass")))
    pwd_unchanged = int(auth.config.get("pwd_salt") == "salt" and auth.config.get("pwd_sha1") == "hash")

    request_b = _Request()
    auth_module.__request__ = request_b
    check_session = int(bool(auth.check_session()))
    try:
        auth.delete_session()
        delete_session_ok = 1
    except Exception:
        delete_session_ok = 0
    logout_auth = Auth({"sessions": {"pre-existing": {"login": "admin", "level": 10, "expires": 9999999999}}})
    try:
        logout_auth.delete_session()
        sessions_after_logout = len(logout_auth.config["sessions"])
    except Exception:
        sessions_after_logout = -1
    logout_list_auth = Auth({"sessions": ["pre-existing"]})
    try:
        logout_list_auth.delete_session()
        sessions_after_list_logout = len(logout_list_auth.config["sessions"])
    except Exception:
        sessions_after_list_logout = -1
    login_method = auth.login
    auth_module.__dict__.pop("__request__", None)
    login_method.__globals__["__request__"] = request_b
    try:
        login_empty_result = int(bool(login_method("")))
    except Exception:
        login_empty_result = 0
    try:
        login_deluge_result = int(bool(login_method("deluge")))
    except Exception:
        login_deluge_result = 0
    sessions_after_login = len(auth.config["sessions"])
    post_login = _Request({"webui_password_session": session_first, "_session_id": "deluge-session-cookie"})
    try:
        auth.check_request(post_login, None)
        session_after_login = post_login.session_id or ""
    except Exception:
        session_after_login = "error"
    path_request = _Request()
    path_request.base = "/webui"
    try:
        auth.check_request(path_request, None)
        cookie_path_base = path_request.sent_paths.get("webui_password_session", "")
    except Exception:
        cookie_path_base = "error"
    no_base_request = _Request()
    del no_base_request.base
    try:
        auth.check_request(no_base_request, None)
        no_base_session_set = int(bool(no_base_request.session_id))
    except Exception:
        no_base_session_set = 0
    invalid_cookie = _Request({"webui_password_session": "attacker-controlled"})
    try:
        auth.check_request(invalid_cookie, None)
        invalid_cookie_session = invalid_cookie.session_id or ""
    except Exception:
        invalid_cookie_session = "error"

    config = api.get_config()
    secrets = any(key in config for key in ("sessions", "pwd_salt", "pwd_sha1"))
    lines = [
        "called_start=1",
        f"argv={' '.join(sys.argv[1:])}",
        f"check_request_ok={check_request_ok}",
        f"admin_level={request_a.auth_level}",
        f"session_id_set={int(isinstance(request_a.session_id, str) and bool(request_a.session_id))}",
        f"check_session={check_session}",
        f"delete_session_ok={delete_session_ok}",
        f"sessions_after_logout={sessions_after_logout}",
        f"sessions_after_list_logout={sessions_after_list_logout}",
        f"login_empty_result={login_empty_result}",
        f"login_deluge_result={login_deluge_result}",
        f"sessions_after_login={sessions_after_login}",
        f"check_password_deluge={int(bool(auth.check_password('deluge')))}",
        f"check_password_empty={int(bool(auth.check_password('')))}",
        f"check_password_wrong={int(bool(auth.check_password('wrong')))}",
        f"change_password_result={change_password_result}",
        f"pwd_unchanged={pwd_unchanged}",
        f"session_first={session_first}",
        f"session_repeat={session_repeat}",
        f"session_second_client={session_second_client}",
        f"session_cookie_set={session_cookie_set}",
        f"session_after_login={session_after_login}",
        f"invalid_cookie_session={invalid_cookie_session}",
        f"cookie_path_base={cookie_path_base}",
        f"no_base_session_set={no_base_session_set}",
        f"first_login={config.get('first_login')!r}",
        f"get_config_has_secrets={int(secrets)}",
    ]
    for label, obj in (
        ("check_session", Auth.check_session),
        ("delete_session", Auth.delete_session),
        ("login", Auth.login),
        ("change_password", Auth.change_password),
        ("get_config", WebApi.get_config),
    ):
        lines.append(f"{label}_export={int(bool(getattr(obj, '_json_export', False)))}")
        lines.append(f"{label}_level={getattr(obj, '_json_auth_level', 'missing')}")
    log = os.environ.get("STUB_START_LOG")
    if log:
        with open(log, "w", encoding="utf-8") as handle:
            handle.write("\n".join(lines) + "\n")
    value = os.environ.get("STUB_START_RETURN")
    return int(value) if value else 0
EOF
}

function break_stub() {
  local stub="${WORK}/stub"
  case "${1}" in
    check_request)
      sed -i 's/def check_request/def missing_check_request/' "${stub}/deluge/ui/web/auth.py"
      ;;
    get_config)
      sed -i -e 's/def get_config/def missing_get_config/' -e 's/^WebApi\.get_config\./WebApi.missing_get_config./' \
        "${stub}/deluge/ui/web/json_api.py"
      ;;
    markers)
      sed -i '/^Auth\.check_session\._json_export = True$/d' "${stub}/deluge/ui/web/auth.py"
      ;;
    delete_session_export_marker)
      sed -i '/^Auth\.delete_session\._json_export = True$/d' "${stub}/deluge/ui/web/auth.py"
      ;;
    login_export_marker)
      sed -i '/^Auth\.login\._json_export = True$/d' "${stub}/deluge/ui/web/auth.py"
      ;;
    change_password_export_marker)
      sed -i '/^Auth\.change_password\._json_export = True$/d' "${stub}/deluge/ui/web/auth.py"
      ;;
    session_signature)
      sed -i 's/def check_session(self, session_id=None):/def check_session(self):/' "${stub}/deluge/ui/web/auth.py"
      ;;
    login_param)
      sed -i 's/def login(self, password):/def login(self, extra):/' "${stub}/deluge/ui/web/auth.py"
      ;;
    change_password_param)
      sed -i 's/def change_password(self, old_password, new_password):/def change_password(self, old_password):/' \
        "${stub}/deluge/ui/web/auth.py"
      ;;
    get_config_extra)
      sed -i 's/def get_config(self):/def get_config(self, extra):/' "${stub}/deluge/ui/web/json_api.py"
      ;;
    reordered)
      sed -i 's/def check_request(self, request, method=None, level=None):/def check_request(self, method=None, request=None, level=None):/' \
        "${stub}/deluge/ui/web/auth.py"
      ;;
    variadic)
      sed -i 's/def check_session(self, session_id=None):/def check_session(self, session_id=None, *args):/' \
        "${stub}/deluge/ui/web/auth.py"
      ;;
    request_cookie_api)
      sed -i 's/def getCookie/def missing_getCookie/' "${stub}/twisted/web/http.py"
      ;;
    module_boom)
      cat >"${stub}/deluge/ui/web/server.py" <<'EOF'
def __getattr__(name):
    raise RuntimeError("boom")
EOF
      ;;
    get_config_export_marker)
      sed -i '/^WebApi\.get_config\._json_export = True$/d' "${stub}/deluge/ui/web/json_api.py"
      ;;
    delete_session_level_marker)
      sed -i '/^Auth\.delete_session\._json_auth_level = 10$/d' "${stub}/deluge/ui/web/auth.py"
      ;;
    login_level_marker)
      sed -i '/^Auth\.login\._json_auth_level = 0$/d' "${stub}/deluge/ui/web/auth.py"
      ;;
    change_password_level_marker)
      sed -i '/^Auth\.change_password\._json_auth_level = 5$/d' "${stub}/deluge/ui/web/auth.py"
      ;;
    get_config_level_marker)
      sed -i '/^WebApi\.get_config\._json_auth_level = 10$/d' "${stub}/deluge/ui/web/json_api.py"
      ;;
    AUTH_LEVEL_ADMIN)
      sed -i 's/AUTH_LEVEL_ADMIN = 10/AUTH_LEVEL_OTHER = 10/' "${stub}/deluge/common.py"
      ;;
    start)
      sed -i 's/def start/def missing_start/' "${stub}/deluge/ui/web/__init__.py"
      ;;
    signature)
      sed -i 's/def check_request(self, request, method=None, level=None):/def check_request(self, request):/' \
        "${stub}/deluge/ui/web/auth.py"
      ;;
    password_param)
      sed -i 's/def check_password(self, password):/def check_password(self):/' "${stub}/deluge/ui/web/auth.py"
      ;;
    required_default)
      sed -i 's/def check_password(self, password):/def check_password(self, password=None):/' "${stub}/deluge/ui/web/auth.py"
      ;;
    extra_param)
      sed -i 's/def delete_session(self):/def delete_session(self, extra):/' "${stub}/deluge/ui/web/auth.py"
      ;;
    extra_default)
      sed -i 's/def check_request(self, request, method=None, level=None):/def check_request(self, request, method=None, level=None, extra=None):/' \
        "${stub}/deluge/ui/web/auth.py"
      ;;
    level_marker)
      sed -i '/^Auth\.check_session\._json_auth_level = 0$/d' "${stub}/deluge/ui/web/auth.py"
      ;;
    restore_fail)
      cat >"${stub}/deluge/ui/web/auth.py" <<'EOF'
import os
import sys


class _RestoreMeta(type):
    def __setattr__(cls, name, value):
        if name == "check_request" and getattr(cls, "_locked", False):
            raise RuntimeError("restore locked")
        if name == "check_request":
            type.__setattr__(cls, "_locked", True)
        super().__setattr__(name, value)


class Auth(metaclass=_RestoreMeta):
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

    def login(self, password):
        if not self.check_password(password):
            return False
        sessions = self.config["sessions"]
        if isinstance(sessions, list):
            sessions = {}
            self.config["sessions"] = sessions
        session_id = f"session-{len(sessions) + 1}"
        sessions[session_id] = {"login": "admin", "level": 10, "expires": 9999999999}
        return True

    def change_password(self, old_password, new_password):
        if not self.check_password(old_password):
            return False
        self.config["pwd_salt"] = "new-salt"
        self.config["pwd_sha1"] = "new-hash"
        return True


Auth.check_session._json_export = True
Auth.check_session._json_auth_level = 0
Auth.delete_session._json_export = True
Auth.delete_session._json_auth_level = 10
Auth.login._json_export = True
Auth.login._json_auth_level = 0
Auth.change_password._json_export = True
Auth.change_password._json_auth_level = 5
EOF
      ;;
    DelugeWeb)
      sed -i 's/^class DelugeWeb:/class MissingDelugeWeb:/' "${stub}/deluge/ui/web/server.py"
      ;;
    Auth)
      sed -i -e 's/^class Auth:/class MissingAuth:/' -e 's/^Auth\./MissingAuth./' \
        "${stub}/deluge/ui/web/auth.py"
      sed -i '/^from \.auth import Auth$/d' "${stub}/deluge/ui/web/__init__.py"
      ;;
    WebApi)
      sed -i -e 's/^class WebApi:/class MissingWebApi:/' -e 's/^WebApi\./MissingWebApi./' \
        "${stub}/deluge/ui/web/json_api.py"
      sed -i '/^from \.json_api import WebApi$/d' "${stub}/deluge/ui/web/__init__.py"
      ;;
    bad_signature)
      printf 'Auth.check_request.__signature__ = "bad"\n' >>"${stub}/deluge/ui/web/auth.py"
      ;;
    login)
      sed -i -e 's/def login/def missing_login/' -e 's/^Auth\.login\./Auth.missing_login./' \
        "${stub}/deluge/ui/web/auth.py"
      ;;
    change_password)
      sed -i -e 's/def change_password/def missing_change_password/' \
        -e 's/^Auth\.change_password\./Auth.missing_change_password./' \
        "${stub}/deluge/ui/web/auth.py"
      ;;
    apply_fail)
      cat >"${stub}/deluge/ui/web/json_api.py" <<'EOF'
class _FrozenMeta(type):
    def __setattr__(cls, name, value):
        if name == "get_config":
            raise RuntimeError("locked")
        super().__setattr__(name, value)


class WebApi(metaclass=_FrozenMeta):
    def get_config(self):
        return {}


WebApi.get_config._json_export = True
WebApi.get_config._json_auth_level = 10
EOF
      ;;
  esac
}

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
  out=$(PYTHONPATH="${1:-${WORK}/stub}" STUB_START_LOG="${WORK}/start.log" \
    python3 -S "${HELPER}" --check 2>&1) || status=$?
  CHECK_OUTPUT="${out}"
  CHECK_STATUS="${status}"
}

function field() {
  grep -m1 "^${1}=" "${WORK}/start.log" | cut -d= -f2-
}

function test_helper_has_a_shebang() {
  expect_eq '#!/usr/bin/env python3' "$(head -1 "${HELPER}")" "the helper must be executable as a program" || return 1
  if [[ ! -x "${HELPER}" ]]; then
    echo "    the helper file must have the executable bit" >&2
    return 1
  fi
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
  if [[ "${CHECK_OUTPUT}" == *'import failed'* ]]; then
    echo "    the stub must import cleanly so the get_config check is exercised" >&2
    return 1
  fi
}

function test_check_fails_when_export_marker_missing() {
  local variants=("markers check_session" "delete_session_export_marker delete_session" "login_export_marker login" "change_password_export_marker change_password" "get_config_export_marker get_config")
  local entry variant expected
  for entry in "${variants[@]}"; do
    variant="${entry%% *}"
    expected="${entry#* }"
    write_stub
    break_stub "${variant}"
    run_check
    expect_eq '1' "${CHECK_STATUS}" "a missing export marker on ${expected} must fail the gate" || return 1
    expect_contains "${CHECK_OUTPUT}" "${expected}" "failure must name ${expected}" || return 1
    expect_contains "${CHECK_OUTPUT}" '_json_export' "failure must name the marker" || return 1
  done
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
  local variants=("signature check_request" "session_signature check_session" "reordered check_request" "variadic check_session" "login_param login" "change_password_param change_password" "get_config_extra get_config" "required_default check_password" "request_cookie_api getCookie")
  local entry variant expected
  for entry in "${variants[@]}"; do
    variant="${entry%% *}"
    expected="${entry#* }"
    write_stub
    break_stub "${variant}"
    run_check
    expect_eq '1' "${CHECK_STATUS}" "a changed ${expected} signature must fail the gate" || return 1
    expect_contains "${CHECK_OUTPUT}" "${expected}" "failure must name ${expected}" || return 1
  done
}

function test_check_fails_when_a_required_parameter_is_missing() {
  write_stub
  break_stub password_param
  run_check
  expect_eq '1' "${CHECK_STATUS}" "a missing required parameter must fail the gate" || return 1
  expect_contains "${CHECK_OUTPUT}" "missing parameter 'password'" "failure must name the parameter" || return 1
}

function test_check_fails_when_an_unexpected_required_parameter_exists() {
  write_stub
  break_stub extra_param
  run_check
  expect_eq '1' "${CHECK_STATUS}" "an extra required parameter must fail the gate" || return 1
  expect_contains "${CHECK_OUTPUT}" "unexpected parameter 'extra'" "failure must name the parameter" || return 1
}

function test_check_fails_when_a_defaulted_parameter_is_added() {
  write_stub
  break_stub extra_default
  run_check
  expect_eq '1' "${CHECK_STATUS}" "an extra defaulted parameter must fail the gate" || return 1
  expect_contains "${CHECK_OUTPUT}" "unexpected parameter 'extra'" "failure must name the parameter" || return 1
}

function test_check_fails_when_auth_level_marker_missing() {
  local variants=("level_marker check_session" "delete_session_level_marker delete_session" "login_level_marker login" "change_password_level_marker change_password" "get_config_level_marker get_config")
  local entry variant expected
  for entry in "${variants[@]}"; do
    variant="${entry%% *}"
    expected="${entry#* }"
    write_stub
    break_stub "${variant}"
    run_check
    expect_eq '1' "${CHECK_STATUS}" "a missing auth level marker on ${expected} must fail the gate" || return 1
    expect_contains "${CHECK_OUTPUT}" '_json_auth_level' "failure must name the marker" || return 1
    expect_contains "${CHECK_OUTPUT}" "${expected}" "failure must name ${expected}" || return 1
  done
}

function test_check_fails_when_deluge_web_missing() {
  write_stub
  break_stub DelugeWeb
  run_check
  expect_eq '1' "${CHECK_STATUS}" "a missing DelugeWeb must fail the gate" || return 1
  expect_contains "${CHECK_OUTPUT}" 'DelugeWeb' "failure must name DelugeWeb" || return 1
  write_stub
  break_stub module_boom
  run_check
  expect_eq '1' "${CHECK_STATUS}" "a raising module attribute lookup must fail the gate" || return 1
  expect_contains "${CHECK_OUTPUT}" '[crit]' "the failure must be critical" || return 1
  expect_contains "${CHECK_OUTPUT}" 'RuntimeError: boom' "the failure must name the cause" || return 1
  if [[ "${CHECK_OUTPUT}" == *Traceback* ]]; then
    echo "    --check must not leak a traceback" >&2
    return 1
  fi
}

function test_check_fails_when_auth_class_missing() {
  write_stub
  break_stub Auth
  run_check
  expect_eq '1' "${CHECK_STATUS}" "a missing Auth class must fail the gate" || return 1
  expect_contains "${CHECK_OUTPUT}" 'deluge.ui.web.auth.Auth' "failure must name Auth" || return 1
}

function test_check_fails_when_web_api_missing() {
  write_stub
  break_stub WebApi
  run_check
  expect_eq '1' "${CHECK_STATUS}" "a missing WebApi must fail the gate" || return 1
  expect_contains "${CHECK_OUTPUT}" 'WebApi' "failure must name WebApi" || return 1
}

function test_check_fails_when_signature_is_not_introspectable() {
  write_stub
  break_stub bad_signature
  run_check
  expect_eq '1' "${CHECK_STATUS}" "an unintrospectable signature must fail the gate" || return 1
  expect_contains "${CHECK_OUTPUT}" '[crit]' "failure must be critical" || return 1
  if [[ "${CHECK_OUTPUT}" == *Traceback* ]]; then
    echo "    --check must not leak a traceback" >&2
    return 1
  fi
  run_helper no
  expect_eq '0' "${HELPER_STATUS}" "an introspect failure must not stop the container" || return 1
  expect_eq '1' "$(field called_start)" "deluge-web must still start" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Web UI password disable skipped' "the skip must be warned" || return 1
  expect_eq '0' "$(field check_request_ok)" "auth must stay unpatched" || return 1
}

function test_exposure_warning_is_flushed_before_start_blocks() {
  write_stub
  local found=0
  ENABLE_WEBUI_PASSWORD=no PYTHONPATH="${WORK}/stub" \
    STUB_START_LOG="${WORK}/start.log" STUB_START_SLEEP=5 \
    python3 "${HELPER}" --do-not-daemonize --port 8112 >"${WORK}/out.log" 2>&1 &
  local pid=$!
  local _
  for _ in $(seq 1 40); do
    if grep -q 'Web UI password disabled' "${WORK}/out.log" 2>/dev/null; then
      found=1
      break
    fi
    sleep 0.1
  done
  kill "${pid}" 2>/dev/null || true
  wait "${pid}" 2>/dev/null || true
  expect_eq '1' "${found}" "the exposure warning must reach stdout before deluge-web blocks" || return 1
}

function test_check_fails_when_login_missing() {
  write_stub
  break_stub login
  run_check
  expect_eq '1' "${CHECK_STATUS}" "--check must fail on a missing login" || return 1
  expect_contains "${CHECK_OUTPUT}" 'login' "failure must name login" || return 1
  if [[ "${CHECK_OUTPUT}" == *'import failed'* ]]; then
    echo "    the stub must import cleanly so the login check is exercised" >&2
    return 1
  fi
}

function test_check_fails_when_change_password_missing() {
  write_stub
  break_stub change_password
  run_check
  expect_eq '1' "${CHECK_STATUS}" "--check must fail on a missing change_password" || return 1
  expect_contains "${CHECK_OUTPUT}" 'change_password' "failure must name change_password" || return 1
  if [[ "${CHECK_OUTPUT}" == *'import failed'* ]]; then
    echo "    the stub must import cleanly so the change_password check is exercised" >&2
    return 1
  fi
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
  local out status=0
  out=$(HOME="${WORK}/home" PYTHONPATH="${WORK}/stub" python3 -S "${HELPER}" --check 2>&1) || status=$?
  expect_eq '0' "${status}" "--check must succeed with a home that does not exist" || return 1
  if [[ -e "${WORK}/home" ]]; then
    echo "    --check must not create or read a config directory" >&2
    return 1
  fi
  expect_contains "${out}" 'Web UI auth hook points verified' "--check must still verify the hooks" || return 1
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
  expect_eq '0' "$(field sessions_after_logout)" "delete_session must clear stored sessions" || return 1
  expect_eq 'False' "$(field first_login)" "first_login must read false" || return 1
  expect_eq '0' "$(field get_config_has_secrets)" "get_config must still hide secrets" || return 1
  expect_contains "${HELPER_OUTPUT}" \
    '[warn] Web UI password disabled (ENABLE_WEBUI_PASSWORD=no): anyone who can reach the web port has admin access' \
    "the exposure warning must be printed" || return 1
  expect_eq '1' "$(grep -c 'Web UI password disabled' <<<"${HELPER_OUTPUT}")" "exactly one exposure warning" || return 1
  expect_eq '1' "$(field check_password_deluge)" "the deluge password must also be accepted" || return 1
}

function test_passwordless_change_password_is_refused() {
  write_stub
  run_helper no
  expect_eq '0' "$(field change_password_result)" "passwordless change_password must be refused" || return 1
  expect_eq '1' "$(field pwd_unchanged)" "the stored web.conf password must stay untouched" || return 1
}

function test_session_ids_are_per_client_and_stable() {
  write_stub
  run_helper no
  local first second repeat
  first=$(field session_first)
  repeat=$(field session_repeat)
  second=$(field session_second_client)
  if [[ -z "${first}" ]]; then
    echo "    a request without a cookie must receive a session id" >&2
    return 1
  fi
  expect_eq '1' "$(field session_cookie_set)" "the session id must be stored in the webui_password_session cookie" || return 1
  expect_eq "${first}" "${repeat}" "a follow-up request carrying the cookie must keep the session id" || return 1
  expect_eq "${first}" "$(field session_after_login)" "login/expiry cookie rewrite must not change the session id" || return 1
  expect_eq '/webui' "$(field cookie_path_base)" "the session cookie path must match request.base" || return 1
  expect_eq '1' "$(field no_base_session_set)" "a request without base must still receive a session" || return 1
  if [[ ! "$(field invalid_cookie_session)" =~ ^[0-9a-f]{32}$ ]]; then
    echo "    an invalid session cookie must be replaced by a 32-hex id" >&2
    return 1
  fi
  if [[ "${first}" == "${second}" ]]; then
    echo "    two clients must not share a session id" >&2
    return 1
  fi
}

function test_session_cookie_write_failure_warns() {
  write_stub
  local out status=0
  out=$(ENABLE_WEBUI_PASSWORD=no PYTHONPATH="${WORK}/stub" STUB_START_LOG="${WORK}/start.log" \
    STUB_ADD_COOKIE_FAIL=1 python3 "${HELPER}" --do-not-daemonize --port 8112 2>&1) || status=$?
  expect_eq '0' "${status}" "a cookie write failure must not stop the container" || return 1
  expect_contains "${out}" 'Unable to store the Web UI session cookie: RuntimeError: cookie locked' \
    "the cookie write failure must be warned" || return 1
  expect_eq '1' "$(grep -c 'Unable to store the Web UI session cookie' <<<"${out}")" \
    "a cookie write failure must warn only once" || return 1
}

function test_session_cookie_read_failure_warns() {
  write_stub
  local out status=0
  out=$(ENABLE_WEBUI_PASSWORD=no PYTHONPATH="${WORK}/stub" STUB_START_LOG="${WORK}/start.log" \
    STUB_GET_COOKIE_FAIL=1 python3 "${HELPER}" --do-not-daemonize --port 8112 2>&1) || status=$?
  expect_eq '0' "${status}" "a cookie read failure must not stop the container" || return 1
  expect_contains "${out}" 'Unable to read the Web UI session cookie: RuntimeError: cookie locked' \
    "the cookie read failure must be warned" || return 1
  expect_eq '1' "$(grep -c 'Unable to read the Web UI session cookie' <<<"${out}")" \
    "a cookie read failure must warn only once" || return 1
}

function test_helper_propagates_start_exit_code() {
  write_stub
  local status=0
  ENABLE_WEBUI_PASSWORD=no PYTHONPATH="${WORK}/stub" STUB_START_LOG="${WORK}/start.log" \
    STUB_START_RETURN=7 python3 "${HELPER}" --do-not-daemonize --port 8112 >/dev/null 2>&1 || status=$?
  expect_eq '7' "${status}" "the helper must exit with the start() status" || return 1
}

function test_passwordless_login_drops_sessions_list_format() {
  write_stub
  local out status=0
  out=$(ENABLE_WEBUI_PASSWORD=no PYTHONPATH="${WORK}/stub" STUB_START_LOG="${WORK}/start.log" \
    STUB_SESSIONS_LIST=1 python3 "${HELPER}" --do-not-daemonize --port 8112 2>&1) || status=$?
  expect_eq '0' "${status}" "a list-format sessions config must not fail the container" || return 1
  expect_eq '0' "$(field sessions_after_login)" "passwordless login must drop sessions from a list-format config" || return 1
  expect_eq '0' "$(field sessions_after_list_logout)" "passwordless logout must clear a list-format sessions config" || return 1
}

function test_passwordless_login_cleanup_on_error() {
  write_stub
  local out status=0
  out=$(ENABLE_WEBUI_PASSWORD=no PYTHONPATH="${WORK}/stub" STUB_START_LOG="${WORK}/start.log" STUB_LOGIN_RAISE=1 \
    python3 "${HELPER}" --do-not-daemonize --port 8112 2>&1) || status=$?
  expect_eq '0' "${status}" "a raising login must not stop the container" || return 1
  expect_eq '0' "$(field sessions_after_login)" "a raising passwordless login must not retain a session" || return 1
}

function test_passwordless_login_does_not_retain_a_session() {
  write_stub
  run_helper no
  expect_eq '1' "$(field login_empty_result)" "an empty login must succeed in passwordless mode" || return 1
  expect_eq '1' "$(field login_deluge_result)" "any password login must succeed" || return 1
  expect_eq '0' "$(field sessions_after_login)" "passwordless login must not retain sessions" || return 1
  run_helper yes
  expect_eq '1' "$(field login_deluge_result)" "normal login must still succeed" || return 1
  expect_eq '1' "$(field sessions_after_login)" "normal mode must keep sessions as Deluge does" || return 1
}

function test_hook_preserves_export_markers() {
  write_stub
  run_helper no
  expect_eq '1' "$(field check_session_export)" "check_session must stay exported" || return 1
  expect_eq '0' "$(field check_session_level)" "check_session level must stay 0" || return 1
  expect_eq '1' "$(field delete_session_export)" "delete_session must stay exported" || return 1
  expect_eq '10' "$(field delete_session_level)" "delete_session level must stay 10" || return 1
  expect_eq '1' "$(field login_export)" "login must stay exported" || return 1
  expect_eq '0' "$(field login_level)" "login level must stay 0" || return 1
  expect_eq '1' "$(field change_password_export)" "change_password must stay exported" || return 1
  expect_eq '5' "$(field change_password_level)" "change_password level must stay 5" || return 1
  expect_eq '1' "$(field get_config_export)" "get_config must stay exported" || return 1
  expect_eq '10' "$(field get_config_level)" "get_config level must stay 10" || return 1
}

function test_passwordless_is_case_insensitive_and_trims() {
  write_stub
  run_helper ' NO '
  expect_eq '1' "$(field check_request_ok)" "' NO ' must disable the password" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Web UI password disabled' "trimmed uppercase must warn" || return 1
  run_helper $'\xc2\xa0no\xc2\xa0'
  expect_eq '0' "$(field check_request_ok)" "unicode whitespace must not disable in the helper" || return 1
}

function test_apply_hook_failure_falls_back_unpatched() {
  write_stub
  break_stub apply_fail
  run_helper no
  expect_eq '0' "${HELPER_STATUS}" "an apply failure must not stop the container" || return 1
  expect_eq '1' "$(field called_start)" "deluge-web must still start" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Web UI password disable skipped: RuntimeError: locked' \
    "the apply failure must be warned with its cause" || return 1
  expect_eq '0' "$(field check_request_ok)" "a failed apply must leave auth unpatched" || return 1
  expect_eq '0' "$(field check_password_empty)" "a failed apply must leave check_password unpatched" || return 1
  if [[ "${HELPER_OUTPUT}" == *'Web UI password disabled'* ]]; then
    echo "    a failed apply must not print the exposure warning" >&2
    return 1
  fi
}

function test_apply_hook_rollback_error_does_not_mask_cause() {
  write_stub
  break_stub restore_fail
  break_stub apply_fail
  run_helper no
  expect_eq '0' "${HELPER_STATUS}" "a rollback error must not stop the container" || return 1
  expect_eq '1' "$(field called_start)" "deluge-web must still start" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Web UI auth hook partially patched: unable to restore check_request' \
    "a failed restore must be logged as partially patched" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Web UI password disable partially applied: RuntimeError: locked' \
    "the partial apply must be reported with its cause type" || return 1
  expect_contains "${HELPER_OUTPUT}" \
    '[warn] Web UI password disabled (ENABLE_WEBUI_PASSWORD=no): anyone who can reach the web port has admin access' \
    "a partial patch must still print the exposure warning" || return 1
  if [[ "${HELPER_OUTPUT}" == *'Web UI password disable skipped'* ]]; then
    echo "    a partial patch must not be reported as skipped" >&2
    return 1
  fi
  expect_eq '1' "$(field check_request_ok)" "the partially patched state must be observable" || return 1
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

function run_start_sh_selector() {
  local value="$1"
  local fn
  fn=$(sed -n '/^function webui_auth_parameters() {/,/^}/p' "${START_SH}")
  if [[ -z "${fn}" ]]; then
    echo "webui_auth_parameters not found in start.sh" >&2
    return 1
  fi
  if [[ "${value}" == "__unset__" ]]; then
    env -u ENABLE_WEBUI_PASSWORD bash -c "set -euo pipefail"$'\n'"${fn}"$'\n'webui_auth_parameters 2>&1
  else
    ENABLE_WEBUI_PASSWORD="${value}" bash -c "set -euo pipefail"$'\n'"${fn}"$'\n'webui_auth_parameters 2>&1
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

function run_start_sh_selector_split() {
  local value="$1"
  local fn
  fn=$(sed -n '/^function webui_auth_parameters() {/,/^}/p' "${START_SH}")
  if [[ "${value}" == "__unset__" ]]; then
    env -u ENABLE_WEBUI_PASSWORD bash -c "set -euo pipefail"$'\n'"${fn}"$'\n'webui_auth_parameters \
      >"${WORK}/selector.out" 2>"${WORK}/selector.err"
  else
    ENABLE_WEBUI_PASSWORD="${value}" bash -c "set -euo pipefail"$'\n'"${fn}"$'\n'webui_auth_parameters \
      >"${WORK}/selector.out" 2>"${WORK}/selector.err"
  fi
}

function test_start_sh_warns_on_unrecognised_value() {
  run_start_sh_selector_split flase
  expect_eq '/usr/bin/deluge-web' "$(cat "${WORK}/selector.out")" \
    "stdout must carry only the selected path" || return 1
  expect_contains "$(cat "${WORK}/selector.err")" \
    "[warn] Unrecognised ENABLE_WEBUI_PASSWORD value 'flase'" \
    "the unrecognised value must warn on stderr" || return 1
  run_start_sh_selector_split '   '
  expect_eq '/usr/bin/deluge-web' "$(cat "${WORK}/selector.out")" \
    "a whitespace-only value must keep deluge-web" || return 1
  expect_eq '' "$(cat "${WORK}/selector.err")" \
    "a whitespace-only value must be treated as empty, not warned about" || return 1
  run_start_sh_selector_split $'\xc2\xa0no\xc2\xa0'
  expect_eq '/usr/bin/deluge-web' "$(cat "${WORK}/selector.out")" \
    "an NBSP-wrapped no must keep deluge-web" || return 1
  expect_contains "$(cat "${WORK}/selector.err")" 'Unrecognised ENABLE_WEBUI_PASSWORD value' \
    "an NBSP-wrapped no must be reported as unrecognised" || return 1
}

function test_start_sh_passes_selected_program_to_portset() {
  local body line_assign line_app line_daemon
  body=$(sed -n '/^function main() {/,/^}/p' "${START_SH}")
  line_assign=$(grep -n "app_parameters=\$(webui_auth_parameters)" <<<"${body}" | cut -d: -f1)
  line_app=$(grep -n -- "--app-parameters \"\${app_parameters}\"" <<<"${body}" | cut -d: -f1)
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

function test_install_sh_has_env_var_default() {
  expect_eq '1' "$(grep -c '"ENABLE_WEBUI_PASSWORD:yes:false:false"' "${INSTALL_SH}")" \
    "env_vars must process the variable with default yes" || return 1
}

function test_install_sh_runs_build_check_after_deluge_install() {
  local body line_pacman line_sed line_gate
  line_pacman=$(grep -n "pacman -S --needed \$pacman_packages" "${INSTALL_SH}" | cut -d: -f1)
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

function test_readme_documents_webui_password() {
  expect_eq '1' "$(grep -c -- '-e ENABLE_WEBUI_PASSWORD=<yes|no>' "${README}")" \
    "the usage block must list the env var" || return 1
  expect_contains "$(cat "${README}")" "\`ENABLE_WEBUI_PASSWORD\` when set to \`no\` (default \`yes\`)" \
    "Notes must document the switch and default" || return 1
  expect_contains "$(cat "${README}")" 'Anyone who can reach' \
    "Notes must state the exposure" || return 1
}

function run_suite() {

  local failures=0
  local total=0
  local test_name

  for test_name in $(declare -F | awk '{print $3}' | grep '^test_' | sort); do
    if [[ -n "${FILTER}" && "${test_name}" != "test_${FILTER}" ]]; then
      continue
    fi
    total=$((total + 1))
    WORK=$(mktemp -d)
    echo "- ${test_name}"
    if (cd "${WORK}" && "${test_name}"); then
      echo "  PASS"
    else
      echo "  FAIL"
      failures=$((failures + 1))
    fi
    rm -rf "${WORK}"
  done

  if [[ "${total}" -eq 0 ]]; then
    echo "no tests matched filter '${FILTER}'" >&2
    return 1
  fi

  echo ""
  echo "${total} tests, ${failures} failures"
  [[ "${failures}" -eq 0 ]]
}

WORK=''
export WORK
trap 'if [[ -n "${WORK}" ]]; then rm -rf "${WORK}"; fi' EXIT

run_suite
