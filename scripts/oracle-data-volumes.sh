#!/usr/bin/env bash
# The data drive of the database machine: ONE 50 GB block volume (Oracle's smallest size) split into
#
#   30 GB  parshwa-data  /srv/parshwa-data   the whole main PostgreSQL (postgres, rysteria, potd databases)
#   20 GB  seeker-data   /srv/seeker-data    the tables of the keys with a table prefix (SEEKER_...),
#                                            a PostgreSQL tablespace named seeker_data
#
# 191 of the 200 GB of the free allowance (boot volumes included). Run on this Mac, the db machine is
# the "db" line of secrets/oracle.conf. Every step can be run again.
#
#   scripts/oracle-data-volumes.sh create      the volume, attached to the db machine (OCI CLI)
#   scripts/oracle-data-volumes.sh format      partitions, XFS, mounts (fstab by UUID, nofail), SELinux labels
#   scripts/oracle-data-volumes.sh postgres    a backup to this Mac, then PostgreSQL moves to parshwa-data
#   scripts/oracle-data-volumes.sh tablespace  seeker_data on seeker-data, for the master's role
#   scripts/oracle-data-volumes.sh all
#
# "postgres" stops the master, potd and vault-runner for a minute or two. The old data directory is kept
# as /var/lib/pgsql/data.old until you remove it. Row counts of every table are compared before and after.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KEY="${SSH_KEY:-$HOME/.ssh/id_c1}"
CONF="$ROOT/secrets/oracle.conf"
TENANCY="${OCI_TENANCY:-ocid1.tenancy.oc1..aaaaaaaatlvqffdcmyxxejkwt2n3jn3td4cspod7tktljkteiidus5evg5ya}"
VOLUME_NAME=parshwa-seeker-data
DB_NAME=db # display name of the instance
db="$(awk '$1 !~ /^#/ && $2 == "db" { print $3; exit }' "$CONF")"
on_db() { ssh -i "$KEY" -o BatchMode=yes -o ConnectTimeout=15 "$db" "$@"; }

create() {
    local ad id instance
    ad="$(oci iam availability-domain list -c "$TENANCY" --query 'data[0].name' --raw-output)"
    instance="$(oci compute instance list -c "$TENANCY" --display-name "$DB_NAME" --lifecycle-state RUNNING --query 'data[0].id' --raw-output)"
    id="$(oci bv volume list -c "$TENANCY" --availability-domain "$ad" --display-name "$VOLUME_NAME" --lifecycle-state AVAILABLE --query 'data[0].id' --raw-output 2>/dev/null || true)"
    if [ -z "$id" ] || [ "$id" = null ]; then
        echo "==> making the 50 GB volume $VOLUME_NAME"
        id="$(oci bv volume create -c "$TENANCY" --availability-domain "$ad" --display-name "$VOLUME_NAME" \
            --size-in-gbs 50 --vpus-per-gb 10 --wait-for-state AVAILABLE --query 'data.id' --raw-output)"
    fi
    if [ -z "$(oci compute volume-attachment list -c "$TENANCY" --instance-id "$instance" --volume-id "$id" \
        --query 'data[?"lifecycle-state"==`ATTACHED`].id | [0]' --raw-output 2>/dev/null | grep -v '^null$' || true)" ]; then
        echo "==> attaching it to $DB_NAME (paravirtualized: no agent or iSCSI login needed)"
        oci compute volume-attachment attach-paravirtualized-volume --instance-id "$instance" --volume-id "$id" \
            --display-name "$VOLUME_NAME" --wait-for-state ATTACHED >/dev/null
    fi
    echo "==> volume $VOLUME_NAME is attached"
}

format() {
    on_db 'bash -s' <<'EOF'
set -euo pipefail
# the disk that has no partition and no file system (the volume is the only such disk)
disk=""
for d in $(lsblk -dnpo NAME,TYPE | awk '$2 == "disk" { print $1 }'); do
    [ -z "$(lsblk -nr "$d" | awk 'NR > 1')" ] && ! sudo blkid "$d" >/dev/null 2>&1 && disk="$d"
done
if [ -n "$disk" ] && [ ! -e /dev/disk/by-label/parshwa-data ]; then
    echo "==> partitioning $disk: 30 GiB parshwa-data, the rest seeker-data"
    sudo parted -s "$disk" mklabel gpt mkpart parshwa-data xfs 1MiB 30GiB mkpart seeker-data xfs 30GiB 100%
    sudo partprobe "$disk"; sleep 2
    sudo mkfs.xfs -q -L parshwa-data "${disk}1"
    sudo mkfs.xfs -q -L seeker-data "${disk}2"
fi
for l in parshwa-data seeker-data; do
    sudo mkdir -p "/srv/$l"
    grep -q "/srv/$l " /etc/fstab ||
        echo "UUID=$(sudo blkid -s UUID -o value "/dev/disk/by-label/$l") /srv/$l xfs defaults,noatime,nofail 0 2" | sudo tee -a /etc/fstab >/dev/null
done
sudo systemctl daemon-reload
sudo mount -a
# (PostgreSQL has to be able to walk into the mount points: a new mount is "unlabeled" for SELinux)
for l in parshwa-data seeker-data; do
    sudo semanage fcontext -a -t var_lib_t "/srv/$l" 2>/dev/null || sudo semanage fcontext -m -t var_lib_t "/srv/$l"
    sudo restorecon "/srv/$l"
done
df -h /srv/parshwa-data /srv/seeker-data
EOF
}

# the rows of every table of the rysteria and potd databases
counts() {
    on_db 'bash -s' <<'EOF'
for d in rysteria potd; do
  echo "[$d]"
  sudo -u postgres psql -d $d -Atc "select format('%I.%I', schemaname, relname) from pg_stat_user_tables order by 1" | while read t; do
    echo "$t $(sudo -u postgres psql -d $d -Atc "select count(*) from $t")"
  done
done
EOF
}

postgres() {
    local dir="$HOME/backup-oracle-db/before-data-drive" before after
    mkdir -p "$dir"; chmod 700 "$dir"
    local dump="$dir/pg_dumpall-$(date +%Y%m%d-%H%M%S).sql.gz"
    echo "==> backup to $dump"
    on_db 'sudo -u postgres pg_dumpall' | gzip >"$dump"; chmod 600 "$dump"
    gzip -t "$dump"
    [ "$(gzip -dc "$dump" | grep -c '^COPY')" -gt 0 ] || { echo "the backup has no tables, stopping" >&2; exit 1; }
    before="$(counts)"
    echo "==> moving PostgreSQL to /srv/parshwa-data/pgsql"
    on_db 'bash -s' <<'EOF'
set -euo pipefail
NEW=/srv/parshwa-data/pgsql
SERVICES="rysteria-master potd vault-runner-api vault-runner-web"
if [ "$(sudo -u postgres psql -Atc 'show data_directory')" = "$NEW/data" ]; then echo "already there"; exit 0; fi
sudo systemctl stop rysteria-db-sync.timer
for s in $SERVICES; do sudo systemctl stop "$s"; done
sudo systemctl stop postgresql
sudo mkdir -p $NEW
sudo rsync -aHAX --numeric-ids /var/lib/pgsql/data/ $NEW/data/
sudo chown postgres:postgres $NEW; sudo chmod 700 $NEW/data
sudo semanage fcontext -a -t postgresql_db_t "$NEW(/.*)?" 2>/dev/null || sudo semanage fcontext -m -t postgresql_db_t "$NEW(/.*)?"
sudo restorecon -R $NEW
sudo mkdir -p /etc/systemd/system/postgresql.service.d
sudo tee /etc/systemd/system/postgresql.service.d/data-drive.conf >/dev/null <<UNIT
[Unit]
RequiresMountsFor=/srv/parshwa-data /srv/seeker-data
[Service]
Environment=PGDATA=$NEW/data
UNIT
sudo systemctl daemon-reload
sudo mv /var/lib/pgsql/data /var/lib/pgsql/data.old
sudo systemctl start postgresql
sleep 3
sudo -u postgres psql -Atc "show data_directory"
for s in $SERVICES; do sudo systemctl start "$s"; done
sudo systemctl start rysteria-db-sync.timer
EOF
    after="$(counts)"
    if [ "$before" = "$after" ]; then echo "==> every table has the same number of rows as before"
    else echo "ROW COUNTS DIFFER:" >&2; diff <(echo "$before") <(echo "$after") >&2 || true; exit 1; fi
}

tablespace() {
    on_db 'bash -s' <<'EOF'
set -euo pipefail
D=/srv/seeker-data/pgtbs
sudo mkdir -p $D; sudo chown postgres:postgres $D; sudo chmod 700 $D
sudo semanage fcontext -a -t postgresql_db_t "$D(/.*)?" 2>/dev/null || sudo semanage fcontext -m -t postgresql_db_t "$D(/.*)?"
sudo restorecon -R $D
sudo -u postgres psql -v ON_ERROR_STOP=1 -q <<SQL
SELECT 'CREATE TABLESPACE seeker_data LOCATION ''$D''' WHERE NOT EXISTS (SELECT 1 FROM pg_tablespace WHERE spcname = 'seeker_data') \gexec
GRANT CREATE ON TABLESPACE seeker_data TO rysteria;
SQL
sudo -u postgres psql -Atc "select spcname, pg_tablespace_location(oid) from pg_tablespace where spcname = 'seeker_data'"
EOF
}

case "${1:-all}" in
create) create ;;
format) format ;;
postgres) postgres ;;
tablespace) tablespace ;;
all) create; format; postgres; tablespace ;;
*) echo "usage: $0 [create|format|postgres|tablespace|all]" >&2; exit 2 ;;
esac
