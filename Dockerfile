FROM debian:12

ENV DEBIAN_FRONTEND=noninteractive

# Tools needed before the official installer runs.
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl gnupg wget procps psmisc tini debconf \
    && echo "resolvconf resolvconf/linkify-resolvconf boolean false" | debconf-set-selections \
    && rm -rf /var/lib/apt/lists/*

# Debian package scripts call systemctl during apt install. Render gives no
# systemd, so a small stub returns success. start.sh replaces it at runtime.
RUN printf '%s\n' \
      '#!/bin/sh' \
      'case "$1" in' \
      '  is-active) echo active; exit 0 ;;' \
      '  is-enabled) echo enabled; exit 0 ;;' \
      '  show) echo "MainPID=0"; exit 0 ;;' \
      '  *) exit 0 ;;' \
      'esac' > /usr/local/bin/systemctl \
    && chmod +x /usr/local/bin/systemctl

# Official YunoHost 12 installer for Debian 12.
# -a: no questions. -f: allow a container.
# It installs YunoHost 12 but does NOT run the postinstall.
RUN curl -fsSL https://install.yunohost.org -o /tmp/install-yunohost.sh \
    && PATH=/usr/local/bin:$PATH bash /tmp/install-yunohost.sh -a -f \
    && rm -f /tmp/install-yunohost.sh \
    && rm -rf /var/lib/apt/lists/* /var/log/apt/* /var/log/dpkg.log

COPY start.sh /start.sh
COPY systemctl-shim.py /usr/local/bin/systemctl-runtime
RUN chmod +x /start.sh /usr/local/bin/systemctl-runtime

EXPOSE 10000

ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["/start.sh"]
