#!/bin/bash
# Start YunoHost 12 by hand. Render gives no systemd, so we skip it.
set -u

# The Render container allows a very high number of open files. slapd
# preallocates its connection table from this limit, so cap it.
ulimit -n 4096 || true

PORT="${PORT:-10000}"
DOMAIN_NAME="${DOMAIN_NAME:-yunohost-manual.onrender.com}"
ADMIN_USER="${ADMIN_USER:-renderadmin}"
ADMIN_PASS="${ADMIN_PASS:-YnhTest-2026-Render!x}"
ADMIN_FULLNAME="${ADMIN_FULLNAME:-Render Admin}"
DEBUG=/tmp/debug.txt
RENDER_CONF=/etc/render-nginx.conf
RENDER_PID=/run/render-nginx.pid
POSTINSTALL_LOG=/tmp/postinstall.log
ADMINER_LOG=/tmp/adminer.log
MASTODON_LOG=/tmp/mastodon.log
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

start_core_services() {
  for service in nslcd nginx yunohost-api yunohost-portal-api; do
    systemctl start "$service" || echo "start $service failed"
  done
}

echo "=== open the Render port first ==="
start_render_proxy
sleep 1
curl -s -m 5 -o /dev/null -w "render healthz -> %{http_code}\n" "http://127.0.0.1:$PORT/healthz" || true

# Use a small LDAP map. A 100 MB map is large for this instance.
for f in $(grep -rl 'olcDbMaxSize: 104857600' /etc/ldap/slapd.d 2>/dev/null); do
  sed -i 's/olcDbMaxSize: 104857600/olcDbMaxSize: 20971520/' "$f"
done

echo "=== start slapd ==="
systemctl start slapd
sleep 2
echo "slapd: $(systemctl is-active slapd 2>&1)"

echo "=== start nslcd (needed for the admins LDAP group) ==="
systemctl start nslcd
echo "nslcd: $(systemctl is-active nslcd 2>&1)"

# The postinstall downloads every catalog logo with a 10s timeout each.
# The catalog JSON is enough to install apps, so skip the logo download.
CATALOG_PY=$(python3 -c 'import yunohost.app_catalog, inspect; print(inspect.getsourcefile(yunohost.app_catalog))' 2>/dev/null || true)
if [ -n "${CATALOG_PY:-}" ] && [ -f "$CATALOG_PY" ]; then
  python3 - "$CATALOG_PY" <<'PY'
import sys
path = sys.argv[1]
src = open(path).read()
needle = "        if len(logos_to_download) > 20:"
if needle in src and "skip logo downloads" not in src:
    src = src.replace(needle, "        continue  # skip logo downloads\n" + needle, 1)
    open(path, "w").write(src)
PY
  echo "catalog logo download patched"
fi

# Do not start nginx or the Python APIs before the postinstall.
if [ ! -f /etc/yunohost/installed ]; then
  echo "=== postinstall (can take several minutes) ==="
  (
    while true; do
      sleep 10
      {
        echo "--- live $(date -u +%H:%M:%S) ---"
        tail -25 "$POSTINSTALL_LOG" 2>/dev/null
        ps -eo pid,ppid,stat,etime,cmd 2>/dev/null | grep -E 'yunohost|python3|apt|slapd|nginx' | grep -v grep | head -25
      } >>"$DEBUG"
    done
  ) &
  MONITOR_PID=$!
  timeout -k 15 900 yunohost tools postinstall \
    -d "$DOMAIN_NAME" \
    -u "$ADMIN_USER" \
    -F "$ADMIN_FULLNAME" \
    -p "$ADMIN_PASS" \
    --ignore-dyndns --force-diskspace </dev/null >"$POSTINSTALL_LOG" 2>&1
  POSTINSTALL_RC=$?
  kill "$MONITOR_PID" 2>/dev/null || true
  echo "postinstall rc=$POSTINSTALL_RC"
  tail -40 "$POSTINSTALL_LOG"
else
  POSTINSTALL_RC=0
  echo "postinstall already done"
fi

# YunoHost reads service status through the systemd DBus, which does not
# exist here. Fall back to the systemctl shim.
SERVICE_PY=$(python3 -c 'import yunohost.service, inspect; print(inspect.getsourcefile(yunohost.service))' 2>/dev/null || true)
if [ -n "${SERVICE_PY:-}" ] && [ -f "$SERVICE_PY" ]; then
  python3 - "$SERVICE_PY" <<'PY'
import sys
path = sys.argv[1]
src = open(path).read()
if "render_service_status_fallback" not in src:
    src += '''

# render_service_status_fallback: no systemd DBus in this container.
_render_real_get_service_information_from_systemd = _get_service_information_from_systemd

def _get_service_information_from_systemd(service):
    try:
        return _render_real_get_service_information_from_systemd(service)
    except Exception:
        import subprocess as _render_sp
        name = service[:-8] if service.endswith(".service") else service
        try:
            active = _render_sp.run(
                ["systemctl", "is-active", name],
                stdout=_render_sp.DEVNULL, stderr=_render_sp.DEVNULL,
            ).returncode == 0
        except Exception:
            active = False
        return (
            {
                "LoadState": "loaded",
                "SubState": "running" if active else "dead",
                "UnitFileState": "enabled",
                "Description": name,
                "StateChangeTimestamp": 0,
            },
            {},
        )
'''
    open(path, "w").write(src)
PY
  echo "service status fallback patched"
fi

# Postinstall may stop or restart services. Make sure they are up.
start_core_services
start_render_proxy

# Try Adminer from the catalog. This records the exact result.
ADMINER_RC=99
if [ -f /etc/yunohost/installed ]; then
  echo "=== try Adminer from the catalog ==="
  timeout 600 yunohost app install adminer \
    -a "domain=$DOMAIN_NAME" \
    -a "path=/adminer" \
    -a "init_main_permission=visitors" \
    -a "admin=$ADMIN_USER" \
    --force >"$ADMINER_LOG" 2>&1
  ADMINER_RC=$?
  echo "adminer rc=$ADMINER_RC"
  tail -40 "$ADMINER_LOG"
fi

# Try Mastodon from the catalog. This is a one-time test.
MASTODON_RC=99
if [ -f /etc/yunohost/installed ]; then
  echo "=== try Mastodon from the catalog ==="
  # Free memory for the heavy build.
  systemctl stop yunohost-api yunohost-portal-api 2>/dev/null || true
  systemctl stop php8.2-fpm 2>/dev/null || true
  {
    echo "--- before mastodon ---"
    free -m
    cat /sys/fs/cgroup/memory.max 2>/dev/null || true
    dpkg-query -W -f='${Package} ${Version}\n' postgresql redis-server ruby nodejs 2>&1 || true
    pg_lsclusters 2>&1 || true
    redis-cli ping 2>&1 || true
  } >>"$DEBUG" 2>&1
  # Mastodon needs Postgres and Redis before the app's database step.
  {
    echo "--- install and start postgres/redis ---"
    apt-get update >/dev/null 2>&1 || true
    apt-get install -y --no-install-recommends postgresql redis-server 2>&1 | tail -20
    PGVER=$(ls /etc/postgresql 2>/dev/null | head -1)
    if [ -n "$PGVER" ]; then
      pg_ctlcluster "$PGVER" main start 2>&1 || true
    fi
    if [ -f /etc/redis/redis.conf ]; then
      redis-server /etc/redis/redis.conf --daemonize yes 2>&1 || true
    fi
    for _ in $(seq 1 30); do
      runuser -u postgres -- psql -tAc 'select 1' >/dev/null 2>&1 && break
      sleep 1
    done
    runuser -u postgres -- psql -tAc 'select 1' 2>&1 || true
    redis-cli ping 2>&1 || true
  } >>"$DEBUG" 2>&1
  (
    while true; do
      sleep 10
      {
        echo "--- mastodon live $(date -u +%H:%M:%S) ---"
        tail -25 "$MASTODON_LOG" 2>/dev/null
        free -m
        ps -eo pid,stat,rss,etime,cmd 2>/dev/null | grep -E 'ruby|node|bundle|gem|psql|postgres|redis|mastodon|apt|dpkg' | grep -v grep | head -20
      } >>"$DEBUG"
    done
  ) &
  MASTODON_MON=$!
  timeout -k 15 1200 yunohost app install mastodon \
    -a "domain=$DOMAIN_NAME" \
    -a "admin=$ADMIN_USER" \
    -a "language=en_EN" \
    -a "init_main_permission=visitors" \
    --force </dev/null 2>&1 | tee -a "$MASTODON_LOG"
  MASTODON_RC=${PIPESTATUS[0]}
  kill "$MASTODON_MON" 2>/dev/null || true
  echo "mastodon rc=$MASTODON_RC"
  tail -60 "$MASTODON_LOG" 2>/dev/null
  start_core_services
  systemctl start php8.2-fpm 2>/dev/null || true
fi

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
  echo "adminer rc: $ADMINER_RC"
  echo "mastodon rc: $MASTODON_RC"
  echo "--- postinstall log (tail) ---"
  tail -60 "$POSTINSTALL_LOG" 2>/dev/null
  echo "--- adminer log (tail) ---"
  tail -100 "$ADMINER_LOG" 2>/dev/null
  echo "--- mastodon log (tail) ---"
  tail -150 "$MASTODON_LOG" 2>/dev/null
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
  timeout 120 yunohost app list --output-as json 2>&1 | head -c 3000
  echo
  echo "--- disk ---"
  df -h / /var 2>&1 | head -5
  echo "--- page tests (local, Host header) ---"
  curl -sk -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "admin -> %{http_code}\n" "https://127.0.0.1/yunohost/admin/" 2>&1
  curl -sk -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "api/installed -> %{http_code}\n" "https://127.0.0.1/yunohost/api/installed" 2>&1
  curl -sk -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "adminer -> %{http_code}\n" "https://127.0.0.1/adminer" 2>&1
  curl -sk -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "mastodon -> %{http_code}\n" "https://127.0.0.1/" 2>&1
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render admin -> %{http_code}\n" "http://127.0.0.1:$PORT/yunohost/admin/" 2>&1
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render api -> %{http_code}\n" "http://127.0.0.1:$PORT/yunohost/api/installed" 2>&1
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render mastodon -> %{http_code}\n" "http://127.0.0.1:$PORT/" 2>&1
} >>"$DEBUG" 2>&1
chmod 644 "$DEBUG"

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
