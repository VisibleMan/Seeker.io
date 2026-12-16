#!/usr/bin/env bash
# Run your own TEST copy of the Parteria (rrolf) and gardn game servers on Linux.
#
# Players log in with their real account: your site sends them to game.parshwa.blog, which asks them
# and hands your site a login that lasts one day. Your servers can read their saves and nothing else:
# nothing done on a test site is saved to an account, and that login does not work on the real game.
# Only game servers run here (and the web page they are played from): no database, no accounts server.
#
#   ./test-server.sh              setup, build, start: the game servers and the web page
#   ./test-server.sh setup        install what is needed (Debian/Ubuntu or Fedora/RHEL, asks for sudo)
#   ./test-server.sh build        build into .test-server/   (several minutes)
#   ./test-server.sh start        start (stop first if running)
#   ./test-server.sh stop | status
#
# Only one of the two games: add rrolf or gardn, e.g. ./test-server.sh gardn or
# ./test-server.sh start rrolf (or GAMES=gardn). Without it both are built and started.
#
# The first run writes .env (next to this script) with the basics, asking a few questions.
# Delete it to be asked again. A variable set in the shell wins over the file.
#
# You need a test key (it starts with rys_t_) from the owner of the game, as TEST_KEY.
# GitHub Codespaces: add it once as a Codespaces secret named TEST_KEY (github.com >
# Settings > Codespaces > Secrets, give it this repository) and run this: no questions.
# BIOMES="default pvp garden minigames" picks the rrolf servers to run (default: default).
# Then open the address it prints. Only port 8080 has to be reachable.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$ROOT/scripts/common/lib.sh"

[ "$(uname -s)" = Linux ] || die "this runs on Linux only"

# the two switches of a test build: the pages send players to the real site to log in, and
# gardn keeps progress to itself (the master refuses every write of a test key anyway)
export TEST_SITE=1 MASTER_READONLY=1

ENV_FILE="$ROOT/.env"
# what .env may set (a variable of the shell wins)
for k in TEST_KEY GAMES BIOMES LOGIN_URL MASTER_ADDR MASTER_PORT MASTER_TLS_NAME EMSDK_VERSION; do
    if [ -z "${!k:-}" ]; then
        v="$(env_get "$ENV_FILE" "$k" | tr -d '"\r'"'")"
        [ -z "$v" ] || export "$k=$v"
    fi
done

MASTER_ADDR="${MASTER_ADDR:-129.146.149.10}"
MASTER_PORT="${MASTER_PORT:-8443}"
MASTER_TLS_NAME="${MASTER_TLS_NAME:-master.rysteria.internal}"
LOGIN_URL="${LOGIN_URL:-https://game.parshwa.blog/link.html}"
# the version of the WebAssembly compiler the real servers are built with (newer ones may not build gardn)
EMSDK_VERSION="${EMSDK_VERSION:-6.0.12}"
# what was already chosen (shell or .env): the first run does not ask about it
given_games="${GAMES:-}"
given_biomes="${BIOMES:-}"
BIOMES="${BIOMES:-default}"

in_codespace() { [ "${CODESPACES:-}" = true ] && [ -n "${CODESPACE_NAME:-}" ]; }

# the address people open: a codespace gives every port its own
site_url() {
    if in_codespace; then
        echo "https://$CODESPACE_NAME-8080.${GITHUB_CODESPACES_PORT_FORWARDING_DOMAIN:-app.github.dev}"
    else
        local ip
        ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
        echo "http://${ip:-localhost}:8080"
    fi
}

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

biome_port() {
    case "$1" in
    default) echo 1234 ;;
    pvp) echo 1235 ;;
    garden) echo 1236 ;;
    minigames) echo 1237 ;;
    esac
}

# the page answers, and every server is still there after a moment
check_running() {
    local f i code=""
    for i in $(seq 20); do
        code="$(curl -s -m 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/health || true)"
        [ "$code" = 200 ] && break
        sleep 0.5
    done
    [ "$code" = 200 ] || die "the web page does not answer on port 8080, see $D/edge.log"
    sleep 2
    for f in "$D"/*.pid; do
        kill -0 "$(cat "$f")" 2>/dev/null || die "$(basename "$f" .pid) stopped, see ${f%.pid}.log"
    done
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
        # (a broken extra repository, as some images have, must not stop the setup)
        $SUDO apt-get update || warn "apt-get update reported errors, going on"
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

    if ! have_emcc; then
        setup_build_env_python
        log "emsdk (WebAssembly compiler) into ~/emsdk"
        [ -x "$HOME/emsdk/emsdk" ] || git clone --depth 1 https://github.com/emscripten-core/emsdk.git "$HOME/emsdk"
        "$HOME/emsdk/emsdk" install "$EMSDK_VERSION"
        "$HOME/emsdk/emsdk" activate "$EMSDK_VERSION"
    fi
    log "setup done"
}

# (.emscripten is written last: an interrupted download is taken up again)
have_emcc() { command -v emcc >/dev/null 2>&1 || [ -f "$HOME/emsdk/.emscripten" ]; }

# emsdk's own programs need the newer python too
setup_build_env_python() {
    local py
    for py in python3.12 python3.11 python3.13; do
        command -v "$py" >/dev/null 2>&1 && { export EMSDK_PYTHON="$(command -v "$py")"; return 0; }
    done
    return 0 # none: the system's python3 is used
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

check_key() {
    case "$1" in
    rys_t_*) ;;
    rys_r_*) die "that is a read key (rys_r_). A test site needs a test key (rys_t_): a read key cannot check test logins" ;;
    *) die "that is not a test key (they start with rys_t_)" ;;
    esac
}

ask_key() {
    local key
    read -rsp "Test key (rys_t_...), from the owner of the game: " key
    echo >&2
    check_key "$key"
    TEST_KEY="$key"
}

# .env with the basics for testing, once. In a codespace (or without a terminal) nothing is
# asked: everything comes from the environment and the defaults
setup_env() {
    [ ! -f "$ENV_FILE" ] || return 0
    local answer key_line="# TEST_KEY comes from the environment"
    local games="${given_games:-rrolf gardn}" biomes="$BIOMES"
    if ! in_codespace && [ -t 0 ]; then
        log "first run: a few questions (Enter takes the answer in [brackets])"
        if [ -z "${TEST_KEY:-}" ]; then
            ask_key
            key_line="TEST_KEY=$TEST_KEY"
        fi
        if [ -z "$chosen$given_games" ]; then
            read -rp "Which game: rrolf, gardn or both [both]: " answer
            case "$answer" in
            rrolf | gardn) games="$answer" ;;
            "" | both) games="rrolf gardn" ;;
            *) die "answer rrolf, gardn or both" ;;
            esac
        fi
        if [ -z "$given_biomes" ] && [[ "${chosen:-$games}" == *rrolf* ]]; then
            read -rp "rrolf servers: default pvp garden minigames [default]: " answer
            biomes="${answer:-default}"
            for answer in $biomes; do biome_flags "$answer" >/dev/null; done
        fi
        GAMES="$games"
        BIOMES="$biomes"
    fi
    (
        umask 077
        cat >"$ENV_FILE" <<ENV
# written by test-server.sh on the first run: change it, or delete it to be asked again
$key_line
GAMES=$(echo $games)
BIOMES=$(echo $biomes)
ENV
    )
    log "wrote $ENV_FILE"
}

read_key() {
    if [ -z "${TEST_KEY:-}" ]; then
        if in_codespace; then
            die "no TEST_KEY. Add a Codespaces secret named TEST_KEY (github.com > Settings > Codespaces > Secrets, give it this repository), then restart the codespace. Or: export TEST_KEY=rys_t_... and run this again"
        fi
        [ -t 0 ] || die "no TEST_KEY: put TEST_KEY=rys_t_... in $ENV_FILE"
        ask_key
        printf 'TEST_KEY=%s\n' "$TEST_KEY" >>"$ENV_FILE"
        chmod 600 "$ENV_FILE"
    fi
    check_key "$TEST_KEY"
}

# something setup installs is missing
need_setup() {
    local c
    for c in git curl cmake make clang pkg-config node npm; do
        command -v "$c" >/dev/null 2>&1 || return 0
    done
    pkg-config --exists libwebsockets || return 0
    [ "$(node -p 'process.versions.node.split(".")[0]')" -ge 18 ] || return 0
    have_emcc || return 0
    return 1
}

start_one() { # <name> <folder> <command...>   (the environment is the caller's)
    local name="$1" dir="$2"
    shift 2
    # (its own session, so closing the terminal does not end it: Node does not keep to nohup)
    (cd "$dir" && { setsid nohup "$@" >>"$D/$name.log" 2>&1 </dev/null & echo $! >"$D/$name.pid"; })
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
    local code b key
    read_key
    key="$TEST_KEY"
    code="$(printf 'X-Server-Secret: %s\n' "$key" | curl -s -m 15 -o /dev/null -w '%{http_code}' --cacert "$CA" \
        --connect-to "$MASTER_TLS_NAME:$MASTER_PORT:$MASTER_ADDR:$MASTER_PORT" -H @- "https://$MASTER_TLS_NAME:$MASTER_PORT/health" || true)"
    [ "$code" = 200 ] || die "could not connect to the accounts server with this key (answer: $code; 401 = the key is wrong or revoked)"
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
    local rrolf_ports=""
    if has_game rrolf; then
        for b in $BIOMES; do rrolf_ports="$rrolf_ports,$(biome_port "$b")"; done
    fi
    EDGE_PORT=8080 EDGE_BIND=0.0.0.0 CLIENT_DIR="$client" GARDN_PORT=9001 EDGE_RROLF_PORTS="${rrolf_ports#,}" \
        start_one edge "$T/edge" node edge.js
    check_running
    local url
    url="$(site_url)"
    log "running: $GAMES. Open $url"
    ! { has_game rrolf && has_game gardn; } || log "gardn is at $url/gardn/"
    if in_codespace; then
        log "(the address is yours only. To let others in: Ports tab > 8080 > Port Visibility > Public)"
    fi
    log "stop with ./test-server.sh stop"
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
pick_games() {
    GAMES="$(echo ${chosen:-${GAMES:-rrolf gardn}})"
    for g in $GAMES; do
        case "$g" in rrolf | gardn) ;; *) die "GAMES is rrolf, gardn or both of them, not $g" ;; esac
    done
}
pick_games

case "$command" in
all)
    in_codespace && log "GitHub codespace $CODESPACE_NAME"
    setup_env
    pick_games
    # (fail before a long build, not after it)
    read_key
    ! need_setup || do_setup
    do_build
    do_start
    ;;
setup) do_setup ;;
build) do_build ;;
start)
    setup_env
    pick_games
    do_start
    ;;
stop) do_stop ;;
status) do_status ;;
*) die "$usage" ;;
esac
