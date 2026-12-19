// Adminer at /adminer: look at the D1 tables and run SQL.
// Only the logged-in admin can open it. This page replaces the PHP Adminer
// app that ran on the Render site.

import { layout, esc, htmlResponse, redirect, readForm } from "./ui.js";
import { sessionFromRequest } from "./auth.js";

function quoteName(name) {
  return `"${String(name).replace(/"/g, '""')}"`;
}

function encPath(text) {
  return encodeURIComponent(text);
}

function adminerPage(user, content, title = "Adminer") {
  const body = `<div class="card">
    <div class="wikibar">
      <a href="/adminer/">Tables</a>
      <span class="muted small">Signed in as ${esc(user.username)}</span>
    </div>
    ${content}
  </div>`;
  return htmlResponse(layout({ title: `${title} - YunoHost Workspace`, body, user, active: "adminer" }));
}

async function listTables(env) {
  const { results } = await env.DB.prepare(
    "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE '_cf_%' ORDER BY name"
  ).all();
  return (results || []).map((row) => row.name);
}

// Run a read query and return column names plus rows.
async function readRows(env, sql, params = []) {
  try {
    const raw = await env.DB.prepare(sql).bind(...params).raw({ columnNames: true });
    return { columns: Array.isArray(raw[0]) ? raw[0] : [], rows: raw.slice(1) };
  } catch (err) {
    // .raw may not exist on every runtime; use .all and keep the key order.
    const res = await env.DB.prepare(sql).bind(...params).all();
    const rows = res.results || [];
    const columns = rows.length ? Object.keys(rows[0]) : [];
    return { columns, rows: rows.map((row) => columns.map((key) => row[key])) };
  }
}

function cell(value) {
  if (value === null || value === undefined) return `<span class="null">NULL</span>`;
  if (value instanceof ArrayBuffer) return `<span class="muted">[blob ${value.byteLength} bytes]</span>`;
  if (ArrayBuffer.isView(value)) return `<span class="muted">[blob ${value.byteLength} bytes]</span>`;
  if (typeof value === "object") return esc(JSON.stringify(value));
  const text = String(value);
  if (text.length > 500) return esc(text.slice(0, 500)) + `… <span class="muted">(${text.length} chars)</span>`;
  return esc(text);
}

function resultTable(columns, rows) {
  if (!columns.length) return `<div class="notice">The statement returned no columns.</div>`;
  const shown = rows.slice(0, 200);
  const head = columns.map((c) => `<th>${esc(c)}</th>`).join("");
  const body = shown.map((row) => `<tr>${row.map((v) => `<td>${cell(v)}</td>`).join("")}</tr>`).join("");
  const more = rows.length > shown.length
    ? `<p class="muted small">Showing the first ${shown.length} of ${rows.length} rows.</p>` : "";
  return `<div class="tablewrap"><table class="data"><thead><tr>${head}</tr></thead><tbody>${body}</tbody></table></div>` +
    `<p class="muted small">${rows.length} row${rows.length === 1 ? "" : "s"}.</p>` + more;
}

function sqlForm(sql = "") {
  return `<h2>Run SQL</h2>
  <p class="muted small">The database is Cloudflare D1 (SQLite). Run one statement at a time. Statements that change data also work; be careful.</p>
  <form method="post" action="/adminer/">
    <div class="field"><label for="sql">SQL statement</label>
    <textarea id="sql" name="sql" rows="4" spellcheck="false" placeholder="SELECT * FROM pages LIMIT 20">${esc(sql)}</textarea></div>
    <button class="primary" type="submit">Run</button>
  </form>`;
}

async function overview(env, user, sql = "", result = "") {
  const tables = await listTables(env);
  const rows = [];
  for (const name of tables) {
    const count = await env.DB.prepare(`SELECT COUNT(*) AS n FROM ${quoteName(name)}`).first();
    rows.push(
      `<tr><td><a href="/adminer/table/${encPath(name)}">${esc(name)}</a></td>` +
      `<td class="num">${count ? count.n : 0}</td>` +
      `<td><a href="/adminer/table/${encPath(name)}">browse</a></td></tr>`
    );
  }
  const content = `<h1 class="wikititle">Adminer</h1>` +
    `<p class="muted small">Tables in the workspace database. Open a table to see its rows, or run SQL below.</p>` +
    `<div class="tablewrap"><table class="data"><thead><tr><th>Table</th><th>Rows</th><th></th></tr></thead>` +
    `<tbody>${rows.join("")}</tbody></table></div>` +
    result +
    `<hr style="border:0;border-top:1px solid var(--line);margin:20px 0">` +
    sqlForm(sql);
  return adminerPage(user, content);
}

async function runSql(request, env, user) {
  const form = await readForm(request);
  const sql = String((form && form.get("sql")) || "").trim();
  if (!form) return adminerPage(user, `<h1 class="wikititle">Adminer</h1>` +
    `<div class="msg err">The form could not be read.</div>` + sqlForm(""));
  if (!sql) {
    return adminerPage(user, `<h1 class="wikititle">Adminer</h1>` +
      `<div class="msg err">Type a SQL statement first.</div>` + sqlForm(""));
  }
  if (sql.length > 50000) {
    return adminerPage(user, `<h1 class="wikititle">Adminer</h1>` +
      `<div class="msg err">The statement is too long.</div>` + sqlForm(""));
  }
  let result;
  // WITH ... SELECT is a read. WITH ... DELETE/UPDATE/INSERT is a write.
  const readOnly = /^\s*(select|pragma|explain)\b/i.test(sql) ||
    (/^\s*with\b/i.test(sql) && !/\b(insert|update|delete|replace)\b/i.test(sql));
  try {
    if (readOnly) {
      const { columns, rows } = await readRows(env, sql);
      result = `<div class="msg ok">Statement OK.</div>` + resultTable(columns, rows);
    } else {
      const res = await env.DB.prepare(sql).run();
      const changes = res && res.meta && typeof res.meta.changes === "number" ? res.meta.changes : 0;
      result = `<div class="msg ok">Statement OK. Rows changed: ${changes}.</div>`;
    }
  } catch (err) {
    result = `<div class="msg err">SQL error: ${esc(err && err.message ? err.message : String(err))}</div>`;
  }
  return adminerPage(user, `<h1 class="wikititle">Adminer</h1>
    <div class="tablewrap"><table class="data"><tbody><tr><th>Last statement</th></tr><tr><td>${esc(sql)}</td></tr></tbody></table></div>` +
    result + `<p><a class="btn" href="/adminer/">Back to the tables</a></p>` + sqlForm(""));
}

async function showTable(env, user, name) {
  const tables = await listTables(env);
  if (!tables.includes(name)) {
    return adminerPage(user, `<h1 class="wikititle">Table not found</h1>` +
      `<div class="msg err">There is no table named "${esc(name)}".</div>` +
      `<p><a class="btn" href="/adminer/">Back to the tables</a></p>`, "Table not found");
  }
  const quoted = quoteName(name);
  const info = await readRows(env, `PRAGMA table_info(${quoted})`);
  const cols = info.rows.map((row) => {
    // PRAGMA table_info: cid, name, type, notnull, dflt_value, pk
    const colName = row[1];
    const colType = row[2] || "";
    const pk = row[5] ? " primary key" : "";
    return `${colName} ${colType}${pk}`.trim();
  }).join(", ");
  const { columns, rows } = await readRows(env, `SELECT * FROM ${quoted} LIMIT 100`);
  const count = await env.DB.prepare(`SELECT COUNT(*) AS n FROM ${quoted}`).first();
  const total = count ? count.n : 0;
  const content = `<h1 class="wikititle">Table: ${esc(name)}</h1>
    <p class="muted small">${total} row${total === 1 ? "" : "s"}. Columns: ${esc(cols)}.</p>` +
    resultTable(columns, rows) +
    (total > rows.length ? `<p class="muted small">Showing the first ${rows.length} rows. Use SQL to see more.</p>` : "") +
    `<p><a class="btn" href="/adminer/">Back to the tables</a></p>`;
  return adminerPage(user, content, `Table ${name}`);
}

export async function handleAdminer(request, env, url) {
  const user = await sessionFromRequest(request, env);
  if (!user) {
    return redirect(url, `/wiki/Special:Login?next=${encodeURIComponent(url.pathname + url.search)}`, 302);
  }
  const rest = url.pathname.slice("/adminer/".length);
  let segs;
  try {
    segs = rest.split("/").filter(Boolean).map((part) => decodeURIComponent(part));
  } catch {
    segs = null;
  }
  if (!segs) {
    return adminerPage(user, `<h1 class="wikititle">Not found</h1><p><a class="btn" href="/adminer/">Back to the tables</a></p>`, "Not found");
  }
  if (segs.length === 2 && segs[0] === "table") {
    if (request.method !== "GET" && request.method !== "HEAD") {
      return new Response("Method not allowed\n", { status: 405, headers: { Allow: "GET, HEAD" } });
    }
    return showTable(env, user, segs[1]);
  }
  if (segs.length === 0) {
    if (request.method === "POST") return runSql(request, env, user);
    if (request.method === "GET" || request.method === "HEAD") return overview(env, user);
    return new Response("Method not allowed\n", { status: 405, headers: { Allow: "GET, HEAD, POST" } });
  }
  return adminerPage(user, `<h1 class="wikititle">Not found</h1>` +
    `<div class="msg err">That Adminer page does not exist.</div>` +
    `<p><a class="btn" href="/adminer/">Back to the tables</a></p>`, "Not found");
}
