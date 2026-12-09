# The image repairs the default-daemon link instead of documenting a manual edit

Deluge never writes `web.conf`'s `default_daemon` itself, so a web UI process that restarts always
shows the connection manager. The image therefore rewrites that key at container start - filling it
when empty and repointing it when it names a host id that is no longer in `hostlist.conf`, while
leaving a valid user choice untouched - rather than shipping a bootstrap `web.conf` (removed in
`e3c395b` and `ef7b975`) or asking every user to hand-edit the file after each config regeneration.

## Considered Options

- **Bootstrap `web.conf` only when absent** (what the image did until 2018): cannot help an existing
  `/config` that was already regenerated empty, which is the state reported by users.
- **Opt-in environment variable**: zero surprise for existing volumes, but nothing changes for the
  affected users until they discover and set it.
- **JSON-RPC (`web.set_config` / `web.connect`) after the web UI starts**: rejected because
  `Auth.check_request` needs a session at `AUTH_LEVEL_DEFAULT` and the password is
  `sha1(pwd_salt + password)` with a per-install salt, so `start.sh` cannot authenticate.

## Consequences

The container writes to files it does not own, on every boot. That is bounded to one key in
`web.conf`, and only when that key is empty or orphaned.

The loopback hostlist entry's `localclient` credentials are also re-synced from `/config/auth` on
every start, because `connect_host()` uses the credentials stored in `hostlist.conf`: once they go
stale, the auto-connect fails with no visible cause.

`ENABLE_WEBUI_AUTOCONNECT=no` skips the entire step (no hostlist creation, no `web.conf` write, no
credential re-sync; our own leftover temp files are still swept), so a user who prefers the connection
manager has a documented switch.
