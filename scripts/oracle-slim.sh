#!/usr/bin/env bash
# Runs ON an Oracle Linux 9 machine, as opc: turns off the Oracle agents and the system services a game
# server does not use. Nothing is uninstalled.
#
#   ssh opc@<machine> 'bash -s' < scripts/oracle-slim.sh            turn them off
#   ssh opc@<machine> 'bash -s -- undo' < scripts/oracle-slim.sh    turn them on again
#
# Kept: sshd, NetworkManager, firewalld, chronyd, nginx, crond (renews the certificates), rsyslog, auditd,
# the journal, the LVM services (the root disk is LVM), ksplice (security patches without a reboot) and the
# user service "rysteria".
set -uo pipefail

ORACLE="oracle-cloud-agent.service oracle-cloud-agent-updater.service unified-monitoring-agent.service
unified-monitoring-agent_config_downloader.service unified-monitoring-agent_config_downloader.timer"
# performance co-pilot and sysstat, NFS, iSCSI (no disk uses it), desktop and hardware services, crash dumps
SYSTEM="pmcd.service pmie.service pmlogger.service pmie_farm.service pmlogger_farm.service
pmie_check.timer pmie_daily.timer pmie_farm_check.timer pmlogger_check.timer pmlogger_daily.timer
pmlogger_farm_check.timer sysstat.service sysstat-collect.timer sysstat-summary.timer
rpcbind.socket rpcbind.service gssproxy.service
iscsid.socket iscsiuio.socket iscsid.service iscsi-onboot.service iscsi-starter.service
avahi-daemon.socket avahi-daemon.service bluetooth.service upower.service udisks2.service rtkit-daemon.service
smartd.service mdmonitor.service multipathd.service libstoragemgmt.service low-memory-monitor.service
dtprobed.service atd.service tuned.service kdump.service
dnf-makecache.timer mlocate-updatedb.timer"
# sound and desktop portals of the opc user
USER_UNITS="pipewire.socket pipewire-pulse.socket pipewire.service pipewire-pulse.service wireplumber.service
xdg-desktop-portal.service xdg-document-portal.service xdg-permission-store.service at-spi-dbus-bus.service"

export XDG_RUNTIME_DIR="/run/user/$(id -u)"
# one unit at a time: a unit that this machine does not have must not stop the others
exists() { [ -n "$(systemctl list-unit-files --no-legend "$1" 2>/dev/null)" ]; }

if [ "${1:-}" = "undo" ]; then
    for u in $ORACLE $SYSTEM; do
        exists "$u" || continue
        sudo systemctl unmask "$u" >/dev/null 2>&1
        sudo systemctl enable "$u" >/dev/null 2>&1
    done
    for u in $USER_UNITS; do systemctl --user unmask "$u" >/dev/null 2>&1; done
    sudo grubby --update-kernel=ALL --args="crashkernel=2G-8G:256M,8G-:1G"
    echo "turned on again: reboot to start them"
    exit 0
fi

for u in $ORACLE $SYSTEM; do
    exists "$u" || continue
    sudo systemctl disable --now "$u" >/dev/null 2>&1
    # masked: an update or another unit cannot start it again
    sudo systemctl mask "$u" >/dev/null 2>&1
done
for u in $USER_UNITS; do systemctl --user mask --now "$u" >/dev/null 2>&1; done

# the memory kept aside for crash dumps: given back now, and not reserved at the next boot
if [ -w /sys/kernel/kexec_crash_size ] || [ -e /sys/kernel/kexec_crash_size ]; then
    sudo sh -c 'echo 0 > /sys/kernel/kexec_crash_size' || echo "crash memory stays until the next reboot"
fi
sudo grubby --update-kernel=ALL --remove-args="crashkernel"
echo "done"
