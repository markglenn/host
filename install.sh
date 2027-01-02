#!/bin/sh
# Installs Homeyard as a systemd service, or updates it.
#
#   sudo ./install.sh                  the latest release
#   sudo ./install.sh homeyard.tar.gz  a release that you built
#   sudo ./install.sh --uninstall      removes Homeyard, but keeps its data and settings
set -eu

REPO="homeyardapp/homeyard"
APP_DIR="/opt/homeyard"
DATA_DIR="/var/lib/homeyard"
CONFIG_DIR="/etc/homeyard"
CONFIG="$CONFIG_DIR/homeyard.env"
UNIT="/etc/systemd/system/homeyard.service"

fail() {
  echo "Error: $*" >&2
  exit 1
}

uninstall() {
  systemctl disable --now homeyard.service 2>/dev/null || true
  # Homeyard runs this one for HTTPS
  docker rm --force homeyard-caddy >/dev/null 2>&1 || true
  rm -f "$UNIT"
  systemctl daemon-reload
  rm -rf "$APP_DIR" "$APP_DIR.old" "$APP_DIR.new"

  echo "Homeyard is removed. The apps you installed keep running."
  echo "Their settings are still in $DATA_DIR, and those of Homeyard in $CONFIG_DIR."
}

check_system() {
  [ -d /run/systemd/system ] || fail "this system does not use systemd"
  command -v curl >/dev/null || fail "curl is not installed"
  command -v docker >/dev/null || fail "Docker is not installed, see https://docs.docker.com/engine/install"
  docker compose version >/dev/null 2>&1 || fail "the Compose plugin of Docker is not installed"
  getent group docker >/dev/null || fail "there is no docker group, which gives access to Docker"
}

# Updates keep the user, as the files of the apps belong to them
find_user() {
  if [ -f "$UNIT" ]; then
    RUN_AS=$(sed -n 's/^User=//p' "$UNIT")
  else
    RUN_AS="${SUDO_USER:-}"
  fi

  if [ -z "$RUN_AS" ] || [ "$RUN_AS" = root ]; then
    fail "run this with sudo as the user that Homeyard should run as, not as root"
  fi
}

download() {
  case "$(uname -m)" in
    x86_64 | amd64) arch=x86_64 ;;
    aarch64 | arm64) arch=aarch64 ;;
    *) fail "there is no release for $(uname -m)" ;;
  esac

  name="homeyard-linux-$arch.tar.gz"
  url="https://github.com/$REPO/releases/latest/download/$name"

  echo "Downloading Homeyard..."
  curl -fsSL -o "$TMP/$name" "$url" || fail "could not download $url"
  curl -fsSL -o "$TMP/$name.sha256" "$url.sha256" || fail "could not download $url.sha256"
  (cd "$TMP" && sha256sum -c --quiet "$name.sha256") || fail "the download is damaged"
  ARCHIVE="$TMP/$name"
}

write_config() {
  mkdir -p "$CONFIG_DIR"
  [ ! -f "$CONFIG" ] || return 0

  # Restrict access before there is a secret in it
  (umask 077 && : >"$CONFIG")
  cat >"$CONFIG" <<EOF
# The settings of Homeyard. Restart it after a change: sudo systemctl restart homeyard

# Other machines can open Homeyard when BIND is 0.0.0.0, and PHX_HOST has the name or
# address of this machine as you type it in the browser. Separate more than one with
# commas. Choose the password of Homeyard before you change this.
BIND=127.0.0.1
PHX_HOST=localhost
PORT=5000

# The same for the apps that you install
APPS_BIND=127.0.0.1

# The places to pick folders for apps in, separated by colons, instead of your
# home folder, /mnt, /media, /run/media and /srv
#FOLDER_ROOTS=/mnt/data:/srv

SECRET_KEY_BASE=$(od -An -N48 -tx1 /dev/urandom | tr -d ' \n')
EOF
}

write_unit() {
  cat >"$UNIT" <<EOF
[Unit]
Description=Homeyard, a dashboard for Docker containers
After=network-online.target docker.service
Wants=network-online.target docker.service

[Service]
User=$RUN_AS
SupplementaryGroups=docker
EnvironmentFile=$CONFIG
Environment=PHX_SERVER=true
Environment=DATABASE_PATH=$DATA_DIR/homeyard.db
Environment=RELEASE_DISTRIBUTION=none
Environment=RELEASE_TMP=/run/homeyard
RuntimeDirectory=homeyard
WorkingDirectory=$DATA_DIR
ExecStart=$APP_DIR/bin/homeyard start
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
}

setting() {
  sed -n "s/^$1=//p" "$CONFIG" | tail -n 1
}

# Waits until Homeyard responds
started() {
  address=$(setting BIND)
  case "$address" in
    "" | 0.0.0.0) address=127.0.0.1 ;;
    ::) address="[::1]" ;;
    *:*) address="[$address]" ;;
  esac
  port=$(setting PORT)
  URL="http://$address:${port:-5000}"

  tries=0
  while [ "$tries" -lt 30 ]; do
    # Another program could have the port, so the service must also be running
    if curl -fs -o /dev/null "$URL" && systemctl is-active --quiet homeyard.service; then
      return 0
    fi
    tries=$((tries + 1))
    sleep 1
  done
  return 1
}

install_homeyard() {
  check_system
  find_user

  TMP=$(mktemp -d)
  trap 'rm -rf "$TMP"' EXIT

  if [ -n "${1:-}" ]; then
    [ -f "$1" ] || fail "$1 does not exist"
    ARCHIVE="$1"
  else
    download
  fi

  rm -rf "$APP_DIR.new"
  mkdir -p "$APP_DIR.new"
  tar -xzf "$ARCHIVE" -C "$APP_DIR.new" --no-same-owner
  chmod -R go+rX "$APP_DIR.new"
  "$APP_DIR.new/bin/homeyard" version >/dev/null || fail "$ARCHIVE is not a release of Homeyard"

  write_config
  install -d -o "$RUN_AS" -g "$(id -gn "$RUN_AS")" -m 750 "$DATA_DIR"

  systemctl stop homeyard.service 2>/dev/null || true
  rm -rf "$APP_DIR.old"
  [ ! -d "$APP_DIR" ] || mv "$APP_DIR" "$APP_DIR.old"
  mv "$APP_DIR.new" "$APP_DIR"

  write_unit
  systemctl daemon-reload
  systemctl enable --quiet homeyard.service
  systemctl start homeyard.service

  if started; then
    rm -rf "$APP_DIR.old"
    echo "Homeyard is running at $URL"
    echo "Its settings are in $CONFIG"
    return 0
  fi

  journalctl -u homeyard.service -n 20 --no-pager >&2 || true
  systemctl stop homeyard.service || true

  if [ -d "$APP_DIR.old" ]; then
    rm -rf "$APP_DIR"
    mv "$APP_DIR.old" "$APP_DIR"
    systemctl start homeyard.service
    fail "the new version did not start, so the previous one is back"
  fi
  fail "Homeyard did not start, see the log above"
}

# In a function, so nothing runs when the download of this script is cut off
main() {
  [ "$(id -u)" = 0 ] || fail "run this with sudo"

  case "${1:-}" in
    --uninstall) uninstall ;;
    -*) fail "unknown option $1" ;;
    *) install_homeyard "${1:-}" ;;
  esac
}

main "$@"
