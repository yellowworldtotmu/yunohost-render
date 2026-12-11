# YunoHost on Render (attempt)

YunoHost needs Debian and systemd. Render gives no systemd.

This image starts the YunoHost services by hand:

- slapd (LDAP)
- php-fpm
- nginx
- yunohost-api on `$PORT`

If the API does not listen, a small Python file server takes its place, so the
Render logs stay readable.
