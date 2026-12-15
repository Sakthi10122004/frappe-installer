#!/usr/bin/env bash
# tools/reset_db.sh — wipe the system MariaDB server (all databases) so the
# installer can install it fresh. Environments' private instances
# (/var/lib/frappe-mariadb/) are not affected.
set -euo pipefail
if [[ "${EUID}" -ne 0 ]]; then
  echo "Run as root: sudo bash $0" >&2
  exit 1
fi
echo "================================================================="
echo "WARNING: This will completely DESTROY all databases in MariaDB!"
echo "Only proceed if this is a fresh setup with NO DATA you care about."
echo "================================================================="
read -r -p "Type DELETE ALL DATABASES to wipe MariaDB and start fresh: " confirm
if [[ "${confirm}" != "DELETE ALL DATABASES" ]]; then
  echo "Aborting."
  exit 1
fi

echo "Stopping MariaDB..."
systemctl stop mariadb 2>/dev/null || true

echo "Purging MariaDB packages..."
apt-get purge -y mariadb-server mariadb-client mariadb-common mysql-common libmariadb-dev >/dev/null

echo "Deleting all database files and configurations..."
rm -rf /var/lib/mysql /etc/mysql /var/lib/mariadb

echo "Done! MariaDB has been completely wiped. The installer will now install it fresh."
