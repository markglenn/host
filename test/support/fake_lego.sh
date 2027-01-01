#!/bin/sh
# Stands in for the `docker` that runs lego. It makes a certificate itself, unless
# the key is wrong. What it was asked is in `calls`, in the folder of all names.
[ "$1" = run ] || exit 0

dir=$(echo "$*" | sed 's/.*source=\([^,]*\),.*/\1/')
name=$(echo "$*" | sed 's/.*--domains \([^ ]*\).*/\1/')
echo "$*" >> "$dir/../calls"

if [ "${CF_DNS_API_TOKEN:-}" = wrong ]; then
  echo '{"level":"INFO","msg":"Use solver."}'
  echo '{"level":"ERROR","msg":"Error","error":"obtain certificate: resolver: one or more domains had a problem: [host.example.com: dns01: Invalid access token]"}'
  exit 1
fi

mkdir -p "$dir/certificates"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days "${DAYS:-90}" \
  -subj "/CN=$name" -addext "subjectAltName=DNS:$name" \
  -keyout "$dir/certificates/host.key" -out "$dir/certificates/host.crt" 2>/dev/null
