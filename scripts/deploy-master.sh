#!/usr/bin/env bash
# Builds the master for the database machine (x86_64, Oracle Linux 9) here, in Docker (the
# machine itself is too small to compile on), copies it there and restarts it. The machine's
# libraries are installed from packages downloaded the same way (dnf there needs too much memory).
#
#   scripts/deploy-master.sh             build, copy, restart
#   scripts/deploy-master.sh --no-start  build and copy only
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KEY="${SSH_KEY:-$HOME/.ssh/id_c1}"
CONF="$ROOT/secrets/oracle.conf"
START=1
[ "${1:-}" = "--no-start" ] && START=0

db="$(awk '$1 !~ /^#/ && $2 == "db" { print $3; exit }' "$CONF")"
jump_name="$(awk '$1 !~ /^#/ && $2 == "db" { print $4; exit }' "$CONF")"
jump="$(awk -v n="$jump_name" '$1 == n { print $3; exit }' "$CONF")"
opts=(-i "$KEY" -o BatchMode=yes -o LogLevel=ERROR)
[ "$jump" = "" ] || opts+=(-o "ProxyCommand=ssh -i $KEY -o BatchMode=yes -o LogLevel=ERROR -W %h:%p $jump")
on_db() { ssh "${opts[@]}" "$db" "$@"; }

out="$ROOT/builds/db-master"
mkdir -p "$out/rpms"
echo "==> building (Docker, linux/amd64)"
docker run --rm --platform linux/amd64 -v "$ROOT/rrolf:/src:ro" -v "$out:/out" oraclelinux:9 bash -c '
    set -e
    dnf -y -q install oracle-epel-release-el9 >/dev/null
    dnf -y -q --enablerepo=ol9_codeready_builder install dnf-plugins-core gcc cmake make pkgconf-pkg-config libwebsockets-devel libsodium-devel \
        libpq-devel libcurl-devel openssl-devel >/dev/null
    cmake -S /src/MasterServer/c -B /tmp/b -DCMAKE_BUILD_TYPE=Release >/dev/null
    cmake --build /tmp/b -j4 --target rysteria-master test_core >/dev/null
    /tmp/b/tests/test_core
    cp /tmp/b/rysteria-master /out/
    cd /out/rpms && dnf -q download libwebsockets libsodium libpq libev libuv >/dev/null 2>&1 || true
'
echo "==> copying to $db"
on_db 'mkdir -p ~/master/rpms'
scp "${opts[@]}" -q "$out/rysteria-master" "$db:master/rysteria-master.new"
scp "${opts[@]}" -q "$out"/rpms/*.x86_64.rpm "$db:master/rpms/"
on_db 'set -e
    cd ~/master
    need=""
    for f in rpms/*.x86_64.rpm; do
        n="$(rpm -qp --qf "%{NAME}" "$f" 2>/dev/null)"
        rpm -q "$n" >/dev/null 2>&1 || need="$need $f"
    done
    [ -z "$need" ] || sudo rpm -U $need
    ldd rysteria-master.new | grep "not found" && exit 1
    # outside /home: SELinux does not let a system service run programs from there
    sudo install -m 755 rysteria-master.new /usr/local/bin/rysteria-master
    rm -f rysteria-master.new'
if [ "$START" = 1 ]; then
    echo "==> restarting"
    on_db 'sudo systemctl restart rysteria-master && sleep 3 && systemctl is-active rysteria-master && curl -s -m 5 http://127.0.0.1:55554/health; echo'
fi
