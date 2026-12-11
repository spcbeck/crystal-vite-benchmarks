import fs from "node:fs";
import path from "node:path";
import zlib from "node:zlib";
import { DatabaseSync } from "node:sqlite";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const assetsDir = path.join(__dirname, "public", "build", "assets");
const seedDbPath = path.join(__dirname, "seed.db");

fs.mkdirSync(assetsDir, { recursive: true });

// 1. Generate deterministic ~24 KB minified JS bundle + precompressed Brotli (level 11)
const chunks = [
  "\"use strict\";",
  "export const VERSION=\"1.0.0\";",
  "export function createClient(baseUrl){const cache=new Map();return{baseUrl,get(id){return cache.get(id)??null},set(id,val){cache.set(id,val);return val},size(){return cache.size}}}",
];

for (let i = 0; i < 180; i += 1) {
  chunks.push(
    `export function handler_${i}(e,t){const n=e?.attributes??{};return{id:String(e?.id??${i}),type:"notes",title:String(n.title??"Note ${i}"),status:t?"published":"draft",score:(${i}*17)%97}}`
  );
}

const jsContent = Buffer.from(chunks.join("\n"), "utf8");
const jsPath = path.join(assetsDir, "app-bench.js");
const brPath = path.join(assetsDir, "app-bench.js.br");

fs.writeFileSync(jsPath, jsContent);
const brContent = zlib.brotliCompressSync(jsContent, {
  params: {
    [zlib.constants.BROTLI_PARAM_QUALITY]: 11,
  },
});
fs.writeFileSync(brPath, brContent);

// 2. Generate deterministic SQLite seed database (10 authors, 500 notes)
for (const suffix of ["", "-wal", "-shm"]) {
  const target = `${seedDbPath}${suffix}`;
  if (fs.existsSync(target)) fs.unlinkSync(target);
}

const db = new DatabaseSync(seedDbPath);
db.exec("PRAGMA foreign_keys = ON;");
db.exec("PRAGMA journal_mode = WAL;");
db.exec("PRAGMA synchronous = NORMAL;");

db.exec(`
  CREATE TABLE authors (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL,
    role TEXT NOT NULL
  );
  CREATE TABLE notes (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    title TEXT NOT NULL,
    body TEXT NOT NULL,
    status TEXT NOT NULL,
    author_id INTEGER NOT NULL REFERENCES authors(id),
    created_at TEXT NOT NULL
  );
  CREATE INDEX idx_notes_status ON notes(status);
`);

const authors = [
  [1, "Ada Lovelace", "Maintainer"],
  [2, "Sean Beck", "Creator"],
  [3, "Grace Hopper", "Compiler Architect"],
  [4, "Donald Knuth", "Reviewer"],
  [5, "Barbara Liskov", "Systems Lead"],
  [6, "Margaret Hamilton", "Flight Software"],
  [7, "Ken Thompson", "Runtime Engineer"],
  [8, "Linus Torvalds", "Kernel Maintainer"],
  [9, "Radia Perlman", "Network Protocol"],
  [10, "Alan Kay", "UI Systems"],
];

const insertAuthor = db.prepare("INSERT INTO authors (id, name, role) VALUES (?, ?, ?)");
const insertNote = db.prepare(
  "INSERT INTO notes (title, body, status, author_id, created_at) VALUES (?, ?, ?, ?, ?)"
);

db.exec("BEGIN;");
try {
  for (const [id, name, role] of authors) {
    insertAuthor.run(id, name, role);
  }
  for (let i = 1; i <= 500; i += 1) {
    const authorId = ((i - 1) % 10) + 1;
    const status = i % 5 === 0 ? "draft" : "published";
    const day = String(((i - 1) % 28) + 1).padStart(2, "0");
    const hour = String((i - 1) % 24).padStart(2, "0");
    const title = `Benchmark Note #${String(i).padStart(3, "0")}`;
    const body = `Zero-ORM JSON:API v1.1 throughput fixture record ${i} with compound relationship linkage and sparse fieldset support.`;
    const createdAt = `2026-12-${day}T${hour}:00:00Z`;
    insertNote.run(title, body, status, authorId, createdAt);
  }
  db.exec("COMMIT;");
} catch (err) {
  db.exec("ROLLBACK;");
  throw err;
}

// Checkpoint WAL into main database file before copying per server
db.exec("PRAGMA wal_checkpoint(TRUNCATE);");
db.exec("PRAGMA journal_mode = DELETE;");

const authorCount = db.prepare("SELECT COUNT(*) AS count FROM authors").get();
const noteCount = db.prepare("SELECT COUNT(*) AS count FROM notes").get();
db.close();

console.log(
  `Generated fixtures: js=${jsContent.length}B, br=${brContent.length}B, authors=${authorCount.count}, notes=${noteCount.count}`
);
