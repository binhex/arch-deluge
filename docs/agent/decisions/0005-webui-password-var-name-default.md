# The password toggle keeps the arch-delugevpn name and defaults to yes

> **Superseded by [ADR 0007](0007-enable-webui-password-name.md):** the variable is now
> `ENABLE_WEBUI_PASSWORD`. The text below records the original decision.

The variable is `DELUGE_ENABLE_WEBUI_PASSWORD` with default `yes`, matching the archived
`arch-delugevpn` image so environment files and documentation carried over during a migration to
`arch-deluge` + Gluetun keep working and no existing user's exposure changes.

## Considered Options

- **`ENABLE_WEBUI_PASSWORD`, default `yes`** (matching this image's `ENABLE_WEBUI_AUTOCONNECT`
  style): breaks carried-over `arch-delugevpn` env vars.
- **`DELUGE_ENABLE_WEBUI_PASSWORD`, default `no`**: turns the password off unless opted in; the
  README publishes port 8112, so a default install would be open.
- **Accept both names as aliases**: more compatible, but adds a precedence rule to document and
  test.

## Consequences

- Any value other than `no` (case-insensitive) leaves the password enabled; an unrecognised non-empty
  value also logs a warning, in line with `ENABLE_WEBUI_AUTOCONNECT`.
- The variable must be added to `install.sh`'s processed environment variable list (the `env_vars`
  array, default `yes`) and to the README usage block with the exposure warning.
