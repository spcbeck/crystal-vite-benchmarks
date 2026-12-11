require "http/server"
require "http_security"
require "jsonapi"
require "socket"
require "sqlite3"
require "static_assets"

module Bench
  record AuthorRecord, id : Int32, name : String, role : String

  record NoteRecord,
    id : Int32,
    title : String,
    body : String,
    status : String,
    author_id : Int32,
    created_at : String

  struct NoteCreateAttributes
    include JSON::Serializable

    getter title : String
    getter body : String
    getter status : String = "draft"
  end

  struct AuthorResource
    include JSONAPI::Resource

    jsonapi_type "authors"
    jsonapi_attributes :name, :role

    getter id : String
    getter name : String
    getter role : String

    def initialize(id : Int32, @name : String, @role : String)
      @id = id.to_s
    end

    def initialize(record : AuthorRecord)
      @id = record.id.to_s
      @name = record.name
      @role = record.role
    end

    def jsonapi_id : String
      @id
    end
  end

  struct NoteResource
    include JSONAPI::Resource

    jsonapi_type "notes"
    jsonapi_attributes :title, :body, :status, :created_at
    jsonapi_has_one :author

    getter id : String
    getter title : String
    getter body : String
    getter status : String
    getter created_at : String
    getter author : AuthorResource | JSONAPI::ResourceRef

    def initialize(
      id : Int32,
      @title : String,
      @body : String,
      @status : String,
      @created_at : String,
      @author : AuthorResource | JSONAPI::ResourceRef,
    )
      @id = id.to_s
    end

    def initialize(record : NoteRecord, @author : AuthorResource | JSONAPI::ResourceRef)
      @id = record.id.to_s
      @title = record.title
      @body = record.body
      @status = record.status
      @created_at = record.created_at
    end

    def jsonapi_id : String
      @id
    end
  end

  class SQLiteBenchStore
    @mutex : Mutex
    @db : DB::Database
    @conn : DB::Connection
    @stmt_health : DB::Statement
    @stmt_count_notes : DB::Statement
    @stmt_list_with_authors : DB::Statement
    @stmt_list_lazy : DB::Statement
    @stmt_find_author : DB::Statement
    @stmt_insert_note : DB::Statement

    def initialize(db_path : String)
      @mutex = Mutex.new
      @db = DB.open("sqlite3://#{db_path}?initial_pool_size=1&max_pool_size=1")
      @conn = @db.checkout
      @conn.exec("PRAGMA foreign_keys = ON")
      @conn.exec("PRAGMA journal_mode = WAL")
      @conn.exec("PRAGMA synchronous = NORMAL")
      @conn.exec("PRAGMA busy_timeout = 5000")

      @stmt_health = @conn.build("SELECT 1")
      @stmt_count_notes = @conn.build("SELECT COUNT(*) FROM notes")
      @stmt_list_with_authors = @conn.build(
        "SELECT n.id, n.title, n.body, n.status, n.author_id, n.created_at, a.name, a.role " \
        "FROM notes n INNER JOIN authors a ON a.id = n.author_id " \
        "ORDER BY n.id ASC LIMIT ? OFFSET ?"
      )
      @stmt_list_lazy = @conn.build(
        "SELECT id, title, body, status, author_id, created_at " \
        "FROM notes ORDER BY id ASC LIMIT ? OFFSET ?"
      )
      @stmt_find_author = @conn.build("SELECT id, name, role FROM authors WHERE id = ? LIMIT 1")
      @stmt_insert_note = @conn.build(
        "INSERT INTO notes (title, body, status, author_id, created_at) VALUES (?, ?, ?, ?, ?)"
      )
    end

    def healthy? : Bool
      @mutex.synchronize do
        @stmt_health.scalar.as(Int64) == 1
      end
    end

    def list_notes_with_authors(limit : Int32, offset : Int32) : {Int64, Array(NoteResource)}
      @mutex.synchronize do
        total = @stmt_count_notes.scalar.as(Int64)
        authors_cache = Hash(Int32, AuthorResource).new(initial_capacity: 16)
        notes = Array(NoteResource).new(limit)

        @stmt_list_with_authors.query(limit, offset) do |rows|
          rows.each do
            note_id = rows.read(Int32)
            title = rows.read(String)
            body = rows.read(String)
            status = rows.read(String)
            author_id = rows.read(Int32)
            created_at = rows.read(String)
            author_name = rows.read(String)
            author_role = rows.read(String)

            author = authors_cache[author_id]? || begin
              created = AuthorResource.new(author_id, author_name, author_role)
              authors_cache[author_id] = created
              created
            end
            notes << NoteResource.new(note_id, title, body, status, created_at, author)
          end
        end

        {total, notes}
      end
    end

    def list_notes_lazy(limit : Int32, offset : Int32) : {Int64, Array(NoteResource)}
      @mutex.synchronize do
        total = @stmt_count_notes.scalar.as(Int64)
        notes = Array(NoteResource).new(limit)

        @stmt_list_lazy.query(limit, offset) do |rows|
          rows.each do
            note_id = rows.read(Int32)
            title = rows.read(String)
            body = rows.read(String)
            status = rows.read(String)
            author_id = rows.read(Int32)
            created_at = rows.read(String)
            notes << NoteResource.new(note_id, title, body, status, created_at, JSONAPI.ref("authors", author_id))
          end
        end

        {total, notes}
      end
    end

    def create_note_for_author(
      author_id : Int32,
      title : String,
      body : String,
      status : String,
      created_at : String,
    ) : NoteResource?
      @mutex.synchronize do
        author = find_author_locked(author_id)
        return if author.nil?

        result = @stmt_insert_note.exec(title, body, status, author_id, created_at)
        NoteResource.new(
          result.last_insert_id.to_i32,
          title,
          body,
          status,
          created_at,
          author,
        )
      end
    end

    def close : Nil
      @mutex.synchronize do
        @stmt_health.close
        @stmt_count_notes.close
        @stmt_list_with_authors.close
        @stmt_list_lazy.close
        @stmt_find_author.close
        @stmt_insert_note.close
        @conn.release
        @db.close
      end
    end

    private def find_author_locked(author_id : Int32) : AuthorResource?
      @stmt_find_author.query(author_id) do |rows|
        return unless rows.move_next

        AuthorResource.new(
          rows.read(Int32),
          rows.read(String),
          rows.read(String),
        )
      end
    end
  end

  class HealthHandler
    include HTTP::Handler

    def initialize(@store : SQLiteBenchStore)
    end

    def call(context : HTTP::Server::Context) : Nil
      req = context.request
      unless req.path == "/healthz" && (req.method == "GET" || req.method == "HEAD")
        call_next(context)
        return
      end

      ok = @store.healthy?
      context.response.content_type = "application/json"
      if ok
        context.response.status = HTTP::Status::OK
        context.response.print(%( {"status":"ok"} ).strip) unless req.method == "HEAD"
      else
        context.response.status = HTTP::Status::SERVICE_UNAVAILABLE
        context.response.print(%( {"status":"error"} ).strip) unless req.method == "HEAD"
      end
    end
  end

  class BenchAPIHandler
    include HTTP::Handler

    VALID_STATUSES = Set{"draft", "published"}
    ALLOWED_FIELDS = {
      "notes"   => ["title", "body", "status", "created_at", "author"],
      "authors" => ["name", "role"],
    }
    ALLOWED_INCLUDES = ["author"]
    ALLOWED_SORTS    = ["id", "title", "created_at"]
    ALLOWED_FILTERS  = ["status"]

    def initialize(@store : SQLiteBenchStore)
    end

    def call(context : HTTP::Server::Context) : Nil
      path = context.request.path
      unless path == "/api" || path.starts_with?("/api/")
        call_next(context)
        return
      end

      method = context.request.method
      if method == "GET" && path == "/api/notes"
        list_notes(context)
      elsif method == "POST" && path == "/api/notes"
        create_note(context)
      else
        err = JSONAPI::ErrorObject.new(
          status: HTTP::Status::NOT_FOUND,
          code: "not_found",
          title: "Resource Not Found",
          detail: "Endpoint '#{method} #{path}' does not exist",
        )
        JSONAPI.render_errors(context, [err], HTTP::Status::NOT_FOUND)
      end
    rescue ex : JSONAPI::Error
      JSONAPI.render_error(context, ex)
    end

    private def list_notes(context : HTTP::Server::Context) : Nil
      query = JSONAPI.parse_query(context.request).validate!(
        allowed_includes: ALLOWED_INCLUDES,
        allowed_sorts: ALLOWED_SORTS,
        allowed_filters: ALLOWED_FILTERS,
        allowed_fields: ALLOWED_FIELDS,
      )

      page = Math.max(1, query.page_number || 1)
      per_page = (query.page_size || 20).clamp(1, 50)
      offset = (page - 1) * per_page

      total, resources = if query.include?("author")
                           @store.list_notes_with_authors(per_page, offset)
                         else
                           @store.list_notes_lazy(per_page, offset)
                         end

      links = JSONAPI::PaginationLinks.build(
        "/api/notes",
        page: page,
        per_page: per_page,
        total_count: total,
        query: context.request.query_params,
      )
      meta = {"total" => JSON::Any.new(total)}

      JSONAPI.render(context, resources, query: query, links: links, meta: meta)
    end

    private def create_note(context : HTTP::Server::Context) : Nil
      raw_body = context.request.body.try(&.gets_to_end) || ""
      input = JSONAPI.deserialize(raw_body, expected_type: "notes")
      attrs = input.attributes_as(NoteCreateAttributes)

      title = attrs.title.strip
      body = attrs.body.strip
      status = attrs.status.strip

      errors = [] of JSONAPI::ErrorObject
      if title.size < 3
        errors << validation_error("/data/attributes/title", "invalid_title", "Title must be at least 3 characters")
      end
      if body.empty?
        errors << validation_error("/data/attributes/body", "invalid_body", "Body cannot be blank")
      end
      unless VALID_STATUSES.includes?(status)
        errors << validation_error("/data/attributes/status", "invalid_status", "Status must be 'draft' or 'published'")
      end

      author_id = input.relationship_id("author").try(&.to_i32?)
      if author_id.nil? || author_id <= 0
        errors << validation_error("/data/relationships/author/data", "invalid_author", "Author must reference an existing author")
      end

      if !errors.empty? || author_id.nil?
        JSONAPI.render_errors(context, errors, HTTP::Status::UNPROCESSABLE_ENTITY)
        return
      end

      created_at = Time.utc.to_rfc3339
      resource = @store.create_note_for_author(author_id, title, body, status, created_at)
      if resource.nil?
        errors << validation_error("/data/relationships/author/data", "invalid_author", "Author must reference an existing author")
        JSONAPI.render_errors(context, errors, HTTP::Status::UNPROCESSABLE_ENTITY)
        return
      end

      JSONAPI.render(context, resource, status: HTTP::Status::CREATED, includes: ALLOWED_INCLUDES)
    end

    private def validation_error(pointer : String, code : String, detail : String) : JSONAPI::ErrorObject
      JSONAPI::ErrorObject.new(
        status: HTTP::Status::UNPROCESSABLE_ENTITY,
        code: code,
        title: "Validation Failed",
        detail: detail,
        source: JSONAPI::ErrorSource.new(pointer: pointer),
      )
    end
  end
end

host = ENV["HOST"]? || "127.0.0.1"
port = (ENV["PORT"]? || "4001").to_i32
db_path = ENV["DB_PATH"]? || File.expand_path("../../data/bench-crystal.db", __DIR__)
public_build_dir = ENV["PUBLIC_BUILD_DIR"]? || File.expand_path("../../fixtures/public/build", __DIR__)

store = Bench::SQLiteBenchStore.new(db_path)

handlers = [
  HTTPSecurity.headers(&.csp=(HTTPSecurity::CSP.strict)),
  HTTPSecurity.csrf,
  Bench::HealthHandler.new(store),
  StaticAssets.handler(public_dir: public_build_dir, url_prefix: "/build"),
  JSONAPI::MediaTypeHandler.new(prefix: "/api"),
  Bench::BenchAPIHandler.new(store),
] of HTTP::Handler

server = HTTP::Server.new(handlers)
Process.on_terminate { server.close }

begin
  tcp_server = TCPServer.new(host, port)
  tcp_server.tcp_nodelay = true
  address = server.bind(tcp_server)
  puts "READY http://#{address}"
  STDOUT.flush
  server.listen
ensure
  store.close
end
