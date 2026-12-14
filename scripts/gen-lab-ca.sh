#!/usr/bin/env bash
# Create a private lab CA and a server certificate for the VIP. Output is git-ignored.
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

VIP_ADDR="${1:-192.168.56.50}"
OUT="$ROOT_DIR/certs"

if [[ -f $OUT/lab.pem ]] && openssl x509 -in "$OUT/lab.pem" -noout -checkend 86400 -checkip "$VIP_ADDR" | grep -q "does match"; then
  echo "Certificate for $VIP_ADDR already present."
  exit 0
fi

umask 077
mkdir -p "$OUT"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 365 \
  -subj "/CN=HA Lab CA" -keyout "$OUT/ca.key" -out "$OUT/ca.crt" \
  -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign"
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
  -subj "/CN=ha-lab.internal" -keyout "$OUT/server.key" -out "$OUT/server.csr"
openssl x509 -req -in "$OUT/server.csr" -CA "$OUT/ca.crt" -CAkey "$OUT/ca.key" -CAcreateserial \
  -days 90 -out "$OUT/server.crt" \
  -extfile <(printf 'subjectAltName=IP:%s,DNS:ha-lab.internal\nbasicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\n' "$VIP_ADDR")
cat "$OUT/server.crt" "$OUT/server.key" >"$OUT/lab.pem"
echo "Certificate written to $OUT"
