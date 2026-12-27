#!/usr/bin/env bash
# Smoke test: fresh server data dir, generated CA + localhost SAN certificate,
# server start, driver build, dial -> login -> ping -> create -> insert -> get.
#
# Required environment:
#   HOARDDB_SERVER_BIN   path to a hoardDB server binary (ring mode)
# Optional environment:
#   BLOOD_BIN            blood executable (default: blood, from PATH)
#   SMOKE_DB             database name to create (default: bloodsmoke)
set -euo pipefail

BLOOD_BIN="${BLOOD_BIN:-blood}"
SMOKE_DB="${SMOKE_DB:-bloodsmoke}"
if [ -z "${HOARDDB_SERVER_BIN:-}" ]; then
    echo "FAIL HOARDDB_SERVER_BIN is not set: point it at a hoardDB server binary" >&2
    exit 1
fi

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
data_dir="$work/data"
mkdir -p "$work/ca" "$data_dir/keys"
password="$(openssl rand -hex 16)"
server_pid=""

cleanup() {
    if [ -n "$server_pid" ]; then
        kill "$server_pid" 2>/dev/null || true
        wait "$server_pid" 2>/dev/null || true
    fi
    rm -rf "$work"
}
trap cleanup EXIT

# CA + leaf with SAN DNS:localhost,IP:127.0.0.1. A stock server certificate
# carries no SAN; Blood's TLS verifier requires a SAN match (see README).
cd "$work/ca"
openssl genpkey -algorithm ED25519 -out ca.key 2>/dev/null
openssl req -x509 -new -key ca.key -out ca.crt -days 365 -subj "/CN=hoarddb-blood-smoke-ca" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
openssl genpkey -algorithm ED25519 -out server.key 2>/dev/null
openssl req -new -key server.key -out server.csr -subj "/CN=localhost" 2>/dev/null
printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\nkeyUsage=digitalSignature\nextendedKeyUsage=serverAuth\nbasicConstraints=critical,CA:FALSE\n' > leaf.ext
openssl x509 -req -in server.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out server.crt -days 365 -extfile leaf.ext 2>/dev/null
cp server.key server.crt "$data_dir/keys/"
cd "$repo_root"

HOARDDB_DATA_DIR="$data_dir" HOARDDB_ROOT_PASSWORD="$password" \
    "$HOARDDB_SERVER_BIN" >"$work/server.log" 2>&1 &
server_pid=$!

for _ in $(seq 1 100); do
    if timeout 1 openssl s_client -connect 127.0.0.1:7433 -alpn hoarddb/1 \
        -servername localhost -CAfile "$work/ca/ca.crt" </dev/null >/dev/null 2>&1; then
        break
    fi
    sleep 0.2
done

"$BLOOD_BIN" build -o "$work/smoke-bin" .
HOARDBLOOD_PASSWORD="$password" "$work/smoke-bin" \
    127.0.0.1 7433 admin localhost "$work/ca/ca.crt" "$SMOKE_DB" User
