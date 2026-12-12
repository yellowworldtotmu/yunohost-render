FROM debian:12

ENV DEBIAN_FRONTEND=noninteractive

# Tools needed before the official installer runs.
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl gnupg wget procps psmisc tini debconf \
    && echo "resolvconf resolvconf/linkify-resolvconf boolean false" | debconf-set-selections \
    && rm -rf /var/lib/apt/lists/*

# Debian package scripts call systemctl during apt install. Render gives no
# systemd, so a small stub returns success. start.sh replaces it at runtime.
# Package hooks do not always have /usr/local/bin in PATH, so also put the
# stub at /usr/bin/systemctl. The diversion keeps a later systemd package
# from overwriting it.
RUN dpkg-divert --local --add /usr/bin/systemctl >/dev/null 2>&1 || true \
    && printf '%s\n' \
      '#!/bin/sh' \
      'case "$1" in' \
      '  is-active) echo active; exit 0 ;;' \
      '  is-enabled) echo enabled; exit 0 ;;' \
      '  show) echo "MainPID=0"; exit 0 ;;' \
      '  *) exit 0 ;;' \
      'esac' > /usr/bin/systemctl \
    && chmod +x /usr/bin/systemctl \
    && cp /usr/bin/systemctl /usr/local/bin/systemctl

# Official YunoHost 12 installer for Debian 12.
# -a: no questions. -f: allow a container.
# It installs YunoHost 12 but does NOT run the postinstall.
RUN curl -fsSL https://install.yunohost.org -o /tmp/install-yunohost.sh \
    && PATH=/usr/local/bin:$PATH bash /tmp/install-yunohost.sh -a -f \
    && rm -f /tmp/install-yunohost.sh \
    && rm -rf /var/lib/apt/lists/* /var/log/apt/* /var/log/dpkg.log

# MediaWiki needs PHP and MariaDB. Install them at build time, where the
# build host has more RAM than the 512 MB free instance.
RUN apt-get update && apt-get install -y --no-install-recommends \
        mariadb-server php8.3-fpm php8.3-mysql php8.3-mbstring php8.3-xml \
        php8.3-intl imagemagick diffutils acl \
    && rm -rf /var/lib/apt/lists/*

COPY start.sh /start.sh
COPY systemctl-shim.py /usr/local/bin/systemctl-runtime
COPY mediawiki-setup.sh /usr/local/bin/mediawiki-setup

# Run the MediaWiki setup once at boot, before the keep-alive loop.
RUN chmod +x /start.sh /usr/local/bin/systemctl-runtime /usr/local/bin/mediawiki-setup \
    && sed -i '/^# Keep the core services alive\./i /usr/local/bin/mediawiki-setup \&' /start.sh \
    && grep -n 'mediawiki-setup' /start.sh

EXPOSE 10000

ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["/start.sh"]
