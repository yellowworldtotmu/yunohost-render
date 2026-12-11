#!/bin/bash
# Start YunoHost services by hand. Render gives no systemd, so we skip it.
set -u

PORT="${PORT:-10000}"
APIPORT="${APIPORT:-6787}"
DOMAIN_NAME="${DOMAIN_NAME:-yunohost-manual.onrender.com}"
ADMIN_PASS="${ADMIN_PASS:-YnhTest-2026-Render!x}"
ADMIN_USER="${ADMIN_USER:-admin}"
DEBUG=/tmp/debug.txt
ONLY_DEBUG=0
[ "${1:-}" = "debug" ] && ONLY_DEBUG=1

echo "=== YunoHost on Render: manual startup ==="

cat >/usr/local/bin/systemctl <<'SHIM'
#!/bin/bash
case "$1" in
  show)
    case "$*" in
      *MainPID*) echo "MainPID=0" ;;
      *ControlPID*) echo "ControlPID=0" ;;
      *) echo "" ;;
    esac
    exit 0 ;;
  is-active) echo active; exit 0 ;;
  is-enabled) echo enabled; exit 0 ;;
  status) echo "Active: active (running)"; exit 0 ;;
  *) exit 0 ;;
esac
SHIM
chmod +x /usr/local/bin/systemctl

mkdir -p /run/slapd /var/run/slapd /run/php /run/nginx

if [ -f /etc/init.d/slapd ]; then
  /etc/init.d/slapd start || echo "slapd init script failed: $?"
fi
sleep 2
pgrep -a slapd >/dev/null && echo "slapd up" || echo "slapd is not running"

if [ -x /usr/sbin/php-fpm7.3 ]; then
  /usr/sbin/php-fpm7.3 --fpm-config /etc/php/7.3/fpm/php-fpm.conf || echo "php-fpm failed: $?"
fi
sleep 1

echo "=== yunohost-api on 127.0.0.1:$APIPORT ==="
if [ -x /usr/bin/yunohost-api ]; then
  /usr/bin/yunohost-api --host 127.0.0.1 --port "$APIPORT" >/tmp/yunohost-api.log 2>&1 &
fi

start_web() {
  if [ -f /etc/ssowat/conf.json ]; then
    sed -i 's/"redirect_to_https"[[:space:]]*:[[:space:]]*true/"redirect_to_https": false/' /etc/ssowat/conf.json
  fi
  if command -v nginx >/dev/null; then
    if pgrep -x nginx >/dev/null; then nginx -s reload 2>/dev/null || true; else nginx || echo "nginx failed: $?"; fi
    sleep 2
  fi
  CODE_HTTPS=$(curl -sk -m 10 -o /dev/null -w '%{http_code}' https://127.0.0.1/ 2>/dev/null || echo 000)
  TARGET=https
  SSL="proxy_ssl_verify off;"
  if [ "$CODE_HTTPS" = "000" ]; then
    TARGET=http
    SSL=""
    grep -rlE 'return 30[12] https' /etc/nginx 2>/dev/null | while read -r f; do
      sed -i -E 's/^([[:space:]]*)return 30[12] https/\1# return https disabled for Render/' "$f"
    done
  fi
  cat >/etc/nginx/conf.d/000-render.conf <<EOF
server {
    listen $PORT;
    server_name _;
    location = /debug.txt {
        alias $DEBUG;
        default_type text/plain;
    }
    location / {
        proxy_pass $TARGET://127.0.0.1/;
        $SSL
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_set_header X-Forwarded-Host \$host;
    }
}
EOF
  nginx -s reload 2>/dev/null || nginx || echo "nginx reload failed: $?"
  echo "web target: $TARGET (local https code $CODE_HTTPS)"
}

if [ "$ONLY_DEBUG" = "1" ]; then
  # Re-run only the fix and the debug dump, for a quick retry.
  echo "debug-only mode"
else
  start_web
  sleep 2

  if [ ! -f /etc/yunohost/installed ]; then
    echo "=== postinstall ==="
    timeout 300 yunohost tools postinstall -d "$DOMAIN_NAME" -p "$ADMIN_PASS" --ignore-dyndns 2>&1 | tail -15
    echo "installed=$( [ -f /etc/yunohost/installed ] && echo yes || echo no )"
  fi

  if [ -f /etc/yunohost/installed ]; then
    echo "=== restart slapd for real ==="
    /etc/init.d/slapd restart 2>&1 | tail -3
    sleep 4
  fi
fi

{
  echo "--- user create help ---"
  timeout 30 yunohost user create -h 2>&1 | head -25
} >>$DEBUG 2>&1

USERS_JSON=$(timeout 60 yunohost user list --output-as json 2>/dev/null | head -c 400)
echo "current users: $USERS_JSON"

if [ "$USERS_JSON" = '{"users": {}}' ] || [ -z "$USERS_JSON" ]; then
  echo "=== create admin user ==="
  timeout 120 yunohost user create "$ADMIN_USER" -f "Render Admin" -p "$ADMIN_PASS" 2>&1 | tail -10
  timeout 60 yunohost user list 2>&1 | head -10
fi

{
  echo "installed: $( [ -f /etc/yunohost/installed ] && echo yes || echo no )"
  echo "--- versions ---"
  timeout 60 yunohost tools versions 2>&1 | head -12
  echo "--- users ---"
  timeout 60 yunohost user list 2>&1 | head -20
  echo "--- json users ---"
  timeout 60 yunohost user list --output-as json 2>&1 | head -40
  echo "--- domains ---"
  timeout 60 yunohost domain list 2>&1 | head -10
  echo "--- ssowat ---"
  grep -E 'redirect_to_https|portal' /etc/ssowat/conf.json 2>/dev/null
  echo "--- api log ---"
  tail -n 20 /tmp/yunohost-api.log 2>/dev/null
} >$DEBUG 2>&1
chmod 644 $DEBUG

start_web
sleep 3
echo "=== page tests ==="
curl -sS -m 15 -o /dev/null -w "admin -> %{http_code}\n" "http://127.0.0.1:$PORT/yunohost/admin/" 2>&1
curl -sS -m 15 -o /dev/null -w "sso -> %{http_code}\n" "http://127.0.0.1:$PORT/yunohost/sso/" 2>&1

trap 'echo stopping' TERM INT
while true; do sleep 30; done
