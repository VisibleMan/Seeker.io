#!/usr/bin/env bash
# Runs on the PC: makes the db machine's nginx answer vault.parshwa.blog, vault-api.parshwa.blog and
# api.parshwa.blog (POTD), in case Cloudflare's DNS sends those names to the db machine (129.146.149.10)
# instead of the game machine's Caddy. Both ways work; nothing on the game machine is touched.
#
#   scripts/oracle-vault-potd-web.sh
#
# Same rules as the Caddy blocks: vault -> :8000, vault-api -> :8001, api.<domain>/potd/ -> :8787 (everything
# else 404), only Cloudflare's addresses get an answer (the visitor IP comes from CF-Connecting-IP).
set -euo pipefail
DB="${DB_HOST:-opc@129.146.149.10}"
KEY="${SSH_KEY:-$HOME/.ssh/id_c1}"
DOMAIN="${DOMAIN:-parshwa.blog}"
SSH=(ssh -i "$KEY" -o ConnectTimeout=15 "$DB")

conf="$(cat <<CONF
# written by scripts/oracle-vault-potd-web.sh: do not edit (the "geo \$rys_from_cf" is in rysteria.conf)
map \$http_upgrade \$vp_conn { default upgrade; '' ''; }
server {
    listen 443 ssl;
    server_name vault.$DOMAIN;
    if (\$rys_from_cf = 0) { return 444; }
    ssl_certificate     /etc/nginx/rysteria-selfsigned.pem;
    ssl_certificate_key /etc/nginx/rysteria-selfsigned.key;
    ssl_protocols TLSv1.2 TLSv1.3;
    gzip on;
    # Kindle edition (static/kindle/): vault-server serves files, not folder indexes
    location = /kindle { return 308 /kindle/\$is_args\$args; }
    location = /kindle/ {
        proxy_pass http://10.0.1.14:8000/kindle/index.html;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$http_cf_connecting_ip;
    }
    location / {
        proxy_pass http://10.0.1.14:8000;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$vp_conn;
        proxy_set_header X-Real-IP \$http_cf_connecting_ip;
    }
}
server {
    listen 443 ssl;
    server_name vault-api.$DOMAIN;
    if (\$rys_from_cf = 0) { return 444; }
    ssl_certificate     /etc/nginx/rysteria-selfsigned.pem;
    ssl_certificate_key /etc/nginx/rysteria-selfsigned.key;
    ssl_protocols TLSv1.2 TLSv1.3;
    client_max_body_size 16k;
    gzip on;
    location / {
        proxy_pass http://10.0.1.14:8001;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$vp_conn;
        proxy_set_header X-Real-IP \$http_cf_connecting_ip;
    }
}
server {
    listen 443 ssl;
    server_name api.$DOMAIN;
    if (\$rys_from_cf = 0) { return 444; }
    ssl_certificate     /etc/nginx/rysteria-selfsigned.pem;
    ssl_certificate_key /etc/nginx/rysteria-selfsigned.key;
    ssl_protocols TLSv1.2 TLSv1.3;
    client_max_body_size 256k;
    gzip on;
    location /potd/ {
        proxy_pass http://10.0.1.14:8787;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header Connection "";
        proxy_set_header X-Forwarded-For \$http_cf_connecting_ip;
    }
    location / { return 404 "Not found"; }
}
CONF
)"
printf '%s\n' "$conf" | "${SSH[@]}" 'sudo tee /etc/nginx/conf.d/vault-potd.conf >/dev/null && sudo nginx -t && sudo systemctl reload nginx'
echo "ok: vault, vault-api and api.$DOMAIN answered by nginx on the db machine"
