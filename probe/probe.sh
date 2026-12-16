#!/bin/bash
# Reports what this Render container allows, then serves the report on $PORT.
PORT="${PORT:-10000}"
R=/tmp/report.txt
: >"$R"
say(){ echo "$@" | tee -a "$R"; }
run(){ say "\$ $*"; timeout 30 bash -c "$*" 2>&1 | head -${LINES_MAX:-40} | tee -a "$R"; say; }

mkdir -p /srv/www && ln -sf "$R" /srv/www/report.txt
(cd /srv/www && python3 -m http.server "$PORT" >/dev/null 2>&1 &)

say "=== identity and capabilities ==="
run 'id; uname -r'
run 'grep -E "Cap(Eff|Prm|Bnd)|Seccomp|NoNewPrivs" /proc/self/status'
run 'capsh --decode=$(grep CapEff /proc/self/status | cut -f2)'
say "=== cgroups ==="
run 'mount | grep -E "cgroup|/sys " ; cat /proc/self/cgroup'
run 'mkdir /sys/fs/cgroup/probe-test && echo "cgroup mkdir OK" && rmdir /sys/fs/cgroup/probe-test'
say "=== namespaces and mounts ==="
run 'unshare --pid --fork --mount-proc sh -c "echo pid-ns OK; ps -e | head -3"'
run 'unshare --mount sh -c "mount -t tmpfs t /mnt && echo tmpfs-mount OK"'
run 'unshare --uts sh -c "hostname probe && echo hostname-set OK"'
run 'mount -t tmpfs t /mnt && echo plain-mount OK && umount /mnt'
say "=== systemd as PID 1 in a new PID namespace ==="
LOG=/tmp/systemd.log
unshare --pid --fork --mount-proc /lib/systemd/systemd --system --log-level=debug --log-target=console >"$LOG" 2>&1 &
sleep 25
say "systemd processes:"; pgrep -a systemd | head -5 | tee -a "$R"
say "--- first lines ---"; head -25 "$LOG" | tee -a "$R"
say "--- errors/failures ---"; grep -iE "fail|cannot|permission|denied|not supported|refus" "$LOG" | head -25 | tee -a "$R"
say "=== done ==="
sleep infinity
