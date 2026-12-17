#!/usr/bin/env bash
# Runs ON the database machine (public IP): the two public doors of the master.
#
#   443   nginx, for api-game.<domain>. Only Cloudflare is answered. Browsers have no API key, so nginx
#         passes them to the master's local port. The routes of the game servers (/srv/ and the
#         websocket /ws) go to the master's own TLS port on this machine, where every request needs an
#         API key: so game servers and test servers reach the master through this name too.
#   8443  the master itself over TLS. Closed on the firewall (everything reaches it through the name
#         above; nginx talks to it on 127.0.0.1). `--open-8443` opens it again (a way back if
#         api-game or Cloudflare are down; also add the rule to rysteria-master-nsg in Oracle).
#
#   sudo scripts/oracle-master-web.sh [domain]      (default parshwa.blog)
#   sudo scripts/oracle-master-web.sh --open-8443 [domain]
#
# PostgreSQL (5432), the key page (55560) and the local port (55554) stay on 127.0.0.1.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo" >&2; exit 1; }
OPEN_8443=0
if [ "${1:-}" = "--open-8443" ]; then OPEN_8443=1; shift; fi
[ "${1:-}" = "--close-8443" ] && shift   # (what it did is now the default)
DOMAIN="${1:-parshwa.blog}"
HOST="api-game.$DOMAIN"
# the master's own certificate authority (public): nginx checks the master's TLS port with it
CA_SRC="$(getent passwd "${SUDO_USER:-opc}" | cut -d: -f6)/.rysteria-secrets/tls/ca.pem"
CA=/etc/nginx/rysteria-master-ca.pem
CERT=/etc/nginx/rysteria-selfsigned.pem
KEY=/etc/nginx/rysteria-selfsigned.key

if ! command -v nginx >/dev/null 2>&1; then
    # a small machine: only the base repositories, no extras
    dnf -y -q --disablerepo='*' --enablerepo=ol9_baseos_latest --enablerepo=ol9_appstream \
        --setopt=install_weak_deps=False --setopt=keepcache=0 install nginx openssl
fi

install -m 644 "$CA_SRC" "$CA"

if [ ! -f "$CERT" ]; then
    # (Cloudflare SSL mode "Full" accepts it; put a Cloudflare Origin certificate here for "Full (strict)")
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -keyout "$KEY" -out "$CERT" \
        -subj "/CN=$DOMAIN" -addext "subjectAltName=DNS:*.$DOMAIN,DNS:$DOMAIN" 2>/dev/null
    chmod 600 "$KEY"
fi

ranges="$( { curl -fsS -m 10 https://www.cloudflare.com/ips-v4; echo; curl -fsS -m 10 https://www.cloudflare.com/ips-v6; } 2>/dev/null |
    grep -E '^[0-9a-f:.]+/[0-9]+$' || true)"
[ -n "$ranges" ] || ranges="173.245.48.0/20 103.21.244.0/22 103.22.200.0/22 103.31.4.0/22 141.101.64.0/18 108.162.192.0/18
190.93.240.0/20 188.114.96.0/20 197.234.240.0/22 198.41.128.0/17 162.158.0.0/15 104.16.0.0/13 104.24.0.0/14 172.64.0.0/13 131.0.72.0/22"

{
    echo "# written by scripts/oracle-master-web.sh: do not edit"
    echo 'geo $rys_from_cf {'
    echo '    default 0;'
    echo '    127.0.0.1/32 1;'
    for cidr in $ranges; do echo "    $cidr 1;"; done
    echo '}'
    echo 'server_tokens off;'
    echo '# any other hostname (or none): refused'
    echo 'server { listen 443 ssl default_server; ssl_reject_handshake on; }'
    cat <<EOF
server {
    listen 443 ssl;
    server_name $HOST;
    if (\$rys_from_cf = 0) { return 444; }
    ssl_certificate     $CERT;
    ssl_certificate_key $KEY;
    ssl_protocols TLSv1.2 TLSv1.3;
    client_max_body_size 1m;
    # the game servers and test servers, with their API key (the master asks for it, on its TLS port).
    # X-Proxy-Key is emptied: nobody may pass as the web server in front of the master
    location /srv/ {
        proxy_pass https://127.0.0.1:8443;
        proxy_http_version 1.1;
        proxy_set_header Host master.rysteria.internal;
        proxy_set_header Connection "";
        proxy_set_header X-Proxy-Key "";
        proxy_ssl_server_name on;
        proxy_ssl_name master.rysteria.internal;
        proxy_ssl_verify on;
        proxy_ssl_trusted_certificate $CA;
    }
    location = /ws {
        proxy_pass https://127.0.0.1:8443;
        proxy_http_version 1.1;
        proxy_set_header Host master.rysteria.internal;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header X-Proxy-Key "";
        proxy_ssl_server_name on;
        proxy_ssl_name master.rysteria.internal;
        proxy_ssl_verify on;
        proxy_ssl_trusted_certificate $CA;
        # (the master pings every 30 seconds, so a quiet server is not cut)
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
    }
    location /api/ { return 404; }
    location / {
        proxy_pass http://127.0.0.1:55554;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header Connection "";
        proxy_set_header X-Server-Secret "";
        proxy_set_header X-Proxy-Key "";
    }
}
EOF
} >/etc/nginx/conf.d/rysteria.conf
rm -f /etc/nginx/conf.d/default.conf
# the stock page on port 80 is not wanted
sed -i -E '/^    server \{/,/^    \}/s/^/#/' /etc/nginx/nginx.conf
setsebool -P httpd_can_network_connect 1 2>/dev/null || true
nginx -t
systemctl enable nginx >/dev/null 2>&1
systemctl restart nginx

firewall-cmd -q --permanent --add-port=443/tcp
if [ "$OPEN_8443" = 1 ]; then
    firewall-cmd -q --permanent --add-port=8443/tcp
else
    firewall-cmd -q --permanent --remove-port=8443/tcp || true
fi
firewall-cmd -q --permanent --remove-rich-rule='rule family=ipv4 source address=10.0.1.0/24 port port=8443 protocol=tcp accept' || true
firewall-cmd -q --reload
if [ "$OPEN_8443" = 1 ]; then
    echo "done: nginx serves $HOST on 443 (Cloudflare only), the master answers on 8443 too (keys only)"
else
    echo "done: nginx serves $HOST on 443 (Cloudflare only), keys work there; 8443 is closed on the firewall"
fi
