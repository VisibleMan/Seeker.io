#!/usr/bin/env bash
# Runs ON the database machine, as opc: keeps only what the machine is for (PostgreSQL, the master,
# nginx, the copy to the online database, ssh, the firewall) and gives the memory back.
#
#   ssh opc@<db> 'bash -s' < scripts/oracle-slim-db.sh     then reboot (frees the crash-dump memory)
#
# Kept: sshd, NetworkManager, firewalld, chronyd (TLS needs the right time), journald, auditd, polkit, logind, the LVM services (the root disk is LVM), ksplice (security patches without a reboot).
# The packages that were then removed on the machine (by hand, after the reboot):
#   sudo dnf remove --noautoremove oracle-cloud-agent 'pcp*' PackageKit 'tuned*' kexec-tools
# Undo: systemctl unmask + enable the units, and
#   sudo grubby --update-kernel=ALL --args="crashkernel=1G-64G:448M,64G-:512M"
set -uo pipefail

UNITS="oracle-cloud-agent.service oracle-cloud-agent-updater.service unified-monitoring-agent.service
pmcd.service pmie.service pmlogger.service pmie_farm.service pmlogger_farm.service
pmie_check.timer pmie_daily.timer pmie_farm_check.timer pmlogger_check.timer pmlogger_daily.timer
pmlogger_farm_check.timer sysstat.service sysstat-collect.timer sysstat-summary.timer
rpcbind.socket rpcbind.service gssproxy.service nfs-client.target
avahi-daemon.socket avahi-daemon.service bluetooth.service udisks2.service smartd.service
mdmonitor.service multipathd.socket multipathd.service libstoragemgmt.service dtprobed.service
atd.service crond.service tuned.service kdump.service mcelog.service irqbalance.service
packagekit.service sssd.service sssd-kcm.socket dnf-makecache.timer mlocate-updatedb.timer
rsyslog.service oci-kloglevel-update.service"
# iSCSI only when no disk hangs on it
if [ -z "$(sudo iscsiadm -m session 2>/dev/null)" ]; then
    UNITS="$UNITS iscsid.socket iscsiuio.socket iscsid.service iscsi-onboot.service iscsi-starter.service"
fi
for u in $UNITS; do
    [ -n "$(systemctl list-unit-files --no-legend "$u" 2>/dev/null)" ] || continue
    sudo systemctl disable --now "$u" >/dev/null 2>&1
    sudo systemctl mask "$u" >/dev/null 2>&1
done

# the copy to the online database: started every 30 minutes, not a program that waits in memory
sudo tee /etc/systemd/system/rysteria-db-sync.service >/dev/null <<UNIT
[Unit]
Description=Rysteria: local PostgreSQL -> online database, one copy (remote-copy.py --once)
After=network-online.target postgresql.service
Wants=network-online.target

[Service]
Type=oneshot
User=$USER
ExecStart=/bin/bash -c 'POSTGRES_URI="\$\$(cat ~/.local-db-uri)" exec python3 $HOME/rysteria-gardn-merged/scripts/common/remote-copy.py --once'
Nice=10
MemoryMax=150M
UNIT
sudo tee /etc/systemd/system/rysteria-db-sync.timer >/dev/null <<UNIT
[Unit]
Description=Rysteria: copy to the online database every 30 minutes

[Timer]
OnBootSec=3min
OnUnitActiveSec=30min

[Install]
WantedBy=timers.target
UNIT
sudo systemctl daemon-reload
sudo systemctl disable --now rysteria-db-sync.service >/dev/null 2>&1
sudo systemctl enable --now rysteria-db-sync.timer >/dev/null 2>&1

# PostgreSQL for a database of a few MB with one client (the master: 4 connections, the copier: 1-2)
CONF=/var/lib/pgsql/data/postgresql.conf
if ! sudo grep -q '# rysteria: small' "$CONF"; then
    sudo tee -a "$CONF" >/dev/null <<PG

# rysteria: small (the last value of a setting wins)
shared_buffers = 32MB
max_connections = 15
autovacuum_max_workers = 1
max_worker_processes = 1
max_parallel_workers = 0
PG
fi
sudo sed -i -E 's/^worker_processes .*/worker_processes 1;/' /etc/nginx/nginx.conf
sudo mkdir -p /etc/systemd/journald.conf.d
printf '[Journal]\nSystemMaxUse=50M\nRuntimeMaxUse=16M\n' | sudo tee /etc/systemd/journald.conf.d/small.conf >/dev/null

# the memory kept aside for crash dumps: not reserved from the next boot on
sudo grubby --update-kernel=ALL --remove-args="crashkernel"
for u in sshd firewalld postgresql rysteria-master nginx; do
    echo "$u at boot: $(systemctl is-enabled "$u" 2>/dev/null)"
done
echo "done: reboot to finish"
