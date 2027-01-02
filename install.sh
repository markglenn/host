#!/bin/sh
# Installs Homeyard as a systemd service, or updates it.
#
#   sudo ./install.sh                  the latest release
#   sudo ./install.sh homeyard.tar.gz  a release that you built
#   sudo ./install.sh --user alex      runs Homeyard and its apps as this user, without asking
#   sudo ./install.sh --uninstall      removes Homeyard, and asks whether to keep its data
set -eu

REPO="homeyardapp/homeyard"
APP_DIR="/opt/homeyard"
DATA_DIR="/var/lib/homeyard"
CONFIG_DIR="/etc/homeyard"
CONFIG="$CONFIG_DIR/homeyard.env"
UNIT="/etc/systemd/system/homeyard.service"
# Homeyard and its apps run as this user, unless another one is chosen
USER_NAME="homeyard"
USER_COMMENT="Homeyard and its apps"
# For the files that people share with their apps
FILES_DIR="/srv/homeyard"

fail() {
  echo "Error: $*" >&2
  exit 1
}

# The terminal, as the script itself can come from a pipe
can_ask() {
  (: </dev/tty) 2>/dev/null
}

# Sets ANSWER, which is empty when there is nobody to ask
ask() {
  ANSWER=""
  can_ask || return 0
  printf '%s ' "$1" >/dev/tty
  read -r ANSWER </dev/tty || ANSWER=""
}

uninstall() {
  systemctl disable --now homeyard.service 2>/dev/null || true
  # Homeyard runs this one for HTTPS
  docker rm --force homeyard-caddy >/dev/null 2>&1 || true
  rm -f "$UNIT"
  systemctl daemon-reload
  rm -rf "$APP_DIR" "$APP_DIR.old" "$APP_DIR.new"

  echo "Homeyard is removed. The apps you installed keep running."

  if can_ask; then
    echo "You can keep the data, to install Homeyard again later. Deleting it also deletes"
    echo "the backups, the settings, and what apps keep in $DATA_DIR."
  fi
  ask "Delete the data of Homeyard? [y/N]"
  case "$ANSWER" in
    y | Y | yes | Yes | YES)
      rm -rf "$DATA_DIR" "$CONFIG_DIR"
      echo "The data is deleted. The volumes of your apps are still in Docker."
      delete_user
      ;;
    *)
      echo "Their settings are still in $DATA_DIR, and those of Homeyard in $CONFIG_DIR."
      ;;
  esac
}

# Only the user that this script made, and only when nothing belongs to it anymore.
# Its number could otherwise go to a new user, who then gets the files.
delete_user() {
  [ "$(getent passwd "$USER_NAME" | cut -d: -f5)" = "$USER_COMMENT" ] || return 0

  # Only works when it is empty
  rmdir "$FILES_DIR" 2>/dev/null || true
  if [ -e "$FILES_DIR" ]; then
    echo "The user $USER_NAME is still there, as it has files in $FILES_DIR."
  elif userdel "$USER_NAME" 2>/dev/null; then
    # Not always deleted with the user, such as when others are in it
    groupdel "$USER_NAME" 2>/dev/null || true
    echo "The user $USER_NAME is deleted."
  else
    echo "The user $USER_NAME is still there, as apps run as it. To delete it once they"
    echo "are gone: sudo userdel $USER_NAME"
  fi
}

check_system() {
  [ -d /run/systemd/system ] || fail "this system does not use systemd"
  command -v curl >/dev/null || fail "curl is not installed"
  command -v docker >/dev/null || fail "Docker is not installed, see https://docs.docker.com/engine/install"
  docker compose version >/dev/null 2>&1 || fail "the Compose plugin of Docker is not installed"
  getent group docker >/dev/null || fail "there is no docker group, which gives access to Docker"
}

# Updates keep the user, as the files of the apps belong to them. So does installing it
# again with the data that was kept, or after using the container.
find_user() {
  RUN_AS=""
  if [ -f "$UNIT" ]; then
    RUN_AS=$(sed -n 's/^User=//p' "$UNIT")
  elif [ -d "$DATA_DIR" ]; then
    RUN_AS=$(stat -c %U "$DATA_DIR")
    [ "$RUN_AS" != UNKNOWN ] || fail "$DATA_DIR belongs to a user that does not exist"
    [ "$RUN_AS" != root ] || RUN_AS=""
  fi

  if [ -n "$RUN_AS" ]; then
    [ -z "$WANTED_USER" ] || [ "$WANTED_USER" = "$RUN_AS" ] ||
      fail "Homeyard already runs as $RUN_AS, and its files belong to that user"
  elif [ -n "$WANTED_USER" ]; then
    RUN_AS="$WANTED_USER"
  else
    choose_user
  fi

  [ "$RUN_AS" != root ] || fail "Homeyard can't run as root"
  [ "$RUN_AS" = "$USER_NAME" ] || id "$RUN_AS" >/dev/null 2>&1 || fail "there is no user $RUN_AS"
}

choose_user() {
  RUN_AS="$USER_NAME"
  person="${SUDO_USER:-root}"
  if [ "$person" = root ] || [ "$person" = "$USER_NAME" ] || ! can_ask; then
    return 0
  fi

  if id "$USER_NAME" >/dev/null 2>&1; then about="which exists already"; else about="which is made for it"; fi
  echo "Homeyard and its apps run as one user, so they can use the same files:"
  echo "  1) $USER_NAME, $about. You share files in $FILES_DIR"
  echo "  2) $person, so apps can use the files in your home folder that you pick"
  while :; do
    ask "Which one? [1]"
    case "$ANSWER" in
      "" | 1) return 0 ;;
      2) RUN_AS="$person" && return 0 ;;
    esac
  done
}

create_user() {
  [ "$RUN_AS" = "$USER_NAME" ] || return 0

  if ! id "$USER_NAME" >/dev/null 2>&1; then
    groupadd --force "$USER_NAME"
    # Not a system user, as images have users of their own with such low numbers
    useradd --gid "$USER_NAME" --home-dir "$DATA_DIR" --no-create-home \
      --shell "$(command -v nologin || echo /bin/false)" \
      --comment "$USER_COMMENT" "$USER_NAME"
  fi

  [ ! -e "$FILES_DIR" ] || return 0

  # New files get the group of the folder, so its members can use those of each other
  install -d -o "$USER_NAME" -g "$USER_NAME" -m 2775 "$FILES_DIR"
  # Most apps only let the user change files, and not the group. This changes that.
  setfacl -d -m u::rwx,g::rwx,o::rx "$FILES_DIR" 2>/dev/null ||
    echo "Without setfacl, you may need sudo to change files that apps make in $FILES_DIR"

  if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
    usermod --append --groups "$USER_NAME" "$SUDO_USER"
    JOINED="$SUDO_USER"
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

# The places to pick folders for apps in, separated by colons, instead of /mnt,
# /media, /run/media, /srv, and your home folder when Homeyard runs as you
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
  create_user
  # Not for the group, as it has the passwords of the apps
  install -d -o "$RUN_AS" -g "$(id -gn "$RUN_AS")" -m 700 "$DATA_DIR"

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
    if [ "$RUN_AS" = "$USER_NAME" ]; then
      echo "Put files for your apps in $FILES_DIR"
    fi
    if [ -n "${JOINED:-}" ]; then
      echo "$JOINED can change the files there after logging in again"
    fi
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

  WANTED_USER=""
  if [ "${1:-}" = --user ]; then
    WANTED_USER="${2:-}"
    [ -n "$WANTED_USER" ] || fail "give the name of the user after --user"
    shift 2
  fi

  case "${1:-}" in
    --uninstall) uninstall ;;
    -*) fail "unknown option $1" ;;
    *) install_homeyard "${1:-}" ;;
  esac
}

main "$@"
