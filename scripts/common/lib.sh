#!/usr/bin/env bash
# Shared helpers for the deployment scripts. Sourced, never executed.
# Works with bash 3.2 (macOS) and newer.
#
# The one rule: nothing in here edits game or server source. Everything lands in
#   <repo>/builds/<os>-<arch>/      (disposable, see clean-builds.sh)
#   ~/.rysteria-secrets/            (kept; never touched by builds or cleans)

set -euo pipefail

RS_COMMON_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RS_ROOT="$(cd "$RS_COMMON_DIR/../.." && pwd)"
RS_REPO_URL="${RS_REPO_URL:-https://github.com/parshwa282011/rysteria-gardn-merged.git}"
RS_SECRETS_DIR="${SECRETS_DIR:-$HOME/.rysteria-secrets}"
RS_DRY_RUN="${RS_DRY_RUN:-0}"
RS_FORCE="${RS_FORCE:-0}"

log() { printf '==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# Runs a command, or only prints it with --dry-run.
run() {
    if [ "$RS_DRY_RUN" = 1 ]; then
        printf '[dry-run]'
        printf ' %q' "$@"
        printf '\n'
    else
        "$@"
    fi
}

# Handles the flags every script shares; leftovers are kept in RS_ARGS.
RS_ARGS=()
parse_common_flags() {
    RS_ARGS=()
    for arg in "$@"; do
        case "$arg" in
        --dry-run) RS_DRY_RUN=1 ;;
        --force) RS_FORCE=1 ;;
        *) RS_ARGS+=("$arg") ;;
        esac
    done
    # child scripts (sync-repo.sh ...) inherit the choice
    export RS_DRY_RUN RS_FORCE
}

# ---------------------------------------------------------------- platform

detect_platform() {
    local uname_s uname_m
    uname_s="$(uname -s)"
    uname_m="$(uname -m)"
    case "$uname_s" in
    Darwin) RS_OS=macos ;;
    Linux)
        # Debian family: Debian, Ubuntu, Raspberry Pi OS. WSL Ubuntu counts.
        # Red Hat family (Oracle Linux, Fedora, RHEL, Rocky, Alma) is treated the same for
        # build and run (setup is scripts/oracle-cloud-init.sh, not debian/setup.sh)
        if [ -r /etc/os-release ] && grep -qiE 'debian|ubuntu|raspbian|fedora|rhel|centos' /etc/os-release; then
            RS_OS=debian
        else
            die "unsupported Linux (only Debian/Ubuntu/Raspberry Pi OS and Oracle Linux/RHEL are supported)"
        fi
        ;;
    *) die "unsupported OS $uname_s (on Windows use scripts/windows/*.ps1)" ;;
    esac
    case "$uname_m" in
    arm64 | aarch64) RS_ARCH=arm64 ;;
    x86_64 | amd64) RS_ARCH=amd64 ;;
    armv7l | armv6l) RS_ARCH=armhf ;;
    *) RS_ARCH="$uname_m" ;;
    esac
    RS_IS_PI=0
    if [ -r /proc/device-tree/model ] && grep -qi 'raspberry' /proc/device-tree/model 2>/dev/null; then
        RS_IS_PI=1
    fi
    RS_TARGET="$RS_ROOT/builds/$RS_OS-$RS_ARCH"
    RS_WORK="$RS_ROOT/builds/.work/$RS_OS-$RS_ARCH"
    export RS_WORK
    RS_RUN="$RS_TARGET/run"

    if [ "$RS_OS" = macos ]; then
        RS_JOBS="$(sysctl -n hw.ncpu)"
    else
        RS_JOBS="$(nproc)"
    fi
    # a Pi runs out of memory long before it runs out of cores
    if [ "$RS_IS_PI" = 1 ] && [ "$RS_JOBS" -gt 2 ]; then
        RS_JOBS=2
    fi
}

# Homebrew's compilers do not look in /opt/homebrew by themselves
setup_build_env() {
    if [ "$RS_OS" = macos ] && command -v brew >/dev/null 2>&1; then
        local prefix
        prefix="$(brew --prefix)"
        export CPATH="$prefix/opt/curl/include:$prefix/include${CPATH:+:$CPATH}"
        export LIBRARY_PATH="$prefix/opt/curl/lib:$prefix/lib${LIBRARY_PATH:+:$LIBRARY_PATH}"
        local pc="$prefix/lib/pkgconfig"
        local keg
        for keg in libpq mongo-c-driver libsodium libwebsockets curl; do
            [ -d "$prefix/opt/$keg/lib/pkgconfig" ] && pc="$prefix/opt/$keg/lib/pkgconfig:$pc"
        done
        export PKG_CONFIG_PATH="$pc${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
        # emscripten's closure compiler needs java
        command -v java >/dev/null 2>&1 || export PATH="$prefix/opt/openjdk/bin:$PATH"
    fi
    # emscripten's closure compiler needs Java 21+; a JRE unpacked in ~/.local/jdk21 (Debian 12 only has 17) comes first
    [ -x "$HOME/.local/jdk21/bin/java" ] && export PATH="$HOME/.local/jdk21/bin:$PATH"
    # emsdk wants python 3.10+; Oracle Linux 9 only has 3.9 as python3, so python3.11/3.12 is used for it
    if [ -z "${EMSDK_PYTHON:-}" ]; then
        local py
        for py in python3.12 python3.11 python3.13; do
            command -v "$py" >/dev/null 2>&1 && { export EMSDK_PYTHON="$(command -v "$py")"; break; }
        done
    fi
    # emcc itself starts "python3": when that is older than 3.10, put a newer one first in PATH (user's ~/.local/bin only)
    if [ -n "${EMSDK_PYTHON:-}" ] && ! python3 -c 'import sys; sys.exit(sys.version_info < (3, 10))' 2>/dev/null; then
        mkdir -p "$HOME/.local/bin" && ln -sf "$EMSDK_PYTHON" "$HOME/.local/bin/python3"
        export PATH="$HOME/.local/bin:$PATH"
    fi
    # emsdk installed by debian/setup.sh
    if [ -f "$HOME/emsdk/emsdk_env.sh" ] && ! command -v emcc >/dev/null 2>&1; then
        # shellcheck disable=SC1091
        . "$HOME/emsdk/emsdk_env.sh" >/dev/null 2>&1 || true
    fi
}

need() {
    local missing=0 cmd
    for cmd in "$@"; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            warn "missing command: $cmd"
            missing=1
        fi
    done
    [ "$missing" = 0 ] || die "run scripts/$RS_OS/setup.sh first"
}

# ----------------------------------------------------------------- servers

# parallel arrays filled from servers.conf
SV_NAME=()
SV_KIND=()
SV_ARG=()
SV_PORT=()
SV_HOST=()
# split mode: the servers of the other machine (see split_get below)
RM_NAME=()
RM_PORT=()
RM_HOST=()

# ---------------------------------------------------------------- split mode
# ~/.rysteria-secrets/split.env, written by scripts/common/split.sh and not by hand,
# shares the game between two machines. Without that file none of this does anything.
#   SPLIT_ROLE=mac|pi
#   SPLIT_RUN=a,b,c        the names of servers.conf that this machine starts
#   SPLIT_BUILD_ONLY=a     built here but not started
#   SPLIT_REMOTE=a,b       served by the other machine: here they only get a forwarder
#                          (forward.js) and their route in the tunnel
#   SPLIT_REMOTE_ADDR / SPLIT_REMOTE_SSH / SPLIT_REMOTE_REPO / SPLIT_SSH_KEY
#                          where the other machine is (to forward to, to restart servers on)
#   SPLIT_MASTER_ADDR      where the master is, for the machine that does not run it
split_get() { env_get "$RS_SECRETS_DIR/split.env" "$1"; }
split_role() { split_get SPLIT_ROLE; }
split_has() { case ",$(split_get "$1")," in *",$2,"*) return 0 ;; esac; return 1; }
# the address the game servers use for the master
master_addr() {
    local a
    a="$(split_get SPLIT_MASTER_ADDR)"
    [ -n "$a" ] || a="$(common_get MASTER_HOST)"
    printf '%s' "$a"
}

# A game machine whose master runs on another machine has this file (written by
# scripts/connect-game-host.sh): where the master is, the keys, its certificate.
remote_master() { [ -f "$RS_SECRETS_DIR/remote-master.env" ]; }
remote_get() { env_get "$RS_SECRETS_DIR/remote-master.env" "$1"; }

# the settings of the host agent (scripts/common/host-agent.js): written by build.sh, and again by
# oracle-finish-game.sh, so that a new master address reaches it without a build
write_host_agent_env() {
    local d="$RS_TARGET/host-agent"
    mkdir -p "$d"
    (
        umask 077
        {
            echo "MASTER_ADDR=$(remote_get MASTER_ADDR)"
            echo "MASTER_PORT=$(remote_get MASTER_PORT)"
            echo "MASTER_TLS_NAME=$(remote_get MASTER_TLS_NAME)"
            echo "MASTER_CA=$(remote_get MASTER_CA)"
            echo "SERVER_SECRET=$(remote_get WRITE_KEY)"
            echo "RESTART_ONE=$RS_COMMON_DIR/restart-one.sh"
            echo "WS_MODULE=$RS_TARGET/gardn/node_modules/ws"
        } >"$d/.env"
    )
}

load_servers() {
    SV_NAME=()
    SV_KIND=()
    SV_ARG=()
    SV_PORT=()
    SV_HOST=()
    RM_NAME=()
    RM_PORT=()
    RM_HOST=()
    local name kind arg port host
    while read -r name kind arg port host; do
        case "$name" in '' | '#'*) continue ;; esac
        # the master is on another machine: not built or started here
        if [ "$kind" = master ] && remote_master; then continue; fi
        # a space inside the arg column shifts every column after it
        if [ "$port" != "-" ] && ! [[ "$port" =~ ^[0-9]+$ ]]; then
            die "servers.conf: the port of \"$name\" is \"$port\", not a number. Several cmake options go in one column separated by commas (-DPVP=1,-DCTF=1), not spaces"
        fi
        if [ -n "$(split_role)" ]; then
            if split_has SPLIT_REMOTE "$name"; then
                RM_NAME+=("$name")
                RM_PORT+=("$port")
                RM_HOST+=("$host")
                continue
            fi
            split_has SPLIT_RUN "$name" || split_has SPLIT_BUILD_ONLY "$name" || continue
        fi
        SV_NAME+=("$name")
        SV_KIND+=("$kind")
        SV_ARG+=("$arg")
        SV_PORT+=("$port")
        SV_HOST+=("$host")
    done <"$RS_COMMON_DIR/servers.conf"
}

# value of KEY in a KEY=VALUE file (empty if absent)
env_get() {
    local file="$1" key="$2"
    [ -f "$file" ] || return 0
    awk -F= -v k="$key" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' "$file"
}

# sets KEY=VALUE in a file (adds it when missing); keeps the rest as it is
env_set() {
    local file="$1" key="$2" value="$3" tmp
    tmp="$(mktemp)"
    awk -v k="$key" -v v="$value" -F= '
        $1 == k { print k "=" v; done = 1; next }
        { print }
        END { if (!done) print k "=" v }' "$file" >"$tmp"
    cat "$tmp" >"$file"
    rm -f "$tmp"
}

random_secret() {
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -hex 32
    else
        head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n'
    fi
}

# -------------------------------------------------------------------- secrets
# One file per server plus common.env and master.env, all outside the repo.
# Existing files are never overwritten.

write_if_missing() {
    local file="$1"
    if [ -f "$file" ]; then
        return 0
    fi
    log "creating template $file"
    if [ "$RS_DRY_RUN" = 1 ]; then
        return 0
    fi
    cat >"$file"
    chmod 600 "$file"
}

# <repo>/secrets/*.env is where you edit the values (it is git-ignored). Every
# run copies those files into the real secrets directory (~/.rysteria-secrets,
# mode 700/600), which is what the builds read.
secrets_import() {
    local src="$RS_ROOT/secrets" f
    [ -d "$src" ] || return 0
    if [ "$RS_DRY_RUN" != 1 ]; then
        umask 077
        mkdir -p "$RS_SECRETS_DIR"
        chmod 700 "$RS_SECRETS_DIR"
    fi
    for f in "$src"/*.env "$src"/*.p8 "$src"/apple-domain.txt "$src"/nodes.conf; do
        [ -f "$f" ] || continue
        log "importing $(basename "$f") from $src"
        if [ "$RS_DRY_RUN" = 1 ]; then
            printf '[dry-run] cp %q %q\n' "$f" "$RS_SECRETS_DIR/"
        else
            cp -f "$f" "$RS_SECRETS_DIR/$(basename "$f")"
            chmod 600 "$RS_SECRETS_DIR/$(basename "$f")"
        fi
    done
}

secrets_init() {
    load_servers
    log "secrets directory $RS_SECRETS_DIR"
    if [ "$RS_DRY_RUN" = 1 ]; then
        printf '[dry-run] mkdir -p %q; chmod 700\n' "$RS_SECRETS_DIR"
    else
        umask 077
        mkdir -p "$RS_SECRETS_DIR"
        chmod 700 "$RS_SECRETS_DIR"
    fi
    secrets_import
    local domain="${DOMAIN:-parshwa.blog}"

    write_if_missing "$RS_SECRETS_DIR/common.env" <<EOF
# Deployment settings shared by the scripts (not given to any server as is).
DOMAIN=$domain
# 1 = run cloudflared after the servers are up (setup.sh installs it)
CLOUDFLARED_ENABLED=0
# 1 = run.sh also starts the mail server (the "email system" folder) and exposes
# its webmail through the tunnel. scripts/<os>/mail.sh setup turns this on.
MAIL_ENABLED=0
TUNNEL_NAME=rysteria
# how cloudflared reaches Cloudflare: quic (UDP, default, best for a game), http2 (TCP,
# for a network that drops UDP) or auto. quic that does not connect falls back to http2
CLOUDFLARED_PROTOCOL=quic
# the tunnel's id (cloudflared tunnel list), used instead of the name when set
TUNNEL_ID=
# the credentials json that "cloudflared tunnel create" wrote. ~ and \$HOME work,
# so one file can serve machines with different home folders; if it is not
# there, ~/.cloudflared/<TUNNEL_NAME>.json and <TUNNEL_ID>.json are tried
TUNNEL_CREDENTIALS=~/.cloudflared/rysteria.json
# 0 = the master does not start a game server again when it drops (default 1)
RESTART_DROPPED_SERVERS=1
# how game servers and gardn reach the master from the same machine
MASTER_HOST=127.0.0.1
MASTER_PORT=55554
MASTER_TLS=0
# baked into the clients at build time
CLIENT_API_URL=https://api-game.$domain/
GARDN_WS_URL=wss://game.$domain/gardn/
EOF

    local master_example="$RS_ROOT/rrolf/MasterServer/c/.env.example"
    if ! remote_master && [ ! -f "$RS_SECRETS_DIR/master.env" ] && [ "$RS_DRY_RUN" != 1 ]; then
        log "creating template $RS_SECRETS_DIR/master.env (secrets generated)"
        cat "$master_example" >"$RS_SECRETS_DIR/master.env"
        chmod 600 "$RS_SECRETS_DIR/master.env"
        env_set "$RS_SECRETS_DIR/master.env" SERVER_SECRET "$(random_secret)"
        env_set "$RS_SECRETS_DIR/master.env" TOKEN_SECRET_1 "$(random_secret)"
        env_set "$RS_SECRETS_DIR/master.env" TOKEN_SECRET_2 "$(random_secret)"
        env_set "$RS_SECRETS_DIR/master.env" OTP_PEPPER "$(random_secret)"
        env_set "$RS_SECRETS_DIR/master.env" ALLOWED_ORIGINS "https://game.$domain"
        env_set "$RS_SECRETS_DIR/master.env" CLIENT_URL "https://game.$domain/"
        env_set "$RS_SECRETS_DIR/master.env" DISCORD_REDIRECT_URI "https://api-game.$domain/oauth/discord/callback"
        warn "edit $RS_SECRETS_DIR/master.env: database URI and Discord keys"
    fi

    mail_secrets_init "$domain"

    local i name kind arg port
    for ((i = 0; i < ${#SV_NAME[@]}; i++)); do
        name="${SV_NAME[$i]}"
        kind="${SV_KIND[$i]}"
        arg="${SV_ARG[$i]}"
        port="${SV_PORT[$i]}"
        case "$kind" in
        master) continue ;; # master.env is the whole file
        rrolf)
            write_if_missing "$RS_SECRETS_DIR/$name.env" <<EOF
# $name: values for this game server only. The mode and port ($port) are
# compiled in. SERVER_SECRET and the master address are added from master.env /
# common.env when the build copies this file to builds/.
EOF
            ;;
        gardn)
            write_if_missing "$RS_SECRETS_DIR/$name.env" <<EOF
# $name: server specific values only (the shared secret comes from master.env).
EOF
            ;;
        edge)
            write_if_missing "$RS_SECRETS_DIR/$name.env" <<EOF
# $name: public web server for the rrolf client and gardn.
EDGE_PORT=$port
EOF
            ;;
        esac
    done
}

# mail.env: settings for the mail server in "email system/". mail.sh copies the
# parts docker compose needs into "email system/.env".
mail_secrets_init() {
    local domain="$1"
    write_if_missing "$RS_SECRETS_DIR/mail.env" <<EOF
# Mail server. Fill this in, then run scripts/<os>/mail.sh setup
MAIL_DOMAIN=$domain
MAIL_HOSTNAME=mail.$domain
# blank = the public IPv4 address is detected automatically
SERVER_IP=
# Let's Encrypt writes here about certificate problems
CERT_EMAIL=
# Cloudflare API token with Zone > DNS > Edit for $domain (creates the DNS records)
CLOUDFLARE_API_TOKEN=
# webmail is served at https://<WEBMAIL_HOST>.$domain through the tunnel
WEBMAIL_HOST=webmail
WEBMAIL_PORT=8989
TZ=UTC
# mailboxes to create, space separated address:password, for example
# MAIL_ACCOUNTS=you@$domain:change-me noreply@$domain:change-me
MAIL_ACCOUNTS=
EOF
}

check_secrets_ready() {
    [ -d "$RS_SECRETS_DIR" ] || die "no $RS_SECRETS_DIR: run scripts/$RS_OS/setup.sh first"
    if remote_master; then
        local k
        for k in MASTER_ADDR MASTER_PORT WRITE_KEY; do
            [ -n "$(remote_get $k)" ] || die "remote-master.env has no $k"
        done
        # (MASTER_TLS_NAME and MASTER_CA only when the master has a certificate of its own, as at
        # its own address and port 8443; at api-game.<domain> the normal certificate is used)
        [ -z "$(remote_get MASTER_CA)" ] || [ -f "$(remote_get MASTER_CA)" ] ||
            die "the master certificate $(remote_get MASTER_CA) is missing"
        return 0
    fi
    [ -f "$RS_SECRETS_DIR/master.env" ] || die "missing $RS_SECRETS_DIR/master.env"
    local db_type uri
    db_type="$(env_get "$RS_SECRETS_DIR/master.env" DB_TYPE)"
    case "$db_type" in
    postgres) uri="$(env_get "$RS_SECRETS_DIR/master.env" POSTGRES_URI)" ;;
    mongo) uri="$(env_get "$RS_SECRETS_DIR/master.env" MONGO_URI)" ;;
    *) die "DB_TYPE in master.env must be postgres or mongo" ;;
    esac
    case "$uri" in
    '' | *user:password*)
        [ "$RS_DRY_RUN" = 1 ] || die "set the $db_type connection string in $RS_SECRETS_DIR/master.env"
        ;;
    esac
}

common_get() { # <key> [default]
    local v
    v="$(env_get "$RS_SECRETS_DIR/common.env" "$1")"
    printf '%s' "${v:-${2:-}}"
}

# The tunnel's credentials file. common.env is the same on every machine but the
# home folder is not (/Users/x on a Mac, /home/y on a Pi), so ~ and $HOME work in
# TUNNEL_CREDENTIALS, and when the file is not where it says, the places
# cloudflared puts it are tried: <TUNNEL_NAME>.json and <TUNNEL_ID>.json in
# ~/.cloudflared. Prints the path, or nothing.
tunnel_credentials() {
    local path name id candidate
    path="$(common_get TUNNEL_CREDENTIALS)"
    path="${path/#\~/$HOME}"
    path="${path//\$HOME/$HOME}"
    name="$(common_get TUNNEL_NAME)"
    id="$(common_get TUNNEL_ID)"
    for candidate in "$path" "$HOME/.cloudflared/$name.json" "$HOME/.cloudflared/$id.json"; do
        case "$candidate" in '' | */.json) continue ;; esac
        if [ -f "$candidate" ]; then
            printf '%s' "$candidate"
            return 0
        fi
    done
    return 1
}
# The cloudflared config: the tunnel, its credentials and one route per hostname,
# to the port of the server on this machine. In split mode the servers of the other
# machine are listed too: their ports here belong to forwarders (forward.js), so the
# routes of both machines are the same as without split mode.
write_tunnel_config() { # <file> <tunnel id or name> <credentials file>
    local out="$1" ref="$2" creds="$3" domain i h hosts all_hosts all_ports
    domain="$(common_get DOMAIN)"
    all_hosts=("${SV_HOST[@]}" ${RM_HOST[@]+"${RM_HOST[@]}"})
    all_ports=("${SV_PORT[@]}" ${RM_PORT[@]+"${RM_PORT[@]}"})
    {
        echo "tunnel: $ref"
        echo "credentials-file: $creds"
        echo "ingress:"
        for ((i = 0; i < ${#all_hosts[@]}; i++)); do
            [ "${all_hosts[$i]}" = "-" ] && continue
            # several hostnames may share one server: "hc-game,default-game"
            IFS=',' read -ra hosts <<<"${all_hosts[$i]}"
            for h in "${hosts[@]}"; do
                echo "  - hostname: $h.$domain"
                echo "    service: http://127.0.0.1:${all_ports[$i]}"
            done
        done
        # webmail for the mail server (SMTP/IMAP cannot go through a tunnel)
        if mail_enabled && [ -n "$(mail_get WEBMAIL_HOST)" ]; then
            echo "  - hostname: $(mail_get WEBMAIL_HOST).$domain"
            echo "    service: http://127.0.0.1:$(mail_get WEBMAIL_PORT)"
        fi
        # ssh through the tunnel: ssh.<domain> reaches this machine's sshd. Only for people who
        # pass Cloudflare Access and have cloudflared (see scripts/README.md)
        if [ -n "$(common_get SSH_HOST)" ]; then
            echo "  - hostname: $(common_get SSH_HOST).$domain"
            echo "    service: ssh://127.0.0.1:$(common_get SSH_PORT 22)"
        fi
        echo "  - service: http_status:404"
    } >"$out"
}

# A Raspberry Pi has no clock that keeps the time while it is off. Until the time
# service has set it, the TLS connection of cloudflared to Cloudflare is refused
# (certificates "not yet valid"), so the tunnel is started after it. Waits at most 45
# seconds, and not at all where no time service is meant to set the clock.
wait_for_clock() {
    command -v timedatectl >/dev/null 2>&1 || return 0
    [ "$(timedatectl show -p NTP --value 2>/dev/null)" = yes ] || return 0
    local i
    for i in $(seq 1 45); do
        [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = yes ] && return 0
        [ "$i" != 1 ] || log "waiting for the clock to be set (cloudflared needs the right time)"
        sleep 1
    done
    warn "the clock is still not synchronised: cloudflared may be refused until it is"
}
# This machine's name: $RS_NODE, else the first line of ~/.rysteria-secrets/node-name (or sync-node, as
# it used to be called), else the short host name. REMOTE_COPY_NODE in common.env is compared with it.
node_name() {
    local name="${RS_NODE:-}" f
    for f in node-name sync-node; do
        if [ -z "$name" ] && [ -f "$RS_SECRETS_DIR/$f" ]; then
            name="$(head -n1 "$RS_SECRETS_DIR/$f")"
        fi
    done
    [ -n "$name" ] || name="$(hostname -s 2>/dev/null || hostname)"
    printf '%s' "$name" | tr 'A-Z' 'a-z' | tr -d '[:space:]'
}

# The database copier (remote-copy.py) runs on ONE machine: the one named by REMOTE_COPY_NODE in common.env, and
# only when master.env has a REMOTE_POSTGRES_URI. A machine that is not it never copies, so a spare machine with
# an old database can not overwrite the online one.
copier_enabled() {
    [ -n "$(env_get "$RS_SECRETS_DIR/master.env" REMOTE_POSTGRES_URI)" ] || return 1
    [ "$(common_get REMOTE_COPY_NODE | tr 'A-Z' 'a-z')" = "$(node_name)" ]
}
mail_get() { env_get "$RS_SECRETS_DIR/mail.env" "$1"; }
mail_enabled() { [ "$(common_get MAIL_ENABLED)" = 1 ]; }

# Writes <dest>/.env for one server. Servers only receive what they need: game
# servers and gardn get the shared secret and the master address, never the
# database credentials, token secrets or Discord keys.
compose_env() {
    local name="$1" kind="$2" dest="$3"
    local env_file="$dest/.env"
    if [ "$RS_DRY_RUN" = 1 ]; then
        printf '[dry-run] compose %s/.env for %s\n' "$dest" "$name"
        return 0
    fi
    (
        umask 077
        case "$kind" in
        master)
            cat "$RS_SECRETS_DIR/master.env" >"$env_file"
            # a game server that drops its connection without saying it is
            # stopping is started again, once (restart-one.sh). Off with
            # RESTART_DROPPED_SERVERS=0 in common.env
            if [ "$(common_get RESTART_DROPPED_SERVERS)" = 0 ]; then
                env_set "$env_file" RESTART_COMMAND ""
            else
                env_set "$env_file" RESTART_COMMAND "\"$RS_COMMON_DIR/restart-one.sh\" {name}"
            fi
            # only this many rrolf servers run at once: the master starts one when a player
            # asks for it, and it stops itself when empty. MAX_GAME_SERVERS=0 in
            # common.env: all of them always run
            env_set "$env_file" ON_DEMAND_MAX "$(common_get MAX_GAME_SERVERS 2)"
            env_set "$env_file" START_COMMAND "\"$RS_COMMON_DIR/restart-one.sh\" {name}"
            # split mode: the other machine's game servers reach this master over the LAN
            if [ "$(split_role)" = mac ]; then
                env_set "$env_file" BIND_ADDRESS ""
            fi
            # the online database is the copier's, not the master's
            env_set "$env_file" REMOTE_POSTGRES_URI ""
            ;;
        copier)
            {
                echo "POSTGRES_URI=$(env_get "$RS_SECRETS_DIR/master.env" POSTGRES_URI)"
                echo "REMOTE_POSTGRES_URI=$(env_get "$RS_SECRETS_DIR/master.env" REMOTE_POSTGRES_URI)"
                echo "REMOTE_COPY_INTERVAL=$(common_get REMOTE_COPY_INTERVAL 1800)"
                echo "REMOTE_COPY_STATE=$RS_SECRETS_DIR/remote-copy-state.json"
            } >"$env_file"
            ;;
        rrolf)
            {
                if remote_master; then
                    echo "SERVER_SECRET=$(remote_get WRITE_KEY)"
                    echo "RR_API_HOST=$(remote_get MASTER_ADDR)"
                    echo "RR_API_PORT=$(remote_get MASTER_PORT)"
                    echo "RR_API_TLS=1"
                    echo "RR_API_TLS_NAME=$(remote_get MASTER_TLS_NAME)"
                    echo "RR_API_CA=$(remote_get MASTER_CA)"
                else
                    echo "SERVER_SECRET=$(env_get "$RS_SECRETS_DIR/master.env" SERVER_SECRET)"
                    echo "RR_API_HOST=$(master_addr)"
                    echo "RR_API_PORT=$(common_get MASTER_PORT)"
                    echo "RR_API_TLS=$(common_get MASTER_TLS)"
                fi
                # the master knows the server by this name (chat, restarts)
                echo "RR_SERVER_NAME=$name"
                [ "$(common_get MAX_GAME_SERVERS 2)" = 0 ] ||
                    echo "RR_IDLE_SHUTDOWN_SECONDS=$(common_get IDLE_SHUTDOWN_SECONDS 30)"
                cat "$RS_SECRETS_DIR/$name.env"
            } >"$env_file"
            ;;
        gardn)
            local scheme=http
            [ "$(common_get MASTER_TLS)" = 1 ] && scheme=https
            {
                if remote_master; then
                    echo "SERVER_SECRET=$(remote_get WRITE_KEY)"
                    echo "MASTER_URL=https://$(remote_get MASTER_ADDR):$(remote_get MASTER_PORT)"
                    echo "MASTER_TLS_NAME=$(remote_get MASTER_TLS_NAME)"
                    echo "MASTER_CA=$(remote_get MASTER_CA)"
                else
                    echo "SERVER_SECRET=$(env_get "$RS_SECRETS_DIR/master.env" SERVER_SECRET)"
                    echo "MASTER_URL=$scheme://$(common_get MASTER_HOST):$(common_get MASTER_PORT)"
                fi
                cat "$RS_SECRETS_DIR/$name.env"
            } >"$env_file"
            ;;
        edge)
            {
                cat "$RS_SECRETS_DIR/$name.env"
                echo "CLIENT_DIR=$RS_TARGET/rrolf-client"
                echo "GARDN_PORT=$(server_port gardn)"
                # the edge starts gardn again when it does not answer
                if [ "$(common_get RESTART_DROPPED_SERVERS)" != 0 ]; then
                    echo "GARDN_RESTART_COMMAND=\"$RS_COMMON_DIR/restart-one.sh\" gardn"
                fi
            } >"$env_file"
            ;;
        esac
    )
    chmod 600 "$env_file"
}

server_port() {
    local i
    for ((i = 0; i < ${#SV_NAME[@]}; i++)); do
        if [ "${SV_KIND[$i]}" = "$1" ] || [ "${SV_NAME[$i]}" = "$1" ]; then
            echo "${SV_PORT[$i]}"
            return 0
        fi
    done
}

# ------------------------------------------------------------------ processes

pid_file() { echo "$RS_RUN/$1.pid"; }

is_running() {
    local file pid
    file="$(pid_file "$1")"
    [ -f "$file" ] || return 1
    pid="$(cat "$file" 2>/dev/null || true)"
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}

any_running() {
    [ -d "$RS_RUN" ] || return 1
    local f name
    for f in "$RS_RUN"/*.pid; do
        [ -e "$f" ] || continue
        name="$(basename "$f" .pid)"
        is_running "$name" && return 0
    done
    return 1
}
