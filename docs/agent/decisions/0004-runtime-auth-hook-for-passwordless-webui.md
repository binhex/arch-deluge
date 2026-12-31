# The web UI password is disabled by a runtime auth hook, not a source patch

Deluge has no supported passwordless web UI: `web.conf` only holds `pwd_salt`/`pwd_sha1`, there is
no environment variable or CLI flag, and the Login window is driven by `check_session` in the web
UI's own JSON API. The image therefore implements `DELUGE_ENABLE_WEBUI_PASSWORD=no` by starting
`deluge-web` through a runtime helper that overrides Deluge's web auth component in-process, so
every request that reaches the web port is treated as a logged-in admin and the Login window never
appears. No Deluge source file and no JavaScript bundle is edited.

## Considered Options

- **Build-time source patch with verification** (`sed` on the installed `auth.py` and the minified
  `deluge-all.js` in `install.sh`, with a grep gate failing the build): catches Deluge changes at
  build time, but still edits Deluge's files and depends on the exact minified JavaScript text.
- **Runtime source patch in `start.sh`** (what `arch-delugevpn` did: `sed` patches applied on every
  container start and reversed when re-enabled): no build changes, but edits site-packages every
  boot and both patterns fail silently on a Deluge update.
- **Document only**: there is no supported Deluge way to disable the password, so this would leave
  the parity request unfulfilled.

## Consequences

- The hook depends on Deluge internal class and method names, not on source text. A Deluge update
  that changes them is caught by a build-time verification so the image build fails before release;
  if it slips through, container start logs a warning and runs with the normal password prompt.
- The name and the stored web UI password in `web.conf` are kept: re-enabling the password needs no
  repair, and existing `arch-delugevpn` migrations keep their environment variable.
- While disabled, the web UI is open to every client that can reach its port; the README must say
  so. The setting defaults to `yes` (see ADR 0005).
