#!/bin/bash
# YunoHost 12 on WebVM (32-bit Debian 12) with a mocked systemd. Experimental.
#
#   su                       (webvm.io root password: password)
#   bash yunohost-webvm.sh   installs, once
#   ynh start                run after install, and after every page reload
#   ynh status | ynh stop
set -eu
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

die() { echo "ERROR: $*" >&2; exit 1; }

[ "$(id -u)" = 0 ] || die "run as root (type: su)"
grep -q '^12' /etc/debian_version 2>/dev/null || die "needs Debian 12 (bookworm)"

# ---------- preflight: fail early, before changing anything ----------
ARCH=$(dpkg --print-architecture)
FREE_MB=$(df -Pm / | awk 'NR==2 {print $4}')
echo "arch=$ARCH kernel=$(uname -r) free_disk=${FREE_MB}MB"
[ "$FREE_MB" -ge "${MIN_FREE_MB:-1500}" ] || die "only ${FREE_MB}MB free. Set MIN_FREE_MB=0 to try anyway."
command -v curl >/dev/null || die "curl is missing"
curl -fsS -m 90 "http://forge.yunohost.org/debian/dists/bookworm/stable/binary-$ARCH/Packages" -o /tmp/ynh-packages \
  || die "cannot reach the YunoHost repo. Connect Tailscale and turn on an exit node."
grep -qx 'Package: yunohost' /tmp/ynh-packages || die "the YunoHost repo has no 'yunohost' package for $ARCH"

mkdir -p /etc/ynh-mock/enabled /var/log/ynh-mock /run/ynh-mock /usr/local/lib/ynh-mock

# ---------- the systemctl mock ----------
cat > /usr/local/lib/ynh-mock/systemctl <<'PY'
#!/usr/bin/python3
"""Fake systemctl: runs services as plain background processes."""
import os, re, shlex, signal, subprocess, sys, time

ROOT = os.environ.get("YNH_MOCK_ROOT", "")  # only used for testing
ETC, LOG, RUN = ROOT + "/etc/ynh-mock", ROOT + "/var/log/ynh-mock", ROOT + "/run/ynh-mock"
UNIT_DIRS = [ROOT + d for d in ("/etc/systemd/system", "/usr/lib/systemd/system", "/lib/systemd/system")]
# Need real kernel features, or are useless here: always report success.
NOOP = {"nftables", "fail2ban", "postfix", "dovecot", "opendkim", "postsrsd", "dnsmasq",
        "avahi-daemon", "yunomdns", "ssh", "sshd", "cron", "rsyslog", "dbus", "udisks2",
        "haveged", "yunoprompt", "proc-hidepid", "systemd-timesyncd", "ntp", "unscd",
        "resolvconf", "unattended-upgrades", "yunohost-firewall"}

def norm(n):
    return n[:-8] if n.endswith(".service") else n

def installing():
    return os.path.exists(ETC + "/installing")

def builtin(name):
    """Foreground commands for the core services, so we can track their PIDs."""
    fixed = {
        "slapd": ["/usr/sbin/slapd", "-d", "0", "-h", "ldap:/// ldapi:///",
                  "-g", "openldap", "-u", "openldap", "-F", "/etc/ldap/slapd.d"],
        "nslcd": ["/usr/sbin/nslcd", "-n"],
        "nginx": ["/usr/sbin/nginx", "-g", "daemon off;"],
        "yunohost-api": ["/usr/bin/yunohost-api", "-h", "127.0.0.1", "-p", "6787"],
        "yunohost-portal-api": ["runuser", "-u", "ynh-portal", "--",
                                "/usr/bin/yunohost-portal-api", "-h", "127.0.0.1", "-p", "6788"],
        "mariadb": ["/usr/sbin/mariadbd", "--user=mysql"],
        "mysql": ["/usr/sbin/mariadbd", "--user=mysql"],
        "redis-server": ["runuser", "-u", "redis", "--", "/usr/bin/redis-server",
                         "/etc/redis/redis.conf", "--daemonize", "no", "--supervised", "no"],
    }
    if name in fixed:
        return fixed[name]
    m = re.match(r"php([0-9.]+)-fpm$", name)
    if m:
        return ["/usr/sbin/php-fpm" + m.group(1), "-F", "--fpm-config",
                "/etc/php/%s/fpm/php-fpm.conf" % m.group(1)]
    if name.startswith("postgresql"):
        base = "/etc/postgresql"
        for ver in sorted(os.listdir(base) if os.path.isdir(base) else []):
            return ["pg_ctlcluster", "--foreground", ver, "main", "start"]
    return None

def read_unit(name):
    """Return the [Service] section of a unit file as {key: [values]}."""
    inst = ""
    files = [name + ".service"]
    if "@" in name:
        head, inst = name.split("@", 1)
        files.append(head + "@.service")
    for f in files:
        for d in UNIT_DIRS:
            path = os.path.join(d, f)
            if not os.path.isfile(path):
                continue
            text = open(path, errors="replace").read().replace("\\\n", " ")
            conf, section = {}, ""
            for line in text.splitlines():
                line = line.strip()
                if line.startswith("["):
                    section = line
                elif section == "[Service]" and "=" in line and line[0] not in "#;":
                    k, v = line.split("=", 1)
                    conf.setdefault(k.strip(), []).append(v.strip().replace("%i", inst))
            return conf
    return None

def unit_command(name, conf):
    env = dict(os.environ)
    def add(item):
        if "=" in item:
            k, v = item.split("=", 1)
            env[k] = v.strip("\"'")
    for f in conf.get("EnvironmentFile", []):
        f = f.lstrip("-")
        if os.path.isfile(f):
            for line in open(f):
                if not line.lstrip().startswith("#"):
                    add(line.strip())
    for line in conf.get("Environment", []):
        for item in shlex.split(line):
            add(item)
    def argv(value):
        value = value.lstrip("-@:+!")
        value = re.sub(r"\$\{?(\w+)\}?", lambda m: env.get(m.group(1), ""), value)
        cmd = shlex.split(value)
        user = conf.get("User", ["root"])[-1]
        if user != "root":
            cmd = ["runuser", "-u", user, "--"] + cmd
        return cmd
    for d in conf.get("RuntimeDirectory", [""])[-1].split():
        os.makedirs("/run/" + d, exist_ok=True)
        if conf.get("User"):
            subprocess.call(["chown", conf["User"][-1], "/run/" + d])
    cwd = conf.get("WorkingDirectory", ["/"])[-1].lstrip("-")
    return env, argv, cwd if os.path.isdir(cwd) else "/"

def pidfile(name):
    return "%s/%s.pid" % (RUN, name)

def pid_of(name):
    """PID of a service we started, or 0. /run survives a reload, so check the PID is ours."""
    try:
        pid, exe = open(pidfile(name)).read().split("\n", 1)
        pid = int(pid)
        os.kill(pid, 0)
    except (OSError, ValueError):
        return 0
    try:
        if open("/proc/%d/stat" % pid).read().rsplit(")", 1)[1].split()[0] == "Z":
            return 0
        cmdline = open("/proc/%d/cmdline" % pid).read()
        if cmdline and exe.strip() not in cmdline and name not in cmdline:
            return 0
    except (OSError, IndexError):
        pass  # /proc is incomplete on some emulators
    return pid

def known(name):
    return builtin(name) is not None or read_unit(name) is not None

def running(name):
    if installing() or name in NOOP:
        return True
    conf = read_unit(name)
    if conf and conf.get("Type", [""])[-1] == "oneshot":
        return os.path.exists(pidfile(name))
    return bool(pid_of(name))

def start(name):
    if running(name):
        return 0
    conf = read_unit(name) or {}
    cmd, env, cwd = builtin(name), None, "/"
    pre, kind = [], conf.get("Type", ["simple"])[-1]
    try:
        if cmd is None:
            if not conf.get("ExecStart"):
                print("Unit %s.service not found." % name, file=sys.stderr)
                return 5
            env, argv, cwd = unit_command(name, conf)
            pre = [(v.startswith("-"), argv(v)) for v in conf.get("ExecStartPre", []) if v]
            cmd = argv(conf["ExecStart"][-1])
        os.makedirs("/run/php", exist_ok=True)
        with open("%s/%s.log" % (LOG, name), "ab") as log:
            for may_fail, p in pre:
                if subprocess.call(p, env=env, cwd=cwd, stdout=log, stderr=log) and not may_fail:
                    return 1
            proc = subprocess.Popen(cmd, env=env, cwd=cwd, stdin=subprocess.DEVNULL,
                                    stdout=log, stderr=log, start_new_session=True)
    except (OSError, ValueError) as err:
        print("start %s failed: %s" % (name, err), file=sys.stderr)
        return 1
    if kind == "oneshot":
        rc = proc.wait()
        if rc == 0:
            open(pidfile(name), "w").write("0\noneshot")
        return rc
    if kind == "forking":
        proc.wait()
        try:
            pid = int(open(conf["PIDFile"][-1]).read())
        except (KeyError, OSError, ValueError):
            return proc.returncode  # no PIDFile: cannot track it
        exe = os.path.basename(cmd[-1] if cmd[0] == "runuser" else cmd[0])
    else:
        pid, exe = proc.pid, os.path.basename(cmd[0])
    open(pidfile(name), "w").write("%d\n%s" % (pid, exe))
    time.sleep(2)  # emulation is slow; catch services that die immediately
    if kind != "forking" and proc.poll() not in (None, 0):
        print("%s exited, see %s/%s.log" % (name, LOG, name), file=sys.stderr)
        return 1
    return 0

def stop(name):
    if installing() or name in NOOP:
        return 0
    pid = pid_of(name)
    for sig, tries in ((signal.SIGTERM, 75), (signal.SIGKILL, 10)):
        if not pid_of(name):
            break
        try:
            os.killpg(pid, sig)  # we started it as a group leader
        except OSError:
            try:
                os.kill(pid, sig)
            except OSError:
                break
        for _ in range(tries):
            if not pid_of(name):
                break
            time.sleep(0.2)
    if os.path.exists(pidfile(name)):
        os.remove(pidfile(name))
    return 0

def reload(name):
    if installing() or name in NOOP:
        return 0
    pid = pid_of(name)
    if not pid:
        return 1
    if name == "nginx":
        os.kill(pid, signal.SIGHUP)
    elif re.match(r"php[0-9.]+-fpm$", name):
        os.kill(pid, signal.SIGUSR2)
    else:
        return stop(name) or start(name)
    return 0

def enabled(name):
    return os.path.exists("%s/enabled/%s" % (ETC, name))

def set_enabled(name, on):
    path = "%s/enabled/%s" % (ETC, name)
    if on:
        open(path, "w").close()
    elif os.path.exists(path):
        os.remove(path)

def main(args):
    os.makedirs(ETC + "/enabled", exist_ok=True)
    os.makedirs(LOG, exist_ok=True)
    os.makedirs(RUN, exist_ok=True)
    if "--version" in args:
        print("systemd 252 (ynh-mock)")
        return 0
    quiet, now, props, words = False, False, [], []
    it = iter(args)
    for a in it:
        if a in ("-q", "--quiet"):
            quiet = True
        elif a == "--now":
            now = True
        elif a in ("-p", "--property"):
            props += next(it, "").split(",")
        elif a.startswith("--property="):
            props += a.split("=", 1)[1].split(",")
        elif a in ("-n", "--lines", "-t", "--type", "--state", "-o", "--output", "--root"):
            next(it, None)
        elif not a.startswith("-"):
            words.append(a)
    if not words:
        return 0
    action, names = words[0], [norm(n) for n in words[1:] if not n.endswith((".timer", ".socket"))]
    def say(text):
        if not quiet:
            print(text)
    if action == "is-system-running":
        say("running")
    elif action == "is-active":
        ok = [running(n) for n in names]
        for o in ok:
            say("active" if o else "inactive")
        return 0 if (any(ok) or not names) else 3
    elif action == "is-failed":
        say("active")
        return 1
    elif action == "is-enabled":
        ok = [installing() or n in NOOP or enabled(n) for n in names]
        for o in ok:
            say("enabled" if o else "disabled")
        return 0 if (any(ok) or not names) else 1
    elif action in ("enable", "reenable", "disable"):
        for n in names:
            set_enabled(n, action != "disable")
            if now:
                (stop if action == "disable" else start)(n)
    elif action == "start":
        return max([start(n) for n in names] or [0])
    elif action == "stop":
        for n in names:
            stop(n)
    elif action in ("restart", "try-restart", "condrestart", "force-reload", "reload-or-restart"):
        rc = 0
        for n in names:
            if action in ("try-restart", "condrestart") and not running(n):
                continue
            if action == "reload-or-restart" and running(n) and reload(n) == 0:
                continue
            stop(n)
            rc = max(rc, start(n))
        return rc
    elif action == "reload":
        return max([reload(n) for n in names] or [0])
    elif action in ("show", "status"):
        for n in names[:1]:
            up, pid = running(n), pid_of(n)
            if action == "status":
                print("%s.service\n     Active: %s" % (n, "active (running)" if up else "inactive (dead)"))
                return 0 if up else 3
            values = {"MainPID": pid, "ActiveState": "active" if up else "inactive",
                      "SubState": "running" if up else "dead", "Description": n,
                      "LoadState": "loaded" if (n in NOOP or known(n)) else "not-found",
                      "UnitFileState": "enabled" if (n in NOOP or enabled(n)) else "disabled"}
            for key in props or values:
                print("%s=%s" % (key, values.get(key, "")))
    return 0

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
PY

# ---------- journalctl and hostnamectl mocks ----------
cat > /usr/local/lib/ynh-mock/journalctl <<'SH'
#!/bin/sh
unit=""; lines=50
while [ $# -gt 0 ]; do
  case "$1" in
    -u|--unit) unit="${2%.service}"; shift ;;
    --unit=*) unit="${1#--unit=}"; unit="${unit%.service}" ;;
    -n|--lines) lines="$2"; shift ;;
    --lines=*) lines="${1#--lines=}" ;;
  esac
  shift
done
[ -n "$unit" ] && [ -f "/var/log/ynh-mock/$unit.log" ] && tail -n "$lines" "/var/log/ynh-mock/$unit.log"
exit 0
SH
cat > /usr/local/lib/ynh-mock/hostnamectl <<'SH'
#!/bin/sh
name=""; set_it=""
for a in "$@"; do
  case "$a" in set-hostname) set_it=1 ;; -*) ;; *) name="$a" ;; esac
done
if [ -n "$set_it" ]; then echo "$name" > /etc/hostname; hostname "$name" 2>/dev/null || true
else hostname; fi
exit 0
SH

# Divert the real tools so a systemd upgrade cannot overwrite the mocks.
for tool in systemctl journalctl hostnamectl; do
  chmod +x "/usr/local/lib/ynh-mock/$tool"
  if ! dpkg-divert --list "/usr/bin/$tool" | grep -q .; then
    dpkg-divert --local --rename --divert "/usr/bin/$tool.real" --add "/usr/bin/$tool" >/dev/null
  fi
  ln -sf "/usr/local/lib/ynh-mock/$tool" "/usr/bin/$tool"
done

# ---------- the 'ynh' launcher ----------
cat > /usr/local/bin/ynh <<'SH'
#!/bin/bash
[ "$(id -u)" = 0 ] || { echo "run as root (su)"; exit 1; }
ulimit -n 1024 2>/dev/null || true   # slapd sizes its tables from this

patch_status() {  # YunoHost asks systemd over DBus; make it ask the mock instead
  local f
  f=$(python3 -c 'import yunohost.service as s; print(s.__file__)' 2>/dev/null) || return 0
  grep -q ynh_mock_status "$f" && return 0
  cat >> "$f" <<'PY'


def _get_service_information_from_systemd(service):  # ynh_mock_status
    import subprocess as sp
    name = service[:-8] if service.endswith(".service") else service
    up = sp.call(["systemctl", "is-active", "--quiet", name]) == 0
    return ({"LoadState": "loaded", "SubState": "running" if up else "dead",
             "UnitFileState": "enabled", "Description": name,
             "StateChangeTimestamp": 0}, {})
PY
}

case "${1:-start}" in
  start)
    mkdir -p /run/slapd /run/php /run/nslcd /run/nginx /run/ynh-mock
    chown openldap:openldap /run/slapd
    chown nslcd:nslcd /run/nslcd 2>/dev/null
    patch_status
    systemctl start slapd && systemctl start nslcd || { echo "LDAP failed, see /var/log/ynh-mock/"; exit 1; }
    if [ ! -f /etc/yunohost/installed ]; then
      echo "First run: YunoHost will now ask for a domain and an admin user."
      yunohost tools postinstall --ignore-dyndns --force-diskspace || exit 1
      patch_status
    fi
    php=$(ls /etc/php 2>/dev/null | sed 's/.*/php&-fpm/')
    extra=$(ls /etc/ynh-mock/enabled 2>/dev/null)
    for s in $php $extra nginx yunohost-api yunohost-portal-api; do
      systemctl start "$s" || echo "could not start $s"
    done
    echo "Open https://<WebVM Tailscale IP>/yunohost/admin from another Tailscale device."
    ;;
  stop)
    for f in /run/ynh-mock/*.pid; do
      [ -e "$f" ] && systemctl stop "$(basename "$f" .pid)"
    done
    ;;
  status)
    for s in slapd nslcd nginx yunohost-api yunohost-portal-api; do
      printf '%-22s %s\n' "$s" "$(systemctl is-active "$s")"
    done
    ;;
  *) echo "usage: ynh start|stop|status"; exit 1 ;;
esac
SH
chmod +x /usr/local/bin/ynh

# ---------- install YunoHost ----------
if dpkg-query -W -f='${Status}' yunohost 2>/dev/null | grep -q 'ok installed'; then
  echo "YunoHost is already installed; mocks refreshed. Run: ynh start"
  exit 0
fi

cleanup() { rm -f /etc/ynh-mock/installing /usr/sbin/policy-rc.d; }
trap cleanup EXIT
touch /etc/ynh-mock/installing               # mock reports success, starts nothing
printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d   # blocks init.d autostart
chmod +x /usr/sbin/policy-rc.d

curl -fsSL https://raw.githubusercontent.com/YunoHost/install_script/main/bookworm -o /tmp/install_yunohost
DEBIAN_FRONTEND=noninteractive bash /tmp/install_yunohost -a -f \
  || die "installer failed; see /var/log/yunohost-installation.log"

echo
echo "Installed. Now run: ynh start"
