#!/bin/bash

# Tests for the GeoIP.dat refresh logic in run/nobody/start.sh.
#
# This repo has no test framework, so this is a plain bash test runner. It sources
# the function definitions from start.sh with the trailing `main` call removed, and
# stubs `rcurl.sh` so every mirror failure mode can be exercised offline.
#
# usage: bash tests/geoip-refresh-test.sh [test_name]

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly ROOT
readonly START_SH="${ROOT}/run/nobody/start.sh"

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

# run_geoip_refresh <dat_path> <url>...
# Echoes combined output, sets REFRESH_STATUS, returns 0 so callers can assert.
function run_geoip_refresh() {

  REFRESH_STATUS=0
  REFRESH_OUTPUT=$(geoip_refresh "${@}" 2>&1) || REFRESH_STATUS=$?
  export REFRESH_OUTPUT REFRESH_STATUS
}

# run_geoip_paths <dat_path> <link_path> <url>...
# Drives the same orchestration the container uses on startup, against temp paths.
function run_geoip_paths() {

  GEOIP_STATUS=0
  GEOIP_OUTPUT=$(geoip_paths "${@}" 2>&1) || GEOIP_STATUS=$?
  export GEOIP_OUTPUT GEOIP_STATUS
}

function test_paths_refreshes_database_older_than_a_week() {

  local dat="${WORK}/GeoIP.dat"
  local link="${WORK}/usr/share/GeoIP/GeoIP.dat"
  # a real-sized database so the age gate is reached rather than the size gate
  gunzip -c "${FIXTURES}/good.dat.gz" >"${dat}"
  touch -d '8 days ago' "${dat}"

  run_geoip_paths "${dat}" "${link}" "https://good.test/GeoIP.dat.gz"

  expect_eq '0' "${GEOIP_STATUS}" "an outdated database must be replaced" || return 1
  expect_contains "${GEOIP_OUTPUT}" 'outdated' "the age branch must be the one taken, not the size gate" || return 1
  expect_eq "$(expected_sum good)" "$(md5sum "${dat}" | cut -d' ' -f1)" "the outdated database must be replaced by the download" || return 1
  expect_eq "${dat}" "$(readlink "${link}" 2>/dev/null || true)" "the refreshed database must be linked for deluge" || return 1
}

function test_paths_leaves_fresh_database_alone() {

  local dat="${WORK}/GeoIP.dat"
  local link="${WORK}/usr/share/GeoIP/GeoIP.dat"
  gunzip -c "${FIXTURES}/good.dat.gz" >"${dat}"
  local before_sum
  before_sum=$(md5sum "${dat}" | cut -d' ' -f1)

  run_geoip_paths "${dat}" "${link}" "https://down.test/GeoIP.dat.gz"

  expect_eq '0' "${GEOIP_STATUS}" "a weekend-old database is not an error" || return 1
  expect_eq "${before_sum}" "$(md5sum "${dat}" | cut -d' ' -f1)" "a fresh database must not be downloaded again" || return 1
  expect_contains "${GEOIP_OUTPUT}" 'up to date' "the up-to-date case must be reported" || return 1
  expect_eq "${dat}" "$(readlink "${link}" 2>/dev/null || true)" "a fresh database must still be linked for deluge" || return 1
}

function test_paths_refreshes_a_truncated_database_that_looks_fresh() {

  local dat="${WORK}/GeoIP.dat"
  local link="${WORK}/usr/share/GeoIP/GeoIP.dat"
  # the previous image left a 0-byte database with a fresh mtime
  : >"${dat}"

  run_geoip_paths "${dat}" "${link}" "https://good.test/GeoIP.dat.gz"

  expect_eq '0' "${GEOIP_STATUS}" "a truncated database must be replaced" || return 1
  expect_eq "$(expected_sum good)" "$(md5sum "${dat}" | cut -d' ' -f1)" "the truncated database must be replaced by the download" || return 1
  expect_contains "${GEOIP_OUTPUT}" 'truncated' "the truncated state must be reported in the log" || return 1
}

function test_paths_keeps_and_links_existing_database_when_refresh_fails() {

  local dat="${WORK}/GeoIP.dat"
  local link="${WORK}/usr/share/GeoIP/GeoIP.dat"
  # real-sized so this exercises the age branch, not the size gate
  gunzip -c "${FIXTURES}/good.dat.gz" >"${dat}"
  touch -d '8 days ago' "${dat}"
  local before_sum
  before_sum=$(md5sum "${dat}" | cut -d' ' -f1)

  run_geoip_paths "${dat}" "${link}" "https://down.test/GeoIP.dat.gz" "https://down.test/GeoIP2.dat.gz"

  expect_eq '1' "${GEOIP_STATUS}" "a failed refresh must report failure" || return 1
  expect_eq "${before_sum}" "$(md5sum "${dat}" | cut -d' ' -f1)" "the outdated database must survive a failed refresh" || return 1
  expect_eq "${dat}" "$(readlink "${link}" 2>/dev/null || true)" "the surviving database must still be linked for deluge" || return 1
}

function test_paths_warns_and_skips_link_when_no_database_exists() {

  local dat="${WORK}/GeoIP.dat"
  local link="${WORK}/usr/share/GeoIP/GeoIP.dat"

  run_geoip_paths "${dat}" "${link}" "https://down.test/GeoIP.dat.gz"

  expect_eq '1' "${GEOIP_STATUS}" "a first-run failure must report failure" || return 1
  expect_contains "${GEOIP_OUTPUT}" '[warn]' "a first-run failure must warn" || return 1
  expect_contains "${GEOIP_OUTPUT}" 'no database is available' "the log must say no database is available" || return 1
  if [[ -e "${link}" || -L "${link}" ]]; then
    echo "    a dangling link must not be created: ${link}" >&2
    return 1
  fi
}

function test_refresh_keeps_existing_database_when_every_source_fails() {

  local dat="${WORK}/GeoIP.dat"
  printf 'EXISTING_DB' >"${dat}"
  touch -d '2020-01-01 00:00:00' "${dat}"

  local before_sum before_mtime
  before_sum=$(md5sum "${dat}" | cut -d' ' -f1)
  before_mtime=$(stat -c %Y "${dat}")

  run_geoip_refresh "${dat}" "https://down.test/GeoIP.dat.gz" "https://down.test/GeoIP2.dat.gz"

  expect_eq '1' "${REFRESH_STATUS}" "a fully failed refresh must report failure" || return 1
  expect_eq "${before_sum}" "$(md5sum "${dat}" | cut -d' ' -f1)" "the existing database must not be destroyed" || return 1
  expect_eq "${before_mtime}" "$(stat -c %Y "${dat}")" "a failed refresh must not touch the database timestamp" || return 1
  expect_contains "${REFRESH_OUTPUT}" '[warn]' "a failed refresh must warn" || return 1
}

function test_refresh_uses_first_source_that_serves_a_database() {

  local dat="${WORK}/GeoIP.dat"
  printf 'EXISTING_DB' >"${dat}"

  run_geoip_refresh "${dat}" "https://down.test/GeoIP.dat.gz" "https://good.test/GeoIP.dat.gz"

  expect_eq '0' "${REFRESH_STATUS}" "a working fallback source must succeed" || return 1
  expect_eq "$(expected_sum good)" "$(md5sum "${dat}" | cut -d' ' -f1)" "the database must come from the working source" || return 1
  expect_contains "${REFRESH_OUTPUT}" 'https://good.test/GeoIP.dat.gz' "the source used must be reported" || return 1
  expect_contains "${REFRESH_OUTPUT}" "Unable to download GeoIP.dat from 'https://down.test/GeoIP.dat.gz'" "the failing source must be reported" || return 1
}

function test_refresh_rejects_payload_that_is_not_gzip() {

  local dat="${WORK}/GeoIP.dat"
  printf 'EXISTING_DB' >"${dat}"

  run_geoip_refresh "${dat}" "https://plain.test/GeoIP.dat.gz" "https://good.test/GeoIP.dat.gz"

  expect_eq '0' "${REFRESH_STATUS}" "the valid fallback must still succeed" || return 1
  expect_eq "$(expected_sum good)" "$(md5sum "${dat}" | cut -d' ' -f1)" "a non-gzip payload must never replace the database" || return 1
  expect_contains "${REFRESH_OUTPUT}" 'not a valid gzip archive' "a non-gzip payload must be reported" || return 1
}

function test_refresh_rejects_gzip_payload_too_small_for_a_database() {

  local dat="${WORK}/GeoIP.dat"
  printf 'EXISTING_DB' >"${dat}"

  run_geoip_refresh "${dat}" "https://tiny.test/GeoIP.dat.gz" "https://good.test/GeoIP.dat.gz"

  expect_eq '0' "${REFRESH_STATUS}" "the valid fallback must still succeed" || return 1
  expect_eq "$(expected_sum good)" "$(md5sum "${dat}" | cut -d' ' -f1)" "a truncated payload must never replace the database" || return 1
  expect_contains "${REFRESH_OUTPUT}" 'too small' "an undersized payload must be reported" || return 1
}

function test_refresh_bounds_each_download_attempt() {

  : >"${RCURL_ARGS_LOG}"

  run_geoip_refresh "${WORK}/GeoIP.dat" "https://good.test/GeoIP.dat.gz"

  expect_contains "$(cat "${RCURL_ARGS_LOG}")" '--max-time 120' "each download attempt must be capped at 120s" || return 1
  expect_contains "$(cat "${RCURL_ARGS_LOG}")" '--retry 0' "per-mirror retries must not multiply the startup delay" || return 1
}

function test_paths_downloads_a_database_on_first_run() {

  local dat="${WORK}/GeoIP.dat"
  local link="${WORK}/usr/share/GeoIP/GeoIP.dat"

  run_geoip_paths "${dat}" "${link}" "https://good.test/GeoIP.dat.gz"

  expect_eq '0' "${GEOIP_STATUS}" "a first run with a working source must succeed" || return 1
  expect_contains "${GEOIP_OUTPUT}" 'No GeoIP.dat found' "the first-run state must be reported" || return 1
  expect_eq "$(expected_sum good)" "$(md5sum "${dat}" | cut -d' ' -f1)" "the downloaded database must be installed" || return 1
  expect_eq "${dat}" "$(readlink "${link}" 2>/dev/null || true)" "the fresh database must be linked for deluge" || return 1
}

function test_paths_reports_a_non_regular_database_path() {

  local dat="${WORK}/GeoIP.dat"
  local link="${WORK}/usr/share/GeoIP/GeoIP.dat"
  mkdir -p "${dat}"

  run_geoip_paths "${dat}" "${link}" "https://good.test/GeoIP.dat.gz"

  expect_eq '1' "${GEOIP_STATUS}" "an unusable database path must report failure" || return 1
  expect_contains "${GEOIP_OUTPUT}" 'is not a regular file' "the real cause must be logged" || return 1
  if [[ "${GEOIP_OUTPUT}" == *"No GeoIP.dat found"* ]]; then
    echo "    the log claims no database exists while the path does exist" >&2
    return 1
  fi
}

function test_paths_reports_a_failed_link() {

  local dat="${WORK}/GeoIP.dat"
  local link="${WORK}/notadir/GeoIP.dat"
  # stale database + working mirror: the refresh succeeds and only the link fails
  gunzip -c "${FIXTURES}/good.dat.gz" >"${dat}"
  touch -d '8 days ago' "${dat}"
  # a regular file where the link's parent directory must be
  printf 'x' >"${WORK}/notadir"

  run_geoip_paths "${dat}" "${link}" "https://good.test/GeoIP.dat.gz"

  expect_contains "${GEOIP_OUTPUT}" 'GeoIP.dat updated' "the refresh must have succeeded" || return 1
  expect_eq '1' "${GEOIP_STATUS}" "a database that cannot be linked must report failure" || return 1
  expect_contains "${GEOIP_OUTPUT}" '[warn] Unable to link' "the failed link must warn" || return 1
}

function test_refresh_refuses_to_replace_a_symlink() {

  local dat="${WORK}/GeoIP.dat"
  local target="${WORK}/external.dat"
  printf 'EXISTING_DB' >"${target}"
  ln -s "${target}" "${dat}"

  run_geoip_refresh "${dat}" "https://good.test/GeoIP.dat.gz"

  expect_eq '1' "${REFRESH_STATUS}" "a symlinked database path must be refused" || return 1
  expect_contains "${REFRESH_OUTPUT}" 'is a symlink' "the refusal must be explained" || return 1
  if [[ ! -L "${dat}" ]]; then
    echo "    the user's symlink was replaced" >&2
    return 1
  fi
  expect_eq 'EXISTING_DB' "$(cat "${target}")" "the symlink target must not be touched" || return 1
}

function test_mirror_list_covers_the_approved_sources() {

  local url
  for url in \
    'https://geo.el0.org/GeoIP.dat.gz' \
    'https://mailfud.org/geoip-legacy/GeoIP.dat.gz' \
    'https://geoip.linuxserver.io/GeoIP.dat.gz'; do
    if ! grep -qF "${url}" "${START_SH}"; then
      echo "    approved mirror URL missing from start.sh: ${url}" >&2
      return 1
    fi
  done
}

function test_geoip_passes_the_container_paths_and_approved_mirrors() {

  local captured="${WORK}/geoip-args"

  # shadow geoip_paths so the wrapper's arguments can be asserted
  # shellcheck disable=SC2329  # shadowed here and invoked indirectly by geoip()
  geoip_paths() { printf '%s\n' "${@}" >"${captured}"; }
  geoip

  expect_eq '/config/GeoIP.dat' "$(sed -n '1p' "${captured}")" "the container database path must be used" || return 1
  expect_eq '/usr/share/GeoIP/GeoIP.dat' "$(sed -n '2p' "${captured}")" "the deluge lookup path must be used" || return 1
  expect_eq 'https://geo.el0.org/GeoIP.dat.gz' "$(sed -n '3p' "${captured}")" "first mirror must be the primary" || return 1
  expect_eq 'https://mailfud.org/geoip-legacy/GeoIP.dat.gz' "$(sed -n '4p' "${captured}")" "second mirror must be the fallback" || return 1
  expect_eq 'https://geoip.linuxserver.io/GeoIP.dat.gz' "$(sed -n '5p' "${captured}")" "third mirror must be the last fallback" || return 1
}

function test_paths_keeps_a_partial_database_under_the_floor_until_refreshed() {

  local dat="${WORK}/GeoIP.dat"
  local link="${WORK}/usr/share/GeoIP/GeoIP.dat"
  # 2 MiB: a plausible partial from the old image, but under GEOIP_MIN_DAT_BYTES
  head -c 2097152 /dev/zero >"${dat}"

  run_geoip_paths "${dat}" "${link}" "https://good.test/GeoIP.dat.gz"

  expect_eq '0' "${GEOIP_STATUS}" "a partial database must be replaced" || return 1
  expect_eq "$(expected_sum good)" "$(md5sum "${dat}" | cut -d' ' -f1)" "the partial database must be replaced by the download" || return 1
  expect_contains "${GEOIP_OUTPUT}" 'truncated' "the partial database must be reported as truncated" || return 1
}

function test_paths_reports_a_failed_link_when_the_database_is_up_to_date() {

  local dat="${WORK}/GeoIP.dat"
  local link="${WORK}/notadir/GeoIP.dat"
  gunzip -c "${FIXTURES}/good.dat.gz" >"${dat}"
  printf 'x' >"${WORK}/notadir"

  run_geoip_paths "${dat}" "${link}" "https://down.test/GeoIP.dat.gz"

  expect_contains "${GEOIP_OUTPUT}" 'up to date' "the up-to-date path must be the one taken" || return 1
  expect_eq '1' "${GEOIP_STATUS}" "a failed link must fail the up-to-date path too" || return 1
  expect_contains "${GEOIP_OUTPUT}" 'Unable to link' "the failed link must warn" || return 1
}

function test_refresh_reports_a_failed_decompress() {

  local bin="${WORK}/bin"
  mkdir -p "${bin}"
  printf '#!/bin/bash\nexit 1\n' >"${bin}/gunzip"
  chmod +x "${bin}/gunzip"

  PATH="${bin}:${PATH}" run_geoip_refresh "${WORK}/GeoIP.dat" "https://good.test/GeoIP.dat.gz"

  expect_eq '1' "${REFRESH_STATUS}" "a failed decompress must be reported as failure" || return 1
  expect_contains "${REFRESH_OUTPUT}" 'Unable to decompress' "the failed decompress must be reported" || return 1
}

function test_refresh_reports_a_failed_replace() {

  local bin="${WORK}/bin"
  mkdir -p "${bin}"
  printf '#!/bin/bash\nexit 1\n' >"${bin}/mv"
  chmod +x "${bin}/mv"

  PATH="${bin}:${PATH}" run_geoip_refresh "${WORK}/GeoIP.dat" "https://good.test/GeoIP.dat.gz"

  expect_eq '1' "${REFRESH_STATUS}" "a failed replace must be reported as failure" || return 1
  expect_contains "${REFRESH_OUTPUT}" 'Unable to replace' "the failed replace must be reported" || return 1
}

function test_paths_reports_no_database_when_only_a_truncated_file_survives() {

  local dat="${WORK}/GeoIP.dat"
  local link="${WORK}/usr/share/GeoIP/GeoIP.dat"
  : >"${dat}"

  run_geoip_paths "${dat}" "${link}" "https://down.test/GeoIP.dat.gz"

  expect_eq '1' "${GEOIP_STATUS}" "a total failure must report failure" || return 1
  expect_contains "${GEOIP_OUTPUT}" 'no database is available' "a truncated file is not a database to keep" || return 1
}

function test_refresh_warns_when_no_temp_directory_can_be_created() {

  local dat="${WORK}/missing-dir/GeoIP.dat"

  run_geoip_refresh "${dat}" "https://good.test/GeoIP.dat.gz"

  expect_eq '1' "${REFRESH_STATUS}" "an unusable temp location must be reported as failure" || return 1
  expect_contains "${REFRESH_OUTPUT}" 'Unable to create a temporary directory' "the cause must be stated" || return 1
}

function test_refresh_refuses_to_replace_a_non_regular_file() {

  # a directory at the database path would silently swallow the download
  mkdir -p "${WORK}/GeoIP.dat"

  run_geoip_refresh "${WORK}/GeoIP.dat" "https://good.test/GeoIP.dat.gz"

  expect_eq '1' "${REFRESH_STATUS}" "a non-regular database path must be reported as failure" || return 1
  expect_contains "${REFRESH_OUTPUT}" 'is not a regular file' "the cause must be stated" || return 1
  expect_eq 'GeoIP.dat' "$(ls -A "${WORK}")" "nothing may be written for a refused replace" || return 1
}

function test_link_warns_when_the_link_cannot_be_created() {

  local dat="${WORK}/GeoIP.dat"
  local link="${WORK}/notadir/GeoIP.dat"
  printf 'EXISTING_DB' >"${dat}"
  # a regular file where the parent directory must be: mkdir fails for root and non-root alike
  printf 'x' >"${WORK}/notadir"

  local status=0 output
  output=$(geoip_link "${dat}" "${link}" 2>&1) || status=$?

  expect_contains "${output}" '[warn]' "a failed link must warn with the project prefix" || return 1
  expect_eq '1' "${status}" "a failed link must report failure to its caller" || return 1
}

function test_paths_removes_stale_temp_directories_on_the_up_to_date_path() {

  local dat="${WORK}/GeoIP.dat"
  local link="${WORK}/usr/share/GeoIP/GeoIP.dat"
  gunzip -c "${FIXTURES}/good.dat.gz" >"${dat}"
  mkdir -p "${WORK}/.geoip-refresh.stale"
  printf 'user data' >"${WORK}/.geoip-refresh.notes"

  run_geoip_paths "${dat}" "${link}" "https://down.test/GeoIP.dat.gz"

  expect_eq '0' "${GEOIP_STATUS}" "an up-to-date database is not an error" || return 1
  if [[ -d "${WORK}/.geoip-refresh.stale" ]]; then
    echo "    a temp directory left by an interrupted run survived" >&2
    return 1
  fi
  if [[ ! -f "${WORK}/.geoip-refresh.notes" ]]; then
    echo "    the sweep deleted a user file that only shares a name prefix" >&2
    return 1
  fi
}

function test_refresh_replaces_a_dangling_symlink() {

  local dat="${WORK}/GeoIP.dat"
  ln -s "${WORK}/gone.dat" "${dat}"

  run_geoip_refresh "${dat}" "https://good.test/GeoIP.dat.gz"

  expect_eq '0' "${REFRESH_STATUS}" "a dangling symlink must not block the refresh" || return 1
  expect_eq "$(expected_sum good)" "$(md5sum "${dat}" | cut -d' ' -f1)" "the database must be downloaded over the broken link" || return 1
}

function test_link_refuses_a_directory_at_the_link_path() {

  local dat="${WORK}/GeoIP.dat"
  local link="${WORK}/usr/share/GeoIP/GeoIP.dat"
  printf 'EXISTING_DB' >"${dat}"
  mkdir -p "${link}"

  local status=0 output
  output=$(geoip_link "${dat}" "${link}" 2>&1) || status=$?

  expect_eq '1' "${status}" "a directory at the link path must be refused" || return 1
  expect_contains "${output}" 'is a directory' "the refusal must be explained" || return 1
  if [[ -e "${link}/GeoIP.dat" ]]; then
    echo "    ln buried the link inside the directory" >&2
    return 1
  fi
}

function test_refresh_leaves_no_temporary_files_behind() {

  local dat="${WORK}/GeoIP.dat"
  printf 'EXISTING_DB' >"${dat}"

  run_geoip_refresh "${dat}" "https://good.test/GeoIP.dat.gz"

  expect_eq '0' "${REFRESH_STATUS}" "the refresh must succeed" || return 1
  expect_eq 'GeoIP.dat' "$(ls -A "${WORK}")" "no partial downloads or temp files may be left next to the database" || return 1
}

function test_link_points_system_path_at_database_without_noise() {

  local dat="${WORK}/GeoIP.dat"
  local link="${WORK}/usr/share/GeoIP/GeoIP.dat"
  printf 'EXISTING_DB' >"${dat}"

  local output status=0
  output=$(geoip_link "${dat}" "${link}" 2>&1) || status=$?

  expect_eq '0' "${status}" "linking an existing database must succeed" || return 1
  expect_eq '' "${output}" "linking must not emit the misleading mkdir error" || return 1
  expect_eq "${dat}" "$(readlink "${link}")" "the system path must point at the database" || return 1
}

function test_link_replaces_existing_regular_file() {

  local dat="${WORK}/GeoIP.dat"
  local link="${WORK}/usr/share/GeoIP/GeoIP.dat"
  printf 'EXISTING_DB' >"${dat}"
  mkdir -p "$(dirname "${link}")"
  printf 'PACKAGED_DB' >"${link}"

  local status=0
  geoip_link "${dat}" "${link}" >/dev/null 2>&1 || status=$?

  expect_eq '0' "${status}" "linking over a packaged database must succeed" || return 1
  expect_eq "${dat}" "$(readlink "${link}")" "the packaged file must be replaced by the link" || return 1
}

function test_link_is_skipped_when_no_database_exists() {

  local link="${WORK}/usr/share/GeoIP/GeoIP.dat"

  local status=0
  geoip_link "${WORK}/does-not-exist.dat" "${link}" >/dev/null 2>&1 || status=$?

  expect_eq '0' "${status}" "a missing database is not an error" || return 1
  if [[ -e "${link}" || -L "${link}" ]]; then
    echo "    a dangling link must not be created: ${link}" >&2
    return 1
  fi
}

function expected_sum() {
  gunzip -c "${FIXTURES}/${1}.dat.gz" | md5sum | cut -d' ' -f1
}

function build_fixtures() {

  # ~4MiB of decompressed data, above the database size floor (real payloads are ~3.5MiB)
  head -c 4194304 /dev/zero | tr '\0' 'x' | gzip -c >"${FIXTURES}/good.dat.gz"
  printf 'not a database' | gzip -c >"${FIXTURES}/tiny.dat.gz"
}

function build_stub_curl() {

  cat <<'STUB' >"${STUBBIN}/rcurl.sh"
#!/bin/bash
printf '%s ' "${@}" >> "${RCURL_ARGS_LOG}"
out=''
url=''
while [[ $# -gt 0 ]]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    *) url="$1"; shift ;;
  esac
done
case "${url}" in
  *down.test*)  exit 7 ;;
  *plain.test*) printf 'this is not gzip\n' > "${out}" ;;
  *tiny.test*)  cp "${FIXTURES}/tiny.dat.gz" "${out}" ;;
  *good.test*)  cp "${FIXTURES}/good.dat.gz" "${out}" ;;
  *) echo "stub rcurl: unexpected url '${url}'" >&2; exit 1 ;;
esac
STUB
  chmod +x "${STUBBIN}/rcurl.sh"
}

function load_subject() {

  # start.sh ends with an unguarded `main` call; drop it, and refuse to source a file
  # that still calls main (which would start deluged and write to /config)
  if ! grep -q '^main' "${START_SH}"; then
    echo "no bare 'main' invocation found in ${START_SH}; update load_subject" >&2
    exit 1
  fi
  sed '/^main/d' "${START_SH}" >"${STUBBIN}/start-under-test.sh"
  if grep -q '^main' "${STUBBIN}/start-under-test.sh"; then
    echo "failed to strip the 'main' invocation from ${START_SH}; refusing to source it" >&2
    exit 1
  fi
  # start.sh sources this from PATH at the top level
  : >"${STUBBIN}/waitproc.sh"
  # shellcheck source=/dev/null
  source "${STUBBIN}/start-under-test.sh"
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

STUBBIN=$(mktemp -d)
FIXTURES=$(mktemp -d)
RCURL_ARGS_LOG="${FIXTURES}/rcurl-args.log"
WORK=''
export STUBBIN FIXTURES WORK RCURL_ARGS_LOG
trap 'rm -rf "${STUBBIN}" "${FIXTURES}" ${WORK:+"${WORK}"}' EXIT

build_fixtures
build_stub_curl
export PATH="${STUBBIN}:${PATH}"
load_subject
run_suite
