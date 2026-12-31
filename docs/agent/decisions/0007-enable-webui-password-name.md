# The web UI password toggle is named ENABLE_WEBUI_PASSWORD

The variable that disables the Deluge Web UI login is named `ENABLE_WEBUI_PASSWORD` (default
`yes`, only `no` disables), superseding ADR 0005's choice of `DELUGE_ENABLE_WEBUI_PASSWORD`. The
feature is still uncommitted and unreleased (HEAD `18070a9`; latest tag `2.2.0-9-05` predates it),
so the rename happens before any user has the old name.

## Considered Options

- **Keep `DELUGE_ENABLE_WEBUI_PASSWORD` for `arch-delugevpn` parity** (ADR 0005): rejected in
  favour of `ENABLE_WEBUI_PASSWORD`, which matches this image's `ENABLE_WEBUI_AUTOCONNECT` naming.
- **Accept the old name as a fallback or warn when it is set**: rejected; no released version used
  it, so a precedence rule or stale-name warning is needless compatibility code.
- **Change the default while renaming**: rejected; the safe default `yes` and `no`-only parsing
  stay unchanged.

## Consequences

- Code, tests, README, spec, plan, glossary and current ADRs (0004, 0006) use
  `ENABLE_WEBUI_PASSWORD`; the old name remains only in this ADR and in the superseded ADR 0005 as
  history.
- Log lines, warning text and README docs name `ENABLE_WEBUI_PASSWORD`; parsing and default
  behaviour are unchanged.
