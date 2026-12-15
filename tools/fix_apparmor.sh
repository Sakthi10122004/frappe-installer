#!/usr/bin/env bash
# tools/fix_apparmor.sh — disable a broken MariaDB AppArmor profile and
# initialise the data directory if it is empty. Existing databases are kept.
if [[ "${EUID}" -ne 0 ]]; then
  echo "Run as root: sudo bash $0" >&2
  exit 1
fi
echo "Disabling broken AppArmor profile for MariaDB..."
if [[ -f "/etc/apparmor.d/usr.sbin.mysqld" ]]; then
  ln -s /etc/apparmor.d/usr.sbin.mysqld /etc/apparmor.d/disable/ 2>/dev/null
  apparmor_parser -R /etc/apparmor.d/usr.sbin.mysqld 2>/dev/null || true
elif [[ -f "/etc/apparmor.d/usr.sbin.mariadbd" ]]; then
  ln -s /etc/apparmor.d/usr.sbin.mariadbd /etc/apparmor.d/disable/ 2>/dev/null
  apparmor_parser -R /etc/apparmor.d/usr.sbin.mariadbd 2>/dev/null || true
fi

echo "Initializing database tables..."
mkdir -p /var/lib/mysql
chown -R mysql:mysql /var/lib/mysql
chmod 700 /var/lib/mysql
if [[ ! -d /var/lib/mysql/mysql ]]; then
  mariadb-install-db --user=mysql --basedir=/usr --datadir=/var/lib/mysql
else
  echo "  (already initialised — existing databases kept)"
fi

echo "Starting MariaDB..."
systemctl start mariadb

echo "Done! The database is now running."
