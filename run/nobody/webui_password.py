#!/usr/bin/env python3
"""Run Deluge's Web UI with a runtime password-disable auth hook.

The helper is both the ``deluge-web`` wrapper (it optionally patches Deluge's auth
methods in-process when ``ENABLE_WEBUI_PASSWORD=no``) and the ``--check``
validator used by the image build to verify every hook point still exists;
container start runs the same hook point check before patching.
"""

from __future__ import annotations

import functools
import inspect
import os
import re
import sys
import uuid
from typing import Any

ENV_VAR = "ENABLE_WEBUI_PASSWORD"
SESSION_COOKIE = "webui_password_session"
SESSION_COOKIE_RE = re.compile(r"^[0-9a-f]{32}$")
_WARNED_COOKIE_ERRORS: set[str] = set()


class PartialPatchError(Exception):
    """Raised when apply_hook failed and at least one hook could not be restored."""


def log_info(message: str) -> None:
    """Print a flushed informational line in the image's log style."""
    print(f"[info] {message}", flush=True)


def log_warn(message: str) -> None:
    """Print a flushed warning line in the image's log style."""
    print(f"[warn] {message}", flush=True)


def log_crit(message: str) -> None:
    """Print a flushed critical line in the image's log style."""
    print(f"[crit] {message}", flush=True)


def _dotted_name(target: Any, name: str) -> str:
    """Return the fully qualified name of one hook method."""
    return f"{target.__module__}.{target.__qualname__}.{name}"


def _method_signature_problems(
    target: Any,
    name: str,
    required: tuple[str, ...],
    defaulted: tuple[str, ...],
) -> list[str]:
    """Return signature problems for one hook method, never raising."""
    try:
        dotted = _dotted_name(target, name)
        method = getattr(target, name, None)
        if not callable(method):
            return [f"{dotted} is missing"]
        params = list(inspect.signature(method).parameters.values())
        if params and params[0].name == "self":
            params = params[1:]
        expected = [(param_name, False) for param_name in required]
        expected.extend((param_name, True) for param_name in defaulted)
        expected_names = [param_name for param_name, _ in expected]
        by_name = {param.name: param for param in params}
        problems: list[str] = []
        for param_name in expected_names:
            if param_name not in by_name:
                problems.append(f"signature mismatch for {dotted}: missing parameter '{param_name}'")
        for param in params:
            if param.name not in expected_names:
                problems.append(f"signature mismatch for {dotted}: unexpected parameter '{param.name}'")
            elif param.kind is not inspect.Parameter.POSITIONAL_OR_KEYWORD:
                problems.append(
                    f"signature mismatch for {dotted}: parameter '{param.name}' is not positional-or-keyword"
                )
        for param_name, has_default in expected:
            default_param = by_name.get(param_name)
            if default_param is None:
                continue
            if has_default and default_param.default is inspect.Parameter.empty:
                problems.append(f"signature mismatch for {dotted}: parameter '{param_name}' must have a default")
            elif not has_default and default_param.default is not inspect.Parameter.empty:
                problems.append(f"signature mismatch for {dotted}: parameter '{param_name}' must not have a default")
        if not problems and [param.name for param in params] != expected_names:
            problems.append(f"signature mismatch for {dotted}: parameter order does not match {expected_names}")
        return problems
    except Exception as ex:
        return [f"check failed for {name}: {type(ex).__name__}: {ex}"]


def _marker_problems(target: Any, name: str) -> list[str]:
    """Return problems when an exported hook method lacks its RPC export markers."""
    try:
        dotted = _dotted_name(target, name)
        method = getattr(target, name, None)
        if not callable(method):
            return []
        problems: list[str] = []
        if not getattr(method, "_json_export", False):
            problems.append(f"missing _json_export marker on {dotted}")
        if getattr(method, "_json_auth_level", None) is None:
            problems.append(f"missing _json_auth_level marker on {dotted}")
        return problems
    except Exception as ex:
        return [f"check failed for {name}: {type(ex).__name__}: {ex}"]


def _collect_hook_problems(deluge: Any, twisted_http: Any) -> list[str]:
    """Return hook-point problems for the imported Deluge and Twisted modules."""
    problems: list[str] = []
    if not hasattr(deluge.common, "AUTH_LEVEL_ADMIN"):
        problems.append("deluge.common.AUTH_LEVEL_ADMIN is missing")
    if not hasattr(deluge.ui.web.server, "DelugeWeb"):
        problems.append("deluge.ui.web.server.DelugeWeb is missing")
    if not callable(getattr(deluge.ui.web, "start", None)):
        problems.append("deluge.ui.web.start is missing")
    request_cls = getattr(twisted_http, "Request", None)
    if request_cls is None:
        problems.append("twisted.web.http.Request is missing")
    else:
        for method_name in ("getCookie", "addCookie"):
            if not callable(getattr(request_cls, method_name, None)):
                problems.append(f"twisted.web.http.Request.{method_name} is missing")
    auth = getattr(deluge.ui.web.auth, "Auth", None)
    if auth is None:
        problems.append("deluge.ui.web.auth.Auth is missing")
    else:
        problems.extend(_method_signature_problems(auth, "check_request", ("request",), ("method", "level")))
        problems.extend(_method_signature_problems(auth, "check_session", (), ("session_id",)))
        problems.extend(_method_signature_problems(auth, "check_password", ("password",), ()))
        problems.extend(_method_signature_problems(auth, "delete_session", (), ()))
        problems.extend(_method_signature_problems(auth, "login", ("password",), ()))
        problems.extend(_method_signature_problems(auth, "change_password", ("old_password", "new_password"), ()))
        problems.extend(_marker_problems(auth, "check_session"))
        problems.extend(_marker_problems(auth, "delete_session"))
        problems.extend(_marker_problems(auth, "login"))
        problems.extend(_marker_problems(auth, "change_password"))
    web_api = getattr(deluge.ui.web.json_api, "WebApi", None)
    if web_api is None:
        problems.append("deluge.ui.web.json_api.WebApi is missing")
    else:
        problems.extend(_method_signature_problems(web_api, "get_config", (), ()))
        problems.extend(_marker_problems(web_api, "get_config"))
    return problems


def hook_point_problems() -> list[str]:
    """Return every missing or changed hook point, or an empty list when all pass."""
    try:
        import deluge.common  # type: ignore[import-not-found]
        import deluge.ui.web  # type: ignore[import-not-found]
        import deluge.ui.web.auth  # type: ignore[import-not-found]
        import deluge.ui.web.json_api  # type: ignore[import-not-found]
        import deluge.ui.web.server  # type: ignore[import-not-found]
        import twisted.web.http  # type: ignore[import-not-found]
    except Exception as ex:
        return [f"import failed: {type(ex).__name__}: {ex}"]
    try:
        return _collect_hook_problems(deluge, twisted.web.http)
    except Exception as ex:
        return [f"check failed: {type(ex).__name__}: {ex}"]


def _warn_cookie_once(key: str, message: str) -> None:
    """Log a cookie failure warning once per failure kind to avoid log flooding."""
    if key not in _WARNED_COOKIE_ERRORS:
        _WARNED_COOKIE_ERRORS.add(key)
        log_warn(message)


def password_disabled(value: str | None) -> bool:
    """Return True only for 'no' with ASCII whitespace trimmed, matching start.sh."""
    return value is not None and value.strip(" \t\n\r\v\f").lower() == "no"


def _client_session_id(request: Any) -> str:
    """Return the client's session id from its cookie, creating one when absent."""
    try:
        cookie = request.getCookie(SESSION_COOKIE.encode("utf-8"))
    except Exception as ex:
        _warn_cookie_once("read", f"Unable to read the Web UI session cookie: {type(ex).__name__}: {ex}")
        cookie = None
    if isinstance(cookie, bytes):
        cookie = cookie.decode("utf-8", "ignore")
    if isinstance(cookie, str) and SESSION_COOKIE_RE.fullmatch(cookie):
        return cookie
    session_id = uuid.uuid4().hex
    try:
        request.addCookie(SESSION_COOKIE, session_id, path=getattr(request, "base", "/"))
    except Exception as ex:
        _warn_cookie_once("write", f"Unable to store the Web UI session cookie: {type(ex).__name__}: {ex}")
    return session_id


def _replacement_check_request(self: Any, request: Any, method: Any = None, level: Any = None) -> None:
    """Grant every request admin rights with a per-client session id."""
    from deluge.common import AUTH_LEVEL_ADMIN  # type: ignore[import-not-found]

    request.auth_level = AUTH_LEVEL_ADMIN
    request.session_id = _client_session_id(request)


def _replacement_check_session(self: Any, session_id: str | None = None) -> bool:
    """Report a live session for any request so the browser skips the Login window."""
    return True


def _replacement_check_password(self: Any, password: str) -> bool:
    """Accept any password, including an empty one."""
    return True


def _replacement_delete_session(self: Any) -> bool:
    """Succeed and clear stored sessions so a Logout cannot survive re-enabling the password."""
    try:
        sessions = self.config["sessions"]
        if isinstance(sessions, dict):
            sessions.clear()
        elif isinstance(sessions, list):
            self.config["sessions"] = {}
    except Exception:
        pass
    return True


def _replacement_change_password(self: Any, old_password: str, new_password: str) -> bool:
    """Refuse password changes so the stored web.conf password is never rewritten."""
    return False


def _set_hook(target: type, name: str, replacement: Any, applied: list[tuple[type, str, Any]]) -> None:
    """Replace one class method, recording the original so a failed patch can be undone."""
    original = getattr(target, name)
    setattr(target, name, functools.wraps(original)(replacement))
    applied.append((target, name, original))


def _make_login_wrapper(original_login: Any) -> Any:
    """Return a login replacement that accepts any password and drops new sessions."""

    def wrapped_login(self: Any, password: str) -> Any:
        """Authenticate with any password and drop the session it creates."""
        request = globals().get("__request__")
        auth_globals = getattr(original_login, "__globals__", None)
        copied_request = False
        if request is not None and isinstance(auth_globals, dict):
            auth_globals["__request__"] = request
            copied_request = True
        before: set[str] = set()
        try:
            try:
                sessions = self.config["sessions"]
            except Exception:
                sessions = None
            if isinstance(sessions, dict):
                before = set(sessions)
            return original_login(self, password)
        finally:
            try:
                after = self.config["sessions"]
            except Exception:
                after = None
            if isinstance(after, dict):
                for session_id in set(after) - before:
                    del after[session_id]
            if copied_request and isinstance(auth_globals, dict):
                auth_globals.pop("__request__", None)

    return wrapped_login


def _make_get_config_wrapper(original: Any) -> Any:
    """Return a get_config replacement that clears first_login on the returned copy."""

    def wrapped_get_config(self: Any) -> dict[str, Any]:
        """Return the config copy with first_login cleared."""
        config = original(self)
        config["first_login"] = False
        return config

    return wrapped_get_config


def _restore_hooks(applied: list[tuple[type, str, Any]]) -> bool:
    """Restore applied hooks in reverse order and return whether any restore failed."""
    restore_failed = False
    for target, name, original_hook in reversed(applied):
        try:
            setattr(target, name, original_hook)
        except Exception as restore_error:
            restore_failed = True
            log_crit(
                f"Web UI auth hook partially patched: unable to restore {name} "
                f"after a failed patch: {type(restore_error).__name__}: {restore_error}"
            )
            continue
    return restore_failed


def apply_hook() -> None:
    """Override Deluge's Web UI auth methods, rolling back on failure, so the UI opens passwordless."""
    from deluge.ui.web.auth import Auth  # type: ignore[import-not-found]
    from deluge.ui.web.json_api import WebApi  # type: ignore[import-not-found]

    applied: list[tuple[type, str, Any]] = []
    try:
        _set_hook(Auth, "check_request", _replacement_check_request, applied)
        _set_hook(Auth, "check_session", _replacement_check_session, applied)
        _set_hook(Auth, "check_password", _replacement_check_password, applied)
        _set_hook(Auth, "delete_session", _replacement_delete_session, applied)
        _set_hook(Auth, "change_password", _replacement_change_password, applied)
        _set_hook(Auth, "login", _make_login_wrapper(Auth.login), applied)
        _set_hook(WebApi, "get_config", _make_get_config_wrapper(WebApi.get_config), applied)
    except Exception as apply_error:
        if _restore_hooks(applied):
            raise PartialPatchError(f"{type(apply_error).__name__}: {apply_error}") from apply_error
        raise


def _run_deluge_web() -> int | None:
    """Start Deluge's Web UI in-process with sys.argv untouched and return its status."""
    import deluge.ui.web  # type: ignore[import-not-found]

    return deluge.ui.web.start()


def log_exposure_warning() -> None:
    """Print the standard warning that passwordless mode exposes the web UI."""
    log_warn("Web UI password disabled (ENABLE_WEBUI_PASSWORD=no): anyone who can reach the web port has admin access")


def _check_mode() -> int:
    """Run the ``--check`` gate and return its exit status."""
    problems = hook_point_problems()
    if problems:
        log_crit(f"Web UI auth hook check failed: {problems[0]}")
        return 1
    log_info("Web UI auth hook points verified")
    return 0


def _apply_passwordless_hook() -> None:
    """Apply the auth hook, or log why passwordless mode was skipped or partial."""
    problems = hook_point_problems()
    if problems:
        log_warn(f"Web UI password disable skipped: {problems[0]}")
        return
    try:
        apply_hook()
    except PartialPatchError as ex:
        log_crit(f"Web UI password disable partially applied: {ex}")
        log_exposure_warning()
    except Exception as ex:
        log_warn(f"Web UI password disable skipped: {type(ex).__name__}: {ex}")
    else:
        log_exposure_warning()


def main(argv: list[str]) -> int:
    """Run the ``--check`` gate or start Deluge's Web UI with the optional auth hook."""
    if len(argv) > 1 and argv[1] == "--check":
        return _check_mode()
    if password_disabled(os.environ.get(ENV_VAR)):
        _apply_passwordless_hook()
    result = _run_deluge_web()
    return result if isinstance(result, int) else 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
