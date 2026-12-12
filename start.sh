#!/bin/bash
# Start YunoHost 12 by hand. Render gives no systemd, so we skip it.
set -u

# The Render container allows a very high number of open files. slapd
# preallocates its connection table from this limit, so cap it.
ulimit -n 4096 || true

PORT="${PORT:-10000}"
DOMAIN_NAME="${DOMAIN_NAME:-yunohost-manual.onrender.com}"
ADMIN_USER="${ADMIN_USER:-renderadmin}"
ADMIN_PASS="${ADMIN_PASS:?Set ADMIN_PASS in the Render environment settings}"
# Extra admin accounts, created at every boot. Passwords come from EXTRA_ADMINS_PASS,
# written as "user1:pass1 user2:pass2".
EXTRA_ADMINS_PASS="${EXTRA_ADMINS_PASS:-}"
ADMIN_FULLNAME="${ADMIN_FULLNAME:-Render Admin}"
DEBUG=/tmp/debug.txt
RENDER_CONF=/etc/render-nginx.conf
RENDER_PID=/run/render-nginx.pid
POSTINSTALL_LOG=/tmp/postinstall.log
ADMINER_LOG=/tmp/adminer.log
MTX_LOG=/tmp/mediamtx.log
export PATH="/usr/local/bin:/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin"
export MALLOC_ARENA_MAX=2

echo "=== YunoHost 12 on Render: manual startup ==="

# The build used a stub systemctl. Use the real shim now.
cp /usr/local/bin/systemctl-runtime /usr/local/bin/systemctl
cp /usr/local/bin/systemctl-runtime /usr/bin/systemctl
chmod +x /usr/local/bin/systemctl /usr/bin/systemctl

mkdir -p /run/slapd /run/php /run/nginx /var/log/ynh-render
chown openldap:openldap /run/slapd 2>/dev/null || true

# /edit is private. It asks for the YunoHost admin user and password.
EDIT_HASH=$(python3 -c 'import crypt, sys; print(crypt.crypt(sys.argv[1], crypt.mksalt(crypt.METHOD_MD5)))' "$ADMIN_PASS" 2>/dev/null || true)
printf '%s:%s\n' "$ADMIN_USER" "${EDIT_HASH:-x}" >/etc/render-edit.htpasswd
chmod 644 /etc/render-edit.htpasswd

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
    absolute_redirect off;
    port_in_redirect off;
    server {
        listen $PORT;
        server_name _;
        location = /healthz { return 200 "ok\n"; }
        location = /broadcast.txt {
            alias /tmp/broadcast.txt;
            default_type text/plain;
            add_header Cache-Control "no-store";
        }
        location = /edit {
            auth_basic "YunoHost admin";
            auth_basic_user_file /etc/render-edit.htpasswd;
            alias /opt/mediamtx/edit.html;
            default_type text/html;
        }
        location = /test { return 302 /test/; }
        location = /gtv { return 302 /gtv/; }
        location = /obs {
            alias /opt/mediamtx/obs.html;
            default_type text/html;
        }
        location ~ ^/(gtv|test|obs|stream[0-9]+)/ {
            proxy_pass http://127.0.0.1:8888;
            proxy_http_version 1.1;
            proxy_set_header Host \$host;
            proxy_set_header X-Forwarded-Proto https;
            proxy_read_timeout 300;
        }
        location = /obs-upload {
            auth_basic "YunoHost admin";
            auth_basic_user_file /etc/render-edit.htpasswd;
            client_max_body_size 500m;
            proxy_pass http://127.0.0.1:9996/upload;
            proxy_http_version 1.1;
            proxy_set_header Host \$host;
            proxy_read_timeout 300;
        }
        location /webrtc/ {
            proxy_pass http://127.0.0.1:8889/;
            proxy_http_version 1.1;
            proxy_set_header Host \$host;
            proxy_read_timeout 300;
        }
        location /mediamtx-api/ {
            auth_basic "YunoHost admin";
            auth_basic_user_file /etc/render-edit.htpasswd;
            proxy_pass http://127.0.0.1:9997/;
            proxy_http_version 1.1;
            proxy_set_header Host \$host;
            proxy_read_timeout 300;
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

# Extra admin accounts. Passwords are never written to the logs.
if [ -f /etc/yunohost/installed ]; then
  for entry in $EXTRA_ADMINS_PASS; do
    name="${entry%%:*}"
    pass="${entry#*:}"
    if ! yunohost user info "$name" >/dev/null 2>&1; then
      yunohost user create "$name" -F "$name" -p "$pass" --domain "$DOMAIN_NAME" >/dev/null 2>&1 \
        || echo "create user $name failed"
    fi
    if yunohost user group add admins "$name" >/dev/null 2>&1; then
      echo "admin account ready: $name"
    else
      echo "add $name to admins failed"
    fi
  done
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

# MediaMTX: a small media server. It runs as a plain process.
MTX_RC=99
MTX_DIR=/opt/mediamtx
if [ -f /etc/yunohost/installed ]; then
  echo "=== install MediaMTX ==="
  apt-get update >/dev/null 2>&1 || true
  apt-get install -y --no-install-recommends ffmpeg 2>&1 | tail -3
  mkdir -p "$MTX_DIR"
  curl -sL -m 180 https://github.com/bluenviron/mediamtx/releases/download/v1.22.1/mediamtx_v1.22.1_linux_amd64.tar.gz -o /tmp/mediamtx.tar.gz
  tar -xzf /tmp/mediamtx.tar.gz -C "$MTX_DIR" 2>&1 | tail -3
  if [ -x "$MTX_DIR/mediamtx" ]; then
    cat >"$MTX_DIR/mediamtx.yml" <<'YML'
logLevel: info
api: yes
apiAddress: :9997
rtsp: yes
rtspAddress: :8554
rtmp: yes
rtmpAddress: :1935
hls: yes
hlsAddress: :8888
hlsAllowOrigins: ["*"]
webrtc: yes
webrtcAddress: :8889
webrtcAllowOrigins: ["*"]
paths:
  test:
    runOnInit: ffmpeg -hide_banner -loglevel error -re -stream_loop -1 -i /opt/mediamtx/test.mp4 -c copy -f rtsp rtsp://127.0.0.1:8554/$MTX_PATH
    runOnInitRestart: yes
  obs:
    source: publisher
  gtv:
    source: publisher
  all_others:
YML
    # Encode the test clip once. Looping it with -c copy costs very little CPU.
    ffmpeg -hide_banner -loglevel error -y -f lavfi -i testsrc=size=640x480:rate=15 -t 10 \
      -c:v libx264 -preset ultrafast -pix_fmt yuv420p -g 15 -bf 0 "$MTX_DIR/test.mp4" </dev/null \
      || echo "test clip encode failed"
    cp "/opt/mediamtx-media/edit.html" "$MTX_DIR/edit.html"
    cp "/opt/mediamtx-media/obs.html" "$MTX_DIR/obs.html"
    cp "/opt/mediamtx-media/upload.py" "$MTX_DIR/upload.py"
    nohup python3 "$MTX_DIR/upload.py" >"$MTX_DIR/upload.log" 2>&1 &
    # This free Render host has no public TCP port, so live OBS cannot reach it.
    # Set PUBLIC_RTMP to a relay on a TCP-capable host to advertise it here.
    if [ -n "${PUBLIC_RTMP:-}" ]; then
      printf 'rtmp://%s/\nstream key: gtv\n' "$PUBLIC_RTMP" >/tmp/broadcast.txt
    else
      printf 'none\n' >/tmp/broadcast.txt
    fi
    "$MTX_DIR/mediamtx" "$MTX_DIR/mediamtx.yml" >"$MTX_LOG" 2>&1 &
    echo $! > /tmp/mediamtx.pid
    for _ in $(seq 1 20); do
      curl -s -m 2 -o /dev/null http://127.0.0.1:9997/v3/config/global/get && break
      sleep 1
    done
    echo "mediamtx api: $(curl -s -m 5 -o /dev/null -w '%{http_code}' http://127.0.0.1:9997/v3/config/global/get)"
    HLS_CODE=000
    for _ in $(seq 1 6); do
      HLS_CODE=$(curl -sL -m 15 -c /tmp/mtx.cookies -b /tmp/mtx.cookies -o /dev/null -w '%{http_code}' http://127.0.0.1:8888/test/index.m3u8)
      [ "$HLS_CODE" = "200" ] && break
      sleep 3
    done
    echo "mediamtx hls: $HLS_CODE"
    timeout 30 ffmpeg -hide_banner -loglevel error -re -f lavfi -i testsrc=size=640x480:rate=15 -c:v libx264 -preset ultrafast -tune zerolatency -f flv rtmp://127.0.0.1:1935/obs >/tmp/obs-pub.log 2>&1 &
    OBS_PID=$!
    sleep 6
    OBS_HLS=$(curl -sL -c /tmp/obs.cookies -b /tmp/obs.cookies -o /dev/null -w '%{http_code}' http://127.0.0.1:8888/obs/index.m3u8)
    echo "obs rtmp hls: $OBS_HLS"
    kill "$OBS_PID" 2>/dev/null || true
    timeout 30 ffmpeg -hide_banner -loglevel error -re -f lavfi -i testsrc=size=640x480:rate=15 -c:v libx264 -preset ultrafast -tune zerolatency -f flv rtmp://127.0.0.1:1935/gtv >/tmp/gtv-pub.log 2>&1 &
    GTV_PID=$!
    sleep 6
    GTV_HLS=$(curl -sL -c /tmp/gtv.cookies -b /tmp/gtv.cookies -o /dev/null -w '%{http_code}' http://127.0.0.1:8888/gtv/index.m3u8)
    echo "gtv rtmp hls: $GTV_HLS"
    kill "$GTV_PID" 2>/dev/null || true
    CREATE_CODE=$(curl -s -m 5 -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d '{"source":"publisher"}' http://127.0.0.1:9997/v3/config/paths/add/stream1)
    echo "create stream1: $CREATE_CODE"
    DELETE_CODE=$(curl -s -m 5 -o /dev/null -w '%{http_code}' -X DELETE http://127.0.0.1:9997/v3/config/paths/delete/stream1)
    echo "delete stream1: $DELETE_CODE"
    echo "mediamtx paths: $(curl -s -m 5 http://127.0.0.1:9997/v3/paths/list | head -c 400)"
    tail -20 "$MTX_LOG"
    [ "$HLS_CODE" = "200" ] && MTX_RC=0 || MTX_RC=2
  else
    echo "mediamtx binary missing"
    MTX_RC=3
  fi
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
  echo "mediamtx rc: $MTX_RC"
  echo "broadcast rtmp: $(head -1 /tmp/broadcast.txt 2>/dev/null)"
  echo "--- postinstall log (tail) ---"
  tail -60 "$POSTINSTALL_LOG" 2>/dev/null
  echo "--- adminer log (tail) ---"
  tail -100 "$ADMINER_LOG" 2>/dev/null
  echo "--- mediamtx log (tail) ---"
  tail -60 "$MTX_LOG" 2>/dev/null
  echo "--- pids ---"
  echo "slapd: $(pgrep -x slapd | tr '\n' ' ')"
  echo "nginx: $(cat /run/nginx.pid 2>/dev/null)"
  echo "render-nginx: $(cat "$RENDER_PID" 2>/dev/null)"
  echo "yunohost-api: $(pgrep -f '/usr/bin/yunohost-api -h 127.0.0.1 -p 6787' | tr '\n' ' ')"
  echo "portal-api: $(pgrep -f '/usr/bin/yunohost-portal-api -h 127.0.0.1 -p 6788' | tr '\n' ' ')"
  echo "nslcd: $(pgrep -x nslcd | tr '\n' ' ')"
  echo "mediamtx: $(pgrep -x mediamtx | tr '\n' ' ')"
  echo "--- versions ---"
  dpkg-query -W -f='${Package} ${Version}\n' yunohost yunohost-admin yunohost-portal moulinette ssowat 2>/dev/null
  echo "--- domains ---"
  timeout 60 yunohost domain list 2>&1 | head -20
  echo "--- users ---"
  timeout 60 yunohost user list 2>&1 | head -20
  echo "--- apps ---"
  timeout 120 yunohost app list --output-as json 2>&1 | head -c 2000
  echo
  echo "--- disk ---"
  df -h / /var 2>&1 | head -5
  echo "--- page tests (local, Host header) ---"
  curl -sk -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "admin -> %{http_code}\n" "https://127.0.0.1/yunohost/admin/" 2>&1
  curl -sk -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "api/installed -> %{http_code}\n" "https://127.0.0.1/yunohost/api/installed" 2>&1
  curl -sk -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "adminer -> %{http_code}\n" "https://127.0.0.1/adminer" 2>&1
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render mediamtx api -> %{http_code}\n" "http://127.0.0.1:$PORT/mediamtx-api/v3/config/global/get" 2>&1
  curl -sL -m 30 -H "Host: $DOMAIN_NAME" -c /tmp/mtx.cookies -b /tmp/mtx.cookies -o /dev/null -w "render mediamtx hls -> %{http_code}\n" "http://127.0.0.1:$PORT/test/index.m3u8" 2>&1
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render mediamtx page -> %{http_code}\n" "http://127.0.0.1:$PORT/test/" 2>&1
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render edit (no login) -> %{http_code}\n" "http://127.0.0.1:$PORT/edit" 2>&1
  curl -s -m 20 -u "$ADMIN_USER:$ADMIN_PASS" -H "Host: $DOMAIN_NAME" -o /dev/null -w "render edit (login) -> %{http_code}\n" "http://127.0.0.1:$PORT/edit" 2>&1
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render gtv no slash -> %{http_code}\n" "http://127.0.0.1:$PORT/gtv" 2>&1
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render broadcast -> %{http_code}\n" "http://127.0.0.1:$PORT/broadcast.txt" 2>&1
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render obs -> %{http_code}\n" "http://127.0.0.1:$PORT/obs" 2>&1
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render obs player -> %{http_code}\n" "http://127.0.0.1:$PORT/obs/" 2>&1
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render gtv page -> %{http_code}\n" "http://127.0.0.1:$PORT/gtv/" 2>&1
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render gtv m3u8 -> %{http_code}\n" "http://127.0.0.1:$PORT/gtv/index.m3u8" 2>&1
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render obs-upload -> %{http_code}\n" -X POST "http://127.0.0.1:$PORT/obs-upload" 2>&1
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render admin -> %{http_code}\n" "http://127.0.0.1:$PORT/yunohost/admin/" 2>&1
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render api -> %{http_code}\n" "http://127.0.0.1:$PORT/yunohost/api/installed" 2>&1
} >>"$DEBUG" 2>&1
sed -i 's/-p [^ ]*/-p ***/g' "$DEBUG" 2>/dev/null || true
chmod 644 "$DEBUG"

# Keep the core services alive.
trap 'echo stopping; exit 0' TERM INT
while true; do
  sleep 30
  sed -i 's/-p [^ ]*/-p ***/g' "$DEBUG" 2>/dev/null || true
  for service in slapd nginx yunohost-api yunohost-portal-api; do
    systemctl start "$service" >/dev/null 2>&1
  done
  if ! pgrep -x mediamtx >/dev/null; then
    nohup "$MTX_DIR/mediamtx" "$MTX_DIR/mediamtx.yml" >>"$MTX_LOG" 2>&1 &
  fi
  if ! pgrep -f "$MTX_DIR/upload.py" >/dev/null; then
    nohup python3 "$MTX_DIR/upload.py" >>"$MTX_DIR/upload.log" 2>&1 &
  fi
  if ! [ -f "$RENDER_PID" ] || ! kill -0 "$(cat "$RENDER_PID")" 2>/dev/null; then
    start_render_proxy >/dev/null 2>&1
  fi
done
