// Admin account, password hashing and login sessions.
//
// There is one admin account. On the first visit the workspace has no
// password yet: the visitor sets the user name and the password once.
// The password hash and the sessions live in the D1 database.

import { esc, layout, readForm, htmlResponse, redirect } from "./ui.js";

const COOKIE = "yw_session";
const SESSION_DAYS = 7;
const ITERATIONS = 100000;

const encoder = new TextEncoder();

function toB64(bytes) {
  const arr = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  let s = "";
  for (let i = 0; i < arr.length; i++) s += String.fromCharCode(arr[i]);
  return btoa(s);
}

function fromB64(text) {
  const bin = atob(text);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

async function pbkdf2(password, salt, iterations) {
  const key = await crypto.subtle.importKey("raw", encoder.encode(password), "PBKDF2", false, ["deriveBits"]);
  const bits = await crypto.subtle.deriveBits({ name: "PBKDF2", salt, iterations, hash: "SHA-256" }, key, 256);
  return new Uint8Array(bits);
}

export async function hashPassword(password) {
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const hash = await pbkdf2(password, salt, ITERATIONS);
  return `pbkdf2-sha256$${ITERATIONS}$${toB64(salt)}$${toB64(hash)}`;
}

export async function verifyPassword(password, stored) {
  const parts = String(stored || "").split("$");
  if (parts.length !== 4 || parts[0] !== "pbkdf2-sha256") return false;
  const iterations = Number(parts[1]);
  if (!Number.isInteger(iterations) || iterations < 1 || iterations > 1000000) return false;
  let salt;
  let expected;
  try {
    salt = fromB64(parts[2]);
    expected = fromB64(parts[3]);
  } catch {
    return false;
  }
  const got = await pbkdf2(password, salt, iterations);
  if (got.length !== expected.length) return false;
  let diff = 0;
  for (let i = 0; i < got.length; i++) diff |= got[i] ^ expected[i];
  return diff === 0;
}

export async function getSetting(env, key) {
  const row = await env.DB.prepare("SELECT value FROM settings WHERE key = ?").bind(key).first();
  return row ? row.value : null;
}

export async function setSetting(env, key, value) {
  await env.DB.prepare(
    "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value"
  ).bind(key, value).run();
}

function randomToken() {
  const bytes = crypto.getRandomValues(new Uint8Array(32));
  let out = "";
  for (let i = 0; i < bytes.length; i++) out += bytes[i].toString(16).padStart(2, "0");
  return out;
}

function parseCookies(header) {
  const out = {};
  for (const part of String(header || "").split(";")) {
    const at = part.indexOf("=");
    if (at < 0) continue;
    const key = part.slice(0, at).trim();
    if (!key) continue;
    try {
      out[key] = decodeURIComponent(part.slice(at + 1).trim());
    } catch {
      out[key] = part.slice(at + 1).trim();
    }
  }
  return out;
}

export function sessionCookie(token, maxAge) {
  return `${COOKIE}=${token}; Path=/; HttpOnly; Secure; SameSite=Lax; Max-Age=${maxAge}`;
}

export function clearSessionCookie() {
  return `${COOKIE}=; Path=/; HttpOnly; Secure; SameSite=Lax; Max-Age=0`;
}

// Return { username, token } for a valid session cookie, or null.
export async function sessionFromRequest(request, env) {
  const token = parseCookies(request.headers.get("Cookie"))[COOKIE];
  if (!token) return null;
  const row = await env.DB.prepare(
    "SELECT token, username, expires_at FROM sessions WHERE token = ?"
  ).bind(token).first();
  if (!row) return null;
  if (Number(row.expires_at) < Date.now()) {
    await env.DB.prepare("DELETE FROM sessions WHERE token = ?").bind(token).run();
    return null;
  }
  return { username: row.username, token: row.token };
}

export async function createSession(env, username) {
  const token = randomToken();
  const now = new Date();
  const expires = now.getTime() + SESSION_DAYS * 24 * 60 * 60 * 1000;
  await env.DB.prepare("DELETE FROM sessions WHERE expires_at < ?").bind(now.getTime()).run();
  await env.DB.prepare(
    "INSERT INTO sessions (token, username, created_at, expires_at) VALUES (?, ?, ?, ?)"
  ).bind(token, username, now.toISOString(), expires).run();
  return { token, maxAge: SESSION_DAYS * 24 * 60 * 60 };
}

export async function destroySession(env, token) {
  if (!token) return;
  await env.DB.prepare("DELETE FROM sessions WHERE token = ?").bind(token).run();
}

// Only allow local paths as the page to show after login.
// Browsers drop tabs and newlines from URLs, so "/\t/evil.test" would become
// "//evil.test". Reject control characters and backslashes.
export function safeNext(value, fallback = "/") {
  const next = String(value || "");
  if (!next.startsWith("/") || next.startsWith("//")) return fallback;
  if (/[\u0000-\u001f\u007f\\]/.test(next)) return fallback;
  return next;
}

// The login or claim form. The caller adds the page frame and the heading.
export function authCard({ user = null, adminExists = false, next = "/", error = "", username = "" } = {}) {
  if (user) {
    return `<p class="msg ok">You are logged in as <strong>${esc(user.username)}</strong>.</p>` +
      `<form method="post" action="/admin/logout">` +
      `<button class="primary" type="submit">Log out</button></form>`;
  }
  const err = error ? `<div class="msg err">${esc(error)}</div>` : "";
  if (!adminExists) {
    const name = username || "admin";
    return `<p>This workspace has no admin account yet. Set the user name and the password now. ` +
      `The admin can edit wiki pages and open Adminer.</p>${err}` +
      `<form method="post" action="/admin/claim">` +
      `<input type="hidden" name="next" value="${esc(next)}">` +
      `<div class="field"><label for="username">User name</label>` +
      `<input id="username" name="username" type="text" value="${esc(name)}" autocomplete="username" required maxlength="32"></div>` +
      `<div class="field"><label for="password">Password (8 characters or more)</label>` +
      `<input id="password" name="password" type="password" autocomplete="new-password" required minlength="8" maxlength="200"></div>` +
      `<div class="field"><label for="password2">Repeat the password</label>` +
      `<input id="password2" name="password2" type="password" autocomplete="new-password" required minlength="8" maxlength="200"></div>` +
      `<button class="primary" type="submit">Set the admin password</button></form>`;
  }
  return `${err}<form method="post" action="/admin/login">` +
    `<input type="hidden" name="next" value="${esc(next)}">` +
    `<div class="field"><label for="username">User name</label>` +
    `<input id="username" name="username" type="text" value="${esc(username || "admin")}" autocomplete="username" required maxlength="32"></div>` +
    `<div class="field"><label for="password">Password</label>` +
    `<input id="password" name="password" type="password" autocomplete="current-password" required maxlength="200"></div>` +
    `<button class="primary" type="submit">Log in</button></form>`;
}

function authPage({ title, active, adminExists, user, next, error = "", username = "", status = 200 }) {
  const body = `<div class="card"><h1>${esc(title)}</h1>` +
    authCard({ user, adminExists, next, error, username }) + `</div>`;
  return htmlResponse(layout({ title: `${title} - YunoHost Workspace`, body, user, active }), status);
}

// POST /admin/claim: set the first admin user and password.
export async function handleClaim(request, env, url) {
  const form = await readForm(request);
  const next = safeNext(form && form.get("next"), "/");
  const username = String((form && form.get("username")) || "").trim();
  const password = String((form && form.get("password")) || "");
  const password2 = String((form && form.get("password2")) || "");
  const fail = (error) => authPage({
    title: "Set the admin password", active: "admin", adminExists: false,
    next, error, username, status: 400,
  });
  if (!form) return fail("The form could not be read.");
  if (await getSetting(env, "admin_hash")) {
    return authPage({
      title: "Log in", active: "admin", adminExists: true, next,
      error: "The admin account already exists. Log in instead.", username, status: 400,
    });
  }
  if (!/^[A-Za-z0-9_.-]{2,32}$/.test(username)) {
    return fail("Use 2 to 32 letters, numbers, dots, dashes or underscores for the user name.");
  }
  if (password.length < 8) return fail("Use at least 8 characters for the password.");
  if (password.length > 200) return fail("The password is too long. Use 200 characters or less.");
  if (password !== password2) return fail("The two passwords are not the same.");

  const hash = await hashPassword(password);
  // The hash row is the lock: the first request that inserts it wins.
  const lock = await env.DB.prepare(
    "INSERT INTO settings (key, value) VALUES ('admin_hash', ?) ON CONFLICT(key) DO NOTHING"
  ).bind(hash).run();
  if (!lock.meta || !lock.meta.changes) {
    return authPage({
      title: "Log in", active: "admin", adminExists: true, next,
      error: "The admin account already exists. Log in instead.", username, status: 400,
    });
  }
  await setSetting(env, "admin_user", username);
  const session = await createSession(env, username);
  return redirect(url, next, 303, { "Set-Cookie": sessionCookie(session.token, session.maxAge) });
}

// POST /admin/login.
export async function handleLogin(request, env, url) {
  const form = await readForm(request);
  const next = safeNext(form && form.get("next"), "/");
  const username = String((form && form.get("username")) || "").trim();
  const password = String((form && form.get("password")) || "");
  const fail = (error, status = 401) => authPage({
    title: "Log in", active: "admin", adminExists: true, next, error, username, status,
  });
  if (!form) return fail("The form could not be read.");
  const storedHash = await getSetting(env, "admin_hash");
  if (!storedHash) return redirect(url, "/admin", 303);
  const storedUser = (await getSetting(env, "admin_user")) || "admin";
  // Run the hash check even for a wrong name, so both cases take the same time.
  const passOk = await verifyPassword(password, storedHash);
  if (username !== storedUser || !passOk) {
    // A short wait makes password guessing slower.
    await new Promise((resolve) => setTimeout(resolve, 700));
    return fail("Wrong user name or password.");
  }
  const session = await createSession(env, storedUser);
  return redirect(url, next, 303, { "Set-Cookie": sessionCookie(session.token, session.maxAge) });
}

// POST /admin/logout.
export async function handleLogout(request, env, url) {
  const session = await sessionFromRequest(request, env);
  if (session) await destroySession(env, session.token);
  return redirect(url, "/", 303, { "Set-Cookie": clearSessionCookie() });
}
