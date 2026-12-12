#!/bin/bash
# Start YunoHost services by hand. Render gives no systemd, so we skip it.
set -u

PORT="${PORT:-10000}"
APIPORT="${APIPORT:-6787}"
DOMAIN_NAME="${DOMAIN_NAME:-yunohost-manual.onrender.com}"
ADMIN_PASS="${ADMIN_PASS:-YnhTest-2026-Render!x}"
ADMIN_USER="${ADMIN_USER:-admin}"
DEBUG=/tmp/debug.txt

{
  echo "=== YunoHost on Render ==="
  echo "--- user create help ---"
  timeout 30 yunohost user create -h 2>&1 | head -40
  echo
} >/tmp/help.txt 2>&1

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

# YunoHost 4.0.8 asks for the v2 app catalog. The project removed it (404).
# Point the code and the catalog config at the published v3 catalog instead.
fix_app_catalog_url() {
  for f in $(grep -rl "APPS_CATALOG_API_VERSION = 2" /usr/lib/python3/dist-packages/yunohost/ 2>/dev/null); do
    sed -i 's/APPS_CATALOG_API_VERSION = 2/APPS_CATALOG_API_VERSION = 3/' "$f"
    sed -i 's|https://app.yunohost.org/default|https://apps.yunohost.org/default|g' "$f"
    echo "patched catalog url in $f"
  done
  if [ -f /etc/yunohost/apps_catalog.yml ]; then
    sed -i 's|https://app.yunohost.org/default|https://apps.yunohost.org/default|g' /etc/yunohost/apps_catalog.yml
  fi
  rm -f /var/cache/yunohost/repo/default.json
}
fix_app_catalog_url >/tmp/catalog-fix.txt 2>&1
cat /tmp/catalog-fix.txt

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

start_web
sleep 2

if [ ! -f /etc/yunohost/installed ]; then
  echo "=== postinstall (takes about 5 minutes) ==="
  timeout 600 yunohost tools postinstall -d "$DOMAIN_NAME" -p "$ADMIN_PASS" --ignore-dyndns 2>&1 | tail -12
  echo "installed=$( [ -f /etc/yunohost/installed ] && echo yes || echo no )"
fi

# The v3 catalog is a plain JSON file. Put it in the cache so YunoHost does
# not need to download it during the first page load.
seed_app_catalog() {
  mkdir -p /var/cache/yunohost/repo
  if [ -s /var/cache/yunohost/repo/default.json ]; then
    echo "catalog cache already exists"
    return
  fi
  if curl -fsSL --max-time 120 https://apps.yunohost.org/default/v3/apps.json -o /tmp/apps-v3.json; then
    python3 - <<'PY'
import json
d = json.load(open('/tmp/apps-v3.json'))
d['from_api_version'] = 3
with open('/var/cache/yunohost/repo/default.json', 'w') as f:
    json.dump(d, f)
print('seeded cached apps:', len(d['apps']))
PY
  else
    echo "catalog seed download failed"
  fi
}
seed_app_catalog

CATALOG_OUT=/tmp/catalog.txt
: >$CATALOG_OUT
echo "=== app catalog update ===" >>$CATALOG_OUT
timeout 300 yunohost app catalog --output-as json >>$CATALOG_OUT 2>&1
echo "catalog rc=$?" >>$CATALOG_OUT
tail -c 600 $CATALOG_OUT

CREATE_OUT=/tmp/create.txt
: >$CREATE_OUT
USERS_JSON=$(timeout 60 yunohost user list --output-as json 2>/dev/null | head -c 400)
echo "current users: $USERS_JSON"

if [ "$USERS_JSON" = '{"users": {}}' ] || [ -z "$USERS_JSON" ]; then
  echo "=== create admin user, attempt 1 ==="
  timeout 120 yunohost user create "$ADMIN_USER" -f "Render" -l "Admin" -m "admin@$DOMAIN_NAME" -p "$ADMIN_PASS" >>$CREATE_OUT 2>&1
  echo "attempt 1 rc=$?" >>$CREATE_OUT

  if [ "$(timeout 60 yunohost user list --output-as json 2>/dev/null | head -c 40)" = '{"users": {}}' ]; then
    echo "=== create admin user, attempt 2 ===" >>$CREATE_OUT
    timeout 120 yunohost user create -u "$ADMIN_USER" -f "Render" -l "Admin" -m "admin@$DOMAIN_NAME" -p "$ADMIN_PASS" >>$CREATE_OUT 2>&1
    echo "attempt 2 rc=$?" >>$CREATE_OUT
  fi
fi

{
  cat /tmp/help.txt
  echo "--- state ---"
  echo "installed: $( [ -f /etc/yunohost/installed ] && echo yes || echo no )"
  echo "slapd: $(pgrep -x slapd >/dev/null && echo up || echo down)"
  echo "--- user create output ---"
  cat $CREATE_OUT
  echo "--- users ---"
  timeout 60 yunohost user list 2>&1 | head -20
  echo "--- json users ---"
  timeout 60 yunohost user list --output-as json 2>&1 | head -40
  echo "--- domains ---"
  timeout 60 yunohost domain list 2>&1 | head -10
  echo "--- catalog fix ---"
  cat /tmp/catalog-fix.txt
  echo "--- app catalog (tail) ---"
  tail -c 600 $CATALOG_OUT
  echo
  echo "--- catalog cache ---"
  ls -l /var/cache/yunohost/repo 2>&1
  python3 -c "import json;d=json.load(open('/var/cache/yunohost/repo/default.json'));print('cached apps:',len(d['apps']))" 2>&1
  echo "--- ldap admin entry ---"
  python3 -c "
from yunohost.utils.ldap import _get_ldap_interface
ldap = _get_ldap_interface()
print(ldap.search('dc=yunohost,dc=org', '(uid=admin)', ['dn', 'uid', 'cn', 'objectClass']))
print(ldap.search('ou=users,dc=yunohost,dc=org', '(uid=*)', ['dn', 'uid']))
" 2>&1 | head -20
} >$DEBUG 2>&1
chmod 644 $DEBUG

start_web
sleep 3
echo "=== page tests ==="
curl -sS -m 15 -o /dev/null -w "admin -> %{http_code}\n" "http://127.0.0.1:$PORT/yunohost/admin/" 2>&1
curl -sS -m 15 -o /dev/null -w "sso -> %{http_code}\n" "http://127.0.0.1:$PORT/yunohost/sso/" 2>&1

trap 'echo stopping' TERM INT
while true; do sleep 30; done
