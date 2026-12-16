#!/usr/bin/env bash
# Builds everything the game machine runs HERE (the machine is a 500 MB x86_64 micro: it cannot
# compile, and dnf there runs out of memory), sends the result and restarts the servers.
#
#   rrolf servers   Docker, linux/amd64 Oracle Linux 9 (with the runtime library RPMs they need)
#   clients, gardn  emscripten on this Mac (the output is the same on every CPU)
#
#   scripts/deploy-game.sh                     build, send, restart
#   scripts/deploy-game.sh --skip-clients      only the rrolf servers (keeps the clients built last time)
#   scripts/deploy-game.sh --no-build          send what was built last time
#   scripts/deploy-game.sh --no-start          do not restart
#   scripts/deploy-game.sh --servers "gardn"   restart only these (names from servers.conf)
#
# The game machine is the "game" line of secrets/oracle.conf. On it: ~/rysteria-gardn-merged holds
# only scripts/ and builds/debian-amd64/, secrets are in ~/.rysteria-secrets (pushed from secrets/*.env
# when it has none, or with --secrets), Caddy serves the hostnames (scripts/oracle-caddy-game.sh) and
# the user service "rysteria" runs the servers.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
KEY="${SSH_KEY:-$HOME/.ssh/id_c1}"
CONF="$ROOT/secrets/oracle.conf"
BUILD=1; CLIENTS=1; START=1; SECRETS=0; ONLY=""
while [ $# -gt 0 ]; do
    case "$1" in
    --skip-clients) CLIENTS=0 ;;
    --no-build) BUILD=0 ;;
    --no-start) START=0 ;;
    --secrets) SECRETS=1 ;;
    --servers) shift; ONLY="${1:?--servers needs names}" ;;
    --key) shift; KEY="${1:?}" ;;
    -h | --help) sed -n 2,/^set/p "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option $1 (see --help)" >&2; exit 2 ;;
    esac
    shift
done

say() { printf '\n==> %s\n' "$*"; }
die() { printf '\nerror: %s\n' "$*" >&2; exit 1; }
host="$(awk '$1 !~ /^#/ && $2 == "game" { print $3; exit }' "$CONF")"
[ -n "$host" ] || die "no game machine in $CONF"
SSH=(ssh -i "$KEY" -o BatchMode=yes -o LogLevel=ERROR -o ServerAliveInterval=30)
on() { "${SSH[@]}" "$host" "$@"; }

OUT="$ROOT/builds/remote-amd64"        # what is sent: becomes builds/debian-amd64 there
WORK="$ROOT/builds/.work/remote-wasm"
SC="$ROOT/scripts/common/servers.conf"
mkdir -p "$OUT/rpms"

# ------------------------------------------------------------------ build
if [ "$BUILD" = 1 ]; then
    docker info >/dev/null 2>&1 || die "Docker is not running"
    rrolf_list="$(awk '$1 !~ /^#/ && $2 == "rrolf" { print $1 ":" $3 }' "$SC" | tr '\n' ' ')"
    grep -q PDEV <<<"$rrolf_list" && die "servers.conf asks for PDEV, which is never deployed"
    say "rrolf servers for linux/amd64 (Docker): $rrolf_list"
    # the toolchain, installed once into a local image (installing it each time is slow under emulation)
    IMG=rysteria-game-build:ol9
    if ! docker image inspect "$IMG" >/dev/null 2>&1; then
        echo "   making the build image $IMG (once)"
        printf '%s\n' 'FROM --platform=linux/amd64 oraclelinux:9' \
            'RUN dnf -y -q install oracle-epel-release-el9 && dnf -y -q --enablerepo=ol9_codeready_builder install dnf-plugins-core gcc gcc-c++ clang make cmake pkgconf-pkg-config libwebsockets-devel libcurl-devel openssl-devel && dnf clean all' |
            docker build --platform linux/amd64 -t "$IMG" -
    fi
    docker run --rm --platform linux/amd64 -e "LIST=$rrolf_list" -v "$ROOT/rrolf:/src:ro" -v "$OUT:/out" "$IMG" bash -c '
        set -e
        for e in $LIST; do
            name="${e%%:*}"; arg="${e#*:}"; extra=""
            [ "$arg" = "-" ] || extra="$(echo "$arg" | tr "," " ")"
            echo "   $name $extra"
            cmake -S /src/Server -B "/tmp/$name" -UPDEV -DDEBUG_BUILD=0 $extra >/dev/null
            cmake --build "/tmp/$name" -j4 >/dev/null
            mkdir -p "/out/$name" && cp "/tmp/$name/rrolf-server" "/out/$name/rrolf-server"
        done
        rm -f /out/rpms/*.rpm
        cd /out/rpms && dnf -q --enablerepo=ol9_codeready_builder download libwebsockets libev libuv >/dev/null 2>&1 || true
        ls /out/rpms
    '
    file "$OUT"/*/rrolf-server | grep -v x86-64 && die "a server is not x86-64"

    if [ "$CLIENTS" = 1 ]; then
        command -v emcc >/dev/null || die "no emcc (brew install emscripten)"
        source "$ROOT/scripts/common/lib.sh"
        RS_OS=macos; setup_build_env
        api="$(awk -F= '$1 == "CLIENT_API_URL" { print $2 }' secrets/common.env)"
        ws="$(awk -F= '$1 == "GARDN_WS_URL" { print $2 }' secrets/common.env)"
        gport="$(awk '$1 !~ /^#/ && $2 == "gardn" { print $4 }' "$SC")"
        hash="$(scripts/common/build-hash.sh "$ROOT")"
        jobs="$(sysctl -n hw.ncpu)"
        cb() { local src="$1" w="$2"; shift 2; cmake -S "$src" -B "$w" "$@" >/dev/null && cmake --build "$w" -j "$jobs" >/dev/null; }
        say "rrolf client (WASM), master at $api"
        cb rrolf/Client "$WORK/rrolf-client" -UPDEV -DWASM_BUILD=1 -DDEBUG_BUILD=0 -DCMAKE_C_FLAGS=-DEMSCRIPTEN "-DRR_API_URL=$api"
        say "gardn server + client (WASM), version $hash, websocket $ws"
        cb gardn/Server "$WORK/gardn-server" -DDEBUG=0 -DWASM_SERVER=1 -DGENERAL_SPATIAL_HASH=1 -DUSE_CODEPOINT_LEN=1 \
            "-DVERSION_HASH=$hash" "-DSERVER_PORT=$gport"
        cb gardn/Client "$WORK/gardn-client" -DDEBUG=0 -DUSE_CODEPOINT_LEN=1 "-DWS_URL=$ws" "-DVERSION_HASH=$hash"

        say "assembling"
        g="$OUT/gardn"; c="$OUT/rrolf-client"
        mkdir -p "$g" "$c"
        cp "$WORK"/gardn-server/gardn-server.{js,wasm} "$WORK"/gardn-client/gardn-client.{js,wasm} "$g/"
        sed "s/const versionHash = '0';/const versionHash = '$hash';/" gardn/Client/public/index.html >"$g/index.html"
        if [ ! -d "$g/node_modules/ws" ]; then
            (cd "$g" && printf '{"name":"gardn-host","private":true}' >package.json && npm install --omit=dev --no-audit --no-fund ws@8 >/dev/null)
        fi
        cp -R rrolf/Client/public/. "$c/"
        cp "$WORK"/rrolf-client/rrolf-client.{js,wasm} "$c/"
        node scripts/gen-icons.mjs --rrolf "$c" --gardn "$g" --out "$c/icons" ||
            echo "   (no petal icons this time: the stats pages show plain tiles)"
    fi
fi
mkdir -p "$OUT/edge" "$OUT/host-agent"
cp scripts/common/edge.js "$OUT/edge/edge.js"
cp scripts/common/host-agent.js "$OUT/host-agent/host-agent.js"
for d in gardn rrolf-client; do [ -d "$OUT/$d" ] || die "$OUT/$d is missing: build without --skip-clients once"; done

# ------------------------------------------------------------------ send
say "sending to $host"
on 'mkdir -p ~/rysteria-gardn-merged/builds/debian-amd64 ~/game-rpms; umask 077; mkdir -p ~/.rysteria-secrets'
if [ "$SECRETS" = 1 ] || ! on 'test -f ~/.rysteria-secrets/remote-master.env'; then
    on 'test -f ~/.rysteria-secrets/remote-master.env' || die "the game machine has no ~/.rysteria-secrets/remote-master.env: run scripts/connect-game-host.sh $host first"
    files=(); for f in secrets/*.env; do case "${f##*/}" in master.env) ;; *) files+=("$f") ;; esac; done
    rsync -q -e "${SSH[*]}" "${files[@]}" "$host:.rysteria-secrets/"
    on 'chmod 600 ~/.rysteria-secrets/*'
fi
rsync -rlpzc --delete -e "${SSH[*]}" --exclude __pycache__ scripts/ "$host:rysteria-gardn-merged/scripts/"
rsync -rlpzc -e "${SSH[*]}" --exclude rpms --exclude run --exclude .env "$OUT/" "$host:rysteria-gardn-merged/builds/debian-amd64/"
rsync -q -e "${SSH[*]}" "$OUT"/rpms/*.x86_64.rpm "$host:game-rpms/" 2>/dev/null || true

# ------------------------------------------------------------------ set up + restart
say "libraries, .env files, Caddy, service"
on "ONLY='$ONLY' START=$START bash -ls" <<'EOF'
set -eo pipefail
need=""
for f in ~/game-rpms/*.rpm; do
    [ -f "$f" ] || continue
    n="$(rpm -qp --qf "%{NAME}" "$f" 2>/dev/null)"; rpm -q "$n" >/dev/null 2>&1 || need="$need $f"
done
[ -z "$need" ] || sudo rpm -U $need
cd ~/rysteria-gardn-merged
source scripts/common/lib.sh; detect_platform; load_servers
# no cloudflared and no database copier here (Caddy is the way in, the copier is on the db machine)
env_set ~/.rysteria-secrets/common.env CLOUDFLARED_ENABLED 0
env_set ~/.rysteria-secrets/common.env REMOTE_COPY_NODE ""
for b in "$RS_TARGET"/*/rrolf-server; do ! ldd "$b" | grep "not found" || { echo "missing libraries for $b"; exit 1; }; done
for ((i = 0; i < ${#SV_NAME[@]}; i++)); do
    [ -d "$RS_TARGET/${SV_NAME[$i]}" ] && compose_env "${SV_NAME[$i]}" "${SV_KIND[$i]}" "$RS_TARGET/${SV_NAME[$i]}"
done
remote_master && write_host_agent_env
scripts/oracle-caddy-game.sh

# a user service (SELinux does not let a system service run programs from /home); linger = starts at boot
sudo loginctl enable-linger "$USER"
export XDG_RUNTIME_DIR="/run/user/$(id -u)"
mkdir -p ~/.config/systemd/user
cat > ~/.config/systemd/user/rysteria.service <<UNIT
[Unit]
Description=Rysteria game servers (rrolf, gardn, edge)
After=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
KillMode=process
TimeoutStartSec=600
Environment=PATH=/usr/local/bin:/usr/bin:/bin
ExecStart=%h/rysteria-gardn-merged/scripts/debian/run.sh
ExecStop=%h/rysteria-gardn-merged/scripts/debian/stop.sh

[Install]
WantedBy=default.target
UNIT
systemctl --user daemon-reload
systemctl --user enable rysteria >/dev/null 2>&1
[ "$START" = 1 ] || exit 0
if [ -n "$ONLY" ]; then
    for n in $ONLY; do
        if is_running "$n"; then
            pid="$(cat "$(pid_file "$n")")"; kill -TERM "$pid" 2>/dev/null || true
            for _ in $(seq 1 40); do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
            kill -KILL "$pid" 2>/dev/null || true
        fi
    done
    RS_ONLY="$ONLY" scripts/debian/run.sh 2>&1 | tail -n 8
else
    systemctl --user restart rysteria
fi
sleep 6
DOMAIN="$(env_get ~/.rysteria-secrets/common.env DOMAIN)"
for h in api-game game; do
    echo "  https://$h.$DOMAIN/ through Caddy: $(curl -sk -m 10 -o /dev/null -w '%{http_code}' --resolve "$h.$DOMAIN:443:127.0.0.1" "https://$h.$DOMAIN/" || true)"
done
echo "  api-game /health: $(curl -sk -m 10 --resolve "api-game.$DOMAIN:443:127.0.0.1" "https://api-game.$DOMAIN/health" || true)"
ps -eo pid,rss,args | grep -E "rrolf-server|gardn-server|edge.js|host-agent" | grep -v grep | cut -c1-80
free -m | sed -n 2,3p
EOF
say "done"
