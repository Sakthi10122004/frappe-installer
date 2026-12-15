#!/usr/bin/env bash
# tools/fix_mariadb.sh — LAST RESORT: purge and reinstall the system MariaDB
# server. This DELETES EVERY DATABASE of that server (/var/lib/mysql).
#
# Not affected: the private database instances of installer environments
# (frappe-db@<id>, data in /var/lib/frappe-mariadb/).
#
# Usage: sudo bash tools/fix_mariadb.sh
set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
  echo "Run as root: sudo bash $0" >&2
  exit 1
fi

echo "================================================================="
echo "WARNING: this DELETES ALL DATABASES of the system MariaDB server"
echo "and reinstalls it from scratch. It cannot be undone."
echo "================================================================="
if [[ -d /var/lib/mysql ]]; then
  echo "Databases that will be lost:"
  find /var/lib/mysql -mindepth 1 -maxdepth 1 -type d \
    ! -name mysql ! -name performance_schema ! -name sys ! -name '#*' \
    -printf '  %f\n' 2>/dev/null | sort || true
fi
echo "Back them up first if you need them, e.g.:"
echo "  sudo mariadb-dump --all-databases > all-databases.sql"
echo
read -r -p "Type DELETE ALL DATABASES to continue: " confirm
if [[ "${confirm}" != "DELETE ALL DATABASES" ]]; then
  echo "Aborted. Nothing was changed."
  exit 1
fi

echo "Stopping MariaDB..."
systemctl stop mariadb 2>/dev/null || true

echo "1. Purging MariaDB packages..."
apt-get purge -y mariadb-server mariadb-client mariadb-common mysql-common libmariadb-dev >/dev/null
apt-get autoremove -y >/dev/null

echo "2. Deleting leftover data and config directories..."
rm -rf /var/lib/mysql /etc/mysql /var/lib/mariadb

echo "3. Reinstalling MariaDB cleanly..."
# A fresh install (not --reinstall) after a purge restores /etc/mysql and
# initialises /var/lib/mysql with the right AppArmor contexts.
apt-get install -y mariadb-server mariadb-client mariadb-common mysql-common libmariadb-dev

echo "4. Starting the service..."
systemctl enable mariadb
systemctl start mariadb

echo "Done. MariaDB is reinstalled and running (with no databases)."
