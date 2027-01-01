#!/bin/bash

# Tests for run/nobody/webui_autoconnect.py.
#
# usage: bash tests/webui-autoconnect-test.sh [test_name]

set -euo pipefail

# match build/deluge.conf: the container runs start.sh with umask 000
umask 000

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly ROOT
readonly HELPER="${ROOT}/run/nobody/webui_autoconnect.py"
readonly START_SH="${ROOT}/run/nobody/start.sh"

readonly AUTH_PASSWORD='p4ssw0rd-from-auth-file'
readonly HOST_ID='aaaabbbbccccddddeeeeffff00001111'
readonly REMOTE_ID='11112222333344445555666677778888'

# two fixtures assert on permission failures, which root ignores
if [[ "${EUID}" -eq 0 ]]; then
  echo "run this suite as a non-root user; root bypasses the permission fixtures" >&2
  exit 1
fi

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

# run_helper [env_value] - no argument unsets ENABLE_WEBUI_AUTOCONNECT
function run_helper() {
  local out status=0
  if (($#)); then
    out=$(ENABLE_WEBUI_AUTOCONNECT="${1}" python3 "${HELPER}" --config-dir "${WORK}" 2>&1) || status=$?
  else
    out=$(env -u ENABLE_WEBUI_AUTOCONNECT python3 "${HELPER}" --config-dir "${WORK}" 2>&1) || status=$?
  fi
  HELPER_OUTPUT="${out}"
  HELPER_STATUS="${status}"
  export HELPER_OUTPUT HELPER_STATUS
}

function write_auth() { printf 'localclient:%s:10\n' "${AUTH_PASSWORD}" >"${WORK}/auth"; }

function test_created_files_match_deluges_mode() {
  write_auth
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a first run must succeed" || return 1
  expect_eq '600' "$(stat -c %a "${WORK}/hostlist.conf")" \
    "a created hostlist must be 0600, as deluge's own save produces" || return 1
  expect_eq '600' "$(stat -c %a "${WORK}/web.conf")" \
    "a created web.conf must be 0600" || return 1
}

function test_uppercase_no_also_disables() {
  write_auth
  run_helper NO
  expect_eq '0' "${HELPER_STATUS}" "an uppercase NO must not fail the container" || return 1
  expect_contains "${HELPER_OUTPUT}" 'disabled' "the documented case-insensitive opt-out must work" || return 1
  expect_eq '0' "$(find "${WORK}" -type f ! -name auth | wc -l)" \
    "an uppercase NO must create no config files" || return 1
}

function test_empty_env_value_enables_autoconnect() {
  write_auth
  run_helper ''
  expect_eq '0' "${HELPER_STATUS}" "an empty env value must not fail the container" || return 1
  expect_eq '1' "$(grep -c '127.0.0.1' "${WORK}/hostlist.conf" 2>/dev/null || true)" \
    "an empty env value means enabled" || return 1
  expect_eq '0' "$(grep -c 'Unrecognised' <<<"${HELPER_OUTPUT}" || true)" \
    "an empty env value must not warn" || return 1
}

function test_ipv6_loopback_entry_is_recognised() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"::1\", 58846, \"localclient\", \"stale-pw\"]"
  run_helper
  expect_eq '1' "$(grep -c '::1' "${WORK}/hostlist.conf")" "the ipv6 loopback entry must survive" || return 1
  expect_eq '0' "$(grep -c '127.0.0.1' "${WORK}/hostlist.conf" || true)" \
    "an ipv6 loopback entry must not be treated as missing" || return 1
  expect_contains "$(cat "${WORK}/web.conf")" "\"default_daemon\": \"${HOST_ID}\"" \
    "the ipv6 loopback entry must become the default daemon" || return 1
}

function test_leftover_temp_files_are_swept() {
  write_auth
  printf 'secret copy' >"${WORK}/.webui-autoconnect-killed01"
  printf 'user file' >"${WORK}/.keep-me"
  run_helper
  expect_eq '0' "$(find "${WORK}" -maxdepth 1 -name '.webui-autoconnect-*' | wc -l)" \
    "a leftover temp file from a killed run must be swept" || return 1
  expect_eq '1' "$(grep -c 'user file' "${WORK}/.keep-me")" \
    "the sweep must not touch files outside our prefix" || return 1
}

function test_unexpected_arguments_still_exit_zero() {
  write_auth
  HELPER_STATUS=0
  HELPER_OUTPUT=$(python3 "${HELPER}" --not-an-option 2>&1) || HELPER_STATUS=$?
  expect_eq '0' "${HELPER_STATUS}" "argv misuse must not break the exit-0 contract" || return 1
  expect_contains "${HELPER_OUTPUT}" '[warn]' "argv misuse must warn" || return 1
}

function test_missing_auth_warns_and_writes_nothing() {
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a missing auth file must not fail the container" || return 1
  expect_contains "${HELPER_OUTPUT}" '[warn]' "a missing auth file must warn" || return 1
  expect_eq '0' "$(find "${WORK}" -type f | wc -l)" "nothing may be written without auth" || return 1
}

function test_auth_without_localclient_line_warns_and_writes_nothing() {
  printf 'other:secret:10\n' >"${WORK}/auth"
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "an auth file without localclient must not fail" || return 1
  expect_contains "${HELPER_OUTPUT}" '[warn]' "an auth file without localclient must warn" || return 1
  expect_eq '0' "$(find "${WORK}" -type f ! -name auth | wc -l)" \
    "nothing may be written without a localclient line" || return 1
}

function test_auth_comment_and_blank_lines_are_skipped() {
  printf '# deluge auth file\n\nlocalclient:%s:10\n' "${AUTH_PASSWORD}" >"${WORK}/auth"
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a commented auth file must still work" || return 1
  expect_eq '1' "$(grep -c "$AUTH_PASSWORD" "${WORK}/hostlist.conf")" \
    "the localclient line after the comment header must be used" || return 1
}

function test_password_is_never_printed() {
  write_auth
  run_helper
  expect_eq '0' "$(grep -c "$AUTH_PASSWORD" <<<"${HELPER_OUTPUT}" || true)" \
    "the localclient password must never reach the log" || return 1
}

function test_env_no_writes_nothing() {
  write_auth
  run_helper no
  expect_eq '0' "${HELPER_STATUS}" "a disabled run must not fail" || return 1
  expect_contains "${HELPER_OUTPUT}" 'disabled' "the disabled state must be logged" || return 1
  expect_eq '0' "$(find "${WORK}" -type f ! -name auth | wc -l)" \
    "a disabled run must create no config files" || return 1
}

function test_unrecognised_env_value_warns_and_proceeds() {
  write_auth
  run_helper maybe
  expect_eq '0' "${HELPER_STATUS}" "an unrecognised value must not fail the container" || return 1
  expect_contains "${HELPER_OUTPUT}" "Unrecognised ENABLE_WEBUI_AUTOCONNECT value 'maybe'" \
    "a typo must be reported" || return 1
}

function test_missing_config_dir_warns_and_exits_zero() {
  WORK="${WORK}/absent"
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a missing config dir must not fail the container" || return 1
  expect_contains "${HELPER_OUTPUT}" '[warn]' "a missing config dir must warn" || return 1
  expect_eq '0' "$(find "${WORK}" -type f 2>/dev/null | wc -l)" "nothing may be created" || return 1
}

function write_hostlist() {
  printf '%s\n' '{"file": 3, "format": 1}' "{\"hosts\": [${1}]}" >"${WORK}/hostlist.conf"
}

function test_loopback_entry_is_appended_to_a_remote_only_hostlist() {
  write_auth
  write_hostlist "[\"${REMOTE_ID}\", \"10.0.0.5\", 58846, \"localclient\", \"remote-pw\"]"
  run_helper
  expect_eq '1' "$(grep -c '127.0.0.1' "${WORK}/hostlist.conf")" "a loopback entry must be added" || return 1
  expect_eq '1' "$(grep -c "${REMOTE_ID}" "${WORK}/hostlist.conf")" "the remote entry must survive" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Added loopback daemon entry' "the addition must be logged" || return 1
}

function test_stale_localclient_password_is_resynced() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  run_helper
  expect_eq '0' "$(grep -c 'stale-pw' "${WORK}/hostlist.conf" || true)" "the stale password must be gone" || return 1
  expect_eq '1' "$(grep -c "$AUTH_PASSWORD" "${WORK}/hostlist.conf")" "the auth password must be written" || return 1
  expect_eq '1' "$(grep -c "${HOST_ID}" "${WORK}/hostlist.conf")" "the host id must not change" || return 1
  expect_eq '1' "$(grep -c '"file": 3' "${WORK}/hostlist.conf")" \
    "a rewritten hostlist must keep the version header" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Updated loopback daemon credentials' "the resync must be logged" || return 1
}

function test_non_localclient_loopback_account_is_left_alone() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"admin\", \"admin-pw\"]"
  local before
  before=$(md5sum "${WORK}/hostlist.conf" | cut -d' ' -f1)
  run_helper
  expect_eq "${before}" "$(md5sum "${WORK}/hostlist.conf" | cut -d' ' -f1)" \
    "a renamed account must not be rewritten" || return 1
  expect_contains "${HELPER_OUTPUT}" "Loopback daemon entry uses account 'admin'" \
    "the skipped account must be reported" || return 1
}

function test_multi_host_hostlist_uses_loopback() {
  write_auth
  local remote loopback
  remote="[\"${REMOTE_ID}\", \"10.0.0.5\", 58846, \"localclient\", \"remote-pw\"]"
  loopback="[\"${HOST_ID}\", \"localhost\", 58846, \"localclient\", \"old-pw\"]"
  write_hostlist "${remote}, ${loopback}"
  run_helper
  expect_eq '2' "$(grep -c '10.0.0.5\|localhost' "${WORK}/hostlist.conf")" "both entries must remain" || return 1
  expect_contains "${HELPER_OUTPUT}" "${HOST_ID}" "the loopback entry's id must be the one reported" || return 1
}

function test_hostlist_with_dict_entries_is_left_alone() {
  write_auth
  printf '%s\n' '{"file": 3, "format": 1}' \
    '{"hosts": [{"id": "x", "host": "127.0.0.1", "port": 58846, "username": "localclient", "password": "p"}]}' \
    >"${WORK}/hostlist.conf"
  local before
  before=$(md5sum "${WORK}/hostlist.conf" | cut -d' ' -f1)
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "an unknown hostlist shape must not fail the container" || return 1
  expect_eq "${before}" "$(md5sum "${WORK}/hostlist.conf" | cut -d' ' -f1)" \
    "an unknown hostlist shape must not be rewritten" || return 1
}

function test_hostlist_without_hosts_list_is_left_alone() {
  write_auth
  printf '%s\n' '{"file": 3, "format": 1}' '{"not_hosts": []}' >"${WORK}/hostlist.conf"
  local before
  before=$(md5sum "${WORK}/hostlist.conf" | cut -d' ' -f1)
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a hostlist without hosts must not fail the container" || return 1
  expect_eq "${before}" "$(md5sum "${WORK}/hostlist.conf" | cut -d' ' -f1)" \
    "a hostlist without hosts must not be rewritten" || return 1
  expect_contains "${HELPER_OUTPUT}" 'no hosts list' "the cause must be reported" || return 1
}

function test_malformed_hostlist_writes_nothing() {
  write_auth
  printf '{"file": 3, "format": 1}\nnot json at all\n' >"${WORK}/hostlist.conf"
  local before
  before=$(md5sum "${WORK}/hostlist.conf" | cut -d' ' -f1)
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a malformed hostlist must not fail the container" || return 1
  expect_eq "${before}" "$(md5sum "${WORK}/hostlist.conf" | cut -d' ' -f1)" \
    "a malformed hostlist must not be rewritten" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Unable to parse hostlist.conf (' \
    "the parse failure must be reported with its cause" || return 1
}

function test_read_only_config_dir_warns_and_exits_zero() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  chmod 555 "${WORK}"
  run_helper
  chmod 755 "${WORK}"
  expect_eq '0' "${HELPER_STATUS}" "a read-only config dir must not fail the container" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Unable to write' "the write failure must be named" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Permission denied' "the write failure must carry its cause" || return 1
}

function test_missing_web_conf_is_created_with_the_loopback_id() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "creating web.conf must succeed" || return 1
  expect_contains "$(cat "${WORK}/web.conf")" '"file": 2' "the file must be version 2" || return 1
  expect_contains "$(cat "${WORK}/web.conf")" "\"default_daemon\": \"${HOST_ID}\"" \
    "the default daemon must be the loopback host id" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Created web.conf' "the creation must be logged" || return 1
}

function write_web_conf() {
  printf '%s\n' '{"file": 2, "format": 1}' \
    "{\"default_daemon\": \"${1}\", \"port\": 9000, \"pwd_sha1\": \"deadbeef\"}" >"${WORK}/web.conf"
}

function test_empty_default_daemon_is_filled() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  write_web_conf ''
  run_helper
  expect_contains "$(cat "${WORK}/web.conf")" "\"default_daemon\": \"${HOST_ID}\"" \
    "an empty default daemon must be filled with the loopback id" || return 1
  expect_contains "$(cat "${WORK}/web.conf")" '"port": 9000' \
    "filling the default daemon must keep the user's other keys" || return 1
  expect_contains "$(cat "${WORK}/web.conf")" '"pwd_sha1": "deadbeef"' \
    "filling the default daemon must not reset the web password" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Set default daemon' "the fill must be logged" || return 1
}

function test_valid_default_daemon_is_untouched() {
  write_auth
  local remote loopback
  loopback="[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  remote="[\"${REMOTE_ID}\", \"10.0.0.5\", 58846, \"localclient\", \"remote-pw\"]"
  write_hostlist "${loopback}, ${remote}"
  write_web_conf "${REMOTE_ID}"
  local before_md5 before_mtime
  before_md5=$(md5sum "${WORK}/web.conf" | cut -d' ' -f1)
  before_mtime=$(stat -c %Y "${WORK}/web.conf")
  run_helper
  expect_eq "${before_md5}" "$(md5sum "${WORK}/web.conf" | cut -d' ' -f1)" \
    "a user's remote default daemon must not be rewritten" || return 1
  expect_eq "${before_mtime}" "$(stat -c %Y "${WORK}/web.conf")" \
    "an untouched web.conf must keep its mtime" || return 1
}

function test_orphaned_default_daemon_is_repointed() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  write_web_conf 'ffffffffffffffffffffffffffffffff'
  run_helper
  expect_contains "$(cat "${WORK}/web.conf")" "\"default_daemon\": \"${HOST_ID}\"" \
    "an orphaned id must be repointed at the loopback entry" || return 1
  expect_contains "$(cat "${WORK}/web.conf")" '"port": 9000' \
    "repointing must keep the user's other keys" || return 1
  expect_contains "$(cat "${WORK}/web.conf")" '"pwd_sha1": "deadbeef"' \
    "repointing must not reset the web password" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Repointed orphaned default daemon' "the repoint must be logged" || return 1
}

function test_malformed_web_conf_is_left_alone_but_hostlist_is_repaired() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  printf 'not json at all\n' >"${WORK}/web.conf"
  local before
  before=$(md5sum "${WORK}/web.conf" | cut -d' ' -f1)
  run_helper
  expect_eq "${before}" "$(md5sum "${WORK}/web.conf" | cut -d' ' -f1)" \
    "a malformed web.conf must be left alone" || return 1
  expect_eq '1' "$(grep -c "$AUTH_PASSWORD" "${WORK}/hostlist.conf")" \
    "the hostlist work must still happen" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Unable to parse web.conf' "the parse failure must be reported" || return 1
}

function test_unreadable_web_conf_is_left_alone() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  printf '%s\n' '{"file": 2, "format": 1}' '{"default_daemon": ""}' >"${WORK}/web.conf"
  chmod 000 "${WORK}/web.conf"
  local before_mtime
  before_mtime=$(stat -c %Y "${WORK}/web.conf")
  run_helper
  chmod 644 "${WORK}/web.conf"
  expect_eq '0' "${HELPER_STATUS}" "an unreadable web.conf must not fail the container" || return 1
  expect_eq "${before_mtime}" "$(stat -c %Y "${WORK}/web.conf")" \
    "an unreadable web.conf must be left alone" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Unable to parse web.conf' "the unreadable file must be reported" || return 1
  expect_eq '1' "$(grep -c "$AUTH_PASSWORD" "${WORK}/hostlist.conf")" \
    "the hostlist work must still happen" || return 1
}

function test_trailing_garbage_after_the_config_is_tolerated() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  printf '%s\n' '{"file": 2, "format": 1}' '{"default_daemon": ""}' 'trailing junk {{{' >"${WORK}/web.conf"
  run_helper
  expect_contains "$(cat "${WORK}/web.conf")" "\"default_daemon\": \"${HOST_ID}\"" \
    "a working config with trailing junk must still be repaired" || return 1
}

function test_single_object_config_is_treated_as_the_config() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  printf '%s\n' "{\"default_daemon\": \"\"}" >"${WORK}/web.conf"
  run_helper
  expect_contains "$(cat "${WORK}/web.conf")" "\"default_daemon\": \"${HOST_ID}\"" \
    "a config file without the version object must still be repaired" || return 1
}

function test_fresh_config_lands_with_a_complete_daemon_link() {
  write_auth
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a first run must succeed" || return 1
  expect_eq '1' "$(grep -c "\"$AUTH_PASSWORD\"" "${WORK}/hostlist.conf")" \
    "the loopback entry must carry the localclient password from auth" || return 1
  expect_contains "$(cat "${WORK}/hostlist.conf")" '"file": 3' "the file must be version 3" || return 1
  expect_contains "$(cat "${WORK}/hostlist.conf")" '"format": 1' "the file must be format 1" || return 1
  expect_contains "$(cat "${WORK}/hostlist.conf")" '"hosts": [' \
    "hosts must be written as a list of 5-field lists" || return 1
  expect_eq '1' "$(grep -c '127.0.0.1' "${WORK}/hostlist.conf")" "the entry must be the loopback" || return 1
  expect_eq '1' "$(grep -c '58846' "${WORK}/hostlist.conf")" "the entry must use the daemon port" || return 1
  expect_eq '1' "$(grep -cE '[0-9a-f]{32}' "${WORK}/hostlist.conf")" \
    "exactly one 32-character host id must be generated" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Created hostlist.conf' "the creation must be logged" || return 1
  local id
  id=$(grep -oE '[0-9a-f]{32}' "${WORK}/hostlist.conf" | head -1)
  expect_contains "$(cat "${WORK}/web.conf")" "\"default_daemon\": \"${id}\"" \
    "web.conf must point at the id just created" || return 1
}

function test_second_run_on_an_unchanged_config_writes_nothing() {
  write_auth
  run_helper
  local hostlist_mtime web_md5 web_mtime
  hostlist_mtime=$(stat -c %Y "${WORK}/hostlist.conf")
  web_md5=$(md5sum "${WORK}/web.conf" | cut -d' ' -f1)
  web_mtime=$(stat -c %Y "${WORK}/web.conf")
  sleep 1
  run_helper
  expect_eq "${hostlist_mtime}" "$(stat -c %Y "${WORK}/hostlist.conf")" \
    "a settled hostlist must not be rewritten" || return 1
  expect_eq "${web_mtime}" "$(stat -c %Y "${WORK}/web.conf")" \
    "a settled web.conf must not be rewritten" || return 1
  expect_eq "${web_md5}" "$(md5sum "${WORK}/web.conf" | cut -d' ' -f1)" \
    "a settled web.conf must keep its content" || return 1
}

function test_symlinked_configs_are_written_through() {
  write_auth
  mkdir -p "${WORK}/real"
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  mv "${WORK}/hostlist.conf" "${WORK}/real/hostlist.conf"
  ln -s "${WORK}/real/hostlist.conf" "${WORK}/hostlist.conf"
  ln -s "${WORK}/real/web.conf" "${WORK}/web.conf"
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a symlinked config must not fail the container" || return 1
  [[ -L "${WORK}/hostlist.conf" ]] || {
    echo "    hostlist symlink was replaced" >&2
    return 1
  }
  [[ -L "${WORK}/web.conf" ]] || {
    echo "    web.conf symlink was replaced" >&2
    return 1
  }
  expect_contains "$(cat "${WORK}/real/web.conf")" "\"default_daemon\": \"${HOST_ID}\"" \
    "the write must land on the symlink target" || return 1
}

function test_dangling_symlinks_are_written_through() {
  write_auth
  mkdir -p "${WORK}/real"
  ln -s "${WORK}/real/hostlist.conf" "${WORK}/hostlist.conf"
  ln -s "${WORK}/real/web.conf" "${WORK}/web.conf"
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a dangling symlink must not fail the container" || return 1
  expect_eq '1' "$(grep -c '127.0.0.1' "${WORK}/real/hostlist.conf")" \
    "the hostlist must be created at the symlink target" || return 1
  expect_eq '1' "$(grep -c 'default_daemon' "${WORK}/real/web.conf")" \
    "web.conf must be created at the symlink target" || return 1
}

function test_start_sh_calls_helper_between_deluged_and_web_ui() {
  local body line_deluged line_helper line_web
  body=$(sed -n '/^function main() {/,/^}/p' "${START_SH}")
  line_deluged=$(grep -n '^  deluged$' <<<"${body}" | cut -d: -f1)
  line_helper=$(grep -n '^  webui_autoconnect$' <<<"${body}" | cut -d: -f1)
  line_web=$(grep -n '^  portset\.sh ' <<<"${body}" | cut -d: -f1)
  # expect_contains matches its needle literally, so the digit check needs grep
  expect_eq '1' "$(grep -cE '^[0-9]+$' <<<"${line_deluged:-none}")" "main must still call deluged" || return 1
  expect_eq '1' "$(grep -cE '^[0-9]+$' <<<"${line_helper:-none}")" "main must call webui_autoconnect" || return 1
  expect_eq '1' "$(grep -cE '^[0-9]+$' <<<"${line_web:-none}")" "main must still start the web UI" || return 1
  if ! ((line_deluged < line_helper && line_helper < line_web)); then
    echo "    order must be deluged < webui_autoconnect < portset.sh" >&2
    echo "    got ${line_deluged}/${line_helper}/${line_web}" >&2
    return 1
  fi
}

function test_start_sh_warns_when_the_helper_fails() {
  local fn
  fn=$(sed -n '/^function webui_autoconnect() {/,/^}/p' "${START_SH}")
  expect_contains "${fn}" 'python3 /home/nobody/webui_autoconnect.py' "the helper must be invoked" || return 1
  expect_contains "${fn}" 'if ! python3' "the call must be guarded" || return 1
  expect_contains "${fn}" '[warn]' "a failed call must warn" || return 1
}

function test_dockerfile_ships_the_python_helper() {
  expect_eq '1' "$(grep -c '^ADD run/nobody/\*\.sh run/nobody/\*\.py /home/nobody/$' "${ROOT}/Dockerfile")" \
    "the runtime ADD must copy *.py into /home/nobody" || return 1
}

function test_readme_documents_the_env_var() {
  expect_eq '1' "$(grep -c -- '-e ENABLE_WEBUI_AUTOCONNECT=<yes|no>' "${ROOT}/README.md")" \
    "the usage block must list the env var" || return 1
  expect_eq '1' "$(grep -c "ENABLE_WEBUI_AUTOCONNECT\` when set to \`no\`" "${ROOT}/README.md")" \
    "Notes must explain the opt-out" || return 1
}

function test_empty_config_files_are_treated_as_absent() {
  write_auth
  : >"${WORK}/hostlist.conf"
  : >"${WORK}/web.conf"
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "an empty config file must not fail the container" || return 1
  expect_eq '1' "$(grep -c '127.0.0.1' "${WORK}/hostlist.conf" 2>/dev/null || true)" \
    "an empty hostlist must be treated as absent and repaired" || return 1
  expect_contains "$(cat "${WORK}/web.conf")" '"default_daemon"' \
    "an empty web.conf must be treated as absent and created" || return 1
}

function test_remote_default_survives_a_loopback_append() {
  write_auth
  write_hostlist "[\"${REMOTE_ID}\", \"10.0.0.5\", 58846, \"localclient\", \"remote-pw\"]"
  write_web_conf "${REMOTE_ID}"
  local before
  before=$(md5sum "${WORK}/web.conf" | cut -d' ' -f1)
  run_helper
  expect_eq '1' "$(grep -c '127.0.0.1' "${WORK}/hostlist.conf")" "a loopback entry must be appended" || return 1
  expect_eq "${before}" "$(md5sum "${WORK}/web.conf" | cut -d' ' -f1)" \
    "appending a loopback entry must not overwrite a valid remote default daemon" || return 1
}

function test_truncated_second_object_is_left_alone() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  printf '%s\n' '{"file": 2, "format": 1}' '{"default_daemon": "", "pwd_sha1": "deadbeef"' >"${WORK}/web.conf"
  local before
  before=$(md5sum "${WORK}/web.conf" | cut -d' ' -f1)
  run_helper
  expect_eq "${before}" "$(md5sum "${WORK}/web.conf" | cut -d' ' -f1)" \
    "a half-written web.conf must be left alone, not rewritten from its version header" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Unable to parse web.conf' "the corrupt config must be reported" || return 1
}

function test_version_only_web_conf_is_treated_as_absent() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  printf '%s\n' '{"file": 2, "format": 1}' >"${WORK}/web.conf"
  run_helper
  expect_contains "$(cat "${WORK}/web.conf")" "\"default_daemon\": \"${HOST_ID}\"" \
    "a version-only web.conf must be rewritten with a default daemon" || return 1
  expect_eq '1' "$(grep -c '"file": 2' "${WORK}/web.conf")" \
    "the version header must not be promoted into the config body" || return 1
}

function test_sweep_reaches_a_symlink_target_directory() {
  write_auth
  mkdir -p "${WORK}/real"
  ln -s "${WORK}/real/hostlist.conf" "${WORK}/hostlist.conf"
  printf 'secret copy' >"${WORK}/real/.webui-autoconnect-killed02"
  run_helper
  expect_eq '0' "$(find "${WORK}/real" -maxdepth 1 -name '.webui-autoconnect-*' | wc -l)" \
    "the sweep must cover the directory a symlinked config is written into" || return 1
}

function test_disabled_run_still_sweeps_leftovers() {
  write_auth
  printf 'secret copy' >"${WORK}/.webui-autoconnect-killed03"
  run_helper no
  expect_eq '0' "$(find "${WORK}" -maxdepth 1 -name '.webui-autoconnect-*' | wc -l)" \
    "an opt-out must still clear our own leftover temp files" || return 1
  expect_eq '0' "$(find "${WORK}" -type f ! -name auth | wc -l)" \
    "an opt-out must still write no config files" || return 1
}

function test_duplicate_localclient_lines_use_the_last() {
  printf 'localclient:first-pw:10\nlocalclient:%s:10\n' "${AUTH_PASSWORD}" >"${WORK}/auth"
  run_helper
  expect_eq '1' "$(grep -c "$AUTH_PASSWORD" "${WORK}/hostlist.conf")" \
    "the last localclient line is the account deluge runs with" || return 1
  expect_eq '0' "$(grep -c 'first-pw' "${WORK}/hostlist.conf" || true)" \
    "the superseded localclient password must not be used" || return 1
}

function test_truncated_object_at_end_of_file_is_left_alone() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  printf '%s\n' '{"file": 2, "format": 1}' '{' >"${WORK}/web.conf"
  local before
  before=$(md5sum "${WORK}/web.conf" | cut -d' ' -f1)
  run_helper
  expect_eq "${before}" "$(md5sum "${WORK}/web.conf" | cut -d' ' -f1)" \
    "a header followed by an unterminated object must not be rewritten as fresh" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Unable to parse web.conf' "the corrupt config must be reported" || return 1
}

function test_whitespace_only_config_is_treated_as_absent() {
  write_auth
  printf '   \n\t\n' >"${WORK}/hostlist.conf"
  run_helper
  expect_eq '1' "$(grep -c '127.0.0.1' "${WORK}/hostlist.conf")" \
    "a whitespace-only hostlist must be provisioned, not skipped" || return 1
}

function test_header_only_hostlist_is_treated_as_absent() {
  write_auth
  printf '%s\n' '{"file": 3, "format": 1}' >"${WORK}/hostlist.conf"
  run_helper
  expect_eq '1' "$(grep -c '127.0.0.1' "${WORK}/hostlist.conf")" \
    "a version-only hostlist must be provisioned, not skipped" || return 1
}

function test_non_utf8_config_is_reported_as_a_parse_failure() {
  write_auth
  printf '\xff\xfe{' >"${WORK}/hostlist.conf"
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a non-utf8 config must not fail the container" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Unable to parse hostlist.conf (' \
    "a non-utf8 config must be reported as that file's parse failure" || return 1
}

function test_excess_auth_fields_are_skipped_like_deluge_does() {
  printf 'localclient:%s:10:extra\n' "${AUTH_PASSWORD}" >"${WORK}/auth"
  run_helper
  expect_eq '0' "$(find "${WORK}" -type f ! -name auth | wc -l)" \
    "a malformed auth line must be skipped, leaving nothing to sync" || return 1
  expect_contains "${HELPER_OUTPUT}" '[warn]' "a skipped auth line must warn" || return 1
}

function test_non_string_host_id_is_reported_as_a_parse_failure() {
  write_auth
  printf '%s\n' '{"file": 3, "format": 1}' \
    '{"hosts": [["ok-id", "10.0.0.5", 58846, "localclient", "x"], [["bad"], "127.0.0.1", 58846, "localclient", "x"]]}' \
    >"${WORK}/hostlist.conf"
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a non-string host id must not fail the container" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Unable to parse hostlist.conf (' \
    "a non-string host id must be reported as a hostlist parse failure" || return 1
  expect_eq '0' "$(grep -c 'unhashable' <<<"${HELPER_OUTPUT}" || true)" \
    "the failure must not surface as an internal TypeError" || return 1
}

function test_two_field_auth_line_is_accepted() {
  printf 'localclient:%s\n' "${AUTH_PASSWORD}" >"${WORK}/auth"
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a two-field auth line must not fail the container" || return 1
  expect_eq '1' "$(grep -c "$AUTH_PASSWORD" "${WORK}/hostlist.conf")" \
    "a two-field localclient line is accepted, as deluge's AuthManager does" || return 1
}

function test_non_utf8_auth_is_reported_as_unreadable() {
  printf '\xff\xfe{' >"${WORK}/auth"
  run_helper
  expect_eq '0' "${HELPER_STATUS}" "a non-utf8 auth file must not fail the container" || return 1
  expect_contains "${HELPER_OUTPUT}" 'Unable to read the localclient password' \
    "a non-utf8 auth file must be reported as unreadable" || return 1
  expect_eq '0' "$(find "${WORK}" -type f ! -name auth | wc -l)" "nothing may be written" || return 1
}

function test_loopback_credentials_are_not_written_to_another_port() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 59999, \"localclient\", \"other-daemon-pw\"]"
  run_helper
  expect_eq '1' "$(grep -c 'other-daemon-pw' "${WORK}/hostlist.conf")" \
    "a loopback entry naming another daemon's port must keep its credentials" || return 1
  expect_contains "${HELPER_OUTPUT}" 'not 58846' "the skipped entry must be named in the log" || return 1
}

function test_rewritten_hostlist_is_private_but_web_conf_keeps_its_mode() {
  write_auth
  write_hostlist "[\"${HOST_ID}\", \"127.0.0.1\", 58846, \"localclient\", \"stale-pw\"]"
  write_web_conf ''
  chmod 640 "${WORK}/hostlist.conf" "${WORK}/web.conf"
  run_helper
  expect_eq '600' "$(stat -c %a "${WORK}/hostlist.conf")" \
    "the file carrying the daemon password must be 0600 after a rewrite" || return 1
  expect_eq '640' "$(stat -c %a "${WORK}/web.conf")" "web.conf must keep the mode the user set" || return 1
}

function test_gitignore_ignores_python_caches() {
  if [[ ! -f "${ROOT}/.gitignore" ]]; then
    echo "    the repository must have a .gitignore" >&2
    return 1
  fi
  if ! git -C "${ROOT}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "    (not a git checkout; skipping ignore check)"
    return 0
  fi
  local path
  for path in run/nobody/__pycache__/example.pyc .mypy_cache/example .ruff_cache/example .pytest_cache/example .coverage progress.md; do
    if ! git -C "${ROOT}" -c core.excludesfile=/dev/null check-ignore -q "${path}"; then
      echo "    the repo .gitignore must ignore ${path}" >&2
      return 1
    fi
  done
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
