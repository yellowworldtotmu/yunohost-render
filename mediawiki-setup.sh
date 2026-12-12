#!/bin/bash
# Run MediaWiki at /wiki.
# Two modes:
#   - DATABASE_URL set: store the pages and the settings in that Postgres.
#     The pages survive a restart.
#   - DATABASE_URL empty: use SQLite in the container. The pages reset on restart.
set -u
LOG=/tmp/mediawiki.log
# Also send the log to the container output, so the Render log shows it.
exec > >(tee -a "$LOG") 2>&1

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
# The web root keeps the /wiki prefix, so MediaWiki sees the same URL.
mkdir -p /opt/site
ln -sfn "$MW_DIR" /opt/site/wiki

if [ ! -f "$MW_DIR/index.php" ]; then
  echo "MediaWiki files are missing. Stop."
  exit 1
fi

echo "php: $(php -v 2>&1 | head -1)"

# Read the database settings from DATABASE_URL, if it is set.
DB_HOST=""
DB_PORT="5432"
DB_NAME=""
DB_USER=""
DB_PASS=""
if [ -n "${DATABASE_URL:-}" ]; then
  eval "$(python3 - <<'PY'
import os, shlex, urllib.parse
u = urllib.parse.urlparse(os.environ.get("DATABASE_URL", ""))
vals = {
    "DB_HOST": u.hostname or "",
    "DB_PORT": str(u.port or 5432),
    "DB_NAME": (u.path or "/").lstrip("/"),
    "DB_USER": urllib.parse.unquote(u.username or ""),
    "DB_PASS": urllib.parse.unquote(u.password or ""),
}
print("\n".join(k + "=" + shlex.quote(v) for k, v in vals.items()))
PY
)"
  echo "database: postgres at ${DB_HOST:-?} / ${DB_NAME:-?}"
else
  echo "database: SQLite (temporary)"
fi

# Install MediaWiki once, then reuse it.
if [ -n "$DB_HOST" ]; then
  # The settings live in the database too, so a new container gets them back.
  # Use a temp file: a failed read must not leave an empty LocalSettings.php.
  if php /usr/local/bin/wiki-config.php get >/tmp/wiki-settings.php 2>/dev/null \
     && [ -s /tmp/wiki-settings.php ]; then
    mv /tmp/wiki-settings.php "$MW_DIR/LocalSettings.php"
    echo "wiki settings restored from the database"
  else
    rm -f /tmp/wiki-settings.php "$MW_DIR/LocalSettings.php"
    echo "=== install MediaWiki on postgres ==="
    php "$MW_DIR/maintenance/install.php" \
      --dbtype=postgres \
      --dbhost="$DB_HOST" \
      --dbport="$DB_PORT" \
      --dbname="$DB_NAME" \
      --dbuser="$DB_USER" \
      --dbpass="$DB_PASS" \
      --dbssl \
      --lang=en \
      --pass="$ADMIN_PASS" \
      --server="https://$DOMAIN_NAME" \
      --scriptpath=/wiki \
      "Render Wiki" "$ADMIN_USER"
    POSTGRES_RC=$?
    echo "postgres install rc=$POSTGRES_RC"
    if [ "$POSTGRES_RC" -ne 0 ]; then
      echo "the database did not work; using SQLite instead"
      DB_HOST=""
      rm -f "$MW_DIR/LocalSettings.php"
    fi
  fi
fi

if [ -z "$DB_HOST" ] && [ ! -f "$MW_DIR/LocalSettings.php" ]; then
  echo "=== install MediaWiki on sqlite ==="
  php "$MW_DIR/maintenance/install.php" \
    --dbtype=sqlite \
    --dbpath="$MW_DATA" \
    --lang=en \
    --pass="$ADMIN_PASS" \
    --server="https://$DOMAIN_NAME" \
    --scriptpath=/wiki \
    "Render Wiki" "$ADMIN_USER"
  echo "install rc=$?"
fi
chmod 600 "$MW_DIR/LocalSettings.php" 2>/dev/null || true

# Let the site find /wiki behind the HTTPS proxy.
if ! grep -q 'Added by the Render start script' "$MW_DIR/LocalSettings.php" 2>/dev/null; then
cat >>"$MW_DIR/LocalSettings.php" <<'PHP'

# Added by the Render start script.
if ( isset( $_SERVER['HTTP_X_FORWARDED_PROTO'] ) && $_SERVER['HTTP_X_FORWARDED_PROTO'] === 'https' ) {
    $_SERVER['HTTPS'] = 'on';
}
$wgServer = 'https://' . ( $_SERVER['HTTP_HOST'] ?? 'yunohost-manual.onrender.com' );
$wgGroupPermissions['*']['edit'] = false;
$wgGroupPermissions['*']['createpage'] = false;
PHP
  if [ -n "$DB_HOST" ]; then
    echo '$wgDBssl = true;' >>"$MW_DIR/LocalSettings.php"
    echo "\$wgSiteNotice = 'This wiki keeps its pages in a database.';" >>"$MW_DIR/LocalSettings.php"
  else
    echo "\$wgSiteNotice = 'This wiki is temporary. It resets when the server restarts.';" >>"$MW_DIR/LocalSettings.php"
  fi
fi

# Save the settings in the database, so the next container finds them.
if [ -n "$DB_HOST" ] && [ -s "$MW_DIR/LocalSettings.php" ]; then
  if php /usr/local/bin/wiki-config.php save <"$MW_DIR/LocalSettings.php"; then
    echo "wiki settings saved in the database"
  else
    echo "could not save the wiki settings"
  fi
fi

# Start the wiki server if it is not running.
if ! pgrep -f 'php .*-S 127.0.0.1:8080' >/dev/null; then
  PHP_CLI_SERVER_WORKERS=4 nohup php -S 127.0.0.1:8080 -t /opt/site >>"$LOG" 2>&1 &
  sleep 2
fi

echo "wiki local: $(curl -s -m 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/wiki/index.php)"

# Keep the wiki server alive.
while true; do
  sleep 60
  if ! pgrep -f 'php .*-S 127.0.0.1:8080' >/dev/null; then
    PHP_CLI_SERVER_WORKERS=4 nohup php -S 127.0.0.1:8080 -t /opt/site >>"$LOG" 2>&1 &
  fi
done
