#!/usr/bin/dumb-init /bin/bash
# shellcheck shell=bash

# source in script to wait for child processes to exit
# shellcheck source=/dev/null  # waitproc.sh ships in the base image, not in this repo
source waitproc.sh

# both mirrors serve ~3.5MiB, so anything under 3MiB is a partial download rather than a
# database; a partial above the floor (left by an image from before this fix) is only replaced
# once it is a week old, because a size gate alone cannot tell it from a complete database
readonly GEOIP_MIN_DAT_BYTES=$((3 * 1024 * 1024))

function geoip() {

  # mirrors serving the legacy MaxMind GeoIP.dat, tried in order
  local geoip_urls=(
    "https://geo.el0.org/GeoIP.dat.gz"
    "https://mailfud.org/geoip-legacy/GeoIP.dat.gz"
    "https://geoip.linuxserver.io/GeoIP.dat.gz"
  )

  geoip_paths '/config/GeoIP.dat' '/usr/share/GeoIP/GeoIP.dat' "${geoip_urls[@]}"

}

function geoip_paths() {

  local dat_path="${1}"
  local link_path="${2}"
  shift 2
  local urls=("${@}")

  local current_time
  local dat_size=0
  local modification_time=0
  local refresh_status=0
  local week_seconds

  current_time=$(date +%s)
  week_seconds=$((7 * 24 * 60 * 60))

  # a killed container can leave a temp directory behind; only our own template is touched
  for stale in "$(dirname "${dat_path}")"/.geoip-refresh.*; do
    if [[ -d "${stale}" ]]; then
      rm -rf "${stale}"
    fi
  done

  if [[ -f "${dat_path}" ]]; then
    modification_time=$(stat -c %Y "${dat_path}")
    dat_size=$(stat -c %s "${dat_path}")
  fi

  if ((dat_size < GEOIP_MIN_DAT_BYTES)); then
    # a truncated or empty file can still carry a fresh mtime, so size wins over age
    if [[ -f "${dat_path}" ]]; then
      echo "[info] Found truncated GeoIP.dat...updating"
    elif [[ -e "${dat_path}" ]]; then
      echo "[info] GeoIP.dat is not a regular file...updating"
    else
      echo "[info] No GeoIP.dat found...updating"
    fi
  elif (((current_time - modification_time) > week_seconds)); then
    echo "[info] Found outdated GeoIP.dat...updating"
  else
    echo "[info] GeoIP.dat is up to date (downloaded in the last week)"
    geoip_link "${dat_path}" "${link_path}" || refresh_status=1
    return "${refresh_status}"
  fi

  geoip_refresh "${dat_path}" "${urls[@]}" || refresh_status=$?

  # link whatever database we have, so a failed refresh still leaves deluge with the previous one
  geoip_link "${dat_path}" "${link_path}" || refresh_status=1

  return "${refresh_status}"
}

function geoip_refresh() {

  local dat_path="${1}"
  shift
  local urls=("${@}")

  local tmp_dir
  local url
  local gz_path
  local dat_tmp

  # mv replaces a symlink with a local copy instead of writing through it, so refuse one -
  # but a dangling link is not a database, so clear it and download normally
  if [[ -L "${dat_path}" ]]; then
    if [[ -e "${dat_path}" ]]; then
      echo "[warn] '${dat_path}' is a symlink, refusing to replace it"
      return 1
    fi
    echo "[info] Removing broken GeoIP.dat symlink...updating"
    rm -f "${dat_path}"
  fi

  # mv into a directory would silently bury the download, so refuse anything but a file
  if [[ -e "${dat_path}" && ! -f "${dat_path}" ]]; then
    echo "[warn] '${dat_path}' is not a regular file, refusing to replace it"
    return 1
  fi

  # keep the temp file on the database's own filesystem so the final rename is atomic
  if ! tmp_dir=$(mktemp -d "$(dirname "${dat_path}")/.geoip-refresh.XXXXXX"); then
    echo "[warn] Unable to create a temporary directory next to '${dat_path}'"
    return 1
  fi
  gz_path="${tmp_dir}/GeoIP.dat.gz"
  dat_tmp="${tmp_dir}/GeoIP.dat"

  # download to a temporary file so that a failed attempt can never truncate the live database
  for url in "${urls[@]}"; do

    rm -f "${gz_path}" "${dat_tmp}"

    # rcurl.sh appends these last, so they override its 600s/12-retry defaults: three
    # mirrors x 120s stays inside the previous single-mirror worst case, and the mirror
    # list already IS the retry strategy
    if ! rcurl.sh -o "${gz_path}" --max-time 120 --retry 0 "${url}"; then
      echo "[warn] Unable to download GeoIP.dat from '${url}'"
      continue
    fi

    if ! gzip -t "${gz_path}" 2>/dev/null; then
      echo "[warn] Download from '${url}' is not a valid gzip archive"
      continue
    fi

    if ! gunzip -c "${gz_path}" >"${dat_tmp}"; then
      echo "[warn] Unable to decompress GeoIP.dat download from '${url}'"
      continue
    fi

    if [[ $(stat -c %s "${dat_tmp}") -lt ${GEOIP_MIN_DAT_BYTES} ]]; then
      echo "[warn] Download from '${url}' is too small to be a GeoIP database"
      continue
    fi

    if ! mv -f "${dat_tmp}" "${dat_path}"; then
      echo "[warn] Unable to replace GeoIP.dat with download from '${url}'"
      continue
    fi

    rm -rf "${tmp_dir}"
    echo "[info] GeoIP.dat updated from '${url}'"
    return 0
  done

  rm -rf "${tmp_dir}"
  if [[ -f "${dat_path}" ]] && (($(stat -c %s "${dat_path}") >= GEOIP_MIN_DAT_BYTES)); then
    echo "[warn] Unable to update GeoIP.dat from any source, keeping the existing database"
  else
    echo "[warn] Unable to update GeoIP.dat from any source, no database is available"
  fi
  return 1
}

function geoip_link() {

  local dat_path="${1}"
  local link_path="${2}"

  # nothing to point at when the first run could not fetch a database
  if [[ ! -f "${dat_path}" ]]; then
    return 0
  fi

  if [[ -d "${link_path}" && ! -L "${link_path}" ]]; then
    echo "[warn] '${link_path}' is a directory, refusing to link over it"
    return 1
  fi

  if ! mkdir -p "$(dirname "${link_path}")" || ! ln -sfn "${dat_path}" "${link_path}"; then
    echo "[warn] Unable to link '${link_path}' to '${dat_path}'"
    return 1
  fi
}

function python_eggs() {

  # set location for python egg cache
  local python_egg_cache
  python_egg_cache="/config/python-eggs"

  if [[ ! -d "${python_egg_cache}" ]]; then
    echo "[info] Creating Deluge Python Egg cache folder..."
    mkdir -p "${python_egg_cache}"
    chmod -R 755 "${python_egg_cache}"
  fi

  # export location of python egg cache
  export PYTHON_EGG_CACHE="${python_egg_cache}"

  # set location for python egg plugins
  local python_egg_plugins
  python_egg_plugins="/config/plugins"

  if [[ ! -d "${python_egg_plugins}" ]]; then
    echo "[info] Creating Deluge Python Egg plugins folder..."
    mkdir -p "${python_egg_plugins}"
    chmod -R 755 "${python_egg_plugins}"
  fi

  # copy itconfig plugin egg file (downloaded in install.sh)
  cp /home/nobody/*.egg "${python_egg_plugins}/"

}

function deluged() {

  echo "[info] Attempting to start Deluge..."

  echo "[info] Removing deluge pid file (if it exists)..."
  rm -f /config/deluged.pid

  # run process non daemonised but backgrounded so we can control sigterm
  nohup /usr/bin/deluged -d -c /config -L "${DELUGE_DAEMON_LOG_LEVEL}" -l /config/deluged.log &
  echo "[info] Deluge process started"

  echo "[info] Waiting for Deluge daemon process to start listening on port 58846..."
  while [[ $(netstat -lnt | awk "\$6 == \"LISTEN\" && \$4 ~ \".58846\"") == "" ]]; do
    sleep 0.1
  done
  echo "[info] Deluge process listening on port 58846"
}

function webui_autoconnect() {

  echo "[info] Checking WebUI default daemon..."

  if ! python3 /home/nobody/webui_autoconnect.py; then
    echo "[warn] Unable to provision the WebUI default daemon, continuing"
  fi
}

function webui_auth_parameters() {

  local LC_ALL=C
  local value="${ENABLE_WEBUI_PASSWORD:-}"
  local lower="${value,,}"

  # trim surrounding whitespace, matching the helper's value rule
  lower="${lower#"${lower%%[![:space:]]*}"}"
  lower="${lower%"${lower##*[![:space:]]}"}"

  if [[ "${lower}" == "no" ]]; then
    echo "/home/nobody/webui_password.py"
    return 0
  fi

  if [[ -n "${lower}" && "${lower}" != "yes" ]]; then
    echo "[warn] Unrecognised ENABLE_WEBUI_PASSWORD value '${value}', Web UI password stays enabled" >&2
  fi

  echo "/usr/bin/deluge-web"

}

function main() {

  # download geoip
  geoip

  # set python eggs path
  python_eggs

  # run deluge daemon
  deluged

  webui_autoconnect

  if [[ -z "${WEBUI_PORT}" ]]; then
    echo "[info] Environment variable 'WEBUI_PORT' is not set, defaulting to 8112..."
    WEBUI_PORT=8112
  else
    echo "[info] Using WEBUI_PORT=${WEBUI_PORT}"
  fi

  local app_parameters
  app_parameters=$(webui_auth_parameters)

  echo "[info] Starting ${APPNAME} Web UI..."
  portset.sh \
    --app-name "${APPNAME}" \
    --webui-port "${WEBUI_PORT}" \
    --gluetun-incoming-port "${GLUETUN_INCOMING_PORT}" \
    --gluetun-control-server-port "${GLUETUN_CONTROL_SERVER_PORT}" \
    --gluetun-control-server-username "${GLUETUN_CONTROL_SERVER_USERNAME}" \
    --gluetun-control-server-password "${GLUETUN_CONTROL_SERVER_PASSWORD}" \
    --app-parameters "${app_parameters}" \
    --do-not-daemonize \
    --port "${WEBUI_PORT}" \
    --config /config \
    --loglevel "${DELUGE_WEB_LOG_LEVEL}" \
    --logfile '/config/deluge-web.log'
}
main
