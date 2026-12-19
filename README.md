# YunoHost workspace

## Cloudflare Workers (current home)

The Render service is suspended. The workspace now runs on Cloudflare Workers
with a Cloudflare D1 database:

- Live: https://yunohost-workspace.therecroommoviebackintime.workers.dev
- Wiki: `/wiki/` - pages and history stay in D1 across restarts and deploys.
- Adminer: `/adminer/` - look at the D1 tables and run SQL (admin only).
- Admin: `/admin` - set the admin password on the first visit, then log in.
- Streaming note: `/obs` - MediaMTX and OBS need TCP ports, so they do not
  run on Workers. The `vps/` files still run them on a host with TCP ports.

The code and the deploy notes are in [cloudflare/README.md](cloudflare/README.md).

Everything below describes the old Render setup. It stays here for reference;
it does not run while the Render service is suspended.

---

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

## MediaWiki at /wiki

MediaWiki 1.43 runs on PHP 8.2 with SQLite. The free Render service has no
disk, so the wiki starts empty after a restart or a redeploy. Each page says
so.

To keep the pages, give the wiki a Postgres database:

1. Make a free Postgres (for example Neon). Copy its connection URL.
2. In Render: open `yunohost-manual`, then Environment. Add a variable
   `DATABASE_URL` with that URL. Keep `?sslmode=require` at the end.
3. Deploy again.

The wiki then keeps its pages in that database. It also keeps its settings
there, so a new container finds them and does not install again.

Uploaded files stay in the container. Only the text is kept in the database.
