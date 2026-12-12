#!/usr/bin/env python3
"""Minimal systemctl replacement for the Render container.

YunoHost 12 calls systemctl to start and reload services. Render containers
do not run systemd. This shim starts the few services YunoHost needs, and
returns success for the other services.
"""

import os
import re
import shlex
import signal
import subprocess
import sys
import time

LOG_DIR = "/var/log/ynh-render"
os.makedirs(LOG_DIR, exist_ok=True)

# Services that are not started in this test container.
NOOP_SERVICES = {
    "nftables", "fail2ban", "postfix", "dovecot", "opendkim", "postsrsd",
    "dnsmasq", "avahi-daemon", "ssh", "cron", "rsyslog",
    "unattended-upgrades", "udisks2", "haveged", "yunoprompt",
    "proc-hidepid", "yunomdns", "systemd-timesyncd", "ntp", "unscd",
    "postgresql", "redis-server",
}


def pgrep(pattern, full=False):
    cmd = ["pgrep", "-f" if full else "-x", pattern]
    try:
        out = subprocess.run(cmd, capture_output=True, text=True).stdout
    except FileNotFoundError:
        return []
    return [int(x) for x in out.split() if x.isdigit()]


def read_pid(path, comm=None):
    try:
        with open(path) as fh:
            pid = int(fh.read().strip())
        os.kill(pid, 0)
        if comm:
            with open("/proc/%d/comm" % pid) as fh:
                if fh.read().strip() != comm:
                    return 0
        return pid
    except Exception:
        return 0


def normalize(name):
    return name[:-8] if name.endswith(".service") else name


def pids(name):
    name = normalize(name)
    if name == "nginx":
        pid = read_pid("/run/nginx.pid", "nginx")
        return [pid] if pid else []
    if name == "yunohost-api":
        return pgrep(r"/usr/bin/yunohost-api -h 127\.0\.0\.1 -p 6787", full=True)
    if name == "yunohost-portal-api":
        return pgrep(r"/usr/bin/yunohost-portal-api -h 127\.0\.0\.1 -p 6788", full=True)
    if name in ("mariadb", "mysql"):
        return pgrep("mariadbd") + pgrep("mysqld")
    m = re.match(r"php([0-9.]+)-fpm$", name)
    if m:
        pid = read_pid("/run/php/%s.pid" % name)
        if pid:
            return [pid]
        return pgrep("/etc/php/%s/fpm/php-fpm.conf" % m.group(1), full=True)
    return pgrep(name)


def running(name):
    name = normalize(name)
    # No-op services are started by design, but have no process here.
    if name in NOOP_SERVICES:
        return True
    return bool(pids(name))


def log_path(name):
    return os.path.join(LOG_DIR, name.replace("/", "_") + ".log")


def spawn(name, cmd):
    try:
        fh = open(log_path(name), "ab", buffering=0)
        subprocess.Popen(
            cmd,
            stdin=subprocess.DEVNULL,
            stdout=fh,
            stderr=fh,
            start_new_session=True,
            close_fds=True,
        )
        return True
    except Exception as exc:
        with open(log_path(name), "a") as fh:
            fh.write("start failed: %r\n" % (exc,))
        return False


def unit_execstart(name):
    for base in ("/etc/systemd/system", "/usr/lib/systemd/system", "/lib/systemd/system"):
        path = os.path.join(base, name + ".service")
        if not os.path.exists(path):
            continue
        exec_start = None
        user = None
        try:
            with open(path) as fh:
                for line in fh:
                    line = line.strip()
                    if line.startswith("ExecStart="):
                        exec_start = line.split("=", 1)[1].strip()
                    elif line.startswith("User="):
                        user = line.split("=", 1)[1].strip()
        except Exception:
            continue
        if exec_start:
            try:
                cmd = shlex.split(exec_start)
            except ValueError:
                return None
            if user and user != "root" and os.path.exists("/usr/sbin/runuser"):
                cmd = ["runuser", "-u", user, "--"] + cmd
            return cmd
    return None


def start(name):
    name = normalize(name)
    if running(name):
        return 0
    if name == "slapd":
        cmd = [
            "/usr/sbin/slapd",
            "-h",
            "ldap:/// ldapi:///",
            "-g",
            "openldap",
            "-u",
            "openldap",
            "-F",
            "/etc/ldap/slapd.d",
        ]
    elif name == "nginx":
        cmd = ["/usr/sbin/nginx"]
    elif name == "yunohost-api":
        cmd = ["/usr/bin/yunohost-api", "-h", "127.0.0.1", "-p", "6787"]
    elif name == "yunohost-portal-api":
        cmd = [
            "runuser", "-u", "ynh-portal", "--",
            "/usr/bin/yunohost-portal-api", "-h", "127.0.0.1", "-p", "6788",
        ]
    elif name == "nslcd":
        cmd = ["/usr/sbin/nslcd"]
    elif name in ("mariadb", "mysql"):
        os.makedirs("/run/mysqld", exist_ok=True)
        try:
            import pwd as _pwd
            ent = _pwd.getpwnam("mysql")
            os.chown("/run/mysqld", ent.pw_uid, ent.pw_gid)
        except Exception:
            pass
        if not os.path.exists("/var/lib/mysql/mysql"):
            subprocess.call([
                "/usr/bin/mariadb-install-db", "--user=mysql",
                "--datadir=/var/lib/mysql",
            ])
        cmd = [
            "/usr/sbin/mariadbd", "--user=mysql",
            "--datadir=/var/lib/mysql",
            "--socket=/run/mysqld/mysqld.sock",
            "--pid-file=/run/mysqld/mysqld.pid",
            "--bind-address=127.0.0.1",
        ]
    elif re.match(r"php[0-9.]+-fpm$", name):
        version = name[3:-4]
        exe = "/usr/sbin/php-fpm" + version
        conf = "/etc/php/%s/fpm/php-fpm.conf" % version
        if not (os.path.exists(exe) and os.path.exists(conf)):
            return 1
        os.makedirs("/run/php", exist_ok=True)
        cmd = [exe, "--fpm-config", conf]
    elif name in NOOP_SERVICES:
        return 0
    else:
        cmd = unit_execstart(name)
        if not cmd:
            return 0
    if not spawn(name, cmd):
        return 1
    for _ in range(20):
        time.sleep(0.3)
        if running(name):
            return 0
    return 0


def stop(name):
    name = normalize(name)
    if name in NOOP_SERVICES:
        return 0
    for pid in pids(name):
        try:
            os.kill(pid, signal.SIGTERM)
        except Exception:
            pass
    for _ in range(30):
        if not running(name):
            return 0
        time.sleep(0.2)
    for pid in pids(name):
        try:
            os.kill(pid, signal.SIGKILL)
        except Exception:
            pass
    return 0


def reload(name):
    name = normalize(name)
    if name == "nginx":
        if not running(name):
            return False
        return subprocess.call(["/usr/sbin/nginx", "-s", "reload"]) == 0
    if re.match(r"php[0-9.]+-fpm$", name):
        ps = pids(name)
        if not ps:
            return False
        try:
            os.kill(ps[0], signal.SIGUSR2)
        except Exception:
            return False
        return True
    return stop(name) == 0 and start(name) == 0


def show(name, prop):
    name = normalize(name)
    ps = pids(name)
    pid = ps[0] if ps else 0
    values = {
        "MainPID": str(pid),
        "ActiveState": "active" if pid else "inactive",
        "SubState": "running" if pid else "dead",
        "LoadState": "loaded",
        "UnitFileState": "enabled",
        "Description": name,
        "ExecMainStartTimestamp": "n/a",
    }
    if prop:
        print("%s=%s" % (prop, values.get(prop, "")))
    else:
        for key, value in values.items():
            print("%s=%s" % (key, value))
    return 0


def main():
    args = sys.argv[1:]
    if "--version" in args:
        print("systemctl 252 (render shim)")
        return 0

    quiet = False
    prop = None
    action = None
    services = []
    i = 0
    while i < len(args):
        arg = args[i]
        if arg in ("-p", "--property"):
            if i + 1 < len(args):
                prop = args[i + 1]
                i += 2
                continue
            i += 1
            continue
        if arg.startswith("--property="):
            prop = arg.split("=", 1)[1]
            i += 1
            continue
        if arg in ("-q", "--quiet"):
            quiet = True
            i += 1
            continue
        if arg.startswith("-"):
            i += 1
            continue
        if action is None:
            action = arg
        else:
            services.append(arg)
        i += 1

    if action is None:
        return 0
    if action == "is-system-running":
        print("running")
        return 0
    if action.startswith("list-"):
        return 0
    if action in ("daemon-reload", "daemon-reexec", "reset-failed", "preset",
                  "mask", "unmask", "enable", "disable", "reenable"):
        return 0
    if action in ("is-active", "is-failed"):
        for service in services:
            if running(service):
                if not quiet:
                    print("active")
                return 0
        if not quiet:
            print("inactive")
        return 3
    if action == "is-enabled":
        if not quiet:
            print("enabled")
        return 0
    if action == "show":
        if not services:
            return 0
        return show(services[0], prop)
    if action == "status":
        pid = pids(services[0])[0] if services else 0
        print("Active: active (running)" if pid else "Active: inactive (dead)")
        return 0 if pid else 3
    if action == "start":
        result = 0
        for service in services:
            result = start(service) or result
        return result
    if action == "stop":
        for service in services:
            stop(service)
        return 0
    if action in ("restart", "force-reload", "try-restart", "condrestart"):
        for service in services:
            if action in ("try-restart", "condrestart") and not running(service):
                continue
            stop(service)
            start(service)
        return 0
    if action == "reload":
        result = 0
        for service in services:
            result = (0 if reload(service) else 1) or result
        return result
    if action in ("reload-or-restart", "reload-or-try-restart"):
        result = 0
        for service in services:
            if running(service) and reload(service):
                continue
            result = start(service) or result
        return result
    return 0


if __name__ == "__main__":
    sys.exit(main())
