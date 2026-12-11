#!/usr/bin/env bash
set -euo pipefail

umask 077
touch /var/log/stratapulse-db-setup.log
chmod 600 /var/log/stratapulse-db-setup.log
exec > >(tee /var/log/stratapulse-db-setup.log) 2>&1

AWS_REGION="__AWS_REGION__"
VPC_CIDR="__VPC_CIDR__"
DB_NAME="__DB_NAME__"
DB_USER="__DB_USER__"
DB_PASSWORD_PARAM="__DB_PASSWORD_PARAM__"
MOUNT_POINT="/mnt/db-data"
PGDATA_DIR="${MOUNT_POINT}/postgresql"

if [[ ! "$DB_USER" =~ ^[a-z_][a-z0-9_]{0,62}$ ]] || [[ ! "$DB_NAME" =~ ^[a-z_][a-z0-9_]{0,62}$ ]]; then
  echo "Invalid PostgreSQL identifier for DB_USER or DB_NAME."
  exit 1
fi

detect_secondary_device() {
  local root_source root_disk candidate
  root_source="$(findmnt -no SOURCE /)"
  root_disk="$(lsblk -no PKNAME "$root_source" 2>/dev/null | head -n 1 || true)"
  if [[ -n "$root_disk" ]]; then
    root_disk="/dev/${root_disk}"
  else
    root_disk="$root_source"
  fi

  for candidate in /dev/nvme1n1 /dev/xvdf /dev/sdf; do
    if [[ -b "$candidate" && "$candidate" != "$root_disk" ]]; then
      echo "$candidate"
      return 0
    fi
  done

  while read -r dev dtype; do
    if [[ "$dtype" == "disk" && "$dev" != "$root_disk" ]]; then
      echo "$dev"
      return 0
    fi
  done < <(lsblk -dpno NAME,TYPE)

  return 1
}

DEVICE=""
for _ in $(seq 1 60); do
  if DEVICE="$(detect_secondary_device)"; then
    break
  fi
  sleep 3
done

if [[ -z "$DEVICE" ]]; then
  echo "Secondary EBS block device not detected within timeout."
  exit 1
fi

echo "Detected secondary EBS block device: ${DEVICE}"

if ! blkid "$DEVICE" >/dev/null 2>&1; then
  echo "Formatting unformatted EBS device ${DEVICE} as ext4..."
  mkfs.ext4 -F "$DEVICE"
else
  echo "Existing filesystem detected on ${DEVICE}; skipping format to preserve data."
fi

mkdir -p "$MOUNT_POINT"
chmod 755 "$MOUNT_POINT"

UUID="$(blkid -s UUID -o value "$DEVICE")"
if ! grep -q "$UUID" /etc/fstab; then
  echo "UUID=${UUID} ${MOUNT_POINT} ext4 defaults,nofail 0 2" >> /etc/fstab
fi

if ! mountpoint -q "$MOUNT_POINT"; then
  mount -a
fi

if ! dnf install -y postgresql17 postgresql17-server; then
  dnf upgrade --releasever=latest -y
  dnf install -y postgresql17 postgresql17-server
fi

mkdir -p "$PGDATA_DIR"
chown -R postgres:postgres "$PGDATA_DIR"
chmod 700 "$PGDATA_DIR"

mkdir -p /etc/systemd/system/postgresql.service.d
cat <<EOF > /etc/systemd/system/postgresql.service.d/override.conf
[Service]
Environment=PGDATA=${PGDATA_DIR}
EOF
chmod 644 /etc/systemd/system/postgresql.service.d/override.conf
systemctl daemon-reload

if [[ ! -f "${PGDATA_DIR}/PG_VERSION" ]]; then
  echo "Initializing new PostgreSQL 17 cluster in ${PGDATA_DIR}..."
  INITDB_BIN="$(command -v initdb || echo /usr/bin/initdb)"
  runuser -u postgres -- "${INITDB_BIN}" -D "${PGDATA_DIR}"
else
  echo "Existing PostgreSQL cluster found in ${PGDATA_DIR}; reusing persisted data."
fi

PG_CONF="${PGDATA_DIR}/postgresql.conf"
if grep -Eq "^#?listen_addresses" "$PG_CONF"; then
  sed -i -E "s|^#?listen_addresses.*|listen_addresses = '*'|" "$PG_CONF"
else
  echo "listen_addresses = '*'" >> "$PG_CONF"
fi

PG_HBA="${PGDATA_DIR}/pg_hba.conf"
HBA_RULE="host    ${DB_NAME}             ${DB_USER}             ${VPC_CIDR}          scram-sha-256"
if ! grep -Fq "$HBA_RULE" "$PG_HBA"; then
  echo "$HBA_RULE" >> "$PG_HBA"
fi

systemctl enable postgresql
systemctl restart postgresql

for _ in $(seq 1 30); do
  if runuser -u postgres -- pg_isready -q; then
    break
  fi
  sleep 2
done

DB_PASSWORD=""
for _ in $(seq 1 30); do
  if DB_PASSWORD="$(aws ssm get-parameter --region "$AWS_REGION" --name "$DB_PASSWORD_PARAM" --with-decryption --query 'Parameter.Value' --output text 2>/dev/null)" && [[ -n "$DB_PASSWORD" ]]; then
    break
  fi
  sleep 3
done

if [[ -z "$DB_PASSWORD" ]]; then
  echo "Failed to retrieve database password from SSM Parameter Store."
  exit 1
fi

export PG_ROLE_NAME="$DB_USER"
export PG_ROLE_PASS="$DB_PASSWORD"
export PG_DB_NAME="$DB_NAME"

runuser -u postgres -- env PG_ROLE_NAME="$PG_ROLE_NAME" PG_ROLE_PASS="$PG_ROLE_PASS" PG_DB_NAME="$PG_DB_NAME" psql -v ON_ERROR_STOP=1 <<'SQL'
\getenv role_name PG_ROLE_NAME
\getenv role_pass PG_ROLE_PASS
\getenv db_name PG_DB_NAME
SELECT CASE
  WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = :'role_name')
  THEN format('ALTER ROLE %I WITH LOGIN PASSWORD %L', :'role_name', :'role_pass')
  ELSE format('CREATE ROLE %I WITH LOGIN PASSWORD %L', :'role_name', :'role_pass')
END \gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'db_name', :'role_name')
WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = :'db_name') \gexec
SQL

unset DB_PASSWORD PG_ROLE_PASS
echo "StrataPulse PostgreSQL 17 EBS bootstrap complete."
