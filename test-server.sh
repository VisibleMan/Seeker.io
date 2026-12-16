#!/usr/bin/env bash
# Run your own TEST copy of the Parteria (rrolf) and gardn game servers on Linux.
#
# Players log in with their real account: your site sends them to game.parshwa.blog, which asks them
# and hands your site a login that lasts one day. Your servers can read their saves and nothing else:
# nothing done on a test site is saved to an account, and that login does not work on the real game.
# Only game servers run here (and the web page they are played from): no database, no accounts server.
#
#   ./test-server.sh              setup, build, start
#   ./test-server.sh setup        install what is needed (Debian/Ubuntu or Fedora/RHEL, asks for sudo)
#   ./test-server.sh build        build into .test-server/   (several minutes)
#   ./test-server.sh start        start (stop first if running)
#   ./test-server.sh stop | status
#
# Only one of the two games: add rrolf or gardn, e.g. ./test-server.sh gardn or
# ./test-server.sh start rrolf (or GAMES=gardn). Without it both are built and started.
#
# You need a test key (it starts with rys_t_) from the owner of the game. It is asked for once
# and kept in .test-server/key, or give it as TEST_KEY=...
# BIOMES="default pvp garden minigames" picks the rrolf servers to run (default: default).
# Then open http://<this machine>:8080 (gardn: /gardn/). Ports 8080 and 1234-1237 must be reachable.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$ROOT/scripts/common/lib.sh"

[ "$(uname -s)" = Linux ] || die "this runs on Linux only"

# the two switches of a test build: the pages send players to the real site to log in, and
# gardn keeps progress to itself (the master refuses every write of a test key anyway)
export TEST_SITE=1 MASTER_READONLY=1

MASTER_ADDR="${MASTER_ADDR:-129.146.149.10}"
MASTER_PORT="${MASTER_PORT:-8443}"
MASTER_TLS_NAME="${MASTER_TLS_NAME:-master.rysteria.internal}"
LOGIN_URL="${LOGIN_URL:-https://game.parshwa.blog/link.html}"
BIOMES="${BIOMES:-default}"
# the version of the WebAssembly compiler the real servers are built with (newer ones may not build gardn)
EMSDK_VERSION="${EMSDK_VERSION:-6.0.12}"

D="$ROOT/.test-server"
W="$D/work"
T="$D/site"
CA="$D/master-ca.pem"

# the certificate of the accounts server (public): it is checked, so nobody can pose as it
write_ca() {
    mkdir -p "$D"
    # (MASTER_CA_FILE: another accounts server, for work on this script)
    [ -z "${MASTER_CA_FILE:-}" ] || { cp "$MASTER_CA_FILE" "$CA"; return 0; }
    cat >"$CA" <<'PEM'
-----BEGIN CERTIFICATE-----
MIIEKzCCApOgAwIBAgIUMHkVQGAg6jLOUyLGn6tnaGEnrjMwDQYJKoZIhvcNAQEL
BQAwHTEbMBkGA1UEAwwScnlzdGVyaWEgbWFzdGVyIENBMB4XDTI2MTIxNjEyNDYy
MVoXDTM2MTIxMzEyNDYyMVowHTEbMBkGA1UEAwwScnlzdGVyaWEgbWFzdGVyIENB
MIIBojANBgkqhkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAlJPuM/5Gw8/KOHp0YRLy
clSUNnb4dG97f4iVJcZKzsQyfA18ogx6qODM511epzQYxQz/f5qhCwA1vNVUramo
3ykoSsQ0ckfSbqN1GBZ1XjSdRAkyDCvW0BQHTcyaMGSY4+T70TpXwyBJSpMQALVu
B+1Q/Jfu+lZHe4DiCD5IDMLp89PjC5MZc6zVxFvJnP4CSaap7VmHYORKS8JB/dg5
ljyuT/tsyHKGIjYxps/6ZMT4g0PuByyCLn+jYK29zVVRNaM3AkTfFTEruPCD4anL
3kpkXeKZkOjRklEczIGd3CwSExvYQebcR+DbaNL/HLFGczQJ7hlic8HvoNKilIB2
8laxk3zcEuIDDz1Y+rNmYLjif2wbGcYn3MY1n3DTWZ1JLZt5DKysmtgvliEgdCBN
2B6iFzthyYV4I0Dxw7lTTmKBWHs5hWqqXEDRnfMCGDdY25IAJYdp3pymsUV/Mi66
yplpnpfMiFoUF8kWdSK9qowjD/uUGkBezDPGmOpo6ilVAgMBAAGjYzBhMB0GA1Ud
DgQWBBSDh3Wquum19XyjnDfZHAJ5RczjnzAfBgNVHSMEGDAWgBSDh3Wquum19Xyj
nDfZHAJ5RczjnzAPBgNVHRMBAf8EBTADAQH/MA4GA1UdDwEB/wQEAwICBDANBgkq
hkiG9w0BAQsFAAOCAYEAfuhvrhh0VQQsySW727lld0sjyDkvQqoCg4TAeqzq3Zzx
kXe81MMKRwnSaJCXnX74V5sqFZs3c2zHdRmHfeVxiG0aZbM195xbap1pbJuaJPuO
e3JW5tlFgVT/O7DKBwR7O9BZxFL08l2pCtEpJ1fCGwEFuwmGkaZow7sYImSnclH+
3CwK1pmH42KIqLC3vTAT/2A0SQBA0SUgD7OH4qJvGIxiUX/Cdspf5qXtEWARONXG
V/IjvSeiuo7kil/1/zrWA81bFRD56jsVYDYQVdPWwlV/NZ82IVCrkzWT4z31tEw7
2+xBaRsF2FgKijmRRKQ9powr8NxU38C4ahl3J/JFBAj9Ja2IJdsA90psMwBn/UWD
cVUqzKdHnG31n6Bt/EWNLv52sfc713UgMPQVC23HmhLNnlFW3QmBo9ogHZCv/VBP
qKhnm1+heKCd8ovTSUV1Tsuymjq7NWDLgjYEnzB8TCMzj/dg+iz+/rWLhJbTNi9W
txEoLMI+ibr4FYThLDWE
-----END CERTIFICATE-----
PEM
}

has_game() {
    case " $GAMES " in *" $1 "*) return 0 ;; esac
    return 1
}

needs() {
    local c
    for c in "$@"; do command -v "$c" >/dev/null 2>&1 || die "missing command $c: run ./test-server.sh setup"; done
}

biome_flags() {
    case "$1" in
    default) ;;
    pvp) echo "-DPVP=1" ;;
    garden) echo "-DGARDEN=1" ;;
    minigames) echo "-DMINIGAMES=1 -DCTF=1" ;;
    *) die "unknown biome $1 (default, pvp, garden, minigames)" ;;
    esac
}

SUDO=""
[ "$(id -u)" = 0 ] || SUDO=sudo

do_setup() {
    . /etc/os-release
    if command -v apt-get >/dev/null 2>&1; then
        log "packages (apt)"
        $SUDO apt-get update
        $SUDO apt-get install -y build-essential clang cmake pkg-config git curl ca-certificates python3 \
            xz-utils default-jre-headless libwebsockets-dev libcurl4-openssl-dev
    elif command -v dnf >/dev/null 2>&1; then
        log "packages (dnf)"
        local repo=()
        case "$ID" in
        ol) $SUDO dnf install -y "oracle-epel-release-el${VERSION_ID%%.*}" && repo=(--enablerepo="ol${VERSION_ID%%.*}_codeready_builder") ;;
        rhel | rocky | almalinux | centos) $SUDO dnf install -y epel-release && repo=(--enablerepo=crb) ;;
        esac
        $SUDO dnf install -y ${repo[@]+"${repo[@]}"} gcc gcc-c++ clang cmake make pkgconf-pkg-config git curl \
            python3 xz java-21-openjdk-headless libwebsockets-devel libcurl-devel
        # emscripten wants python 3.10 or newer
        python3 -c 'import sys; sys.exit(sys.version_info < (3, 10))' || $SUDO dnf install -y python3.11
    else
        die "no apt or dnf here: install a C/C++ compiler, cmake, libwebsockets, Node 18+ and emsdk yourself"
    fi

    local major=0
    command -v node >/dev/null 2>&1 && major="$(node -p 'process.versions.node.split(".")[0]')"
    if [ "$major" -lt 18 ]; then
        log "Node.js (the system one is missing or too old)"
        if command -v apt-get >/dev/null 2>&1; then
            # (as root there is no sudo, and no -E to give it)
            curl -fsSL https://deb.nodesource.com/setup_lts.x | ${SUDO:+$SUDO -E} bash -
            $SUDO apt-get install -y nodejs
        else
            $SUDO dnf module reset -y nodejs || true
            $SUDO dnf module enable -y nodejs:20 && $SUDO dnf install -y nodejs npm
        fi
    fi

    if ! command -v emcc >/dev/null 2>&1 && [ ! -d "$HOME/emsdk" ]; then
        setup_build_env_python
        log "emsdk (WebAssembly compiler) into ~/emsdk"
        git clone --depth 1 https://github.com/emscripten-core/emsdk.git "$HOME/emsdk"
        "$HOME/emsdk/emsdk" install "$EMSDK_VERSION"
        "$HOME/emsdk/emsdk" activate "$EMSDK_VERSION"
    fi
    log "setup done"
}

# emsdk's own programs need the newer python too
setup_build_env_python() {
    local py
    for py in python3.12 python3.11 python3.13; do
        command -v "$py" >/dev/null 2>&1 && { export EMSDK_PYTHON="$(command -v "$py")"; return 0; }
    done
}

make_build() { # <source> <work> <cmake options...>
    local src="$1" work="$2"
    shift 2
    cmake -S "$src" -B "$work" "$@"
    cmake --build "$work" -j "$RS_JOBS"
}

do_build() {
    detect_platform
    setup_build_env
    needs cmake git emcc node npm
    if [ ! -f "$ROOT/rrolf/Server/CMakeLists.txt" ] || [ ! -f "$ROOT/gardn/Server/CMakeLists.txt" ]; then
        git -C "$ROOT" submodule update --init
    fi
    write_ca
    mkdir -p "$W" "$T/gardn" "$T/edge" "$T/client"
    local version b flags
    version="$("$ROOT/scripts/common/build-hash.sh" "$ROOT")"

    if has_game rrolf; then
        for b in $BIOMES; do
            flags="$(biome_flags "$b")"
            log "rrolf server: $b"
            # shellcheck disable=SC2086
            make_build "$ROOT/rrolf/Server" "$W/rrolf-$b" -UPDEV -DDEBUG_BUILD=0 $flags
            mkdir -p "$T/rrolf-$b"
            # (under another name first: a running server's file cannot be written over)
            cp "$W/rrolf-$b/rrolf-server" "$T/rrolf-$b/.new" && mv -f "$T/rrolf-$b/.new" "$T/rrolf-$b/rrolf-server"
        done

        log "rrolf client"
        make_build "$ROOT/rrolf/Client" "$W/rrolf-client" -UPDEV -DWASM_BUILD=1 -DDEBUG_BUILD=0 \
            -DCMAKE_C_FLAGS=-DEMSCRIPTEN -DTEST_SITE="$TEST_SITE" "-DTEST_LOGIN_URL=$LOGIN_URL"
        cp -R "$ROOT/rrolf/Client/public/." "$T/client/"
        cp "$W/rrolf-client/rrolf-client.js" "$W/rrolf-client/rrolf-client.wasm" "$T/client/"
    fi

    if has_game gardn; then
        log "gardn server and client"
        make_build "$ROOT/gardn/Server" "$W/gardn-server" -DDEBUG=0 -DWASM_SERVER=1 -DGENERAL_SPATIAL_HASH=1 \
            -DUSE_CODEPOINT_LEN=1 "-DVERSION_HASH=$version" -DSERVER_PORT=9001
        make_build "$ROOT/gardn/Client" "$W/gardn-client" -DDEBUG=0 -DUSE_CODEPOINT_LEN=1 \
            -DWS_URL=ws://localhost:8080/gardn/ "-DVERSION_HASH=$version"
        cp "$W/gardn-server/gardn-server.js" "$W/gardn-server/gardn-server.wasm" \
            "$W/gardn-client/gardn-client.js" "$W/gardn-client/gardn-client.wasm" "$T/gardn/"
        sed -e "s/const versionHash = '0';/const versionHash = '$version';/" \
            -e "s|const testLogin = '';|const testLogin = '$LOGIN_URL';|" \
            "$ROOT/gardn/Client/public/index.html" >"$T/gardn/index.html"
        grep -qF "const testLogin = '$LOGIN_URL';" "$T/gardn/index.html" || die "could not set the login page in gardn's index.html"
        if [ ! -d "$T/gardn/node_modules/ws" ]; then
            (cd "$T/gardn" && printf '{"name":"gardn-host","private":true}' >package.json &&
                npm install --omit=dev --no-audit --no-fund ws@8)
        fi
    fi
    cp "$ROOT/scripts/common/edge.js" "$T/edge/edge.js"
    log "build done"
}

read_key() {
    local key="${TEST_KEY:-}"
    [ -n "$key" ] || { [ -f "$D/key" ] && key="$(cat "$D/key")"; }
    if [ -z "$key" ]; then
        read -rsp "Test key (rys_t_...), from the owner of the game: " key </dev/tty
        echo >&2
    fi
    case "$key" in rys_t_*) ;; *) die "that is not a test key (they start with rys_t_)" ;; esac
    mkdir -p "$D"
    (umask 077 && printf '%s\n' "$key" >"$D/key")
    printf '%s' "$key"
}

start_one() { # <name> <folder> <command...>   (the environment is the caller's)
    local name="$1" dir="$2"
    shift 2
    (cd "$dir" && { nohup "$@" >>"$D/$name.log" 2>&1 & echo $! >"$D/$name.pid"; })
    sleep 1
    kill -0 "$(cat "$D/$name.pid")" 2>/dev/null || die "$name stopped right away, see $D/$name.log"
    log "$name started (log: $D/$name.log)"
}

do_stop() {
    local f pid
    for f in "$D"/*.pid; do
        [ -f "$f" ] || continue
        pid="$(cat "$f")"
        # only what this script started (the number may belong to something else by now)
        if tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null | grep -qE 'rrolf-server|gardn-server\.js|edge\.js'; then
            kill "$pid" && log "stopped $(basename "$f" .pid)"
            # gone before anything takes its port
            for _ in $(seq 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
        fi
        rm -f "$f"
    done
}

do_status() {
    local f
    for f in "$D"/*.pid; do
        [ -f "$f" ] || { echo "nothing is running"; return 0; }
        if kill -0 "$(cat "$f")" 2>/dev/null; then echo "$(basename "$f" .pid): running"; else echo "$(basename "$f" .pid): stopped"; fi
    done
}

do_start() {
    detect_platform
    setup_build_env
    needs node curl
    if has_game gardn; then
        [ -f "$T/gardn/gardn-server.js" ] || die "gardn is not built: ./test-server.sh build gardn"
    fi
    if has_game rrolf; then
        for b in $BIOMES; do
            [ -x "$T/rrolf-$b/rrolf-server" ] || die "the rrolf $b server is not built: BIOMES=\"$BIOMES\" ./test-server.sh build rrolf"
        done
    fi
    write_ca
    local key code b
    key="$(read_key)"
    code="$(printf 'X-Server-Secret: %s\n' "$key" | curl -s -m 15 -o /dev/null -w '%{http_code}' --cacert "$CA" \
        --connect-to "$MASTER_TLS_NAME:$MASTER_PORT:$MASTER_ADDR:$MASTER_PORT" -H @- "https://$MASTER_TLS_NAME:$MASTER_PORT/health" || true)"
    [ "$code" = 200 ] || { rm -f "$D/key"; die "the accounts server did not accept this key (answer: $code)"; }
    do_stop

    if has_game gardn; then
        MASTER_URL="https://$MASTER_ADDR:$MASTER_PORT" MASTER_TLS_NAME="$MASTER_TLS_NAME" MASTER_CA="$CA" \
            SERVER_SECRET="$key" start_one gardn "$T/gardn" node gardn-server.js
    fi
    if has_game rrolf; then
        for b in $BIOMES; do
            RR_API_HOST="$MASTER_ADDR" RR_API_PORT="$MASTER_PORT" RR_API_TLS=1 RR_API_TLS_NAME="$MASTER_TLS_NAME" \
                RR_API_CA="$CA" SERVER_SECRET="$key" RR_SERVER_NAME="test-$b" \
                start_one "rrolf-$b" "$T/rrolf-$b" ./rrolf-server
        done
    fi
    # the web page: the rrolf client at /, gardn under /gardn/. Without rrolf, / leads to gardn
    local client="$T/client"
    if ! has_game rrolf; then
        client="$T/gardn-only"
        mkdir -p "$client"
        printf '<!DOCTYPE html><meta http-equiv="refresh" content="0; url=/gardn/">\n' >"$client/index.html"
    fi
    EDGE_PORT=8080 EDGE_BIND=0.0.0.0 CLIENT_DIR="$client" GARDN_PORT=9001 start_one edge "$T/edge" node edge.js
    local ip
    ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
    log "running: $GAMES. Open http://${ip:-localhost}:8080 (or http://localhost:8080)$(has_game rrolf && has_game gardn && echo '; gardn is at /gardn/')"
}

# a command and, if wanted, the game(s): in any order
usage="usage: ./test-server.sh [setup|build|start|stop|status] [rrolf|gardn|both]"
command=all
chosen=""
for a in "$@"; do
    case "$a" in
    rrolf | gardn) chosen="$chosen $a" ;;
    both) chosen="rrolf gardn" ;;
    all | setup | build | start | stop | status) command="$a" ;;
    *) die "$usage" ;;
    esac
done
GAMES="$(echo ${chosen:-${GAMES:-rrolf gardn}})"
for g in $GAMES; do
    case "$g" in rrolf | gardn) ;; *) die "GAMES is rrolf, gardn or both of them, not $g" ;; esac
done

case "$command" in
all)
    { command -v emcc >/dev/null 2>&1 || [ -d "$HOME/emsdk" ]; } || do_setup
    do_build
    do_start
    ;;
setup) do_setup ;;
build) do_build ;;
start) do_start ;;
stop) do_stop ;;
status) do_status ;;
*) die "$usage" ;;
esac
