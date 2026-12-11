import crypto from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const HOST = process.env.HOST || "127.0.0.1";
const PORT = Number.parseInt(process.env.PORT || "4002", 10);
const DB_PATH = process.env.DB_PATH || path.resolve(__dirname, "../data/bench-node.db");
const PUBLIC_BUILD_DIR =
  process.env.PUBLIC_BUILD_DIR || path.resolve(__dirname, "../fixtures/public/build");
const REAL_BUILD_ROOT = fs.realpathSync(PUBLIC_BUILD_DIR);

const JSONAPI_MEDIA_TYPE = "application/vnd.api+json";
const SAFE_METHODS = new Set(["GET", "HEAD", "OPTIONS"]);
const BODY_METHODS = new Set(["POST", "PATCH", "PUT"]);
const VALID_STATUSES = new Set(["draft", "published"]);
const ALLOWED_INCLUDES = new Set(["author"]);
const ALLOWED_SORTS = new Set(["id", "title", "created_at"]);
const ALLOWED_FILTERS = new Set(["status"]);
const ALLOWED_FIELDS = {
  notes: new Set(["title", "body", "status", "created_at", "author"]),
  authors: new Set(["name", "role"]),
};

const MIME_TYPES = {
  ".js": "text/javascript; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".svg": "image/svg+xml",
  ".png": "image/png",
  ".wasm": "application/wasm",
};

const db = new DatabaseSync(DB_PATH);
db.exec("PRAGMA foreign_keys = ON;");
db.exec("PRAGMA journal_mode = WAL;");
db.exec("PRAGMA synchronous = NORMAL;");
db.exec("PRAGMA busy_timeout = 5000;");

const stmtHealth = db.prepare("SELECT 1 AS ok");
const stmtCountNotes = db.prepare("SELECT COUNT(*) AS count FROM notes");
const stmtListNotesWithAuthor = db.prepare(
  "SELECT n.id, n.title, n.body, n.status, n.author_id, n.created_at, a.name AS author_name, a.role AS author_role " +
    "FROM notes n INNER JOIN authors a ON a.id = n.author_id ORDER BY n.id ASC LIMIT ? OFFSET ?"
);
const stmtListNotesLazy = db.prepare(
  "SELECT id, title, body, status, author_id, created_at FROM notes ORDER BY id ASC LIMIT ? OFFSET ?"
);
const stmtFindAuthor = db.prepare("SELECT id, name, role FROM authors WHERE id = ? LIMIT 1");
const stmtInsertNote = db.prepare(
  "INSERT INTO notes (title, body, status, author_id, created_at) VALUES (?, ?, ?, ?, ?)"
);

function buildCsp(nonce) {
  return (
    `default-src 'self'; script-src 'self' 'nonce-${nonce}'; style-src 'self'; ` +
    "img-src 'self' data:; font-src 'self' data:; connect-src 'self'; " +
    "object-src 'none'; frame-ancestors 'none'; base-uri 'self'; form-action 'self'"
  );
}

function applySecurityHeaders(res) {
  const nonce = crypto.randomBytes(16).toString("base64");
  res.setHeader("Content-Security-Policy", buildCsp(nonce));
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.setHeader("Referrer-Policy", "strict-origin-when-cross-origin");
  res.setHeader("X-Frame-Options", "DENY");
  res.setHeader("Permissions-Policy", "geolocation=(), microphone=(), camera=()");
  res.setHeader("Cross-Origin-Opener-Policy", "same-origin");
  res.setHeader("Cross-Origin-Resource-Policy", "same-origin");
}

function sendJson(res, status, contentType, payload) {
  const body = typeof payload === "string" ? payload : JSON.stringify(payload);
  res.statusCode = status;
  res.setHeader("Content-Type", contentType);
  res.end(body);
}

function sendJsonApiError(res, status, code, title, detail, pointer) {
  const err = {
    status: String(status),
    code,
    title,
    detail,
  };
  if (pointer) {
    err.source = { pointer };
  }
  sendJson(res, status, JSONAPI_MEDIA_TYPE, {
    jsonapi: { version: "1.1" },
    errors: [err],
  });
}

function checkCsrf(req) {
  if (SAFE_METHODS.has(req.method || "GET")) return null;
  const secFetchSite = (req.headers["sec-fetch-site"] || "").toString().trim().toLowerCase();
  if (secFetchSite) {
    if (secFetchSite === "same-origin" || secFetchSite === "none") return null;
    return `Cross-origin request rejected (${secFetchSite})`;
  }
  const origin = (req.headers.origin || "").toString().trim().replace(/\/+$/, "").toLowerCase();
  if (origin) {
    const host = (req.headers.host || "").toString().trim().toLowerCase();
    try {
      const parsed = new URL(origin);
      if (parsed.host.toLowerCase() === host) return null;
    } catch {
      return "Cross-origin request from untrusted Origin";
    }
    return "Cross-origin request from untrusted Origin";
  }
  return null;
}

function validJsonApiMediaType(header) {
  const segments = header.split(";");
  const mediaType = segments[0].trim().toLowerCase();
  if (mediaType !== JSONAPI_MEDIA_TYPE) return false;
  for (let i = 1; i < segments.length; i += 1) {
    const key = segments[i].split("=", 1)[0].trim().toLowerCase();
    if (key && key !== "q" && key !== "ext" && key !== "profile") return false;
  }
  return true;
}

function acceptableJsonApi(header) {
  const trimmed = header.trim();
  if (!trimmed) return true;
  let sawJsonApi = false;
  let validJsonApi = false;
  let validWildcard = false;
  for (const part of trimmed.split(",")) {
    const segments = part.split(";");
    const range = segments[0].trim().toLowerCase();
    if (!range) continue;
    let q = 1.0;
    let paramsOk = true;
    for (let i = 1; i < segments.length; i += 1) {
      const seg = segments[i].trim().toLowerCase();
      if (seg.startsWith("q=")) {
        const parsed = Number.parseFloat(seg.slice(2));
        if (!Number.isNaN(parsed)) q = parsed;
      } else {
        const key = seg.split("=", 1)[0].trim();
        if (key && key !== "ext" && key !== "profile") paramsOk = false;
      }
    }
    if (q <= 0) continue;
    if (range === JSONAPI_MEDIA_TYPE) {
      sawJsonApi = true;
      if (paramsOk) validJsonApi = true;
    } else if (range === "*/*" || range === "application/*") {
      validWildcard = true;
    }
  }
  return sawJsonApi ? validJsonApi || validWildcard : validWildcard;
}

function resolveSafeStaticFile(relPath) {
  const cleanSegments = [];
  for (const seg of decodeURIComponent(relPath).split("/")) {
    if (!seg || seg === ".") continue;
    if (seg === "..") {
      if (cleanSegments.length === 0) return null;
      cleanSegments.pop();
    } else {
      cleanSegments.push(seg);
    }
  }
  const candidate = path.join(REAL_BUILD_ROOT, ...cleanSegments);
  try {
    const real = fs.realpathSync(candidate);
    if (real !== REAL_BUILD_ROOT && !real.startsWith(REAL_BUILD_ROOT + path.sep)) {
      return null;
    }
    return real;
  } catch {
    return null;
  }
}

function tryServeStatic(req, res, pathname) {
  if (pathname !== "/build" && !pathname.startsWith("/build/")) return false;
  const method = req.method || "GET";
  if (method !== "GET" && method !== "HEAD") return false;

  const relRaw = pathname.slice("/build".length);
  let basePath;
  try {
    basePath = resolveSafeStaticFile(relRaw);
  } catch {
    res.statusCode = 400;
    res.end();
    return true;
  }
  if (!basePath) return false;

  let baseStat;
  try {
    baseStat = fs.statSync(basePath);
    if (!baseStat.isFile()) return false;
  } catch {
    return false;
  }

  const acceptEncoding = (req.headers["accept-encoding"] || "").toString().toLowerCase();
  const brPath = `${basePath}.br`;
  const gzPath = `${basePath}.gz`;

  let brStat = null;
  let gzStat = null;
  try {
    const s = fs.statSync(brPath);
    if (s.isFile()) brStat = s;
  } catch {}
  try {
    const s = fs.statSync(gzPath);
    if (s.isFile()) gzStat = s;
  } catch {}

  let selectedPath = basePath;
  let selectedStat = baseStat;
  let encoding = "identity";
  if (brStat && acceptEncoding.includes("br")) {
    selectedPath = brPath;
    selectedStat = brStat;
    encoding = "br";
  } else if (gzStat && acceptEncoding.includes("gzip")) {
    selectedPath = gzPath;
    selectedStat = gzStat;
    encoding = "gzip";
  }

  const ext = path.extname(basePath).toLowerCase();
  const contentType = MIME_TYPES[ext] || "application/octet-stream";
  const mtimeSec = Math.floor(baseStat.mtimeMs / 1000);
  const etag = `W/"${baseStat.size}-${mtimeSec}-${encoding}"`;
  const cacheControl = pathname.startsWith("/build/assets/")
    ? "public, max-age=31536000, immutable"
    : "public, max-age=0, must-revalidate";

  res.setHeader("Content-Type", contentType);
  res.setHeader("Cache-Control", cacheControl);
  if (brStat || gzStat) res.setHeader("Vary", "Accept-Encoding");
  res.setHeader("Accept-Ranges", "bytes");
  if (encoding !== "identity") res.setHeader("Content-Encoding", encoding);
  res.setHeader("ETag", etag);
  res.setHeader("Last-Modified", baseStat.mtime.toUTCString());

  if (req.headers["if-none-match"] === etag) {
    res.statusCode = 304;
    res.end();
    return true;
  }

  const data = method === "HEAD" ? null : fs.readFileSync(selectedPath);
  res.statusCode = 200;
  res.setHeader("Content-Length", selectedStat.size);
  if (method === "HEAD") {
    res.end();
  } else {
    res.end(data);
  }
  return true;
}

function buildPaginationLinks(baseUrl, page, perPage, totalCount, rawParams) {
  const totalPages = Math.max(1, Math.ceil(totalCount / perPage));
  const pageUrl = (pageNum) => {
    const params = new URLSearchParams(rawParams);
    params.set("page[number]", String(pageNum));
    params.set("page[size]", String(perPage));
    return `${baseUrl}?${params.toString()}`;
  };
  const links = {
    self: pageUrl(page),
    first: pageUrl(1),
  };
  if (page > 1) links.prev = pageUrl(page - 1);
  if (page < totalPages) links.next = pageUrl(page + 1);
  links.last = pageUrl(totalPages);
  return links;
}

function serializeNote(row, noteFields, includeAuthor) {
  const attrs = {};
  if (!noteFields || noteFields.has("title")) attrs.title = row.title;
  if (!noteFields || noteFields.has("body")) attrs.body = row.body;
  if (!noteFields || noteFields.has("status")) attrs.status = row.status;
  if (!noteFields || noteFields.has("created_at")) attrs.created_at = row.created_at;

  const resource = {
    type: "notes",
    id: String(row.id),
  };
  if (Object.keys(attrs).length > 0) {
    resource.attributes = attrs;
  }
  if (!noteFields || noteFields.has("author")) {
    resource.relationships = {
      author: {
        data: {
          type: "authors",
          id: String(row.author_id),
        },
      },
    };
  }
  return resource;
}

function serializeAuthor(id, name, role, authorFields) {
  const attrs = {};
  if (!authorFields || authorFields.has("name")) attrs.name = name;
  if (!authorFields || authorFields.has("role")) attrs.role = role;
  const resource = {
    type: "authors",
    id: String(id),
  };
  if (Object.keys(attrs).length > 0) {
    resource.attributes = attrs;
  }
  return resource;
}

function handleListNotes(req, res, url) {
  const params = url.searchParams;
  const includeRaw = params.get("include") || "";
  const includes = includeRaw
    ? includeRaw
        .split(",")
        .map((s) => s.trim())
        .filter(Boolean)
    : [];
  for (const inc of includes) {
    if (!ALLOWED_INCLUDES.has(inc)) {
      sendJsonApiError(res, 400, "invalid_query", "Invalid Query Parameter", `Unknown include '${inc}'`);
      return;
    }
  }

  let noteFields = null;
  let authorFields = null;
  for (const [key, value] of params.entries()) {
    if (key === "fields[notes]") {
      const list = value.split(",").map((s) => s.trim()).filter(Boolean);
      for (const f of list) {
        if (!ALLOWED_FIELDS.notes.has(f)) {
          sendJsonApiError(res, 400, "invalid_query", "Invalid Query Parameter", `Unknown field '${f}'`);
          return;
        }
      }
      noteFields = new Set(list);
    } else if (key === "fields[authors]") {
      const list = value.split(",").map((s) => s.trim()).filter(Boolean);
      for (const f of list) {
        if (!ALLOWED_FIELDS.authors.has(f)) {
          sendJsonApiError(res, 400, "invalid_query", "Invalid Query Parameter", `Unknown field '${f}'`);
          return;
        }
      }
      authorFields = new Set(list);
    } else if (key === "sort") {
      for (const s of value.split(",")) {
        const name = s.replace(/^-/, "").trim();
        if (name && !ALLOWED_SORTS.has(name)) {
          sendJsonApiError(res, 400, "invalid_query", "Invalid Query Parameter", `Unknown sort '${name}'`);
          return;
        }
      }
    } else if (key.startsWith("filter[")) {
      const fk = key.slice(7, -1);
      if (!ALLOWED_FILTERS.has(fk)) {
        sendJsonApiError(res, 400, "invalid_query", "Invalid Query Parameter", `Unknown filter '${fk}'`);
        return;
      }
    } else if (!key.startsWith("page[") && key !== "include") {
      if (/^[a-z]+$/.test(key)) {
        sendJsonApiError(res, 400, "invalid_query", "Invalid Query Parameter", `Unknown parameter '${key}'`);
        return;
      }
    }
  }

  const pageNum = Math.max(1, Number.parseInt(params.get("page[number]") || "1", 10) || 1);
  const rawSize = Number.parseInt(params.get("page[size]") || "20", 10) || 20;
  const perPage = Math.min(50, Math.max(1, rawSize));
  const offset = (pageNum - 1) * perPage;
  const includeAuthor = includes.includes("author");

  const total = stmtCountNotes.get().count;
  const rows = includeAuthor
    ? stmtListNotesWithAuthor.all(perPage, offset)
    : stmtListNotesLazy.all(perPage, offset);

  const data = [];
  const includedMap = new Map();

  for (const row of rows) {
    data.push(serializeNote(row, noteFields, includeAuthor));
    if (includeAuthor && !includedMap.has(row.author_id)) {
      includedMap.set(
        row.author_id,
        serializeAuthor(row.author_id, row.author_name, row.author_role, authorFields)
      );
    }
  }

  const doc = {
    jsonapi: { version: "1.1" },
    data,
  };
  if (includeAuthor && includedMap.size > 0) {
    doc.included = Array.from(includedMap.values());
  }
  doc.links = buildPaginationLinks("/api/notes", pageNum, perPage, total, params);
  doc.meta = { total };

  sendJson(res, 200, JSONAPI_MEDIA_TYPE, doc);
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    req.on("data", (chunk) => chunks.push(chunk));
    req.on("end", () => resolve(Buffer.concat(chunks).toString("utf8")));
    req.on("error", reject);
  });
}

async function handleCreateNote(req, res) {
  let payload;
  try {
    const raw = await readBody(req);
    payload = JSON.parse(raw);
  } catch {
    sendJsonApiError(res, 400, "invalid_json", "Invalid JSON", "Malformed JSON request body");
    return;
  }

  const resource = payload?.data;
  if (!resource || typeof resource !== "object" || Array.isArray(resource)) {
    sendJsonApiError(res, 400, "invalid_document", "Invalid JSON:API Document", "Missing 'data' object", "/data");
    return;
  }
  if (resource.type !== "notes") {
    sendJsonApiError(res, 409, "type_mismatch", "Resource Type Mismatch", `Expected type 'notes', got '${resource.type}'`, "/data/type");
    return;
  }

  const attrs = resource.attributes && typeof resource.attributes === "object" ? resource.attributes : {};
  const title = typeof attrs.title === "string" ? attrs.title.trim() : "";
  const body = typeof attrs.body === "string" ? attrs.body.trim() : "";
  const status = typeof attrs.status === "string" ? attrs.status.trim() : "draft";

  const errors = [];
  if (title.length < 3) {
    errors.push({
      status: "422",
      code: "invalid_title",
      title: "Validation Failed",
      detail: "Title must be at least 3 characters",
      source: { pointer: "/data/attributes/title" },
    });
  }
  if (!body) {
    errors.push({
      status: "422",
      code: "invalid_body",
      title: "Validation Failed",
      detail: "Body cannot be blank",
      source: { pointer: "/data/attributes/body" },
    });
  }
  if (!VALID_STATUSES.has(status)) {
    errors.push({
      status: "422",
      code: "invalid_status",
      title: "Validation Failed",
      detail: "Status must be 'draft' or 'published'",
      source: { pointer: "/data/attributes/status" },
    });
  }

  const rawAuthorId = resource.relationships?.author?.data?.id;
  const parsedAuthorId = typeof rawAuthorId === "string" || typeof rawAuthorId === "number"
    ? Number.parseInt(String(rawAuthorId), 10)
    : Number.NaN;
  const author = Number.isInteger(parsedAuthorId) && parsedAuthorId > 0 ? stmtFindAuthor.get(parsedAuthorId) : null;
  if (!author) {
    errors.push({
      status: "422",
      code: "invalid_author",
      title: "Validation Failed",
      detail: "Author must reference an existing author",
      source: { pointer: "/data/relationships/author/data" },
    });
  }

  if (errors.length > 0) {
    sendJson(res, 422, JSONAPI_MEDIA_TYPE, { jsonapi: { version: "1.1" }, errors });
    return;
  }

  const createdAt = new Date().toISOString().replace(/\.\d{3}Z$/, "Z");
  const info = stmtInsertNote.run(title, body, status, author.id, createdAt);
  const noteRow = {
    id: Number(info.lastInsertRowid),
    title,
    body,
    status,
    author_id: author.id,
    created_at: createdAt,
  };

  sendJson(res, 201, JSONAPI_MEDIA_TYPE, {
    jsonapi: { version: "1.1" },
    data: serializeNote(noteRow, null, true),
    included: [serializeAuthor(author.id, author.name, author.role, null)],
  });
}

const server = http.createServer(async (req, res) => {
  try {
    applySecurityHeaders(res);

    const csrfError = checkCsrf(req);
    if (csrfError) {
      sendJson(res, 403, "application/json; charset=utf-8", { error: csrfError });
      return;
    }

    const url = new URL(req.url || "/", `http://${req.headers.host || "127.0.0.1"}`);
    const pathname = url.pathname;
    const method = req.method || "GET";

    if (pathname === "/healthz" && (method === "GET" || method === "HEAD")) {
      const row = stmtHealth.get();
      if (row && row.ok === 1) {
        res.statusCode = 200;
        res.setHeader("Content-Type", "application/json");
        res.end(method === "HEAD" ? undefined : '{"status":"ok"}');
      } else {
        res.statusCode = 503;
        res.setHeader("Content-Type", "application/json");
        res.end(method === "HEAD" ? undefined : '{"status":"error"}');
      }
      return;
    }

    if (tryServeStatic(req, res, pathname)) {
      return;
    }

    if (pathname === "/api" || pathname.startsWith("/api/")) {
      const ct = req.headers["content-type"];
      if (typeof ct === "string") {
        if (!validJsonApiMediaType(ct)) {
          sendJsonApiError(res, 415, "unsupported_media_type", "Unsupported Media Type", "Content-Type must be application/vnd.api+json");
          return;
        }
      } else if (BODY_METHODS.has(method)) {
        const cl = Number.parseInt((req.headers["content-length"] || "0").toString(), 10);
        if (req.headers["transfer-encoding"] || cl > 0) {
          sendJsonApiError(res, 415, "unsupported_media_type", "Unsupported Media Type", "Content-Type must be application/vnd.api+json");
          return;
        }
      }

      const accept = req.headers.accept;
      if (typeof accept === "string" && !acceptableJsonApi(accept)) {
        sendJsonApiError(res, 406, "not_acceptable", "Not Acceptable", "Accept header must permit application/vnd.api+json");
        return;
      }

      if (method === "GET" && pathname === "/api/notes") {
        handleListNotes(req, res, url);
        return;
      }
      if (method === "POST" && pathname === "/api/notes") {
        await handleCreateNote(req, res);
        return;
      }

      sendJsonApiError(res, 404, "not_found", "Resource Not Found", `Endpoint '${method} ${pathname}' does not exist`);
      return;
    }

    res.statusCode = 404;
    res.setHeader("Content-Type", "text/plain");
    res.end("Not Found");
  } catch (err) {
    sendJsonApiError(res, 500, "internal_error", "Internal Server Error", err instanceof Error ? err.message : "Unexpected error");
  }
});

function shutdown() {
  server.close(() => {
    db.close();
    process.exit(0);
  });
}

process.on("SIGTERM", shutdown);
process.on("SIGINT", shutdown);

server.listen(PORT, HOST, () => {
  process.stdout.write(`READY http://${HOST}:${PORT}\n`);
});
