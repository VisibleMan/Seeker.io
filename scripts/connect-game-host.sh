#!/usr/bin/env bash
# Points a game machine at the master: writes ~/.rysteria-secrets/remote-master.env and the
# master's certificate there. Make the two keys first (scripts/admin-ui.sh): one "Read and
# write" for the game servers, one "Read only" for the machine's web server (nginx).
#
#   scripts/connect-game-host.sh <user@host> [ssh key]
#
# Then set the machine up as usual (quick-deploy-oracle.sh with the machine in
# secrets/oracle.conf, or scripts/oracle-finish-game.sh on it).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
target="${1:?user@host of the game machine}"
key="${2:-$HOME/.ssh/id_c1}"
settings="$ROOT/secrets/master-public.conf"
[ -f "$settings" ] || { echo "no $settings (MASTER_ADDR, MASTER_PORT, MASTER_TLS_NAME)" >&2; exit 1; }
[ -f "$ROOT/secrets/master-ca.pem" ] || { echo "no secrets/master-ca.pem" >&2; exit 1; }

# (read, not echoed, and never an argument of a program)
read -rsp "Read and write key (game servers): " write_key; echo
read -rsp "Read only key (web server): " read_key; echo
case "$write_key" in rys_w_*) ;; *) echo "that is not a read and write key" >&2; exit 1 ;; esac
case "$read_key" in rys_r_*) ;; *) echo "that is not a read only key" >&2; exit 1 ;; esac

opts=(-i "$key" -o BatchMode=yes)
ssh "${opts[@]}" "$target" 'umask 077; mkdir -p ~/.rysteria-secrets'
scp "${opts[@]}" -q "$ROOT/secrets/master-ca.pem" "$target:.rysteria-secrets/master-ca.pem"
{
    cat "$settings"
    printf 'WRITE_KEY=%s\nREAD_KEY=%s\n' "$write_key" "$read_key"
} | ssh "${opts[@]}" "$target" 'umask 077; { cat; echo "MASTER_CA=$HOME/.rysteria-secrets/master-ca.pem"; } > ~/.rysteria-secrets/remote-master.env; rm -f ~/.rysteria-secrets/master.env'
echo "done: $target talks to the master at $(sed -n 's/^MASTER_ADDR=//p' "$settings")"
