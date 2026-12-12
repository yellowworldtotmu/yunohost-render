#!/bin/bash
# Install MediaWiki at boot, after the YunoHost postinstall and the shim.
# The packages come from the image; this script starts MariaDB and runs the app.
set -u
LOG=/tmp/mediawiki.log
exec >>"$LOG" 2>&1

echo "=== mediawiki setup $(date -u) ==="
export PATH="/usr/local/bin:/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin"
DOMAIN_NAME="${DOMAIN_NAME:-yunohost-manual.onrender.com}"
ADMIN_USER="${ADMIN_USER:-renderadmin}"
ADMIN_PASS="${ADMIN_PASS:-}"

if [ ! -f /etc/yunohost/installed ]; then
  echo "YunoHost is not installed. Stop."
  exit 1
fi

if yunohost app info mediawiki >/dev/null 2>&1; then
  echo "MediaWiki is already installed."
  exit 0
fi

# Keep MariaDB small. The instance has 512 MB of RAM.
mkdir -p /run/mysqld /etc/mysql/mariadb.conf.d
chown mysql:mysql /run/mysqld 2>/dev/null || true
cat >/etc/mysql/mariadb.conf.d/99-render.cnf <<'CNF'
[mysqld]
innodb_buffer_pool_size = 48M
key_buffer_size = 8M
max_connections = 40
performance_schema = OFF
table_open_cache = 128
CNF

echo "=== start mariadb ==="
systemctl start mariadb
PING=no
for _ in $(seq 1 60); do
  if mysqladmin ping --silent >/dev/null 2>&1; then
    PING=yes
    break
  fi
  sleep 2
done
echo "mariadb ping: $PING"
mysqladmin ping 2>&1 | head -1
if [ "$PING" != "yes" ]; then
  echo "MariaDB did not start. See /var/log/ynh-render/mariadb.log."
  exit 2
fi

echo "=== install MediaWiki ==="
timeout -k 15 1200 yunohost app install mediawiki \
  -a "domain=$DOMAIN_NAME" \
  -a "path=/wiki" \
  -a "init_main_permission=visitors" \
  -a "language=en" \
  -a "admin=$ADMIN_USER" \
  -a "password=$ADMIN_PASS" \
  -a "wiki_name=Render Wiki" \
  --force
echo "mediawiki rc=$?"

# Keep MariaDB alive.
while true; do
  sleep 60
  systemctl start mariadb >/dev/null 2>&1
done
