#!/bin/bash
# Start YunoHost services by hand. Render gives no systemd, so we skip it.
set -u

PORT="${PORT:-10000}"
echo "=== YunoHost on Render: manual startup ==="
echo "PORT=$PORT"
echo -n "debian: " && cat /etc/debian_version

# systemd normally creates these directories
mkdir -p /run/slapd /var/run/slapd /run/php /run/nginx

# Give slapd a bigger file limit, as the image does
trap 'echo stopping' TERM INT

if [ -f /etc/init.d/slapd ]; then
  echo "=== slapd ==="
  /etc/init.d/slapd start || echo "slapd init script failed: $?"
fi
sleep 2
pgrep -a slapd || echo "slapd is not running"

if [ -x /usr/sbin/php-fpm7.3 ]; then
  echo "=== php-fpm ==="
  /usr/sbin/php-fpm7.3 --fpm-config /etc/php/7.3/fpm/php-fpm.conf || echo "php-fpm failed: $?"
fi
sleep 1
pgrep -a php-fpm7.3 || echo "php-fpm is not running"

if command -v nginx >/dev/null; then
  echo "=== nginx ==="
  nginx || echo "nginx failed: $?"
  sleep 1
  pgrep -a nginx || echo "nginx is not running"
  tail -n 20 /var/log/nginx/error.log 2>/dev/null
fi

echo "=== yunohost-api on port $PORT ==="
if [ -x /usr/bin/yunohost-api ]; then
  /usr/bin/yunohost-api --host 0.0.0.0 --port "$PORT" >/tmp/yunohost-api.log 2>&1 &
else
  echo "no /usr/bin/yunohost-api found"
fi

sleep 12
echo "=== listening ports ==="
(ss -ltnp || netstat -ltnp) 2>/dev/null
echo "=== yunohost-api log ==="
tail -n 40 /tmp/yunohost-api.log 2>/dev/null

if ! (ss -ltn 2>/dev/null | grep -q ":$PORT "); then
  echo "=== API is not listening. Start a fallback listener so logs stay readable ==="
  cd /tmp && exec python3 -m http.server "$PORT"
fi

wait
