#!/usr/bin/env bash
# Runs ON the database machine (public IP): the two public doors of the master.
#
#   443   nginx, for the website: api-game.<domain>. Only Cloudflare is answered. Browsers have no API
#         key, so nginx passes them to the master's local port; the routes of the game servers are refused.
#   8443  the master itself over TLS, for game machines anywhere. Every request needs an API key.
#
#   sudo scripts/oracle-master-web.sh [domain]      (default parshwa.blog)
#
# PostgreSQL (5432), the key page (55560) and the local port (55554) stay on 127.0.0.1.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo" >&2; exit 1; }
DOMAIN="${1:-parshwa.blog}"
HOST="api-game.$DOMAIN"
CERT=/etc/nginx/rysteria-selfsigned.pem
KEY=/etc/nginx/rysteria-selfsigned.key

if ! command -v nginx >/dev/null 2>&1; then
    # a small machine: only the base repositories, no extras
    dnf -y -q --disablerepo='*' --enablerepo=ol9_baseos_latest --enablerepo=ol9_appstream \
        --setopt=install_weak_deps=False --setopt=keepcache=0 install nginx openssl
fi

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
    # for the game servers only
    location /srv/ { return 404; }
    location = /ws { return 404; }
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
firewall-cmd -q --permanent --add-port=8443/tcp
firewall-cmd -q --permanent --remove-rich-rule='rule family=ipv4 source address=10.0.1.0/24 port port=8443 protocol=tcp accept' || true
firewall-cmd -q --reload
echo "done: nginx serves $HOST on 443 (Cloudflare only), the master answers on 8443 (keys only)"
