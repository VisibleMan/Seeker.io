#!/usr/bin/env bash
# Makes the certificate of the master's TLS port: an own certificate authority and one
# server certificate signed by it. Game machines trust ONLY that authority (ca.pem), so
# nothing else can pose as the master. The authority's private key is thrown away: to
# change the certificate, run this again and give the game machines the new ca.pem.
#
#   scripts/make-master-certs.sh <folder> [name]     name: what game machines check for
set -euo pipefail
out="${1:?folder}"
name="${2:-master.rysteria.internal}"
umask 077
mkdir -p "$out"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
openssl req -x509 -sha256 -newkey rsa:3072 -nodes -days 3650 \
    -keyout "$tmp/ca.key" -out "$out/ca.pem" -subj "/CN=rysteria master CA" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign" 2>/dev/null
openssl req -sha256 -newkey rsa:3072 -nodes \
    -keyout "$out/server.key" -out "$tmp/server.csr" -subj "/CN=$name" 2>/dev/null
printf 'subjectAltName=DNS:%s\nbasicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\n' "$name" >"$tmp/ext"
openssl x509 -req -sha256 -in "$tmp/server.csr" -CA "$out/ca.pem" -CAkey "$tmp/ca.key" -CAcreateserial \
    -days 3650 -extfile "$tmp/ext" -out "$out/server.pem" 2>/dev/null
rm -f "$out/ca.srl"
chmod 644 "$out/ca.pem" "$out/server.pem"
chmod 600 "$out/server.key"
echo "made $out/ca.pem, server.pem, server.key (for $name)"
