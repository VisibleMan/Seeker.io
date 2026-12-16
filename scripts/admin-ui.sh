#!/usr/bin/env bash
# The key page of the master. It listens only on the database machine itself, so this
# opens an SSH tunnel to it and then the page: http://127.0.0.1:55560  (passcode asked).
# Ctrl-C closes the tunnel.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KEY="${SSH_KEY:-$HOME/.ssh/id_c1}"
CONF="$ROOT/secrets/oracle.conf"
db="$(awk '$1 !~ /^#/ && $2 == "db" { print $3; exit }' "$CONF")"
jump_name="$(awk '$1 !~ /^#/ && $2 == "db" { print $4; exit }' "$CONF")"
jump="$(awk -v n="$jump_name" '$1 == n { print $3; exit }' "$CONF")"
opts=(-i "$KEY" -o ExitOnForwardFailure=yes -o ServerAliveInterval=30)
[ "$jump" = "" ] || opts+=(-o "ProxyCommand=ssh -i $KEY -o BatchMode=yes -W %h:%p $jump")

echo "Open http://127.0.0.1:55560   (Ctrl-C here to close)"
(sleep 3; command -v open >/dev/null 2>&1 && open http://127.0.0.1:55560) &
exec ssh "${opts[@]}" -N -L 127.0.0.1:55560:127.0.0.1:55560 "$db"
