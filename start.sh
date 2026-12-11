#!/bin/bash
# Start YunoHost services by hand. Render gives no systemd, so we skip it.
set -u

PORT="${PORT:-10000}"
APIPORT="${APIPORT:-6787}"
DOMAIN_NAME="${DOMAIN_NAME:-yunohost-manual.onrender.com}"
ADMIN_USER="${ADMIN_USER:-yadmin}"
ADMIN_PASS="${ADMIN_PASS:-YnhTest-2026-Render!x}"

echo "=== YunoHost on Render: manual startup ==="
echo "PORT=$PORT APIPORT=$APIPORT DOMAIN=$DOMAIN_NAME"
echo -n "debian: " && cat /etc/debian_version

# YunoHost calls systemctl for every service action. Answer like systemd does,
# so service_start() does not crash with UnboundLocalError on PID.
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
echo "systemctl shim: $(command -v systemctl)"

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

start_web() {
  if [ -f /etc/ssowat/conf.json ]; then
    sed -i 's/"redirect_to_https"[[:space:]]*:[[:space:]]*true/"redirect_to_https": false/' /etc/ssowat/conf.json
  fi

  if command -v nginx >/dev/null; then
    if pgrep -x nginx >/dev/null; then
      nginx -s reload 2>/dev/null || true
    else
      nginx || echo "nginx failed: $?"
    fi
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

start_web
sleep 2

echo "=== current state ==="
ls -la /etc/yunohost 2>/dev/null | head -20
timeout 60 yunohost tools versions 2>&1 | head -20

if [ ! -f /etc/yunohost/installed ]; then
  echo "=== postinstall (this may take a few minutes) ==="
  timeout 480 yunohost tools postinstall \
    --domain "$DOMAIN_NAME" \
    --username "$ADMIN_USER" \
    --fullname "Render Admin" \
    --password "$ADMIN_PASS" \
    --force-diskspace \
    --ignore-dyndns \
    --i-have-read-terms-of-services 2>&1 | tail -40
  echo "postinstall exit: $?"
  echo "installed flag: $(ls /etc/yunohost/installed 2>/dev/null || echo missing)"
else
  echo "=== already installed, list users ==="
  timeout 60 yunohost user list 2>&1 | head -20
fi

# Postinstall rewrites the nginx config, so put our port back.
start_web
sleep 3
echo "=== listening ports ==="
(ss -ltnp || netstat -ltnp) 2>/dev/null | head -15
echo "=== page tests ==="
curl -sS -m 15 -o /dev/null -w "root -> %{http_code}\n" "http://127.0.0.1:$PORT/" 2>&1
curl -sS -m 15 -o /dev/null -w "admin -> %{http_code}\n" "http://127.0.0.1:$PORT/yunohost/admin/" 2>&1
curl -sS -m 15 -o /dev/null -w "api versions -> %{http_code}\n" "http://127.0.0.1:$PORT/yunohost/api/versions" 2>&1

trap 'echo stopping' TERM INT
while true; do sleep 30; done
