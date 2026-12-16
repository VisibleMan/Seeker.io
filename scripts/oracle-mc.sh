#!/usr/bin/env bash
# Runs ON the game instance (Oracle Linux 9). The modded Minecraft server (NeoForge 1.21.1, from
# "~/mods for server" on the Mac) lives on its own block volume, mounted at /srv/mc.
#
#   scripts/oracle-mc.sh service    the systemd user unit "minecraft" (starts at boot, memory + cpu capped)
#   scripts/oracle-mc.sh nginx      plain-http block for the two web views (the Let's Encrypt challenge)
#   scripts/oracle-mc.sh certs      certificate for the two web views, then their https blocks
#   scripts/oracle-mc.sh bind       the railways API only listens on 127.0.0.1 (nginx is the way in)
#   scripts/oracle-mc.sh all        service + bind + nginx (+ certs when the DNS records exist)
#
# Names (MC_DOMAIN, default mc.parshwa.blog), all DNS-only ("grey cloud") records to this machine's IP:
#   mc.parshwa.blog                 Minecraft, port 25565 (no web server in front of it)
#   trackmap.mc.parshwa.blog        Create Track Map web view, port 3876   -> nginx 443
#   railwayapi.mc.parshwa.blog      Create Railways Navigator API, 25580   -> nginx 443
# The web views cannot be proxied by Cloudflare: its free certificate only covers *.parshwa.blog, not
# *.mc.parshwa.blog. nginx has a Let's Encrypt certificate for them instead.
set -euo pipefail

MC_DIR=/srv/mc
DOMAIN="${MC_DOMAIN:-mc.parshwa.blog}"
TRACK="trackmap.$DOMAIN"
API="railwayapi.$DOMAIN"
TRACK_PORT=3876
API_PORT=25580
LIVE="/etc/letsencrypt/live/$TRACK"

log() { echo "==> $*"; }
die() { echo "error: $*" >&2; exit 1; }

service() {
    mountpoint -q "$MC_DIR" || die "$MC_DIR is not mounted (the block volume)"
    [ -x "$MC_DIR/run.sh" ] || die "$MC_DIR/run.sh is missing: copy the server folder first"
    mkdir -p "$HOME/.config/systemd/user"
    cat >"$HOME/.config/systemd/user/minecraft.service" <<EOF
[Unit]
Description=Minecraft (NeoForge 1.21.1) server
After=network-online.target
RequiresMountsFor=$MC_DIR

[Service]
WorkingDirectory=$MC_DIR
ExecStart=$MC_DIR/run.sh
Restart=on-failure
RestartSec=20
# the world is saved when java gets the SIGTERM of "systemctl stop"
TimeoutStopSec=180
# the machine also runs the games and nginx: this server cannot take more than this
MemoryMax=15G
CPUQuota=250%

[Install]
WantedBy=default.target
EOF
    export XDG_RUNTIME_DIR="/run/user/$(id -u)"
    systemctl --user daemon-reload
    systemctl --user enable minecraft >/dev/null 2>&1
    log "service minecraft written + enabled (systemctl --user start|stop|status minecraft; logs: $MC_DIR/logs/latest.log)"
}

bind() {
    local f="$MC_DIR/config/createrailwaysnavigator-common.toml"
    [ -f "$f" ] || die "$f not found"
    sed -i 's/^\(\s*bind_address = \).*/\1"127.0.0.1"/' "$f"
    log "railways API bind_address: $(grep bind_address "$f" | tr -d '\t')"
}

nginx_http() {
    sudo mkdir -p /var/www/acme
    sudo chcon -R -t httpd_sys_content_t /var/www/acme 2>/dev/null || true
    local tmp
    tmp="$(mktemp)"
    cat >"$tmp" <<EOF
# written by scripts/oracle-mc.sh: the web views of the Minecraft server (plain http: the certificate challenge, then https)
server {
    listen 80;
    server_name $TRACK $API;
    location /.well-known/acme-challenge/ { root /var/www/acme; }
    location / { return 301 https://\$host\$request_uri; }
}
EOF
    sudo install -m 644 "$tmp" /etc/nginx/conf.d/mc-http.conf
    rm -f "$tmp"
    sudo nginx -t
    sudo systemctl reload nginx
    log "nginx: port 80 for $TRACK and $API"
}

nginx_https() {
    local tmp
    tmp="$(mktemp)"
    cat >"$tmp" <<EOF
# written by scripts/oracle-mc.sh: https for the web views (Let's Encrypt)
server {
    listen 443 ssl;
    server_name $TRACK;
    ssl_certificate     $LIVE/fullchain.pem;
    ssl_certificate_key $LIVE/privkey.pem;
    location / {
        proxy_pass http://127.0.0.1:$TRACK_PORT;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$rys_connection;
        proxy_read_timeout 3600s;
        proxy_buffering off;
    }
}
server {
    listen 443 ssl;
    server_name $API;
    ssl_certificate     $LIVE/fullchain.pem;
    ssl_certificate_key $LIVE/privkey.pem;
    client_max_body_size 1m;
    location / {
        proxy_pass http://127.0.0.1:$API_PORT;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$rys_connection;
    }
}
EOF
    sudo install -m 644 "$tmp" /etc/nginx/conf.d/mc-https.conf
    rm -f "$tmp"
    sudo nginx -t
    sudo systemctl reload nginx
    log "nginx: https for $TRACK and $API"
}

certs() {
    local ip
    ip="$(curl -fsS -m 10 https://checkip.amazonaws.com | tr -d '[:space:]')"
    for h in "$TRACK" "$API"; do
        local got
        got="$(getent ahostsv4 "$h" | awk 'NR==1 {print $1}')"
        [ "$got" = "$ip" ] || die "$h resolves to '${got:-nothing}', not to $ip: add the DNS-only (grey cloud) record first"
    done
    nginx_http
    if [ ! -d "$LIVE" ]; then
        sudo certbot certonly --webroot -w /var/www/acme -d "$TRACK" -d "$API" \
            --non-interactive --agree-tos --register-unsafely-without-email
    fi
    sudo mkdir -p /etc/letsencrypt/renewal-hooks/deploy
    printf '#!/bin/sh\nsystemctl reload nginx\n' | sudo tee /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh >/dev/null
    sudo chmod +x /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh
    # renewals twice a day (certbot only renews what is due)
    echo '17 3,15 * * * root certbot renew -q' | sudo tee /etc/cron.d/certbot-renew >/dev/null
    nginx_https
}

case "${1:-all}" in
service) service ;;
bind) bind ;;
nginx) nginx_http ;;
certs) certs ;;
all)
    service
    bind
    nginx_http
    certs || echo "(certificate later: scripts/oracle-mc.sh certs, when the DNS records exist)"
    ;;
*) die "usage: $0 service|bind|nginx|certs|all" ;;
esac
