// Shared page frame, styles and small helpers for the workspace Worker.

export const SITE_NAME = "YunoHost Workspace";
export const WIKI_NAME = "Workspace Wiki";

// Escape text for HTML. Keep single quotes as they are: wiki markup uses them.
export function esc(value) {
  return String(value ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

export function htmlResponse(body, status = 200, headers = {}) {
  return new Response(body, {
    status,
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
      "Referrer-Policy": "same-origin",
      "X-Frame-Options": "DENY",
      "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; img-src 'self' data:; form-action 'self'; base-uri 'none'; frame-ancestors 'none'",
      ...headers,
    },
  });
}

export function jsonResponse(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
    },
  });
}

// Send a redirect. The Location is always a full URL on this host.
export function redirect(url, location, status = 302, headers = {}) {
  return new Response(null, {
    status,
    headers: { Location: new URL(location, url).toString(), "Cache-Control": "no-store", ...headers },
  });
}

export function formatTime(iso) {
  const date = new Date(iso || "");
  if (Number.isNaN(date.getTime())) return String(iso || "");
  const pad = (n) => String(n).padStart(2, "0");
  return `${date.getUTCFullYear()}-${pad(date.getUTCMonth() + 1)}-${pad(date.getUTCDate())} ` +
    `${pad(date.getUTCHours())}:${pad(date.getUTCMinutes())} UTC`;
}

// Read a URL-encoded or multipart form. Return null if it is not a form.
export async function readForm(request) {
  const type = request.headers.get("Content-Type") || "";
  if (!/^application\/x-www-form-urlencoded\b/i.test(type) && !/^multipart\/form-data\b/i.test(type)) {
    return null;
  }
  try {
    return await request.formData();
  } catch {
    return null;
  }
}

const CSS = `
:root{--ink:#14212e;--muted:#5b6b7b;--line:#d8e0e8;--bg:#eef2f6;--card:#fff;--blue:#1a6fc4;--navy:#12304a;--green:#1e7f4f;--red:#b3261e}
*{box-sizing:border-box}
html{-webkit-text-size-adjust:100%}
body{margin:0;font-family:system-ui,-apple-system,"Segoe UI",Roboto,Arial,sans-serif;background:var(--bg);color:var(--ink);line-height:1.55}
a{color:var(--blue);text-decoration:none}
a:hover{text-decoration:underline}
.wrap{max-width:980px;margin:0 auto;padding:0 18px}
header.top{background:var(--navy);color:#fff}
header.top .wrap{display:flex;align-items:center;gap:12px;min-height:56px;flex-wrap:wrap;padding-top:8px;padding-bottom:8px}
.brand{color:#fff;font-weight:700;font-size:1.12rem;letter-spacing:.2px}
.brand span{font-weight:400;color:#bcd6ee}
.brand:hover{text-decoration:none}
.badge{font-size:.68rem;text-transform:uppercase;letter-spacing:.08em;background:rgba(255,255,255,.14);color:#d7e6f5;padding:2px 8px;border-radius:999px}
nav.nav{display:flex;gap:4px;margin-left:auto}
nav.nav a{color:#d7e6f5;padding:6px 10px;border-radius:6px}
nav.nav a:hover{background:rgba(255,255,255,.1);text-decoration:none}
nav.nav a.on{background:rgba(255,255,255,.18);color:#fff}
.acct{color:#d7e6f5;display:flex;gap:8px;align-items:center}
.acct a{color:#d7e6f5}
.who{font-weight:600;color:#fff}
.inline{display:inline}
.linkbtn{background:none;border:0;padding:0;color:#d7e6f5;font:inherit;cursor:pointer;text-decoration:underline}
main.wrap{padding-top:26px;padding-bottom:40px}
.card{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:24px;box-shadow:0 1px 2px rgba(16,35,55,.05);margin-bottom:18px}
h1{font-size:1.55rem;line-height:1.2;margin:0 0 10px}
h2{font-size:1.15rem;margin:0 0 6px}
p{margin:0 0 12px}
.muted{color:var(--muted)}
.small{font-size:.875rem}
.hero{padding:28px}
.hero h1{font-size:1.9rem}
.hero p{max-width:720px}
.pill{display:inline-block;background:#e3f3ea;color:var(--green);font-weight:600;font-size:.78rem;padding:2px 10px;border-radius:999px;vertical-align:middle}
.tiles{display:grid;grid-template-columns:repeat(auto-fit,minmax(215px,1fr));gap:14px;margin-top:18px}
.tile{display:block;background:var(--card);border:1px solid var(--line);border-radius:12px;padding:18px;color:var(--ink);box-shadow:0 1px 2px rgba(16,35,55,.05)}
.tile:hover{border-color:#9dbfe0;text-decoration:none;box-shadow:0 4px 14px rgba(16,35,55,.08)}
.tile .ico{width:38px;height:38px;border-radius:9px;display:flex;align-items:center;justify-content:center;font-weight:700;color:#fff;margin-bottom:10px;font-size:1.05rem}
.ico.w{background:#1a6fc4}.ico.a{background:#0f7b6c}.ico.s{background:#7a4bd0}.ico.m{background:#c2611a}
.tile h2{font-size:1.05rem}
.tile p{font-size:.9rem;color:var(--muted);margin-bottom:10px}
.tile .go{font-weight:600;font-size:.9rem;color:var(--blue)}
.stats{display:grid;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));gap:12px;margin-top:16px}
.stat{background:#f7f9fc;border:1px solid var(--line);border-radius:10px;padding:12px 14px}
.stat b{display:block;font-size:1.2rem}
.stat span{font-size:.8rem;color:var(--muted)}
.wikibar{display:flex;gap:14px;align-items:center;flex-wrap:wrap;margin-bottom:14px;font-size:.9rem}
.wsearch{margin-left:auto;display:flex;gap:6px}
.wsearch input{padding:5px 8px;border:1px solid var(--line);border-radius:6px;font:inherit;font-size:.88rem;width:170px}
.wsearch button{padding:5px 10px}
.wikititle{border-bottom:1px solid var(--line);padding-bottom:8px;font-size:1.75rem;font-weight:500}
.tabs{display:flex;gap:4px;border-bottom:1px solid var(--line);margin:0 0 16px}
.tab{padding:6px 12px;font-size:.9rem;border:1px solid transparent;border-bottom:0;border-radius:6px 6px 0 0;color:var(--blue)}
.tab.on{background:var(--card);border-color:var(--line);color:var(--ink);font-weight:600}
.tab:hover{text-decoration:none}
.wikibody{font-size:1rem}
.wikibody h1,.wikibody h2,.wikibody h3,.wikibody h4{font-weight:500;line-height:1.25;margin:20px 0 8px}
.wikibody h1{font-size:1.6rem;border-bottom:1px solid var(--line);padding-bottom:4px}
.wikibody h2{font-size:1.35rem;border-bottom:1px solid var(--line);padding-bottom:4px}
.wikibody h3{font-size:1.15rem}
.wikibody ul,.wikibody ol{margin:0 0 12px;padding-left:26px}
.wikibody li{margin:3px 0}
.wikibody pre{background:#f5f7fa;border:1px solid var(--line);border-radius:8px;padding:10px 12px;overflow:auto;font-size:.88rem}
.wikibody code{background:#f1f4f8;padding:1px 5px;border-radius:4px;font-size:.9em}
.wikibody pre code{background:none;padding:0}
.wikibody hr{border:0;border-top:1px solid var(--line);margin:18px 0}
a.new{color:var(--red)}
.wikimeta{margin-top:22px;padding-top:10px;border-top:1px solid var(--line);color:var(--muted);font-size:.85rem}
.field{margin-bottom:14px}
.field label{display:block;font-weight:600;font-size:.9rem;margin-bottom:4px}
input[type=text],input[type=password],input[type=search],textarea,select{width:100%;padding:8px 10px;border:1px solid #c5d0dc;border-radius:7px;font:inherit;background:#fff;color:var(--ink)}
textarea{font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;font-size:.9rem;line-height:1.5}
button,.btn{display:inline-block;font:inherit;font-weight:600;font-size:.92rem;padding:8px 14px;border-radius:8px;border:1px solid #c5d0dc;background:#fff;color:var(--ink);cursor:pointer}
button:hover,.btn:hover{background:#f3f6fa;text-decoration:none}
.btn.primary,button.primary{background:var(--blue);border-color:var(--blue);color:#fff}
.btn.primary:hover,button.primary:hover{background:#155da6}
.msg{padding:10px 12px;border-radius:8px;margin-bottom:14px}
.msg.ok{background:#e6f4ec;border:1px solid #b8dfc8;color:#145a38}
.msg.err{background:#fdeceb;border:1px solid #f2beb9;color:#8c1d18}
.notice{background:#fff8e6;border:1px solid #f0d998;color:#6b4e00;padding:10px 12px;border-radius:8px;margin-bottom:14px}
.tablewrap{overflow-x:auto;border:1px solid var(--line);border-radius:10px;background:#fff;margin-bottom:14px}
table.data{border-collapse:collapse;width:100%;font-size:.88rem}
table.data th,table.data td{text-align:left;padding:7px 10px;border-bottom:1px solid #e7edf3;vertical-align:top}
table.data th{background:#f4f7fa;font-weight:600;white-space:nowrap}
table.data tr:last-child td{border-bottom:0}
table.data td{font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;word-break:break-word;max-width:420px}
table.data.plain td{font-family:inherit;max-width:none}
table.data td.num{text-align:right}
.null{color:#98a5b3;font-style:italic}
.page-list{list-style:none;padding:0;margin:0}
.page-list li{padding:7px 0;border-bottom:1px solid #e7edf3;display:flex;gap:10px;justify-content:space-between;flex-wrap:wrap}
.page-list li:last-child{border-bottom:0}
.page-list .muted{font-size:.82rem}
.foot{border-top:1px solid var(--line);color:var(--muted);font-size:.82rem;padding:16px 0 30px;margin-top:10px}
.foot a{color:var(--muted);text-decoration:underline}
`;

export function layout({ title, body, user = null, active = "" }) {
  const nav = [
    ["home", "/", "Home"],
    ["wiki", "/wiki/", "Wiki"],
    ["adminer", "/adminer/", "Adminer"],
    ["admin", "/admin", "Admin"],
  ]
    .map(([key, href, label]) => `<a class="${key === active ? "on" : ""}" href="${href}">${label}</a>`)
    .join("");
  const account = user
    ? `<span class="who">${esc(user.username)}</span>` +
      `<form method="post" action="/admin/logout" class="inline">` +
      `<button class="linkbtn" type="submit">Log out</button></form>`
    : `<a href="/wiki/Special:Login">Log in</a>`;
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${esc(title)}</title>
<style>${CSS}</style>
</head>
<body>
<header class="top"><div class="wrap">
<a class="brand" href="/">YunoHost <span>Workspace</span></a>
<span class="badge">Cloudflare Workers</span>
<nav class="nav">${nav}</nav>
<div class="acct">${account}</div>
</div></header>
<main class="wrap">
${body}
</main>
<footer class="foot"><div class="wrap">${esc(SITE_NAME)} on Cloudflare Workers with D1 &middot; <a href="/obs">Streaming note</a> &middot; <a href="/healthz">Status</a></div></footer>
</body>
</html>`;
}

export function simplePage({ title, message, user = null, status = 200, active = "" }) {
  const body = `<div class="card"><h1>${esc(title)}</h1><p>${esc(message)}</p>` +
    `<p><a class="btn" href="/">Back to the workspace</a></p></div>`;
  return htmlResponse(layout({ title: `${title} - ${SITE_NAME}`, body, user, active }), status);
}
