-- YunoHost Workspace on Cloudflare Workers: D1 schema.
-- Run once: wrangler d1 execute yunohost-workspace --remote --file=schema.sql

CREATE TABLE IF NOT EXISTS settings (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS sessions (
  token TEXT PRIMARY KEY,
  username TEXT NOT NULL,
  created_at TEXT NOT NULL,
  expires_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS pages (
  slug TEXT PRIMARY KEY,
  title TEXT NOT NULL,
  body TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  updated_by TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS revisions (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  slug TEXT NOT NULL,
  title TEXT NOT NULL,
  body TEXT NOT NULL,
  summary TEXT NOT NULL DEFAULT '',
  saved_at TEXT NOT NULL,
  saved_by TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS revisions_by_slug ON revisions (slug, id DESC);

INSERT OR IGNORE INTO settings (key, value) VALUES ('wiki_name', 'Workspace Wiki');

INSERT OR IGNORE INTO pages (slug, title, body, updated_at, updated_by) VALUES (
'Main_Page',
'Main Page',
'Welcome to the Workspace Wiki.

This wiki runs on Cloudflare Workers. Its pages live in Cloudflare D1, so they stay when the Worker restarts or a new version goes live.

== Start here ==
* [[Special:AllPages|All pages]] - every page in this wiki.
* [[Special:RecentChanges|Recent changes]] - the latest edits.
* [[Special:Search|Search]] - find a page by text.
* [[Special:Version|Version]] - what runs this wiki.
* [[Streaming]] - OBS and MediaMTX on Workers.

== Editing ==
Open Admin and set the admin password on the first visit. Then log in to edit a page or create a new one. Unknown links show in red: click one to start that page.',
strftime('%Y-%m-%dT%H:%M:%fZ','now'),
'system'
);

INSERT OR IGNORE INTO revisions (slug, title, body, summary, saved_at, saved_by)
SELECT slug, title, body, 'First version', updated_at, updated_by FROM pages WHERE slug = 'Main_Page';

INSERT OR IGNORE INTO pages (slug, title, body, updated_at, updated_by) VALUES (
'Streaming',
'Streaming',
'MediaMTX and OBS need TCP ports: RTMP 1935, RTSP 8554, HLS 8888 and WebRTC 8889. A Cloudflare Worker only answers HTTP and HTTPS requests. It cannot accept an OBS stream, so live streaming does not run here.

The old Render site had MediaMTX with the streams test, obs and gtv. The Render service is suspended.

== Run MediaMTX on a host with TCP ports ==
The vps/ folder in the repository has a docker-compose.yml and a mediamtx.yml for a VPS or any host with a public IP.

* Start it with docker compose up -d.
* Open TCP ports 1935, 8554, 8888 and 8889 in the host firewall.
* In OBS use Service Custom, Server rtmp://YOUR-HOST:1935/ and stream key gtv.
* Viewer link: http://YOUR-HOST:8888/gtv/index.m3u8

[https://github.com/yellowworldtotmu/yunohost-render/tree/main/vps Open the vps folder on GitHub]',
strftime('%Y-%m-%dT%H:%M:%fZ','now'),
'system'
);

INSERT OR IGNORE INTO revisions (slug, title, body, summary, saved_at, saved_by)
SELECT slug, title, body, 'First version', updated_at, updated_by FROM pages WHERE slug = 'Streaming';
