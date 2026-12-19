# YunoHost Workspace on Cloudflare Workers

The Render service is suspended. This folder is the new home of the workspace:
one Cloudflare Worker with a wiki that keeps its pages, an Adminer page and
the admin login.

Live: <https://yunohost-workspace.therecroommoviebackintime.workers.dev>

## What is in the workspace

- `/` - home page with the apps and the counts.
- `/wiki/` - the wiki. Pages and the full history live in Cloudflare D1, so a
  restart or a new deploy does not reset them.
  - Markup: `== Heading ==`, `'''bold'''`, `''italic''`, `` `code` ``,
    `[[Page]]`, `[[Page|label]]`, `[https://example.com label]`, `*` and `#`
    lists, `----` line, and lines that start with a space (fixed width).
  - Special pages: `Special:AllPages`, `Special:RecentChanges`,
    `Special:Search`, `Special:NewPage`, `Special:Version`,
    `Special:Login`.
  - Only the admin can edit or create pages. Other visitors can read.
- `/adminer/` - see the D1 tables and run SQL. Admin only.
- `/admin` - on the first visit, set the admin user name and password. After
  that: log in or log out. There is one admin account. The password is stored
  as a PBKDF2 hash and the login lasts 7 days.
- `/obs` - why MediaMTX and OBS (the old streaming part) cannot run on
  Workers, and how to run them from the files in `vps/`.
- `/healthz` - status as JSON.

## Files

- `src/worker.js` - routes, home page, Admin page, streaming note.
- `src/ui.js` - page frame, styles, small helpers.
- `src/auth.js` - admin account, password hashing, sessions, login forms.
- `src/wiki.js` - wiki pages, edit, history, special pages.
- `src/wikitext.js` - page title rules and the wiki text renderer.
- `src/adminer.js` - database table view and SQL console.
- `schema.sql` - D1 tables and the first two pages.
- `wrangler.toml` - Worker name and the D1 binding.
- `build.mjs` - makes `dist/worker.js` (one file) from `src/`.

## Data

Cloudflare D1 database `yunohost-workspace`, id
`bc7355b7-52c4-4dfe-9258-8f67eae1badf`, region WEUR.

Tables: `settings`, `sessions`, `pages`, `revisions`.

## First run

1. Open `/admin` and set the admin user name and the password.
2. Open `/wiki/Main_Page` and click Edit, or make a new page.
3. Open `/adminer/` to see the `pages` and `revisions` tables.

To hand the workspace to a new owner, delete `admin_hash` and `admin_user`
from `settings` and delete all rows from `sessions`.

## Deploy

With wrangler:

```sh
cd cloudflare
wrangler d1 create yunohost-workspace   # once; copy the id to wrangler.toml
wrangler d1 execute yunohost-workspace --remote --file=schema.sql   # once
wrangler deploy
```

Wrangler bundles `src/worker.js` and its imports by itself. Without wrangler,
`node build.mjs` joins the files into `dist/worker.js` for a single-file
upload. A script upload keeps the D1 binding of the Worker.

## Limits (Workers free plan)

- Workers Free: 100,000 requests per day and 10 ms CPU time per request.
- D1 Free: 5 million rows read and 100,000 rows written per day, 5 GB storage.
- No PHP and no MediaWiki: this wiki is a small JavaScript wiki. It has the
  markup people use most, but no templates, no file uploads and no extensions.
- No TCP ports: MediaMTX and OBS cannot run here. Use `vps/` on a host with
  TCP ports for live streaming.
