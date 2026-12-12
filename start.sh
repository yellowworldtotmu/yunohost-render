#!/bin/bash
# Start YunoHost 12 by hand. Render gives no systemd, so we skip it.
set -u

PORT="${PORT:-10000}"
DOMAIN_NAME="${DOMAIN_NAME:-yunohost-manual.onrender.com}"
ADMIN_USER="${ADMIN_USER:-admin}"
ADMIN_PASS="${ADMIN_PASS:-YnhTest-2026-Render!x}"
ADMIN_FULLNAME="${ADMIN_FULLNAME:-Render Admin}"
SKIP_POSTINSTALL="${SKIP_POSTINSTALL:-1}"
DEBUG=/tmp/debug.txt
RENDER_CONF=/etc/render-nginx.conf
RENDER_PID=/run/render-nginx.pid
POSTINSTALL_LOG=/tmp/postinstall.log
export PATH="/usr/local/bin:/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin"
export MALLOC_ARENA_MAX=2

echo "=== YunoHost 12 on Render: manual startup ==="

# The build used a stub systemctl. Use the real shim now.
cp /usr/local/bin/systemctl-runtime /usr/local/bin/systemctl
cp /usr/local/bin/systemctl-runtime /usr/bin/systemctl
chmod +x /usr/local/bin/systemctl /usr/bin/systemctl

mkdir -p /run/slapd /run/php /run/nginx /var/log/ynh-render
chown openldap:openldap /run/slapd 2>/dev/null || true

write_early_debug() {
  {
    echo "=== YunoHost 12 on Render ==="
    echo "date: $(date -u)"
    echo "debian: $(cat /etc/debian_version 2>/dev/null)"
    echo "installed: $( [ -f /etc/yunohost/installed ] && echo yes || echo no )"
    echo "domain: $DOMAIN_NAME"
    echo "port: $PORT"
  } >"$DEBUG" 2>&1
  chmod 644 "$DEBUG"
}
write_early_debug

start_render_proxy() {
  cat >"$RENDER_CONF" <<EOF
worker_processes 1;
pid $RENDER_PID;
error_log /var/log/nginx/render-error.log warn;
events { worker_connections 1024; }
http {
    access_log /var/log/nginx/render-access.log;
    client_max_body_size 512m;
    proxy_read_timeout 3600;
    proxy_send_timeout 3600;
    server {
        listen $PORT;
        server_name _;
        location = /healthz { return 200 "ok\n"; }
        location = /debug.txt {
            alias $DEBUG;
            default_type text/plain;
        }
        location / {
            proxy_pass https://127.0.0.1;
            proxy_ssl_verify off;
            proxy_http_version 1.1;
            proxy_set_header Host \$host;
            proxy_set_header X-Real-IP \$remote_addr;
            proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
            proxy_set_header X-Forwarded-Proto https;
            proxy_set_header X-Forwarded-Host \$host;
        }
    }
}
EOF
  if [ -f "$RENDER_PID" ] && kill -0 "$(cat "$RENDER_PID")" 2>/dev/null; then
    nginx -c "$RENDER_CONF" -s reload || echo "render proxy reload failed"
  else
    nginx -c "$RENDER_CONF" || echo "render proxy start failed"
  fi
}

echo "=== open the Render port first ==="
start_render_proxy
sleep 1
curl -s -m 5 -o /dev/null -w "render healthz -> %{http_code}\n" "http://127.0.0.1:$PORT/healthz" || true

# The default 100 MB LDAP map is large for a 512 MiB instance.
for f in $(grep -rl 'olcDbMaxSize: 104857600' /etc/ldap/slapd.d 2>/dev/null); do
  sed -i 's/olcDbMaxSize: 104857600/olcDbMaxSize: 20971520/' "$f"
done

if [ "${SKIP_POSTINSTALL:-0}" = "1" ]; then
  echo "=== debug: start slapd with sampling ==="
  {
    echo "--- runtime slapd config (no start) ---"
    grep -r 'olcDbMaxSize\|olcDbCacheSize\|olcDbEnvFlags\|olcSuffix\|olcThreads' /etc/ldap/slapd.d/ 2>&1
    echo "--- ldap files ---"
    ls -lh /var/lib/ldap/ 2>&1
    du -h /var/lib/ldap/* 2>&1
    echo "--- schema files ---"
    ls /etc/ldap/schema/ 2>&1 | head -20
    echo "--- previous slapd log ---"
    tail -60 /var/log/ynh-render/slapd.log 2>&1
    echo "--- ldap dir sizes ---"
    du -sh /etc/ldap/slapd.d /etc/ldap/schema /var/lib/ldap 2>&1
  } >>"$DEBUG" 2>&1
  ( while true; do
      p=$(pgrep -x slapd | sort -n | tail -1)
      if [ -n "$p" ]; then
        echo "SAMPLE pid=$p $(grep -E 'VmRSS|VmSize|VmData' /proc/$p/status 2>/dev/null | tr '\n' ' ')"
        echo "HEAP $(grep '\[heap\]' /proc/$p/maps 2>/dev/null)"
        echo "NLWP $(ps -o nlwp= -p $p 2>/dev/null)"
        pmap -x "$p" 2>/dev/null | sort -k2 -nr | head -6
      fi
      sleep 0.5
    done ) &
  /usr/sbin/slapd -h "ldap:/// ldapi:///" -F /etc/ldap/slapd.d
  echo "slapd start returned"
  sleep 4
  systemctl stop slapd >/dev/null 2>&1 || true
else
  echo "=== start slapd ==="
  systemctl start slapd
  echo "slapd start returned"
  sleep 2
  echo "slapd: $(systemctl is-active slapd 2>&1)"
fi

start_core_services() {
  for service in nslcd nginx yunohost-api yunohost-portal-api; do
    systemctl start "$service" || echo "start $service failed"
  done
}

# 512 MiB is tight. Do not start the Python APIs or nginx before the
# postinstall. The postinstall starts nginx itself when it needs it.
if [ "${SKIP_POSTINSTALL:-0}" = "1" ]; then
  POSTINSTALL_RC=99
  echo "postinstall skipped for debug"
elif [ ! -f /etc/yunohost/installed ]; then
  echo "=== postinstall (can take several minutes) ==="
  timeout 900 yunohost tools postinstall \
    -d "$DOMAIN_NAME" \
    -u "$ADMIN_USER" \
    -F "$ADMIN_FULLNAME" \
    -p "$ADMIN_PASS" \
    --ignore-dyndns --force-diskspace >"$POSTINSTALL_LOG" 2>&1
  POSTINSTALL_RC=$?
  echo "postinstall rc=$POSTINSTALL_RC"
  tail -40 "$POSTINSTALL_LOG"
else
  POSTINSTALL_RC=0
  echo "postinstall already done"
fi

# Postinstall may stop or restart services. Make sure they are up.
if [ "${SKIP_POSTINSTALL:-0}" != "1" ]; then
  start_core_services
fi
start_render_proxy

# Collect state for /debug.txt.
{
  echo
  echo "=== state dump ==="
  echo "=== YunoHost 12 on Render ==="
  echo "date: $(date -u)"
  echo "debian: $(cat /etc/debian_version 2>/dev/null)"
  echo "yunohost: $(yunohost --version 2>&1 | tr '\n' ' ')"
  echo "installed: $( [ -f /etc/yunohost/installed ] && echo yes || echo no )"
  echo "postinstall rc: $POSTINSTALL_RC"
  echo "--- postinstall log (tail) ---"
  tail -60 "$POSTINSTALL_LOG" 2>/dev/null
  echo "--- pids ---"
  echo "slapd: $(pgrep -x slapd | tr '\n' ' ')"
  echo "nginx: $(cat /run/nginx.pid 2>/dev/null)"
  echo "render-nginx: $(cat "$RENDER_PID" 2>/dev/null)"
  echo "yunohost-api: $(pgrep -f '/usr/bin/yunohost-api -h 127.0.0.1 -p 6787' | tr '\n' ' ')"
  echo "portal-api: $(pgrep -f '/usr/bin/yunohost-portal-api -h 127.0.0.1 -p 6788' | tr '\n' ' ')"
  echo "nslcd: $(pgrep -x nslcd | tr '\n' ' ')"
  echo "--- versions ---"
  dpkg-query -W -f='${Package} ${Version}\n' yunohost yunohost-admin yunohost-portal moulinette ssowat 2>/dev/null
  echo "--- domains ---"
  timeout 60 yunohost domain list 2>&1 | head -20
  echo "--- users ---"
  timeout 60 yunohost user list 2>&1 | head -20
  echo "--- apps ---"
  timeout 120 yunohost app list --output-as json 2>&1 | head -c 1000
  echo
  echo "--- disk ---"
  df -h / /var 2>&1 | head -5
  echo "--- page tests (local, Host header) ---"
  curl -sk -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "admin -> %{http_code}\n" "https://127.0.0.1/yunohost/admin/" 2>&1
  curl -sk -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "api/installed -> %{http_code}\n" "https://127.0.0.1/yunohost/api/installed" 2>&1
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render admin -> %{http_code}\n" "http://127.0.0.1:$PORT/yunohost/admin/" 2>&1
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render api -> %{http_code}\n" "http://127.0.0.1:$PORT/yunohost/api/installed" 2>&1
} >>"$DEBUG" 2>&1
chmod 644 "$DEBUG"

if [ "${SKIP_POSTINSTALL:-0}" = "1" ]; then
  echo "debug run: keeping the port open"
  while true; do sleep 30; done
fi

# Keep the core services alive.
trap 'echo stopping; exit 0' TERM INT
while true; do
  sleep 30
  for service in slapd nginx yunohost-api yunohost-portal-api; do
    systemctl start "$service" >/dev/null 2>&1
  done
  if ! [ -f "$RENDER_PID" ] || ! kill -0 "$(cat "$RENDER_PID")" 2>/dev/null; then
    start_render_proxy >/dev/null 2>&1
  fi
done
