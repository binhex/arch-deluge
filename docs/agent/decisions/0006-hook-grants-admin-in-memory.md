# The auth hook grants admin and a live session in memory, never editing web.conf or JavaScript

When `ENABLE_WEBUI_PASSWORD=no`, the runtime helper overrides seven things in Deluge's web
auth component in-process, without writing any file:

- `Auth.check_request` grants `AUTH_LEVEL_ADMIN` with a per-client session id from a hook-owned
  `webui_password_session` cookie (read when present, otherwise a generated id stored in that
  cookie) on every request, so the JSON API, uploads and tracker icon requests all pass, clients do
  not share event-queue keys, and Deluge's expiring `_session_id` login cookie cannot change the id.
- `Auth.check_session` reports a live session, so the existing JavaScript never shows the Login
  window on page load.
- `Auth.check_password` accepts any password, so if the Login window is ever reached (the Logout
  button force-shows it after `delete_session`), clicking Login with an empty password returns to
  the admin UI.
- `Auth.delete_session` returns true without raising and clears stored sessions, so the Logout
  button's RPC succeeds, shows the Login window instead of an error, and no pre-existing session
  can survive re-enabling the password.
- `Auth.login` stays Deluge's own session creation, but the hook removes the session it just
  created from `config['sessions']`, so a passwordless login leaves no persisted session that could
  survive a later re-enabling of the password.
- `Auth.change_password` returns false, so the Preferences "Change Password" action cannot
  overwrite the stored `web.conf` password while the password is disabled.
- The web config's `first_login` reads as false in memory, suppressing the "Change Default
  Password" dialog for as long as the password is disabled.

No Deluge source file, JavaScript bundle or `/config` file is touched by the hook. `web.conf` keeps
the user's stored password for when the variable is set back to `yes`. `start.sh` routes `deluge-web`
through the helper only when the variable is `no`; the default path stays `/usr/bin/deluge-web`.

## Considered Options

- **Patch the served minified JavaScript to auto-submit login** (old `arch-delugevpn` approach):
  same outcome but depends on exact minified text that changes between Deluge releases.
- **Persist `first_login: false` into `/config/web.conf`**: permanently loses the default-password
  warning after the password is re-enabled.
- **Always launch through the wrapper / `PYTHONPATH` sitecustomize**: puts new code in the default
  launch path or silently affects other Python processes.
- **Leave the Logout path broken behind the Login window**: a page reload recovers, but the Login
  window cannot be dismissed without knowing the password.

## Consequences

- The build-time gate is `python3 /home/nobody/webui_password.py --check` run from `install.sh`;
  the image build fails if Deluge's hook points are missing, and the same check at container start
  logs a warning and leaves the normal password prompt in place if it fails there.
- While active, container start logs a `[warn]` line that anyone reaching the web port has admin
  access; `ENABLE_WEBUI_PASSWORD` is documented in the README with that warning.
- Only `no` (case-insensitive) disables the password; an unrecognised non-empty value warns and
  leaves the password enabled (ADR 0007).
