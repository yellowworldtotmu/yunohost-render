# YunoHost 12 on Render (attempt)

This image runs YunoHost 12 on Debian 12. Render gives no systemd, so the
image starts the services by hand:

- slapd (LDAP)
- nslcd (LDAP name lookup)
- nginx (YunoHost web server)
- yunohost-api on 127.0.0.1:6787
- yunohost-portal-api on 127.0.0.1:6788

A second nginx instance listens on Render's `$PORT` and proxies to the local
HTTPS vhost. It opens the port before the postinstall starts.

`systemctl-shim.py` is a small replacement for `systemctl`. The Docker build
uses a stub, and `start.sh` installs the real shim at runtime.

The official installer runs with `-a -f` at build time. The postinstall runs
at container start with the domain `yunohost-manual.onrender.com`.
