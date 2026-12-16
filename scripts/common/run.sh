#!/usr/bin/env bash
# Starts everything that build.sh produced, detached, in this order:
#   master (waits for /health) -> rrolf game servers -> gardn -> edge
#   -> remote-copy.py, only on the machine named by REMOTE_COPY_NODE in common.env
#   -> cloudflared, only if CLOUDFLARED_ENABLED=1 in ~/.rysteria-secrets/common.env
# Each process runs in its own builds/<os>-<arch>/<name>/ folder and reads the
# .env sitting there. Logs and pid files: builds/<os>-<arch>/run/
#
# Usage: [RS_ONLY="master gardn edge"] scripts/<os>/run.sh [--dry-run]
#   RS_ONLY limits it to the named servers of servers.conf (cloudflared still starts if enabled)

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

parse_common_flags "$@"
[ "${#RS_ARGS[@]}" = 0 ] || die "unknown option ${RS_ARGS[0]}"
detect_platform
load_servers
[ -d "$RS_TARGET" ] || die "nothing built yet: run scripts/$RS_OS/build.sh"
check_secrets_ready
run mkdir -p "$RS_RUN"
# stop.sh leaves this while it stops everything, so that nothing is restarted
run rm -f "$RS_RUN/stopping"

start() { # <name> <command...> ; runs inside the server's folder
    local name="$1"
    shift
    local dir="$RS_TARGET/$name"
    [ -d "$dir" ] || die "$dir does not exist: build first"
    [ -f "$dir/.env" ] || die "$dir/.env is missing: build.sh writes it"
    if is_running "$name"; then
        log "$name already running (pid $(cat "$(pid_file "$name")"))"
        return 0
    fi
    log "starting $name"
    if [ "$RS_DRY_RUN" = 1 ]; then
        printf '[dry-run] (cd %q && nohup' "$dir"
        printf ' %q' "$@"
        printf ' >> %q 2>&1 &)\n' "$RS_RUN/$name.log"
        return 0
    fi
    (
        cd "$dir" || exit 1
        nohup "$@" >>"$RS_RUN/$name.log" 2>&1 &
        echo $! >"$(pid_file "$name")"
    )
    sleep 0.5
    is_running "$name" || die "$name exited right away, see $RS_RUN/$name.log"
}

wait_for_master() {
    [ "$RS_DRY_RUN" = 1 ] && return 0
    local port i
    port="$(server_port master)"
    for i in $(seq 1 30); do
        if curl -fsS "http://127.0.0.1:$port/health" >/dev/null 2>&1; then
            log "master is healthy"
            return 0
        fi
        sleep 1
    done
    die "master did not become healthy, see $RS_RUN/master.log"
}

# Is this the machine that has the tunnel? (always, except in split mode on the machine without the master)
is_primary_here() {
    # split mode: the machine with the master always has the tunnel, the other never
    case "$(split_role)" in mac) return 0 ;; pi) return 1 ;; esac
    return 0
}

# a server of the other machine: connections to its port here are passed on to it
start_forwarder() { # <name> <port>
    local fwd="fwd-$1" addr
    addr="$(split_get SPLIT_REMOTE_ADDR)"
    [ -n "$addr" ] || die "split.env has no SPLIT_REMOTE_ADDR"
    need node
    if is_running "$fwd"; then
        log "$fwd already running"
        return 0
    fi
    log "forwarding port $2 to $addr:$2 for $1"
    if [ "$RS_DRY_RUN" = 1 ]; then
        echo "[dry-run] nohup node $RS_COMMON_DIR/forward.js 127.0.0.1 $2 $addr $2 >> $RS_RUN/$fwd.log"
        return 0
    fi
    (
        cd "$RS_RUN" || exit 1
        nohup node "$RS_COMMON_DIR/forward.js" 127.0.0.1 "$2" "$addr" "$2" >>"$RS_RUN/$fwd.log" 2>&1 &
        echo $! >"$(pid_file "$fwd")"
    )
    sleep 0.5
    is_running "$fwd" || die "$fwd exited right away, see $RS_RUN/$fwd.log"
}

for kind in master rrolf gardn edge copier; do
    for ((i = 0; i < ${#SV_NAME[@]}; i++)); do
        [ "${SV_KIND[$i]}" = "$kind" ] || continue
        name="${SV_NAME[$i]}"
        # built here, run by the other machine
        ! split_has SPLIT_BUILD_ONLY "$name" || continue
        # RS_ONLY="master gardn edge" starts just those (the others stay as they are)
        [ -z "${RS_ONLY:-}" ] || case " $RS_ONLY " in *" $name "*) ;; *) continue ;; esac
        case "$kind" in
        master)
            start "$name" ./rysteria-master --env .env
            wait_for_master
            ;;
        rrolf)
            # on demand, the master starts them when players ask (MAX_GAME_SERVERS)
            if [ "$(common_get MAX_GAME_SERVERS 2)" = 0 ]; then start "$name" ./rrolf-server; fi
            ;;
        gardn) start "$name" node gardn-server.js ;;
        edge) start "$name" node edge.js ;;
        copier)
            # the database of this machine is copied to the online one every 30 minutes (remote-copy.py)
            copier_enabled || continue
            start "$name" python3 remote-copy.py --loop
            ;;
        esac
    done
done

# the master is on another machine: it asks this to start servers
if remote_master; then
    case " ${RS_ONLY:-host-agent} " in *" host-agent "*) start host-agent node host-agent.js ;; esac
fi

# split mode: the servers of the other machine are reached through these
for ((i = 0; i < ${#RM_NAME[@]}; i++)); do
    start_forwarder "${RM_NAME[$i]}" "${RM_PORT[$i]}"
done

# ------------------------------------------------------------------ mail server
# "email system/" (docker). A failure here must not take the game servers down.
if mail_enabled && is_primary_here; then
    "$RS_COMMON_DIR/mail.sh" start || warn "mail server did not start (see: scripts/$RS_OS/mail.sh status)"
fi

# ----------------------------------------------------------------- cloudflared
if [ "$(common_get CLOUDFLARED_ENABLED)" = 1 ] && [ "$(split_role)" = pi ]; then
    log "split mode: no tunnel on this machine, the other machine has it and passes the connections on"
elif [ "$(common_get CLOUDFLARED_ENABLED)" = 1 ]; then
    need cloudflared
    domain="$(common_get DOMAIN)"
    tunnel_name="$(common_get TUNNEL_NAME)"
    # the id, when known, is what cloudflared is least likely to get wrong
    tunnel_ref="$(common_get TUNNEL_ID)"
    [ -n "$tunnel_ref" ] || tunnel_ref="$tunnel_name"
    tunnel_yml="$RS_RUN/tunnel.yml"
    tunnel_creds="$(tunnel_credentials || true)"
    # quic (UDP) is the better transport for a game: every request has its own stream, so one
    # lost packet does not hold up all the others, as it does on the single TCP connection of
    # http2. CLOUDFLARED_PROTOCOL in common.env: quic (default), http2 or auto. A quic that does
    # not connect is replaced by http2 on the last of the three tries (a network that drops UDP)
    tunnel_protocol="$(common_get CLOUDFLARED_PROTOCOL quic)"
    case "$tunnel_protocol" in quic | http2 | auto) ;; *) warn "CLOUDFLARED_PROTOCOL=$tunnel_protocol is not quic, http2 or auto: using quic"; tunnel_protocol=quic ;; esac
    log "cloudflared tunnel $tunnel_name for $domain ($tunnel_protocol)"
    if [ -z "$tunnel_creds" ] && [ "$RS_DRY_RUN" != 1 ]; then
        warn "no credentials file for the tunnel: TUNNEL_CREDENTIALS=$(common_get TUNNEL_CREDENTIALS) does not exist here, nor does ~/.cloudflared/$tunnel_name.json. Copy it from the machine that made the tunnel (cloudflared tunnel create). The game runs, but not through the tunnel"
    elif [ "$RS_DRY_RUN" != 1 ]; then
        write_tunnel_config "$tunnel_yml" "$tunnel_ref" "$tunnel_creds"
    fi
    if is_running cloudflared; then
        log "cloudflared already running"
    elif [ "$RS_DRY_RUN" = 1 ]; then
        echo "[dry-run] nohup cloudflared tunnel --no-autoupdate --protocol $tunnel_protocol --config $tunnel_yml run $tunnel_ref"
    elif [ -n "$tunnel_creds" ]; then
        # Started up to three times, and it has to register a connection with Cloudflare to
        # count as started. The last try is over TCP (http2) whatever was asked: a network
        # that drops UDP made the QUIC connections time out every few minutes
        tunnel_up=0
        wait_for_clock
        for attempt in 1 2 3; do
            seen=0
            attempt_protocol="$tunnel_protocol"
            [ "$attempt" != 3 ] || attempt_protocol=http2
            [ ! -f "$RS_RUN/cloudflared.log" ] || seen=$(wc -l <"$RS_RUN/cloudflared.log")
            (
                cd "$RS_RUN" || exit 1
                nohup cloudflared tunnel --no-autoupdate --protocol "$attempt_protocol" --config "$tunnel_yml" run "$tunnel_ref" >>"$RS_RUN/cloudflared.log" 2>&1 &
                echo $! >"$(pid_file cloudflared)"
            )
            for _ in $(seq 1 30); do
                sleep 1
                is_running cloudflared || break
                if tail -n +"$((seen + 1))" "$RS_RUN/cloudflared.log" 2>/dev/null | grep -q "Registered tunnel connection"; then
                    tunnel_up=1
                    break
                fi
            done
            [ "$tunnel_up" = 1 ] && break
            warn "cloudflared did not connect (try $attempt of 3), last lines of $RS_RUN/cloudflared.log:"
            tail -n 5 "$RS_RUN/cloudflared.log" >&2 || true
            if is_running cloudflared; then
                kill "$(cat "$(pid_file cloudflared)")" 2>/dev/null || true
            fi
            rm -f "$(pid_file cloudflared)"
            sleep 2
        done
        if [ "$tunnel_up" = 1 ]; then
            log "cloudflared is connected"
        else
            warn "cloudflared could not connect: the game runs here but not through the tunnel. run.sh again tries again"
        fi
    fi
fi

log "everything is up. logs: $RS_RUN/*.log   stop: scripts/$RS_OS/stop.sh"
