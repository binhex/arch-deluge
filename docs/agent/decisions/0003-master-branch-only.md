# The auto-connect fix ships on master only

Earlier work in this repo (the 2026-10-11 plugin-lookup port) was applied to both `master` and
`libtorrentv1` for parity. This change does not follow that: `libtorrentv1` was dropped from both
build workflows in `c848015`, and its `run/nobody/start.sh` is 216 lines behind `master` (it predates
the GeoIP rewrite) with no `tests/` directory at all, so porting there would mean transcribing the
change onto unbuilt code with nothing to verify it.

## Consequences

The two branches now diverge further. If `libtorrentv1` is ever revived, this change has to be
re-applied to it deliberately.
