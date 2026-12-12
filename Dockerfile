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

# MediaWiki runs on the PHP 8.2 that Debian 12 has, with SQLite or Postgres.
# PHP 8.3 is not in this image, and MariaDB is too large for 512 MB.
RUN apt-get update && apt-get install -y --no-install-recommends \
        php8.2-cli php8.2-sqlite3 php8.2-pgsql php8.2-mbstring php8.2-xml \
        php8.2-intl php8.2-gd \
    && curl -fsSL -o /tmp/mediawiki.tar.gz \
        https://releases.wikimedia.org/mediawiki/1.43/mediawiki-1.43.3.tar.gz \
    && tar -xzf /tmp/mediawiki.tar.gz -C /opt \
    && mv /opt/mediawiki-1.43.3 /opt/mediawiki \
    && rm -f /tmp/mediawiki.tar.gz \
    && rm -rf /var/lib/apt/lists/*

COPY start.sh /start.sh
COPY systemctl-shim.py /usr/local/bin/systemctl-runtime
COPY media /opt/mediamtx-media
COPY mediawiki-setup.sh /usr/local/bin/mediawiki-setup
COPY wiki-config.php /usr/local/bin/wiki-config.php

# Route /wiki to the wiki server before the YunoHost proxy.
RUN sed -i 's|^        location / {|        location /wiki/ {\n            proxy_pass http://127.0.0.1:8080;\n            proxy_set_header Host yunohost-manual.onrender.com;\n            proxy_set_header X-Forwarded-Proto https;\n        }\n        location / {|' /start.sh

# Run the MediaWiki setup once at boot, before the keep-alive loop.
RUN chmod +x /start.sh /usr/local/bin/systemctl-runtime /usr/local/bin/mediawiki-setup \
    /usr/local/bin/wiki-config.php \
    && sed -i '/^# Keep the core services alive\./i /usr/local/bin/mediawiki-setup \&' /start.sh \
    && grep -n 'mediawiki' /start.sh

EXPOSE 10000

ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["/start.sh"]
