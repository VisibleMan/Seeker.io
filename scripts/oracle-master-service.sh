#!/usr/bin/env bash
# Runs ON the database machine: makes the master a service there, next to PostgreSQL.
# The master's settings are in two files:
#   ~/.rysteria-secrets/master.env      the same file as always (tokens, Discord, mail ...)
#   /etc/rysteria-master/machine.env    what is particular to this machine; it wins
# Needs the binary (scripts/deploy-master.sh from the Mac) and, on stdin, the passcode of
# the key page on a first install (only its argon2 hash is kept).
set -euo pipefail

S="$HOME/.rysteria-secrets"
M=/etc/rysteria-master/machine.env

[ -x /usr/local/bin/rysteria-master ] || { echo "no master binary: run scripts/deploy-master.sh" >&2; exit 1; }
[ -f "$S/master.env" ] || { echo "no $S/master.env" >&2; exit 1; }
[ -f "$S/tls/server.pem" ] || bash "$HOME/master/make-master-certs.sh" "$S/tls"

sudo install -d -m 700 /etc/rysteria-master
if ! sudo test -f "$M"; then
    IFS= read -r passcode
    hash="$(printf '%s\n' "$passcode" | /usr/local/bin/rysteria-master --hash-passcode)"
    unset passcode
    sudo sh -c "umask 077; cat > $M" <<EOF
POSTGRES_URI=$(cat "$HOME/.local-db-uri")
PORT=55554
BIND_ADDRESS=127.0.0.1
TLS_PORT=8443
TLS_CERT=$S/tls/server.pem
TLS_KEY=$S/tls/server.key
ADMIN_PORT=55560
ADMIN_PASSCODE_HASH=$hash
KEYS_FILE=/var/lib/rysteria-master/api-keys.json
TRUST_PROXY_HEADER=CF-Connecting-IP
ON_DEMAND_MAX=2
RESTART_WAIT_SECONDS=90
RESTART_COMMAND=
START_COMMAND=
EOF
fi

sudo tee /etc/systemd/system/rysteria-master.service >/dev/null <<EOF
[Unit]
Description=Rysteria master (accounts, saves, keys)
After=network-online.target postgresql.service
Wants=network-online.target

[Service]
User=$USER
EnvironmentFile=$M
ExecStart=/usr/local/bin/rysteria-master --env $S/master.env
StateDirectory=rysteria-master
StateDirectoryMode=0700
Restart=always
RestartSec=5
MemoryMax=250M
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
ProtectHome=read-only

[Install]
WantedBy=multi-user.target
EOF
# the TLS port is not open to the outside: everything comes through nginx (oracle-master-web.sh,
# api-game.<domain>), which reaches it on 127.0.0.1 (every request there needs an API key)
sudo firewall-cmd -q --permanent --remove-port=8443/tcp 2>/dev/null || true
sudo firewall-cmd -q --reload
sudo systemctl daemon-reload
sudo systemctl enable rysteria-master >/dev/null 2>&1
echo "service written (not started): sudo systemctl start rysteria-master"
