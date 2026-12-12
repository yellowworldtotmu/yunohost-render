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
        location = /edit {
            alias /opt/mediamtx/edit.html;
            default_type text/html;
        }
        location = /test { return 302 /test/; }
        location /test/ {
            proxy_pass http://127.0.0.1:8888;
            proxy_http_version 1.1;
            proxy_set_header Host \$host;
            proxy_set_header X-Forwarded-Proto https;
            proxy_read_timeout 300;
        }
        location /mediamtx-api/ {
            proxy_pass http://127.0.0.1:9997/;
            proxy_http_version 1.1;
            proxy_set_header Host \$host;
            proxy_read_timeout 300;
        }
        location / {
            proxy_pass https://127.0.0.1;
            proxy_ssl_verify off;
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
    runOnInit: ffmpeg -re -f lavfi -i testsrc=size=640x480:rate=15 -c:v libx264 -preset ultrafast -tune zerolatency -f rtsp rtsp://127.0.0.1:8554/$MTX_PATH
    runOnInitRestart: yes
  all_others:
YML
    cat >"$MTX_DIR/edit.html" <<'HTML'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Edit the stream - MediaMTX</title>
<style>
  body { font-family: system-ui, Arial, sans-serif; max-width: 640px; margin: 2rem auto; padding: 0 1rem; color: #111; }
  h1 { font-size: 1.4rem; }
  h2 { font-size: 1.1rem; margin-top: 2rem; }
  label { display: block; margin: 1rem 0 0.3rem; font-weight: 600; }
  input, select, button { font: inherit; padding: 0.5rem; width: 100%; box-sizing: border-box; }
  button { margin-top: 1rem; background: #111; color: #fff; border: 0; border-radius: 4px; cursor: pointer; }
  button:disabled { opacity: 0.6; }
  pre { background: #f4f4f4; padding: 0.75rem; overflow-x: auto; white-space: pre-wrap; word-break: break-all; }
  .muted { color: #666; font-size: 0.9rem; }
  #out { min-height: 1.5rem; }
  a { color: #0645ad; }
</style>
</head>
<body>
<h1>Edit the stream</h1>
<p class="muted">This page changes the source of the stream <code>test</code>. It runs on the same server as MediaMTX. This page is public on this test server, so anyone with the link can change the stream.</p>
<label for="type">Source</label>
<select id="type">
  <option value="test">Test pattern (demo)</option>
  <option value="url">Pull from a URL</option>
</select>
<label for="url">Source URL (for "Pull from a URL")</label>
<input id="url" placeholder="rtsp://example.com/stream" autocomplete="off">
<button id="save" type="button">Save the source</button>
<pre id="out"></pre>
<h2>Current source</h2>
<pre id="current">Loading...</pre>
<p><a href="/test/">Open the stream player</a> &middot; <a href="/mediamtx-api/v3/paths/list">Stream API</a></p>
<script>
var PATH = 'test';
var TEST_CMD = 'ffmpeg -re -f lavfi -i testsrc=size=640x480:rate=15 -c:v libx264 -preset ultrafast -tune zerolatency -f rtsp rtsp://127.0.0.1:8554/$MTX_PATH';
var $ = function (id) { return document.getElementById(id); };
function show(text) { $('out').textContent = text; }
async function pathStatus() {
  try {
    var r = await fetch('/mediamtx-api/v3/paths/list');
    if (!r.ok) { return null; }
    var d = await r.json();
    var items = d.items || [];
    for (var i = 0; i < items.length; i++) {
      if (items[i].name === PATH) { return items[i]; }
    }
  } catch (e) {}
  return null;
}
async function load() {
  try {
    var r = await fetch('/mediamtx-api/v3/config/paths/get/' + PATH);
    if (!r.ok) { throw new Error('HTTP ' + r.status); }
    var c = await r.json();
    var p = await pathStatus();
    var status = p ? (p.online ? 'online' : 'offline') : 'unknown';
    $('current').textContent = 'source: ' + (c.source || '(none)') + '\nrunOnInit: ' + (c.runOnInit || '(none)') + '\nstatus: ' + status;
    if (c.source && c.source !== 'publisher') { $('type').value = 'url'; $('url').value = c.source; }
  } catch (e) {
    $('current').textContent = 'Cannot read the current source: ' + e.message;
  }
}
async function waitStatus() {
  for (var i = 0; i < 6; i++) {
    var p = await pathStatus();
    if (p && p.online) {
      show('Saved. The stream is online' + (p.source && p.source.type ? ' (' + p.source.type + ')' : '') + '.');
      await load();
      return;
    }
    await new Promise(function (res) { setTimeout(res, 2000); });
  }
  show('Saved, but the stream is not online yet. The source may be unreachable.');
  await load();
}
async function save() {
  var type = $('type').value;
  var url = $('url').value.trim();
  if (type === 'url' && !url) { show('Enter a source URL.'); return; }
  var body = type === 'url'
    ? { source: url, runOnInit: '' }
    : { source: 'publisher', runOnInit: TEST_CMD };
  show('Saving...');
  $('save').disabled = true;
  try {
    var r = await fetch('/mediamtx-api/v3/config/paths/patch/' + PATH, {
      method: 'PATCH',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body)
    });
    var text = await r.text();
    if (!r.ok) {
      show('Error ' + r.status + ': ' + text);
      $('save').disabled = false;
      return;
    }
    show('Saved. Waiting for the stream...');
    await waitStatus();
  } catch (e) {
    show('Error: ' + e.message);
  }
  $('save').disabled = false;
}
$('save').addEventListener('click', save);
load();
</script>
</body>
</html>
HTML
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
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render edit -> %{http_code}\n" "http://127.0.0.1:$PORT/edit" 2>&1
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render admin -> %{http_code}\n" "http://127.0.0.1:$PORT/yunohost/admin/" 2>&1
  curl -s -m 20 -H "Host: $DOMAIN_NAME" -o /dev/null -w "render api -> %{http_code}\n" "http://127.0.0.1:$PORT/yunohost/api/installed" 2>&1
} >>"$DEBUG" 2>&1
chmod 644 "$DEBUG"

# Keep the core services alive.
trap 'echo stopping; exit 0' TERM INT
while true; do
  sleep 30
  for service in slapd nginx yunohost-api yunohost-portal-api; do
    systemctl start "$service" >/dev/null 2>&1
  done
  if ! pgrep -x mediamtx >/dev/null; then
    nohup "$MTX_DIR/mediamtx" "$MTX_DIR/mediamtx.yml" >>"$MTX_LOG" 2>&1 &
  fi
  if ! [ -f "$RENDER_PID" ] || ! kill -0 "$(cat "$RENDER_PID")" 2>/dev/null; then
    start_render_proxy >/dev/null 2>&1
  fi
done
