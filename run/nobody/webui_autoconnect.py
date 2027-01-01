"""Provision the Deluge Web UI default daemon at container start.


The helper repairs ``hostlist.conf`` and ``web.conf`` under the config directory so
the Web UI reconnects to the daemon inside this container instead of showing the
connection manager. It runs before ``deluge-web`` reads ``default_daemon`` and
always exits 0: a failure only produces a warning line.
"""

from __future__ import annotations

import argparse
import glob
import json
import os
import stat
import sys
import tempfile
import uuid
from typing import Any

CONFIG_DIR_DEFAULT = "/config"
LOOPBACK_HOSTS = ("127.0.0.1", "localhost", "::1")
DAEMON_PORT = 58846
HOSTLIST_FILE_VERSION = 3
WEB_CONF_FILE_VERSION = 2
TEMP_PREFIX = ".webui-autoconnect-"


class ConfigError(Exception):
    """Raised when a config file cannot be parsed."""


def log_info(message: str) -> None:
    """Print an informational line in the image's log style."""
    print(f"[info] {message}")


def log_warn(message: str) -> None:
    """Print a warning line in the image's log style."""
    print(f"[warn] {message}")


def auto_connect_enabled(value: str | None) -> bool:
    """Return False only for an explicit 'no'; warn on an unrecognised value."""
    if value is None:
        return True
    normalised = value.strip().lower()
    if normalised == "no":
        return False
    if normalised not in ("", "yes"):
        log_warn(f"Unrecognised ENABLE_WEBUI_AUTOCONNECT value '{value.strip()}'")
    return True


def parse_args(argv: list[str]) -> argparse.Namespace:
    """Parse the optional ``--config-dir`` argument."""
    parser = argparse.ArgumentParser(description="Provision the Deluge Web UI default daemon.")
    parser.add_argument("--config-dir", default=CONFIG_DIR_DEFAULT)
    return parser.parse_args(argv)


def read_localclient_password(config_dir: str) -> str | None:
    """Return the localclient password from auth, or None when it is unavailable.

    Deluge's ``AuthManager`` keys accounts by username, so a later ``localclient`` line overwrites
    an earlier one; the last match is therefore the password the daemon actually runs with.
    """
    auth_path = os.path.join(config_dir, "auth")
    try:
        with open(auth_path, encoding="utf-8") as auth_file:
            lines = auth_file.read().splitlines()
    except (OSError, UnicodeDecodeError):
        return None
    password = None
    for line in lines:
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        fields = stripped.split(":")
        # Deluge accepts 2 fields (no auth level) and 3 fields, and skips any other count as malformed
        if len(fields) in (2, 3) and fields[0] == "localclient":
            password = fields[1]
    return password


def _read_config_text(path: str) -> str | None:
    """Return the config file text, or None when the file is absent or empty."""
    if not os.path.exists(path):
        return None
    try:
        with open(path, encoding="utf-8") as config_file:
            text = config_file.read()
    except (OSError, UnicodeDecodeError) as error:
        raise ConfigError(str(error)) from error
    if not text.strip():
        # an empty file is a broken config, not an unparseable one: Deluge treats it as fresh
        return None
    return text


def _last_json_object(text: str) -> tuple[dict, int]:
    """Return the last JSON object and its end offset; raise when none decodes."""
    # Deluge's own Config.load scans for objects and takes the last one as the config,
    # so a file holding only the config object is as valid as version + config.
    decoder = json.JSONDecoder()
    config: dict | None = None
    config_end = 0
    offset = 0
    while True:
        start = text.find("{", offset)
        if start == -1:
            break
        try:
            parsed, end = decoder.raw_decode(text, start)
        except json.JSONDecodeError:
            offset = start + 1
            continue
        config = parsed
        config_end = end
        offset = end
    if not isinstance(config, dict):
        raise ConfigError("no JSON object found")
    return config, config_end


def load_config(path: str) -> dict | None:
    """Return the last JSON object in ``path``.

    Return None when the file is absent, empty, or holds only a version header. Raise ConfigError
    when the file cannot be read or parsed.
    """
    text = _read_config_text(path)
    if text is None:
        return None
    config, config_end = _last_json_object(text)
    trailing = text[config_end:].strip()
    if set(config) <= {"file", "format"}:
        if trailing:
            # the config object the header introduces did not parse: truncated or corrupt file
            raise ConfigError("the config object after the version header does not parse")
        # only a version header: Deluge loads such a file as fresh defaults
        return None
    return config


def save_config(path: str, file_version: int, data: dict, secret: bool = False) -> None:
    """Write a version object and a config object atomically to ``path``.

    The mode follows Deluge's own ``Config.save``: a new file is 0600 (Deluge writes a
    ``NamedTemporaryFile`` with that mode and moves it into place), and rewriting an existing file
    keeps the mode that file already had, so a hardened ``/config`` stays hardened. When ``secret``
    is true, the file is always written as 0600.
    """
    resolved = os.path.realpath(path)
    temp_path = ""
    try:
        mode = 0o600
        if not secret:
            try:
                mode = stat.S_IMODE(os.stat(resolved).st_mode)
            except OSError:
                mode = 0o600
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            dir=os.path.dirname(resolved),
            prefix=TEMP_PREFIX,
            delete=False,
        ) as temp_file:
            temp_path = temp_file.name
            json.dump({"format": 1, "file": file_version}, temp_file, indent=4, sort_keys=True)
            json.dump(data, temp_file, indent=4, sort_keys=True)
        os.replace(temp_path, resolved)
        temp_path = ""
    except OSError as error:
        raise OSError(f"Unable to write '{path}': {error}") from error
    finally:
        if temp_path:
            try:
                os.unlink(temp_path)
            except OSError:
                pass
    try:
        os.chmod(resolved, mode)
    except OSError as error:
        # the config is written either way; only the restored mode failed, so say so
        log_warn(f"Unable to restore the mode of '{path}': {error}")


def sweep_temp_files(config_dir: str) -> None:
    """Remove temp files this helper left behind, in every directory it can write to.

    A killed container cannot clean up after itself, and the leftovers may hold the hostlist with
    the ``localclient`` password, so only our own prefix is touched. The write goes to the
    ``realpath`` target's directory, which is not ``config_dir`` when a config is a symlink.
    """
    directories = {config_dir}
    for name in ("hostlist.conf", "web.conf"):
        directories.add(os.path.dirname(os.path.realpath(os.path.join(config_dir, name))))
    for directory in directories:
        for leftover in glob.glob(os.path.join(directory, f"{TEMP_PREFIX}*")):
            try:
                os.unlink(leftover)
            except OSError as error:
                log_warn(f"Unable to remove leftover '{leftover}': {error}")


def _hosts_from_config(config: dict) -> list[list[Any]]:
    hosts = config.get("hosts")
    if not isinstance(hosts, list):
        raise ConfigError("hostlist.conf has no hosts list")
    for entry in hosts:
        if not isinstance(entry, list) or len(entry) != 5:
            raise ConfigError("hostlist.conf has an entry that is not a 5-field list")
        if not isinstance(entry[0], str):
            raise ConfigError("hostlist.conf has an entry whose host id is not a string")
    return hosts


def find_loopback_entry(hosts: list[list[Any]]) -> list[Any] | None:
    """Return the first 5-field entry whose host is a loopback address."""
    for entry in hosts:
        if isinstance(entry, list) and len(entry) == 5 and entry[1] in LOOPBACK_HOSTS:
            return entry
    return None


def repair_hostlist(config_dir: str, password: str) -> str:
    """Repair hostlist.conf so it holds a loopback entry; return that entry's host id, or '' on a parse failure."""
    path = os.path.join(config_dir, "hostlist.conf")
    try:
        config = load_config(path)
        if config is None:
            host_id = uuid.uuid4().hex
            entry: list[Any] | None = [host_id, "127.0.0.1", DAEMON_PORT, "localclient", password]
            save_config(path, HOSTLIST_FILE_VERSION, {"hosts": [entry]}, secret=True)
            log_info("Created hostlist.conf with loopback daemon entry")
            return host_id
        hosts = _hosts_from_config(config)
    except ConfigError as error:
        log_warn(f"Unable to parse hostlist.conf ({error}), skipping WebUI auto-connect")
        return ""
    entry = find_loopback_entry(hosts)
    if entry is None:
        host_id = uuid.uuid4().hex
        hosts.append([host_id, "127.0.0.1", DAEMON_PORT, "localclient", password])
        save_config(path, HOSTLIST_FILE_VERSION, config, secret=True)
        log_info("Added loopback daemon entry to hostlist.conf")
        return host_id
    if entry[3] != "localclient":
        log_warn(f"Loopback daemon entry uses account '{entry[3]}', leaving it unchanged")
        return entry[0]
    if entry[2] != DAEMON_PORT:
        log_warn(f"Loopback daemon entry is on port {entry[2]}, not {DAEMON_PORT}, leaving its credentials unchanged")
        return entry[0]
    if entry[4] != password:
        entry[4] = password
        save_config(path, HOSTLIST_FILE_VERSION, config, secret=True)
        log_info(f"Updated loopback daemon credentials for {entry[0]} in hostlist.conf")
    return entry[0]


def _host_ids(config_dir: str) -> set[str]:
    config = load_config(os.path.join(config_dir, "hostlist.conf"))
    if config is None:
        return set()
    return {entry[0] for entry in _hosts_from_config(config)}


def repair_web_conf(config_dir: str, host_id: str, host_ids: set[str]) -> None:
    """Point web.conf's default daemon at a host id that exists in the hostlist."""
    path = os.path.join(config_dir, "web.conf")
    try:
        config = load_config(path)
    except ConfigError:
        log_warn("Unable to parse web.conf, leaving it unchanged")
        return
    if config is None:
        save_config(path, WEB_CONF_FILE_VERSION, {"default_daemon": host_id})
        log_info(f"Created web.conf with default daemon {host_id}")
        return
    current = config.get("default_daemon", "")
    if isinstance(current, str) and current in host_ids:
        return
    config["default_daemon"] = host_id
    save_config(path, WEB_CONF_FILE_VERSION, config)
    if current:
        log_info(f"Repointed orphaned default daemon to {host_id} in web.conf")
    else:
        log_info(f"Set default daemon to {host_id} in web.conf")


def main(argv: list[str]) -> int:
    """Provision the default daemon; always return 0 so the container starts."""
    try:
        try:
            config_dir = parse_args(argv).config_dir
        except SystemExit:
            log_warn("Unrecognised arguments, skipping WebUI auto-connect")
            return 0
        if not auto_connect_enabled(os.environ.get("ENABLE_WEBUI_AUTOCONNECT")):
            log_info("WebUI auto-connect disabled (ENABLE_WEBUI_AUTOCONNECT=no)")
            sweep_temp_files(config_dir)
            return 0
        if not os.path.isdir(config_dir):
            log_warn(f"Config directory '{config_dir}' does not exist")
            return 0
        sweep_temp_files(config_dir)
        password = read_localclient_password(config_dir)
        if password is None:
            log_warn("Unable to read the localclient password from auth, skipping WebUI auto-connect")
            return 0
        host_id = repair_hostlist(config_dir, password)
        if not host_id:
            return 0
        repair_web_conf(config_dir, host_id, _host_ids(config_dir))
    except OSError as error:
        log_warn(str(error))
    except Exception as error:
        log_warn(f"WebUI auto-connect failed: {error}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
