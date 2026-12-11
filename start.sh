#!/bin/bash
# Start YunoHost services by hand. Render gives no systemd, so we skip it.
set -u

PORT="${PORT:-10000}"
APIPORT="${APIPORT:-6787}"
echo "=== YunoHost on Render: manual startup ==="
echo "PORT=$PORT APIPORT=$APIPORT"
echo -n "debian: " && cat /etc/debian_version

mkdir -p /run/slapd /var/run/slapd /run/php /run/nginx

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

echo "=== yunohost-api on 127.0.0.1:$APIPORT ==="
if [ -x /usr/bin/yunohost-api ]; then
  /usr/bin/yunohost-api --host 127.0.0.1 --port "$APIPORT" >/tmp/yunohost-api.log 2>&1 &
else
  echo "no /usr/bin/yunohost-api found"
fi

# Render ends TLS, so SSOwat must not send us to https again and again.
if [ -f /etc/ssowat/conf.json ]; then
  echo "=== ssowat: stop forcing https ==="
  sed -i 's/"redirect_to_https"[[:space:]]*:[[:space:]]*true/"redirect_to_https": false/' /etc/ssowat/conf.json
  grep -n redirect_to_https /etc/ssowat/conf.json || true
fi

# Give the web page to the port that Render sends traffic to.
cat >/etc/nginx/conf.d/000-render.conf <<EOF
server {
    listen $PORT;
    server_name _;
    location / {
        proxy_pass http://127.0.0.1:80;
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_set_header X-Forwarded-Host \$host;
    }
}
EOF

if command -v nginx >/dev/null; then
  echo "=== nginx ==="
  nginx || echo "nginx failed: $?"
  sleep 1
  pgrep -a nginx | head -5 || echo "nginx is not running"
  tail -n 20 /var/log/nginx/error.log 2>/dev/null
fi

sleep 10
echo "=== listening ports ==="
(ss -ltnp || netstat -ltnp) 2>/dev/null
echo "=== local page test ==="
curl -sS -m 10 -o /dev/null -w "port $PORT -> %{http_code}\n" "http://127.0.0.1:$PORT/" 2>&1
curl -sS -m 10 -o /dev/null -w "admin -> %{http_code}\n" "http://127.0.0.1:$PORT/yunohost/admin/" 2>&1

trap 'echo stopping' TERM INT
while true; do sleep 30; done
