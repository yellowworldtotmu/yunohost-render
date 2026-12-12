#!/bin/bash
# Run MediaWiki at /wiki on the YunoHost vhost.
# MediaWiki runs on PHP's built-in server with SQLite. This is small enough
# for the 512 MB free instance. No MariaDB and no PHP 8.3 are needed.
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

MW_DIR=/opt/mediawiki
MW_DATA=/var/lib/mediawiki
mkdir -p "$MW_DATA"

if [ ! -f "$MW_DIR/index.php" ]; then
  echo "MediaWiki files are missing. Stop."
  exit 1
fi

echo "php: $(php -v 2>&1 | head -1)"

# Install MediaWiki once. SQLite keeps the data in one file.
if [ ! -f "$MW_DIR/LocalSettings.php" ]; then
  echo "=== install MediaWiki ==="
  php "$MW_DIR/maintenance/install.php" \
    --dbtype=sqlite \
    --dbpath="$MW_DATA" \
    --lang=en \
    --pass="$ADMIN_PASS" \
    --server="https://$DOMAIN_NAME" \
    --scriptpath=/wiki \
    "Render Wiki" "$ADMIN_USER"
  echo "install rc=$?"
  chmod 600 "$MW_DIR/LocalSettings.php" 2>/dev/null || true
fi

# Let the site find /wiki behind the HTTPS proxy.
if ! grep -q 'Added by the Render start script' "$MW_DIR/LocalSettings.php"; then
cat >>"$MW_DIR/LocalSettings.php" <<'PHP'

# Added by the Render start script.
if ( isset( $_SERVER['HTTP_X_FORWARDED_PROTO'] ) && $_SERVER['HTTP_X_FORWARDED_PROTO'] === 'https' ) {
    $_SERVER['HTTPS'] = 'on';
}
$wgServer = 'https://' . ( $_SERVER['HTTP_HOST'] ?? 'yunohost-manual.onrender.com' );
PHP
fi

# A small nginx file for the YunoHost vhost. YunoHost includes this folder.
CONF_DIR="/etc/nginx/conf.d/$DOMAIN_NAME.d"
mkdir -p "$CONF_DIR"
cat >"$CONF_DIR/zz-mediawiki.conf" <<'CONF'
location /wiki/ {
    proxy_pass http://127.0.0.1:8080/;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto https;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_read_timeout 300;
}
CONF

# Start the wiki server if it is not running.
if ! pgrep -f 'php .*-S 127.0.0.1:8080' >/dev/null; then
  nohup php -S 127.0.0.1:8080 -t "$MW_DIR" >>"$LOG" 2>&1 &
  sleep 2
fi
systemctl reload nginx >/dev/null 2>&1 || nginx -s reload >/dev/null 2>&1 || true

echo "wiki local: $(curl -s -m 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/index.php)"
echo "wiki via yunohost: $(curl -sk -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w '%{http_code}' "https://127.0.0.1/wiki/index.php")"

# Keep the wiki server alive.
while true; do
  sleep 60
  if ! pgrep -f 'php .*-S 127.0.0.1:8080' >/dev/null; then
    nohup php -S 127.0.0.1:8080 -t "$MW_DIR" >>"$LOG" 2>&1 &
  fi
done
