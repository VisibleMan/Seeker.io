#!/usr/bin/env bash
# Runs ON a game machine whose web server is Caddy (serverhost: Caddy already serves api.parshwa.blog
# and the vault sites there), instead of the nginx that scripts/oracle-finish-game.sh writes.
#
#   scripts/oracle-caddy-game.sh
#
# Writes /etc/caddy/rysteria-game.caddy from scripts/common/servers.conf (one site per public hostname,
# proxied to the server's port on 127.0.0.1, websockets included), makes sure /etc/caddy/Caddyfile
# imports it, and reloads Caddy. The same rules as the nginx version:
#   - only Cloudflare's addresses (and this machine) get an answer, everybody else is cut off
#   - certificate: /etc/caddy/rysteria-origin.pem + .key (Cloudflare Origin certificate) when there,
#     else the self-signed /etc/caddy/rysteria-selfsigned.pem + .key (Cloudflare SSL mode "Full")
#   - with remote-master.env, api-game goes to the master on the db machine over TLS with the read-only key
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
S="$HOME/.rysteria-secrets"
DOMAIN="$(sed -n 's/^DOMAIN=//p' "$S/common.env")"
[ -n "$DOMAIN" ] || { echo "DOMAIN is not set in $S/common.env" >&2; exit 1; }
CADDY="$(command -v caddy)" || { echo "caddy is not installed" >&2; exit 1; }

cert=/etc/caddy/rysteria-origin.pem key=/etc/caddy/rysteria-origin.key
if ! sudo test -f "$cert" || ! sudo test -f "$key"; then
    cert=/etc/caddy/rysteria-selfsigned.pem; key=/etc/caddy/rysteria-selfsigned.key
    if ! sudo test -f "$cert" || ! sudo openssl x509 -in "$cert" -noout -ext subjectAltName 2>/dev/null | grep -q "\*\.$DOMAIN"; then
        echo "==> making a self-signed certificate for *.$DOMAIN (10 years)"
        sudo openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -keyout "$key" -out "$cert" \
            -subj "/CN=$DOMAIN" -addext "subjectAltName=DNS:*.$DOMAIN,DNS:$DOMAIN" 2>/dev/null
    fi
fi
sudo chown root:caddy "$cert" "$key"; sudo chmod 640 "$cert" "$key"

cf="$( { curl -fsS -m 10 https://www.cloudflare.com/ips-v4; echo; curl -fsS -m 10 https://www.cloudflare.com/ips-v6; } 2>/dev/null | grep -E '^[0-9a-f:.]+/[0-9]+$' || true)"
[ -n "$cf" ] || cf="173.245.48.0/20 103.21.244.0/22 103.22.200.0/22 103.31.4.0/22 141.101.64.0/18 108.162.192.0/18 190.93.240.0/20 188.114.96.0/20 197.234.240.0/22 198.41.128.0/17 162.158.0.0/15 104.16.0.0/13 104.24.0.0/14 172.64.0.0/13 131.0.72.0/22 2400:cb00::/32 2606:4700::/32 2803:f800::/32 2405:b500::/32 2405:8100::/32 2a06:98c0::/29 2c0f:f248::/32"

master_port="$(awk '$1 !~ /^#/ && $2 == "master" { print $4 }' scripts/common/servers.conf)"
remote=0; [ -f "$S/remote-master.env" ] && remote=1
rget() { sed -n "s/^$1=//p" "$S/remote-master.env"; }

tmp="$(mktemp)"
{
    echo "# written by scripts/oracle-caddy-game.sh from scripts/common/servers.conf: do not edit"
    echo "(rys_site) {"
    echo "	@rys_not_cf not remote_ip 127.0.0.1/32 ::1/128 $(echo $cf)"
    echo "	abort @rys_not_cf"
    echo "	tls $cert $key"
    echo "	request_body {"
    echo "		max_size 8MB"
    echo "	}"
    echo "}"
    awk '$1 !~ /^#/ && NF >= 5 && $4 ~ /^[0-9]+$/ && $5 != "-" { print $2, $4, $5 }' scripts/common/servers.conf |
        while read -r kind port hosts; do
            names=""
            IFS=',' read -ra hs <<<"$hosts"
            for h in "${hs[@]}"; do names="${names:+$names, }$h.$DOMAIN"; done
            echo
            echo "$names {"
            echo "	import rys_site"
            if [ "$kind" = master ] && [ "$remote" = 1 ]; then
                sudo install -m 644 "$(rget MASTER_CA)" /etc/caddy/rysteria-master-ca.pem
                echo "	@rys_blocked path /srv/* /ws /api/*"
                echo "	respond @rys_blocked 404"
                echo "	reverse_proxy https://$(rget MASTER_ADDR):$(rget MASTER_PORT) {"
                echo "		header_up Host {host}"
                echo "		header_up X-Proxy-Key $(rget READ_KEY)"
                echo "		header_up -X-Server-Secret"
                echo "		transport http {"
                echo "			tls_trusted_ca_certs /etc/caddy/rysteria-master-ca.pem"
                echo "			tls_server_name $(rget MASTER_TLS_NAME)"
                echo "		}"
                echo "	}"
            else
                [ "$kind" != master ] || port="$master_port"
                echo "	reverse_proxy 127.0.0.1:$port {"
                echo "		flush_interval -1"
                echo "	}"
            fi
            echo "}"
        done
} >"$tmp"
# it holds the read-only key: root and caddy only
sudo install -m 640 -o root -g caddy "$tmp" /etc/caddy/rysteria-game.caddy; rm -f "$tmp"
sudo grep -q '^import /etc/caddy/rysteria-game.caddy' /etc/caddy/Caddyfile ||
    printf '\n# the Rysteria game hostnames (scripts/oracle-caddy-game.sh)\nimport /etc/caddy/rysteria-game.caddy\n' | sudo tee -a /etc/caddy/Caddyfile >/dev/null
sudo "$CADDY" validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null
sudo systemctl reload caddy
echo "==> caddy: $(grep -c '^[a-z].*{$' /etc/caddy/rysteria-game.caddy 2>/dev/null || sudo grep -c '^[a-z].*{$' /etc/caddy/rysteria-game.caddy) game site block(s) in /etc/caddy/rysteria-game.caddy"
