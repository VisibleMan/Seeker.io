#!/usr/bin/env bash
# Resizes an OCI instance (default: servers-stronger-tmp -> 1 OCPU, 14 GB), then makes sure the game servers
# and the Minecraft server run again. Needs the OCI CLI (oci setup config) and the SSH key of the machine.
#
#   scripts/oci-resize-game.sh                      the defaults below
#   OCPUS=2 MEMORY_GB=12 scripts/oci-resize-game.sh
#   caffeinate -i scripts/oci-resize-game.sh        keeps the Mac awake while it retries
#
# What it does:
#   1. finds the instance by name
#   2. leaves everything running while it waits for Oracle (the reboot of the resize stops the servers)
#   3. changes the shape config. "Out of host capacity" is a normal answer: it retries every RETRY_SECONDS
#   4. starts the instance if it is stopped, waits until it runs the new size and answers on SSH
#   5. starts the game servers (user service "rysteria": master, rrolf, gardn, edge) and "minecraft" (if enabled), checks them
#
# A shape change of a running instance reboots it. Enabled services come up by themselves at boot; step 5 only
# makes sure.
set -uo pipefail

# ============================== SETTINGS ==============================
: "${INSTANCE_NAME:=servers-stronger-tmp}"
: "${OCPUS:=1}"
: "${MEMORY_GB:=14}"
: "${COMPARTMENT_ID:=ocid1.tenancy.oc1..aaaaaaaatlvqffdcmyxxejkwt2n3jn3td4cspod7tktljkteiidus5evg5ya}"
: "${SSH_TARGET:=opc@129.146.250.114}"      # servers-stronger-tmp (no longer the game machine: that is serverhost)
: "${SSH_KEY:=$HOME/.ssh/id_c1}"
: "${RETRY_SECONDS:=30}"                    # pause between tries when Oracle has no capacity
: "${MAX_TRIES:=240}"                       # 240 x 30 s = 2 hours
: "${MC_MEMORY_MAX:=}"                      # e.g. 9G: rewrites MemoryMax of the minecraft unit (it says 15G, more than 14 GB of RAM)
# ======================================================================

die() { echo "error: $*" >&2; exit 1; }
log() { echo "==> $*"; }
command -v oci >/dev/null 2>&1 || die "OCI CLI not found: brew install oci-cli, then oci setup config"
command -v jq >/dev/null 2>&1 || die "jq not found: brew install jq"
[ -f "$SSH_KEY" ] || die "SSH key $SSH_KEY not found"

ssh_cmd() { ssh -i "$SSH_KEY" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15 -o BatchMode=yes "$SSH_TARGET" "$@"; }
# the user services need their runtime dir when run over ssh
USER_SYSTEMCTL='export XDG_RUNTIME_DIR=/run/user/$(id -u); systemctl --user'

instance_json() { oci compute instance get --instance-id "$ID" --output json 2>/dev/null; }
state() { instance_json | jq -r '.data."lifecycle-state"'; }
size_now() { instance_json | jq -r '.data."shape-config" | "\(.ocpus) \(."memory-in-gbs")"'; }

log "looking for the instance $INSTANCE_NAME"
ID="$(oci compute instance list --compartment-id "$COMPARTMENT_ID" --all --output json |
    jq -r --arg n "$INSTANCE_NAME" '.data[] | select(."display-name" == $n and ."lifecycle-state" != "TERMINATED") | .id' | head -1)"
[ -n "$ID" ] || die "no instance named $INSTANCE_NAME"
echo "    $ID, state $(state), size $(size_now) (OCPU, GB), wanted $OCPUS $MEMORY_GB"

# ---- 3. the new size
want="$(printf '%s %s' "$(printf '%.1f' "$OCPUS")" "$(printf '%.1f' "$MEMORY_GB")")"
tries=0
while :; do
    have="$(size_now)"
    if [ "$have" = "$want" ]; then log "the instance has the new size ($have)"; break; fi
    tries=$((tries + 1))
    [ "$tries" -le "$MAX_TRIES" ] || die "gave up after $MAX_TRIES tries"
    log "try $tries: $have -> $want"
    out="$(oci compute instance update --instance-id "$ID" --force \
        --shape-config "{\"ocpus\": $OCPUS, \"memoryInGBs\": $MEMORY_GB}" 2>&1)"
    if echo "$out" | grep -q '"lifecycle-state"'; then
        continue   # worked: the loop checks the size
    fi
    echo "$out" | grep -E '"message"|"code"' | head -2 | sed 's/^ */    /'
    if echo "$out" | grep -qi 'capacity'; then
        echo "    no capacity, trying again in ${RETRY_SECONDS}s"
        sleep "$RETRY_SECONDS"
    else
        die "the update failed (not a capacity problem), see the message above"
    fi
done

# ---- 4. running, on the new size, answering
if [ "$(state)" = "STOPPED" ]; then
    log "starting the instance"
    oci compute instance action --instance-id "$ID" --action START --wait-for-state RUNNING >/dev/null || die "start failed"
fi
log "waiting for RUNNING and SSH (a resize reboots the machine)"
sleep 20
for _ in $(seq 1 120); do
    [ "$(state)" = "RUNNING" ] && ssh_cmd true 2>/dev/null && break
    sleep 5
done
ssh_cmd true 2>/dev/null || die "SSH does not answer on $SSH_TARGET"

# ---- 5. the services
if [ -n "$MC_MEMORY_MAX" ]; then
    log "MemoryMax of the minecraft unit: $MC_MEMORY_MAX"
    ssh_cmd "sed -i 's/^MemoryMax=.*/MemoryMax=$MC_MEMORY_MAX/' ~/.config/systemd/user/minecraft.service && $USER_SYSTEMCTL daemon-reload"
fi
log "starting the game servers (and the Minecraft server, if it is enabled)"
ssh_cmd "$USER_SYSTEMCTL start rysteria; $USER_SYSTEMCTL is-enabled -q minecraft && $USER_SYSTEMCTL start minecraft; sleep 5; \
    echo \"cpus: \$(nproc)   \$(free -g | awk '/Mem:/ {print \$2\" GB RAM\"}')\"; \
    echo \"rysteria: \$($USER_SYSTEMCTL is-active rysteria)   minecraft: \$($USER_SYSTEMCTL is-active minecraft)\"; \
    pgrep -fa 'gardn-server|rrolf-server|java' | cut -c1-100"
log "done. Minecraft needs a minute or two before it takes players; its log: /srv/mc/logs/latest.log"
