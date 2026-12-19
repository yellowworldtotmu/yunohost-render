// YunoHost Workspace on Cloudflare Workers.
//
// Routes:
//   /            workspace home
//   /wiki/...    the wiki (pages and history in D1)
//   /adminer/    database tables and SQL console (admin only)
//   /admin       set the admin password, log in or log out
//   /obs         why MediaMTX and OBS do not run on Workers
//   /healthz     status JSON

import { layout, esc, htmlResponse, jsonResponse, redirect, formatTime, simplePage, SITE_NAME } from "./ui.js";
import { sessionFromRequest, authCard, getSetting, safeNext, handleClaim, handleLogin, handleLogout } from "./auth.js";
import { handleWiki } from "./wiki.js";
import { handleAdminer } from "./adminer.js";

const isRead = (request) => request.method === "GET" || request.method === "HEAD";
const isPost = (request) => request.method === "POST";

function methodNotAllowed() {
  return simplePage({ title: "Method not allowed", message: "This address does not accept that request.", status: 405 });
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    try {
      if (!isRead(request) && !isPost(request)) {
        return new Response("Method not allowed\n", {
          status: 405,
          headers: { Allow: "GET, HEAD, POST", "Content-Type": "text/plain; charset=utf-8" },
        });
      }
      // Block form posts that come from another site.
      if (isPost(request)) {
        const origin = request.headers.get("Origin");
        if (origin) {
          let originHost = "";
          try {
            originHost = new URL(origin).host;
          } catch {
            originHost = "";
          }
          if (originHost !== url.host) {
            return simplePage({ title: "Forbidden", message: "The request came from another site.", status: 403 });
          }
        }
      }

      const path = url.pathname;

      if (path === "/healthz") {
        if (!isRead(request)) return methodNotAllowed();
        try {
          const row = await env.DB.prepare("SELECT COUNT(*) AS n FROM pages").first();
          return jsonResponse({ ok: true, worker: "yunohost-workspace", database: "ok", pages: row ? row.n : 0 });
        } catch (err) {
          console.error("healthz:", err && err.stack ? err.stack : err);
          return jsonResponse({ ok: false, worker: "yunohost-workspace", database: "error" }, 500);
        }
      }

      if (path === "/robots.txt") {
        if (!isRead(request)) return methodNotAllowed();
        return new Response("User-agent: *\nDisallow: /adminer\nDisallow: /admin\n", {
          headers: { "Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store" },
        });
      }

      if (path === "/obs" || path === "/obs/") {
        if (!isRead(request)) return methodNotAllowed();
        return obsPage(request, env);
      }

      if (path === "/admin/login") return isPost(request) ? handleLogin(request, env, url) : methodNotAllowed();
      if (path === "/admin/claim") return isPost(request) ? handleClaim(request, env, url) : methodNotAllowed();
      if (path === "/admin/logout") return isPost(request) ? handleLogout(request, env, url) : methodNotAllowed();
      if (path === "/admin" || path === "/admin/") {
        if (!isRead(request)) return methodNotAllowed();
        return adminPage(request, env, url);
      }

      if (path === "/adminer") return redirect(url, "/adminer/", 301);
      if (path.startsWith("/adminer/")) return handleAdminer(request, env, url);

      if (path === "/wiki") return redirect(url, "/wiki/", 301);
      if (path.startsWith("/wiki/")) return handleWiki(request, env, url);

      if (path === "/") {
        if (!isRead(request)) return methodNotAllowed();
        return homePage(request, env);
      }

      const user = await sessionFromRequest(request, env);
      return simplePage({ title: "Not found", message: "There is no page at this address.", user, status: 404 });
    } catch (err) {
      console.error("worker error:", err && err.stack ? err.stack : err);
      return simplePage({
        title: "Something went wrong",
        message: "The workspace hit an error. Try again in a moment.",
        status: 500,
      });
    }
  },
};

async function homePage(request, env) {
  const user = await sessionFromRequest(request, env);
  const results = await env.DB.batch([
    env.DB.prepare("SELECT COUNT(*) AS n FROM pages"),
    env.DB.prepare("SELECT COUNT(*) AS n FROM revisions"),
    env.DB.prepare("SELECT title, slug, saved_at FROM revisions ORDER BY id DESC LIMIT 1"),
  ]);
  const pages = results[0] && results[0].results && results[0].results[0] ? results[0].results[0].n : 0;
  const edits = results[1] && results[1].results && results[1].results[0] ? results[1].results[0].n : 0;
  const lastRow = results[2] && results[2].results ? results[2].results[0] : null;
  const adminExists = !!(await getSetting(env, "admin_hash"));
  const adminHint = user
    ? `You are logged in as ${user.username}.`
    : adminExists
      ? "Log in to edit the wiki and open Adminer."
      : "First visit: set the admin password here.";
  const last = lastRow
    ? `<a href="/wiki/${encodeURIComponent(lastRow.slug)}">${esc(lastRow.title)}</a> <span class="muted">${esc(formatTime(lastRow.saved_at))}</span>`
    : `<span class="muted">No edits yet</span>`;

  const body = `
  <section class="card hero">
    <span class="pill">Online</span>
    <h1>YunoHost Workspace</h1>
    <p>This workspace runs on <strong>Cloudflare Workers</strong> now. The Render service is suspended. The wiki keeps its pages in Cloudflare D1, so a restart or a new version no longer resets it.</p>
    <p class="muted small">Worker: yunohost-workspace.therecroommoviebackintime.workers.dev &middot; Database: yunohost-workspace (D1)</p>
  </section>
  <section class="tiles">
    <a class="tile" href="/wiki/"><div class="ico w">W</div><h2>Wiki</h2><p>Read and edit pages. The text and its history stay in the database.</p><span class="go">Open the wiki &rarr;</span></a>
    <a class="tile" href="/adminer/"><div class="ico a">A</div><h2>Adminer</h2><p>Look at the database tables and run SQL. Admin only.</p><span class="go">Open Adminer &rarr;</span></a>
    <a class="tile" href="/admin"><div class="ico s">U</div><h2>Admin</h2><p>${esc(adminHint)}</p><span class="go">Open Admin &rarr;</span></a>
    <a class="tile" href="/obs"><div class="ico m">O</div><h2>Streaming</h2><p>MediaMTX and OBS need TCP ports. Workers do not have them.</p><span class="go">Read the note &rarr;</span></a>
  </section>
  <section class="card">
    <h2>Workspace at a glance</h2>
    <div class="stats">
      <div class="stat"><b>${pages}</b><span>wiki page${pages === 1 ? "" : "s"}</span></div>
      <div class="stat"><b>${edits}</b><span>saved edit${edits === 1 ? "" : "s"}</span></div>
      <div class="stat"><b style="font-size:.95rem;font-weight:600">${last}</b><span>last edit</span></div>
    </div>
  </section>`;
  return htmlResponse(layout({ title: `${SITE_NAME} - Cloudflare Workers`, body, user, active: "home" }));
}

async function adminPage(request, env, url) {
  const user = await sessionFromRequest(request, env);
  const adminExists = !!(await getSetting(env, "admin_hash"));
  const next = safeNext(url.searchParams.get("next"), "/admin");
  const adminUser = adminExists ? (await getSetting(env, "admin_user")) || "admin" : "";
  let extra = "";
  if (user) {
    extra = `<h2 style="margin-top:22px">What the admin can do</h2>
    <ul>
      <li><a href="/wiki/Special:NewPage">Create a wiki page</a>, or edit a page that already exists.</li>
      <li><a href="/adminer/">Open Adminer</a> to look at the database tables and run SQL.</li>
      <li><a href="/wiki/Special:RecentChanges">See the recent changes</a> in the wiki.</li>
    </ul>`;
  } else if (adminExists) {
    extra = `<p class="muted small">The admin user name is <strong>${esc(adminUser)}</strong>.</p>`;
  }
  const body = `<div class="card"><h1>Admin</h1>` +
    authCard({ user, adminExists, next }) + extra +
    `<p class="muted small" style="margin-top:18px">The workspace keeps one admin account, stored in Cloudflare D1. Passwords are stored as a PBKDF2 hash. The login lasts 7 days.</p></div>`;
  return htmlResponse(layout({ title: `Admin - ${SITE_NAME}`, body, user, active: "admin" }));
}

async function obsPage(request, env) {
  const user = await sessionFromRequest(request, env);
  const body = `<div class="card">
    <h1>Streaming with MediaMTX and OBS</h1>
    <div class="notice">MediaMTX and OBS cannot run on Cloudflare Workers.</div>
    <p>Live OBS needs TCP ports: RTMP 1935, RTSP 8554, HLS 8888 and WebRTC 8889. A Worker only answers HTTP and HTTPS requests. It cannot accept an OBS stream.</p>
    <p>The old Render site ran MediaMTX with the streams <code>test</code>, <code>obs</code> and <code>gtv</code>. The Render service is suspended now.</p>
    <h2>Run MediaMTX on a host with TCP ports</h2>
    <p>The <code>vps/</code> folder in the repository has a <code>docker-compose.yml</code> and a <code>mediamtx.yml</code> for any host with a public IP and open TCP ports. Start it with <code>docker compose up -d</code>. In OBS use Service <strong>Custom</strong>, Server <code>rtmp://YOUR-HOST:1935/</code> and stream key <code>gtv</code>.</p>
    <p><a class="btn" href="https://github.com/yellowworldtotmu/yunohost-render/tree/main/vps" rel="nofollow noopener">Open the vps folder on GitHub</a> <a class="btn" href="/">Back to the workspace</a></p>
  </div>`;
  return htmlResponse(layout({ title: `Streaming - ${SITE_NAME}`, body, user }));
}
