#!/bin/sh
# Stands in for the `docker` that runs lego and Caddy. What it was asked is in `calls`,
# in the folder FAKE_DOCKER_DIR. Tests write there what Docker has to answer.
dir=$FAKE_DOCKER_DIR
mkdir -p "$dir"
# Before the call can be seen, as a test may stop lego right after that
[ "$1 $2" != "run --rm" ] || rm -f "$dir/stop"
echo "$*" >> "$dir/calls"

lego() {
  if [ "${CF_DNS_API_TOKEN:-}" = wrong ]; then
    echo '{"level":"INFO","msg":"Use solver."}'
    echo '{"level":"ERROR","msg":"Error","error":"obtain certificate: resolver: one or more domains had a problem: [homeyard.example.com: dns01: Invalid access token]"}'
    exit 1
  fi

  # With `slow` it only ends when it is stopped, or after 5 seconds
  tries=0
  while [ -f "$dir/slow" ] && [ "$tries" -lt 100 ]; do
    [ ! -f "$dir/stop" ] || exit 137
    sleep 0.05
    tries=$((tries + 1))
  done

  data=$(echo "$*" | sed 's/.*source=\([^,]*\),target=\/data.*/\1/')
  mkdir -p "$data/certificates"
  cp "$dir/new.crt" "$data/certificates/homeyard.crt"
}

case "$1 $2" in
  "run --rm") lego "$@" ;;
  "run --detach")
    echo "$*" | sed 's/.*homeyard.config=\([0-9a-f]*\).*/\1/' > "$dir/container" ;;
  "rm --force")
    if [ "$3" = homeyard-certificate ]; then touch "$dir/stop"; exit 0; fi
    if [ -f "$dir/broken" ]; then echo "Cannot connect to the Docker daemon"; exit 1; fi
    rm -f "$dir/container" ;;
  "container inspect")
    if [ -f "$dir/container" ]; then
      echo "$(cat "$dir/status" 2>/dev/null || echo running) 2027-01-01T10:00:00Z $(cat "$dir/container")"
    else
      echo "Error response from daemon: No such container: homeyard-caddy"
      exit 1
    fi ;;
  "info "*) cat "$dir/info" 2>/dev/null || echo 'Debian ["name=seccomp"]' ;;
  "start "*) rm -f "$dir/status" ;;
  "logs "*) cat "$dir/log" 2>/dev/null ;;
esac
exit 0
