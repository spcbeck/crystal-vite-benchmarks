import base64
from datetime import datetime, timezone
from email.utils import formatdate
import os
from pathlib import Path
import re
import secrets
import sqlite3
from typing import Any
from urllib.parse import urlencode

from fastapi import FastAPI, Request, Response
from fastapi.responses import JSONResponse
from pydantic import BaseModel

HOST = os.environ.get("HOST", "127.0.0.1")
PORT = int(os.environ.get("PORT", "4003"))
ROOT_DIR = Path(__file__).resolve().parent.parent
DB_PATH = os.environ.get("DB_PATH", str(ROOT_DIR / "data" / "bench-python.db"))
PUBLIC_BUILD_DIR = os.environ.get(
    "PUBLIC_BUILD_DIR", str(ROOT_DIR / "fixtures" / "public" / "build")
)
REAL_BUILD_ROOT = os.path.realpath(PUBLIC_BUILD_DIR)

JSONAPI_MEDIA_TYPE = "application/vnd.api+json"
SAFE_METHODS = {"GET", "HEAD", "OPTIONS"}
BODY_METHODS = {"POST", "PATCH", "PUT"}
VALID_STATUSES = {"draft", "published"}
ALLOWED_INCLUDES = {"author"}
ALLOWED_SORTS = {"id", "title", "created_at"}
ALLOWED_FILTERS = {"status"}
ALLOWED_FIELDS = {
    "notes": {"title", "body", "status", "created_at", "author"},
    "authors": {"name", "role"},
}
RESERVED_PARAM_RE = re.compile(r"^[a-z]+$")
MIME_TYPES = {
    ".js": "text/javascript; charset=utf-8",
    ".mjs": "text/javascript; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".json": "application/json; charset=utf-8",
    ".svg": "image/svg+xml",
    ".png": "image/png",
    ".wasm": "application/wasm",
}


class AuthorIdentifier(BaseModel):
    type: str = "authors"
    id: str | int


class AuthorRelationship(BaseModel):
    data: AuthorIdentifier | None = None


class NoteRelationships(BaseModel):
    author: AuthorRelationship | None = None


class NoteCreateAttributes(BaseModel):
    title: str = ""
    body: str = ""
    status: str = "draft"


class NoteCreateData(BaseModel):
    type: str
    attributes: NoteCreateAttributes = NoteCreateAttributes()
    relationships: NoteRelationships | None = None


class NoteCreateDocument(BaseModel):
    data: NoteCreateData


def open_db() -> sqlite3.Connection:
    conn = sqlite3.connect(DB_PATH, check_same_thread=False)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON")
    conn.execute("PRAGMA journal_mode = WAL")
    conn.execute("PRAGMA synchronous = NORMAL")
    conn.execute("PRAGMA busy_timeout = 5000")
    return conn


db = open_db()
app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)


def apply_security_headers(headers: Any) -> None:
    nonce = base64.b64encode(secrets.token_bytes(16)).decode("ascii")
    csp = (
        f"default-src 'self'; script-src 'self' 'nonce-{nonce}'; style-src 'self'; "
        "img-src 'self' data:; font-src 'self' data:; connect-src 'self'; "
        "object-src 'none'; frame-ancestors 'none'; base-uri 'self'; form-action 'self'"
    )
    headers["Content-Security-Policy"] = csp
    headers["X-Content-Type-Options"] = "nosniff"
    headers["Referrer-Policy"] = "strict-origin-when-cross-origin"
    headers["X-Frame-Options"] = "DENY"
    headers["Permissions-Policy"] = "geolocation=(), microphone=(), camera=()"
    headers["Cross-Origin-Opener-Policy"] = "same-origin"
    headers["Cross-Origin-Resource-Policy"] = "same-origin"


def valid_jsonapi_media_type(header: str) -> bool:
    segments = header.split(";")
    if segments[0].strip().lower() != JSONAPI_MEDIA_TYPE:
        return False
    for seg in segments[1:]:
        key = seg.split("=", 1)[0].strip().lower()
        if key and key not in {"q", "ext", "profile"}:
            return False
    return True


def acceptable_jsonapi(header: str) -> bool:
    trimmed = header.strip()
    if not trimmed:
        return True
    saw_jsonapi = False
    valid_jsonapi = False
    valid_wildcard = False
    for part in trimmed.split(","):
        segments = part.split(";")
        media_range = segments[0].strip().lower()
        if not media_range:
            continue
        q = 1.0
        params_ok = True
        for seg in segments[1:]:
            s = seg.strip().lower()
            if s.startswith("q="):
                try:
                    q = float(s[2:])
                except ValueError:
                    pass
            else:
                key = s.split("=", 1)[0].strip()
                if key and key not in {"ext", "profile"}:
                    params_ok = False
        if q <= 0:
            continue
        if media_range == JSONAPI_MEDIA_TYPE:
            saw_jsonapi = True
            if params_ok:
                valid_jsonapi = True
        elif media_range in {"*/*", "application/*"}:
            valid_wildcard = True
    return (valid_jsonapi or valid_wildcard) if saw_jsonapi else valid_wildcard


def jsonapi_error_response(
    status: int, code: str, title: str, detail: str, pointer: str | None = None
) -> JSONResponse:
    err: dict[str, Any] = {
        "status": str(status),
        "code": code,
        "title": title,
        "detail": detail,
    }
    if pointer is not None:
        err["source"] = {"pointer": pointer}
    return JSONResponse(
        status_code=status,
        media_type=JSONAPI_MEDIA_TYPE,
        content={"jsonapi": {"version": "1.1"}, "errors": [err]},
    )


@app.middleware("http")
async def security_and_media_type_middleware(request: Request, call_next: Any) -> Response:
    if request.method not in SAFE_METHODS:
        sec_fetch_site = request.headers.get("sec-fetch-site", "").strip().lower()
        if sec_fetch_site and sec_fetch_site not in {"same-origin", "none"}:
            resp = JSONResponse(
                status_code=403,
                content={"error": f"Cross-origin request rejected ({sec_fetch_site})"},
            )
            apply_security_headers(resp.headers)
            return resp

    path = request.url.path
    if path == "/api" or path.startswith("/api/"):
        ct = request.headers.get("content-type")
        if ct is not None:
            if not valid_jsonapi_media_type(ct):
                resp = jsonapi_error_response(
                    415,
                    "unsupported_media_type",
                    "Unsupported Media Type",
                    "Content-Type must be application/vnd.api+json",
                )
                apply_security_headers(resp.headers)
                return resp
        elif request.method in BODY_METHODS:
            cl = int(request.headers.get("content-length") or "0")
            if "transfer-encoding" in request.headers or cl > 0:
                resp = jsonapi_error_response(
                    415,
                    "unsupported_media_type",
                    "Unsupported Media Type",
                    "Content-Type must be application/vnd.api+json",
                )
                apply_security_headers(resp.headers)
                return resp

        accept = request.headers.get("accept")
        if accept is not None and not acceptable_jsonapi(accept):
            resp = jsonapi_error_response(
                406,
                "not_acceptable",
                "Not Acceptable",
                "Accept header must permit application/vnd.api+json",
            )
            apply_security_headers(resp.headers)
            return resp

    response = await call_next(request)
    apply_security_headers(response.headers)
    return response


@app.get("/healthz")
async def healthz(request: Request) -> Response:
    row = db.execute("SELECT 1").fetchone()
    ok = row is not None and row[0] == 1
    status = 200 if ok else 503
    body = b"" if request.method == "HEAD" else (b'{"status":"ok"}' if ok else b'{"status":"error"}')
    return Response(content=body, status_code=status, media_type="application/json")


@app.get("/build/{asset_path:path}")
async def serve_static(asset_path: str, request: Request) -> Response:
    parts: list[str] = []
    for seg in asset_path.split("/"):
        if not seg or seg == ".":
            continue
        if seg == "..":
            if not parts:
                return Response(status_code=400)
            parts.pop()
        else:
            parts.append(seg)

    candidate = os.path.join(REAL_BUILD_ROOT, *parts)
    real = os.path.realpath(candidate)
    if real != REAL_BUILD_ROOT and not real.startswith(REAL_BUILD_ROOT + os.sep):
        return Response(status_code=404)
    if not os.path.isfile(real):
        return Response(status_code=404)

    base_stat = os.stat(real)
    accept_encoding = request.headers.get("accept-encoding", "").lower()
    br_path = f"{real}.br"
    gz_path = f"{real}.gz"
    has_br = os.path.isfile(br_path)
    has_gz = os.path.isfile(gz_path)

    selected_path = real
    selected_stat = base_stat
    encoding = "identity"
    if has_br and "br" in accept_encoding:
        selected_path = br_path
        selected_stat = os.stat(br_path)
        encoding = "br"
    elif has_gz and "gzip" in accept_encoding:
        selected_path = gz_path
        selected_stat = os.stat(gz_path)
        encoding = "gzip"

    ext = os.path.splitext(real)[1].lower()
    content_type = MIME_TYPES.get(ext, "application/octet-stream")
    etag = f'W/"{base_stat.st_size}-{int(base_stat.st_mtime)}-{encoding}"'
    cache_control = (
        "public, max-age=31536000, immutable"
        if request.url.path.startswith("/build/assets/")
        else "public, max-age=0, must-revalidate"
    )

    headers: dict[str, str] = {
        "Content-Type": content_type,
        "Cache-Control": cache_control,
        "Accept-Ranges": "bytes",
        "ETag": etag,
        "Last-Modified": formatdate(base_stat.st_mtime, usegmt=True),
    }
    if has_br or has_gz:
        headers["Vary"] = "Accept-Encoding"
    if encoding != "identity":
        headers["Content-Encoding"] = encoding

    if request.headers.get("if-none-match") == etag:
        return Response(status_code=304, headers=headers)

    if request.method == "HEAD":
        headers["Content-Length"] = str(selected_stat.st_size)
        return Response(status_code=200, headers=headers)

    with open(selected_path, "rb") as fh:
        data = fh.read()
    return Response(content=data, status_code=200, headers=headers, media_type=content_type)


def serialize_note(row: sqlite3.Row, note_fields: set[str] | None) -> dict[str, Any]:
    attrs: dict[str, Any] = {}
    if note_fields is None or "title" in note_fields:
        attrs["title"] = row["title"]
    if note_fields is None or "body" in note_fields:
        attrs["body"] = row["body"]
    if note_fields is None or "status" in note_fields:
        attrs["status"] = row["status"]
    if note_fields is None or "created_at" in note_fields:
        attrs["created_at"] = row["created_at"]

    resource: dict[str, Any] = {
        "type": "notes",
        "id": str(row["id"]),
    }
    if attrs:
        resource["attributes"] = attrs
    if note_fields is None or "author" in note_fields:
        resource["relationships"] = {
            "author": {
                "data": {
                    "type": "authors",
                    "id": str(row["author_id"]),
                }
            }
        }
    return resource


def serialize_author(
    author_id: int, name: str, role: str, author_fields: set[str] | None
) -> dict[str, Any]:
    attrs: dict[str, Any] = {}
    if author_fields is None or "name" in author_fields:
        attrs["name"] = name
    if author_fields is None or "role" in author_fields:
        attrs["role"] = role
    resource: dict[str, Any] = {
        "type": "authors",
        "id": str(author_id),
    }
    if attrs:
        resource["attributes"] = attrs
    return resource


def build_pagination_links(
    base_url: str,
    page: int,
    per_page: int,
    total_count: int,
    query_items: list[tuple[str, str]],
) -> dict[str, str]:
    total_pages = max(1, (total_count + per_page - 1) // per_page)
    base_params = [(k, v) for k, v in query_items if not k.startswith("page[")]

    def page_url(page_num: int) -> str:
        items = list(base_params)
        items.append(("page[number]", str(page_num)))
        items.append(("page[size]", str(per_page)))
        return f"{base_url}?{urlencode(items)}"

    links: dict[str, str] = {
        "self": page_url(page),
        "first": page_url(1),
    }
    if page > 1:
        links["prev"] = page_url(page - 1)
    if page < total_pages:
        links["next"] = page_url(page + 1)
    links["last"] = page_url(total_pages)
    return links


@app.get("/api/notes")
async def list_notes(request: Request) -> JSONResponse:
    params = request.query_params
    include_raw = params.get("include", "")
    includes = [s.strip() for s in include_raw.split(",") if s.strip()] if include_raw else []
    for inc in includes:
        if inc not in ALLOWED_INCLUDES:
            return jsonapi_error_response(
                400, "invalid_query", "Invalid Query Parameter", f"Unknown include '{inc}'"
            )

    note_fields: set[str] | None = None
    author_fields: set[str] | None = None
    for key, value in params.multi_items():
        if key == "fields[notes]":
            cols = [s.strip() for s in value.split(",") if s.strip()]
            for col in cols:
                if col not in ALLOWED_FIELDS["notes"]:
                    return jsonapi_error_response(
                        400, "invalid_query", "Invalid Query Parameter", f"Unknown field '{col}'"
                    )
            note_fields = set(cols)
        elif key == "fields[authors]":
            cols = [s.strip() for s in value.split(",") if s.strip()]
            for col in cols:
                if col not in ALLOWED_FIELDS["authors"]:
                    return jsonapi_error_response(
                        400, "invalid_query", "Invalid Query Parameter", f"Unknown field '{col}'"
                    )
            author_fields = set(cols)
        elif key == "sort":
            for s in value.split(","):
                name = s.lstrip("-").strip()
                if name and name not in ALLOWED_SORTS:
                    return jsonapi_error_response(
                        400, "invalid_query", "Invalid Query Parameter", f"Unknown sort '{name}'"
                    )
        elif key.startswith("filter["):
            fk = key[7:-1]
            if fk not in ALLOWED_FILTERS:
                return jsonapi_error_response(
                    400, "invalid_query", "Invalid Query Parameter", f"Unknown filter '{fk}'"
                )
        elif not key.startswith("page[") and key != "include":
            if RESERVED_PARAM_RE.match(key):
                return jsonapi_error_response(
                    400, "invalid_query", "Invalid Query Parameter", f"Unknown parameter '{key}'"
                )

    try:
        page_num = max(1, int(params.get("page[number]") or "1"))
    except ValueError:
        page_num = 1
    try:
        raw_size = int(params.get("page[size]") or "20")
    except ValueError:
        raw_size = 20
    per_page = min(50, max(1, raw_size))
    offset = (page_num - 1) * per_page
    include_author = "author" in includes

    total = db.execute("SELECT COUNT(*) FROM notes").fetchone()[0]
    if include_author:
        rows = db.execute(
            "SELECT n.id, n.title, n.body, n.status, n.author_id, n.created_at, "
            "a.name AS author_name, a.role AS author_role "
            "FROM notes n INNER JOIN authors a ON a.id = n.author_id "
            "ORDER BY n.id ASC LIMIT ? OFFSET ?",
            (per_page, offset),
        ).fetchall()
    else:
        rows = db.execute(
            "SELECT id, title, body, status, author_id, created_at "
            "FROM notes ORDER BY id ASC LIMIT ? OFFSET ?",
            (per_page, offset),
        ).fetchall()

    data: list[dict[str, Any]] = []
    included_map: dict[int, dict[str, Any]] = {}
    for row in rows:
        data.append(serialize_note(row, note_fields))
        if include_author:
            aid = row["author_id"]
            if aid not in included_map:
                included_map[aid] = serialize_author(
                    aid, row["author_name"], row["author_role"], author_fields
                )

    doc: dict[str, Any] = {
        "jsonapi": {"version": "1.1"},
        "data": data,
    }
    if include_author and included_map:
        doc["included"] = list(included_map.values())
    doc["links"] = build_pagination_links(
        "/api/notes", page_num, per_page, total, list(params.multi_items())
    )
    doc["meta"] = {"total": total}
    return JSONResponse(status_code=200, media_type=JSONAPI_MEDIA_TYPE, content=doc)


@app.post("/api/notes")
async def create_note(request: Request) -> JSONResponse:
    raw = await request.body()
    try:
        doc = NoteCreateDocument.model_validate_json(raw)
    except Exception as exc:
        return jsonapi_error_response(
            400, "invalid_document", "Invalid JSON:API Document", str(exc), "/data"
        )

    if doc.data.type != "notes":
        return jsonapi_error_response(
            409,
            "type_mismatch",
            "Resource Type Mismatch",
            f"Expected type 'notes', got '{doc.data.type}'",
            "/data/type",
        )

    title = doc.data.attributes.title.strip()
    body = doc.data.attributes.body.strip()
    status = doc.data.attributes.status.strip()

    errors: list[dict[str, Any]] = []
    if len(title) < 3:
        errors.append(
            {
                "status": "422",
                "code": "invalid_title",
                "title": "Validation Failed",
                "detail": "Title must be at least 3 characters",
                "source": {"pointer": "/data/attributes/title"},
            }
        )
    if not body:
        errors.append(
            {
                "status": "422",
                "code": "invalid_body",
                "title": "Validation Failed",
                "detail": "Body cannot be blank",
                "source": {"pointer": "/data/attributes/body"},
            }
        )
    if status not in VALID_STATUSES:
        errors.append(
            {
                "status": "422",
                "code": "invalid_status",
                "title": "Validation Failed",
                "detail": "Status must be 'draft' or 'published'",
                "source": {"pointer": "/data/attributes/status"},
            }
        )

    author_row = None
    raw_author_id = (
        doc.data.relationships.author.data.id
        if doc.data.relationships and doc.data.relationships.author and doc.data.relationships.author.data
        else None
    )
    if raw_author_id is not None:
        try:
            author_id_int = int(raw_author_id)
            author_row = db.execute(
                "SELECT id, name, role FROM authors WHERE id = ? LIMIT 1", (author_id_int,)
            ).fetchone()
        except ValueError:
            author_row = None

    if author_row is None:
        errors.append(
            {
                "status": "422",
                "code": "invalid_author",
                "title": "Validation Failed",
                "detail": "Author must reference an existing author",
                "source": {"pointer": "/data/relationships/author/data"},
            }
        )

    if errors:
        return JSONResponse(
            status_code=422,
            media_type=JSONAPI_MEDIA_TYPE,
            content={"jsonapi": {"version": "1.1"}, "errors": errors},
        )

    assert author_row is not None
    created_at = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    cursor = db.execute(
        "INSERT INTO notes (title, body, status, author_id, created_at) VALUES (?, ?, ?, ?, ?)",
        (title, body, status, author_row["id"], created_at),
    )
    db.commit()
    note_row = {
        "id": cursor.lastrowid,
        "title": title,
        "body": body,
        "status": status,
        "author_id": author_row["id"],
        "created_at": created_at,
    }

    return JSONResponse(
        status_code=201,
        media_type=JSONAPI_MEDIA_TYPE,
        content={
            "jsonapi": {"version": "1.1"},
            "data": serialize_note(note_row, None),  # type: ignore[arg-type]
            "included": [
                serialize_author(author_row["id"], author_row["name"], author_row["role"], None)
            ],
        },
    )
