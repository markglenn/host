#!/bin/sh
# Prepares the data folder, and runs Host as the user in PUID and PGID.
set -eu

data=/var/lib/host
socket=/var/run/docker.sock

fail() {
  echo "Error: $*" >&2
  exit 1
}

[ -S "$socket" ] || fail "mount the Docker socket at $socket"

# Everything in it belongs to one user, so only the folder itself is checked
if [ "$(stat -c %u:%g "$data")" != "$PUID:$PGID" ]; then
  chown -R "$PUID:$PGID" "$data"
fi

if [ -z "${SECRET_KEY_BASE:-}" ]; then
  secret="$data/.secret_key_base"

  if [ ! -s "$secret" ]; then
    # Restrict access before there is anything to read
    (umask 077 && : >"$secret")
    od -An -N48 -tx1 /dev/urandom | tr -d ' \n' >"$secret"
    chown "$PUID:$PGID" "$secret"
  fi

  SECRET_KEY_BASE=$(cat "$secret")
  export SECRET_KEY_BASE
fi

set -- --reuid "$PUID" --regid "$PGID" --groups "$PGID,$(stat -c %g "$socket")" "$@"

# To open Host on port 443. The container may not have this right itself.
if setpriv --inh-caps +net_bind_service --ambient-caps +net_bind_service true 2>/dev/null; then
  set -- --inh-caps +net_bind_service --ambient-caps +net_bind_service "$@"
fi

# The group of the socket gives access to Docker
exec setpriv "$@"
