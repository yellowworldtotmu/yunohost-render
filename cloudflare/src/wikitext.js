// Wiki page titles and wiki text markup.
// Markup: == headings ==, '''bold''', ''italic'', [[Page|label]], [url label],
// * / # lists, ---- line, and lines that start with a space (fixed width).

import { esc } from "./ui.js";

const TITLE_BAD = /[\/#<>\[\]{}|?\\]/;

export function normalizeTitle(input) {
  const text = String(input || "").replace(/_/g, " ").replace(/\s+/g, " ").trim();
  if (!text) return "";
  return text.charAt(0).toUpperCase() + text.slice(1);
}

export function titleToSlug(title) {
  return title.replace(/ /g, "_");
}

export function slugToTitle(slug) {
  return normalizeTitle(slug);
}

export function isSpecial(title) {
  return /^special:/i.test(title);
}

export function validTitle(title) {
  return !!title && title.length <= 100 && !TITLE_BAD.test(title) && !isSpecial(title) &&
    !/^[.]+$/.test(title) && !/[\u0000-\u001f]/.test(title);
}

function renderInline(raw, opts = {}) {
  const exists = opts.exists || new Set();
  const stash = [];
  const put = (html) => `\u0000${stash.push(html) - 1}\u0000`;
  let s = esc(raw);

  // `code`
  s = s.replace(/`([^`\n]+)`/g, (m, code) => put(`<code>${code}</code>`));

  // [https://example.com label]
  s = s.replace(/\[(https?:\/\/[^\s\]]+)(?:\s+([^\]]*))?\]/g, (m, url, label) => {
    const text = String(label || "").trim() || url;
    return put(`<a href="${url}" rel="nofollow noopener">${text}</a>`);
  });

  // [[Page]] or [[Page|label]]
  s = s.replace(/\[\[([^\]|]+)(?:\|([^\]]+))?\]\]/g, (m, rawTarget, label) => {
    const target = normalizeTitle(rawTarget);
    const text = String(label || "").trim() || target || rawTarget;
    if (!target) return text;
    if (isSpecial(target)) return put(`<a href="/wiki/${encodeURIComponent(target)}">${text}</a>`);
    if (!validTitle(target)) return put(`<span class="new" title="${target}">${text}</span>`);
    const slug = titleToSlug(target);
    const cls = exists.has(slug) ? "" : ` class="new"`;
    return put(`<a href="/wiki/${encodeURIComponent(slug)}"${cls} title="${target}">${text}</a>`);
  });

  // Bare URLs.
  s = s.replace(/(^|[\s(])(https?:\/\/[^\s\u0000]+)/g, (m, pre, rawUrl) => {
    let url = rawUrl;
    let trail = "";
    const tm = url.match(/[.,;:!?]+$/);
    if (tm) {
      trail = tm[0];
      url = url.slice(0, url.length - trail.length);
    }
    if (!url) return m;
    return pre + put(`<a href="${url}" rel="nofollow noopener">${url}</a>`) + trail;
  });

  // Bold and italic.
  s = s.replace(/'''([^'\n]+)'''/g, "<strong>$1</strong>");
  s = s.replace(/''([^'\n]+)''/g, "<em>$1</em>");

  // Put the links back.
  return s.replace(/\u0000(\d+)\u0000/g, (m, i) => stash[Number(i)] || "");
}

export function renderWikiText(raw, opts = {}) {
  const lines = String(raw ?? "").replace(/\r\n?/g, "\n").split("\n");
  const out = [];
  let para = [];
  let listType = null;
  let listItems = [];
  let pre = [];

  const flushPara = () => {
    if (para.length) {
      out.push(`<p>${para.map((line) => renderInline(line, opts)).join("\n")}</p>`);
      para = [];
    }
  };
  const flushList = () => {
    if (listType) {
      out.push(`<${listType}>${listItems.map((item) => `<li>${renderInline(item, opts)}</li>`).join("")}</${listType}>`);
      listType = null;
      listItems = [];
    }
  };
  const flushPre = () => {
    if (pre.length) {
      out.push(`<pre>${esc(pre.join("\n"))}</pre>`);
      pre = [];
    }
  };

  for (const line of lines) {
    if (/^\s+/.test(line) && !/^\s*[*#]\s+/.test(line)) {
      flushPara();
      flushList();
      pre.push(line.replace(/^ /, ""));
      continue;
    }
    flushPre();
    if (line.trim() === "") {
      flushPara();
      flushList();
      continue;
    }
    if (/^-{4,}\s*$/.test(line)) {
      flushPara();
      flushList();
      out.push("<hr>");
      continue;
    }
    const heading = line.match(/^(={1,6})\s*(.+?)\s*\1\s*$/);
    if (heading) {
      flushPara();
      flushList();
      const level = heading[1].length;
      out.push(`<h${level}>${renderInline(heading[2], opts)}</h${level}>`);
      continue;
    }
    const item = line.match(/^\s*([*#])\s+(.*)$/);
    if (item) {
      flushPara();
      const type = item[1] === "*" ? "ul" : "ol";
      if (listType && listType !== type) flushList();
      listType = type;
      listItems.push(item[2]);
      continue;
    }
    flushList();
    para.push(line);
  }
  flushPara();
  flushList();
  flushPre();
  return out.join("\n");
}
