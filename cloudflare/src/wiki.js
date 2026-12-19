// The wiki at /wiki. Pages and revisions live in D1.
// The wiki text markup and the title rules are in wikitext.js.

import { layout, esc, htmlResponse, redirect, formatTime, readForm, WIKI_NAME } from "./ui.js";
import { sessionFromRequest, authCard, getSetting, safeNext } from "./auth.js";
import { normalizeTitle, titleToSlug, slugToTitle, isSpecial, validTitle, renderWikiText } from "./wikitext.js";

function encSlug(slug) {
  return encodeURIComponent(slug);
}

function loginUrl(next) {
  return `/wiki/Special:Login?next=${encodeURIComponent(next)}`;
}

// Find which [[linked]] pages exist, so missing pages show as red links.
async function existingSlugs(env, text) {
  const targets = new Set();
  const re = /\[\[([^\]|]+)(?:\|[^\]]+)?\]\]/g;
  let match;
  while ((match = re.exec(text || ""))) {
    const target = normalizeTitle(match[1]);
    if (!target || isSpecial(target) || !validTitle(target)) continue;
    targets.add(titleToSlug(target));
  }
  const list = [...targets].slice(0, 60);
  const found = new Set();
  for (let i = 0; i < list.length; i += 30) {
    const chunk = list.slice(i, i + 30);
    const marks = chunk.map(() => "?").join(",");
    const res = await env.DB.prepare(`SELECT slug FROM pages WHERE slug IN (${marks})`).bind(...chunk).all();
    for (const row of res.results || []) found.add(row.slug);
  }
  return found;
}

// ---------- page frame ----------

function shell(user, content, opts = {}) {
  const bar = `<div class="wikibar">
    <a href="/wiki/Main_Page">Main Page</a>
    <a href="/wiki/Special:AllPages">All pages</a>
    <a href="/wiki/Special:RecentChanges">Recent changes</a>
    <a href="/wiki/Special:Version">Version</a>
    <form class="wsearch" method="get" action="/wiki/Special:Search">
      <input type="search" name="q" placeholder="Search the wiki" value="${esc(opts.q || "")}">
      <button type="submit">Search</button>
    </form>
  </div>`;
  const body = `<div class="card">${bar}${content}</div>`;
  return layout({ title: opts.title || WIKI_NAME, body, user, active: "wiki" });
}

function tabs(slug, on) {
  const base = `/wiki/${encSlug(slug)}`;
  const items = [
    ["page", "Page", base],
    ["edit", "Edit", base + "/edit"],
    ["history", "History", base + "/history"],
  ];
  return `<nav class="tabs">` +
    items.map(([key, label, href]) => `<a class="tab${key === on ? " on" : ""}" href="${href}">${label}</a>`).join("") +
    `</nav>`;
}

function messagePage(user, title, message, status = 400) {
  const content = `<h1 class="wikititle">${esc(title)}</h1>` +
    `<div class="msg err">${esc(message)}</div>` +
    `<p><a class="btn" href="/wiki/Main_Page">Back to the Main Page</a></p>`;
  return htmlResponse(shell(user, content, { title: `${title} - ${WIKI_NAME}` }), status);
}

function notFound(user, message) {
  return messagePage(user, "Not found", message || "The page was not found.", 404);
}

function wikiMethodNotAllowed(user) {
  return messagePage(user, "Method not allowed", "This page does not accept that request.", 405);
}

// ---------- router ----------

export async function handleWiki(request, env, url) {
  const user = await sessionFromRequest(request, env);
  const rest = url.pathname.slice("/wiki/".length);
  if (rest === "") return redirect(url, "/wiki/Main_Page");

  let segs;
  try {
    segs = rest.split("/").map((part) => decodeURIComponent(part));
  } catch {
    return notFound(user, "The page name is not valid.");
  }
  if (segs.length === 0 || !segs[0] || segs.length > 2) {
    return notFound(user, "The page name is not valid.");
  }
  const first = segs[0];
  const action = segs[1] || "";

  if (isSpecial(first)) {
    if (action) return notFound(user, "There is no special page with that name.");
    return handleSpecial(request, env, url, user, first);
  }

  const title = slugToTitle(first);
  if (!validTitle(title)) {
    return notFound(user, "That page name is not valid. A page name cannot contain / # < > [ ] { } | ? and cannot start with Special:.");
  }
  const slug = titleToSlug(title);

  if (action === "") {
    if (request.method !== "GET" && request.method !== "HEAD") return wikiMethodNotAllowed(user);
    return viewPage(env, url, user, slug, title);
  }
  if (action === "history") {
    if (request.method !== "GET" && request.method !== "HEAD") return wikiMethodNotAllowed(user);
    return historyPage(env, user, slug, title);
  }
  if (action === "edit") {
    if (request.method !== "GET" && request.method !== "HEAD") return wikiMethodNotAllowed(user);
    return editPage(env, url, user, slug, title);
  }
  if (action === "save") {
    if (request.method !== "POST") return wikiMethodNotAllowed(user);
    return savePage(request, env, url, user, slug, title);
  }
  return notFound(user, "There is no page with that name.");
}

async function handleSpecial(request, env, url, user, nameWithPrefix) {
  const name = nameWithPrefix.slice("Special:".length).toLowerCase();
  const isRead = request.method === "GET" || request.method === "HEAD";
  const readOnlyPages = ["allpages", "recentchanges", "search", "version", "login"];
  if (readOnlyPages.includes(name) && !isRead) return wikiMethodNotAllowed(user);
  if (name === "allpages") return allPages(env, user);
  if (name === "recentchanges") return recentChanges(env, user);
  if (name === "search") return searchPage(env, url, user);
  if (name === "version") return versionPage(env, user);
  if (name === "login") return loginPage(env, url, user);
  if (name === "newpage") {
    if (!isRead) {
      if (request.method !== "POST") return wikiMethodNotAllowed(user);
      if (!user) return redirect(url, loginUrl("/wiki/Special:NewPage"), 303);
      const form = await readForm(request);
      const title = normalizeTitle(form && form.get("title"));
      if (!validTitle(title)) {
        return messagePage(user, "New page", "That page name is not valid. A page name cannot contain / # < > [ ] { } | ? and cannot start with Special:.", 400);
      }
      return redirect(url, `/wiki/${encSlug(titleToSlug(title))}/edit`, 303);
    }
    if (!user) return redirect(url, loginUrl("/wiki/Special:NewPage"), 302);
    const pref = (url.searchParams.get("title") || "").trim();
    const content = `<h1 class="wikititle">New page</h1>` +
      `<form method="post" action="/wiki/Special:NewPage">` +
      `<div class="field"><label for="title">Page title</label>` +
      `<input id="title" name="title" type="text" value="${esc(pref)}" required maxlength="100" placeholder="For example: Notes"></div>` +
      `<button class="primary" type="submit">Open the editor</button></form>`;
    return htmlResponse(shell(user, content, { title: `New page - ${WIKI_NAME}` }));
  }
  return notFound(user, "There is no special page with that name. Open Special:AllPages for the list of pages.");
}

// ---------- special pages ----------

async function loginPage(env, url, user) {
  const adminExists = !!(await getSetting(env, "admin_hash"));
  const next = safeNext(url.searchParams.get("next"), "/wiki/Main_Page");
  const heading = adminExists || user ? "Log in" : "Set the admin password";
  const content = `<h1 class="wikititle">${heading}</h1>` +
    authCard({ user, adminExists, next }) +
    (user ? "" : `<p class="muted small">Only the admin can edit pages. After the login you go back to the page you opened.</p>`);
  return htmlResponse(shell(user, content, { title: `${heading} - ${WIKI_NAME}` }));
}

async function allPages(env, user) {
  const { results } = await env.DB.prepare(
    "SELECT slug, title, updated_at FROM pages ORDER BY title COLLATE NOCASE"
  ).all();
  const list = results.length
    ? `<ul class="page-list">` + results.map((p) =>
        `<li><a href="/wiki/${encSlug(p.slug)}">${esc(p.title)}</a>` +
        `<span class="muted">changed ${esc(formatTime(p.updated_at))}</span></li>`
      ).join("") + `</ul>`
    : `<div class="notice">The wiki has no pages yet.</div>`;
  const create = user
    ? `<h2>Create a page</h2><form method="post" action="/wiki/Special:NewPage">` +
      `<div class="field"><label for="title">Page title</label>` +
      `<input id="title" name="title" type="text" required maxlength="100" placeholder="For example: Notes"></div>` +
      `<button type="submit">Open the editor</button></form>`
    : `<p class="muted">Log in as the admin to create or edit pages.</p>`;
  const content = `<h1 class="wikititle">All pages</h1>` +
    `<p class="muted small">${results.length} page${results.length === 1 ? "" : "s"} in this wiki.</p>` +
    list + `<hr style="border:0;border-top:1px solid var(--line);margin:20px 0">` + create;
  return htmlResponse(shell(user, content, { title: `All pages - ${WIKI_NAME}` }));
}

async function recentChanges(env, user) {
  const { results } = await env.DB.prepare(
    "SELECT id, slug, title, summary, saved_at, saved_by FROM revisions ORDER BY id DESC LIMIT 50"
  ).all();
  const rows = results.map((r) =>
    `<tr><td>${esc(formatTime(r.saved_at))}</td>` +
    `<td><a href="/wiki/${encSlug(r.slug)}">${esc(r.title)}</a> <span class="muted">(<a href="/wiki/${encSlug(r.slug)}?rev=${r.id}">rev ${r.id}</a>)</span></td>` +
    `<td>${esc(r.saved_by)}</td><td>${esc(r.summary || "")}</td></tr>`
  ).join("");
  const content = `<h1 class="wikititle">Recent changes</h1>` +
    (results.length
      ? `<div class="tablewrap"><table class="data plain"><thead><tr><th>Date</th><th>Page</th><th>User</th><th>Summary</th></tr></thead><tbody>${rows}</tbody></table></div>`
      : `<div class="notice">No edits yet.</div>`);
  return htmlResponse(shell(user, content, { title: `Recent changes - ${WIKI_NAME}` }));
}

async function searchPage(env, url, user) {
  const q = (url.searchParams.get("q") || "").trim();
  let resultsHtml = "";
  if (q) {
    const like = "%" + q.replace(/[\\%_]/g, "\\$&") + "%";
    const { results } = await env.DB.prepare(
      "SELECT slug, title, body FROM pages WHERE title LIKE ? ESCAPE '\\' OR body LIKE ? ESCAPE '\\' ORDER BY updated_at DESC LIMIT 50"
    ).bind(like, like).all();
    if (!results.length) {
      resultsHtml = `<div class="notice">No page matches "<strong>${esc(q)}</strong>".` +
        (user ? ` Open <a href="/wiki/Special:AllPages">All pages</a> to create it.` : "") + `</div>`;
    } else {
      resultsHtml = `<p class="muted small">${results.length} result${results.length === 1 ? "" : "s"} for "<strong>${esc(q)}</strong>".</p>` +
        `<ul class="page-list">` + results.map((p) => {
          const at = p.body.toLowerCase().indexOf(q.toLowerCase());
          let snippet = p.body;
          if (at > 60) snippet = "… " + p.body.slice(at - 60);
          snippet = snippet.replace(/\s+/g, " ").slice(0, 180);
          return `<li><div><a href="/wiki/${encSlug(p.slug)}">${esc(p.title)}</a>` +
            `<div class="muted small">${esc(snippet)}${snippet.length === 180 ? "…" : ""}</div></div></li>`;
        }).join("") + `</ul>`;
    }
  }
  const content = `<h1 class="wikititle">Search</h1>` +
    `<form method="get" action="/wiki/Special:Search">` +
    `<div class="field"><label for="q">Search the wiki</label>` +
    `<input id="q" name="q" type="search" value="${esc(q)}" placeholder="Words from a page"></div>` +
    `<button class="primary" type="submit">Search</button></form>` + resultsHtml;
  return htmlResponse(shell(user, content, { title: `Search - ${WIKI_NAME}`, q }));
}

async function versionPage(env, user) {
  const counts = await env.DB.batch([
    env.DB.prepare("SELECT COUNT(*) AS n FROM pages"),
    env.DB.prepare("SELECT COUNT(*) AS n FROM revisions"),
  ]);
  const pages = counts[0].results && counts[0].results[0] ? counts[0].results[0].n : 0;
  const revs = counts[1].results && counts[1].results[0] ? counts[1].results[0].n : 0;
  const content = `<h1 class="wikititle">Version</h1>
  <div class="tablewrap"><table class="data plain"><tbody>
  <tr><th>Wiki software</th><td>Workspace Wiki 1.0 (a small wiki written for Cloudflare Workers)</td></tr>
  <tr><th>Runtime</th><td>Cloudflare Workers</td></tr>
  <tr><th>Database</th><td>Cloudflare D1 (SQLite). Pages and history stay across restarts.</td></tr>
  <tr><th>Pages</th><td>${pages}</td></tr>
  <tr><th>Revisions</th><td>${revs}</td></tr>
  </tbody></table></div>
  <p>This wiki replaces the MediaWiki at <code>/wiki</code> on the old Render site. PHP and MediaWiki cannot run on Cloudflare Workers. Open <a href="/adminer/">Adminer</a> to look at the database.</p>`;
  return htmlResponse(shell(user, content, { title: `Version - ${WIKI_NAME}` }));
}

// ---------- page actions ----------

async function viewPage(env, url, user, slug, title) {
  const page = await env.DB.prepare(
    "SELECT slug, title, body, updated_at, updated_by FROM pages WHERE slug = ?"
  ).bind(slug).first();
  const revParam = url.searchParams.get("rev");
  let rev = null;
  if (revParam) {
    if (!/^\d+$/.test(revParam)) return notFound(user, "There is no revision with that number.");
    rev = await env.DB.prepare(
      "SELECT id, slug, title, body, saved_at, saved_by, summary FROM revisions WHERE id = ? AND slug = ?"
    ).bind(Number(revParam), slug).first();
    if (!rev) return notFound(user, "There is no revision with that number on this page.");
  }

  if (!page && !rev) {
    const editHref = user ? `/wiki/${encSlug(slug)}/edit` : loginUrl(`/wiki/${encSlug(slug)}/edit`);
    const content = `<h1 class="wikititle">${esc(title)}</h1>` +
      `<div class="notice">There is no page titled "<strong>${esc(title)}</strong>" in this wiki yet.</div>` +
      `<p>${user
        ? `<a class="btn primary" href="${editHref}">Create this page</a>`
        : `<a class="btn primary" href="${editHref}">Log in to create this page</a>`} ` +
      `<a class="btn" href="/wiki/Special:Search?q=${encodeURIComponent(title)}">Search for it</a></p>`;
    return htmlResponse(shell(user, content, { title: `${title} - ${WIKI_NAME}` }), 404);
  }

  const shown = rev || page;
  const savedNotice = !rev && url.searchParams.get("saved") === "1"
    ? `<div class="msg ok">Your edit was saved.</div>` : "";
  const revNotice = rev
    ? `<div class="notice">You are reading the revision from ${esc(formatTime(rev.saved_at))} by ${esc(rev.saved_by)}.` +
      (page ? ` <a href="/wiki/${encSlug(slug)}">Go to the current page</a>.` : "") + `</div>`
    : "";
  const exists = await existingSlugs(env, shown.body);
  const rendered = renderWikiText(shown.body, { exists });
  const when = shown.updated_at || shown.saved_at;
  const who = shown.updated_by || shown.saved_by;
  const content = `<h1 class="wikititle">${esc(shown.title)}</h1>` +
    (page ? tabs(slug, "page") : "") + savedNotice + revNotice +
    `<div class="wikibody">${rendered}</div>` +
    `<div class="wikimeta">Last changed on ${esc(formatTime(when))} by ${esc(who)}. ` +
    (page ? `<a href="/wiki/${encSlug(slug)}/history">Page history</a>.` : "") + `</div>`;
  return htmlResponse(shell(user, content, { title: `${shown.title} - ${WIKI_NAME}` }));
}

async function editPage(env, url, user, slug, title) {
  if (!user) return redirect(url, loginUrl(`/wiki/${encSlug(slug)}/edit`), 302);
  const page = await env.DB.prepare(
    "SELECT slug, title, body FROM pages WHERE slug = ?"
  ).bind(slug).first();
  let text = page ? page.body : "";
  let note = "";
  const revParam = url.searchParams.get("rev");
  if (page && revParam && /^\d+$/.test(revParam)) {
    const rev = await env.DB.prepare(
      "SELECT body, saved_at, saved_by FROM revisions WHERE id = ? AND slug = ?"
    ).bind(Number(revParam), slug).first();
    if (rev) {
      text = rev.body;
      note = `<div class="notice">The editor holds the text from ${esc(formatTime(rev.saved_at))} by ${esc(rev.saved_by)}. Save the page to make it current again.</div>`;
    }
  }
  const displayTitle = page ? page.title : title;
  const create = !page;
  const content = `<h1 class="wikititle">${create ? "Create " + esc(displayTitle) : "Edit " + esc(displayTitle)}</h1>` +
    (page ? tabs(slug, "edit") : "") + note +
    `<form method="post" action="/wiki/${encSlug(slug)}/save">` +
    (create
      ? `<div class="field"><label for="title">Page title</label>` +
        `<input id="title" name="title" type="text" value="${esc(displayTitle)}" required maxlength="100"></div>`
      : "") +
    `<div class="field"><label for="body">Text</label>` +
    `<textarea id="body" name="body" rows="18" spellcheck="false" required>${esc(text)}</textarea></div>` +
    `<div class="field"><label for="summary">Summary (optional)</label>` +
    `<input id="summary" name="summary" type="text" maxlength="200" placeholder="What did you change?"></div>` +
    `<p class="muted small">Wiki markup: <code>== Heading ==</code>, <code>'''bold'''</code>, <code>''italic''</code>, ` +
    `<code>[[Page]]</code> or <code>[[Page|label]]</code>, <code>[https://example.com label]</code>, ` +
    `<code>* item</code> for a bullet list, <code># item</code> for a numbered list, <code>----</code> for a line, ` +
    `and a line that starts with a space for fixed-width text.</p>` +
    `<p><button class="primary" type="submit">Save page</button> ` +
    `<a class="btn" href="/wiki/${encSlug(slug)}">Cancel</a></p></form>`;
  return htmlResponse(shell(user, content, { title: `${create ? "Create" : "Edit"} ${displayTitle} - ${WIKI_NAME}` }));
}

async function savePage(request, env, url, user, slug, title) {
  if (!user) return redirect(url, loginUrl(`/wiki/${encSlug(slug)}/edit`), 303);
  const form = await readForm(request);
  if (!form) return messagePage(user, "Save page", "The form could not be read.", 400);
  const existing = await env.DB.prepare("SELECT slug, title FROM pages WHERE slug = ?").bind(slug).first();
  const rawTitle = String(form.get("title") || (existing ? existing.title : title) || "");
  const text = form.get("body");
  if (typeof text !== "string") return messagePage(user, "Save page", "The page text is missing.", 400);
  if (text.length > 200000) return messagePage(user, "Save page", "The page is too long. The limit is 200 KB of text.", 400);

  let finalTitle;
  if (existing) {
    finalTitle = existing.title;
  } else {
    finalTitle = normalizeTitle(rawTitle);
    if (!validTitle(finalTitle)) {
      return messagePage(user, "Save page", "That page name is not valid. A page name cannot contain / # < > [ ] { } | ? and cannot start with Special:.", 400);
    }
  }
  const finalSlug = titleToSlug(finalTitle);
  const summary = String(form.get("summary") || "").trim().slice(0, 200);
  const now = new Date().toISOString();

  await env.DB.batch([
    env.DB.prepare(
      "INSERT INTO pages (slug, title, body, updated_at, updated_by) VALUES (?, ?, ?, ?, ?) " +
      "ON CONFLICT(slug) DO UPDATE SET title = excluded.title, body = excluded.body, " +
      "updated_at = excluded.updated_at, updated_by = excluded.updated_by"
    ).bind(finalSlug, finalTitle, text, now, user.username),
    env.DB.prepare(
      "INSERT INTO revisions (slug, title, body, summary, saved_at, saved_by) VALUES (?, ?, ?, ?, ?, ?)"
    ).bind(finalSlug, finalTitle, text, summary, now, user.username),
  ]);
  return redirect(url, `/wiki/${encSlug(finalSlug)}?saved=1`, 303);
}

async function historyPage(env, user, slug, title) {
  const page = await env.DB.prepare("SELECT slug, title FROM pages WHERE slug = ?").bind(slug).first();
  const displayTitle = page ? page.title : title;
  const { results } = await env.DB.prepare(
    "SELECT id, summary, saved_at, saved_by, length(body) AS size FROM revisions WHERE slug = ? ORDER BY id DESC LIMIT 100"
  ).bind(slug).all();
  const content = `<h1 class="wikititle">${esc(displayTitle)}</h1>` +
    (page ? tabs(slug, "history") : "") +
    (results.length === 0
      ? `<div class="notice">This page has no revision history yet.${page ? "" : " The page does not exist."}</div>`
      : `<div class="tablewrap"><table class="data plain"><thead><tr><th>Revision</th><th>Date</th><th>User</th><th>Size</th><th>Summary</th><th></th></tr></thead><tbody>` +
        results.map((r) =>
          `<tr><td>#${r.id}</td><td>${esc(formatTime(r.saved_at))}</td><td>${esc(r.saved_by)}</td>` +
          `<td class="num">${r.size}</td><td>${esc(r.summary || "")}</td>` +
          `<td><a href="/wiki/${encSlug(slug)}?rev=${r.id}">view</a> &middot; ` +
          `<a href="/wiki/${encSlug(slug)}/edit?rev=${r.id}">edit</a></td></tr>`
        ).join("") + `</tbody></table></div>`) +
    (page ? `<p><a class="btn" href="/wiki/${encSlug(slug)}">Back to the page</a></p>` : "");
  return htmlResponse(shell(user, content, { title: `History of ${displayTitle} - ${WIKI_NAME}` }));
}
