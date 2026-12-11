require "file_utils"
require "http/client"
require "json"
require "option_parser"

module BenchHarness
  record ScenarioSpec,
    id : String,
    label : String,
    method : String,
    path : String,
    headers : HTTP::Headers,
    body : String? = nil

  record TargetSpec,
    id : String,
    label : String,
    runtime_version : String,
    port : Int32,
    cmd : String,
    args : Array(String)

  record WorkerResult,
    requests : Int64,
    bytes : Int64,
    errors : Int64,
    latencies_us : Array(Float64)

  struct ScenarioMetrics
    include JSON::Serializable

    getter scenario_id : String
    getter scenario_label : String
    getter requests : Int64
    getter errors : Int64
    getter elapsed_s : Float64
    getter req_per_sec : Float64
    getter p50_ms : Float64
    getter p95_ms : Float64
    getter p99_ms : Float64
    getter mb_per_sec : Float64

    def initialize(
      @scenario_id : String,
      @scenario_label : String,
      @requests : Int64,
      @errors : Int64,
      @elapsed_s : Float64,
      @req_per_sec : Float64,
      @p50_ms : Float64,
      @p95_ms : Float64,
      @p99_ms : Float64,
      @mb_per_sec : Float64,
    )
    end
  end

  struct TargetReport
    include JSON::Serializable

    getter id : String
    getter label : String
    getter runtime_version : String
    getter cold_start_ms : Float64
    getter rss_mb : Float64
    getter scenarios : Array(ScenarioMetrics)

    def initialize(
      @id : String,
      @label : String,
      @runtime_version : String,
      @cold_start_ms : Float64,
      @rss_mb : Float64,
      @scenarios : Array(ScenarioMetrics),
    )
    end
  end

  struct FullReport
    include JSON::Serializable

    getter generated_at : String
    getter cpu : String
    getter cpu_cores : Int32
    getter memory_gb : Float64
    getter os : String
    getter concurrency : Int32
    getter warmup_s : Int32
    getter duration_s : Int32
    getter targets : Array(TargetReport)

    def initialize(
      @generated_at : String,
      @cpu : String,
      @cpu_cores : Int32,
      @memory_gb : Float64,
      @os : String,
      @concurrency : Int32,
      @warmup_s : Int32,
      @duration_s : Int32,
      @targets : Array(TargetReport),
    )
    end
  end

  def self.run_cmd(cmd : String, args : Array(String) = [] of String) : String
    stdout = IO::Memory.new
    status = Process.run(cmd, args, output: stdout)
    return "" unless status.success?
    stdout.to_s.strip
  end

  def self.build_scenarios : Array(ScenarioSpec)
    base_headers = HTTP::Headers{
      "Accept"     => "application/vnd.api+json",
      "Connection" => "keep-alive",
    }

    brotli_headers = HTTP::Headers{
      "Accept-Encoding" => "br",
      "Connection"      => "keep-alive",
    }

    post_headers = HTTP::Headers{
      "Content-Type"   => "application/vnd.api+json",
      "Accept"         => "application/vnd.api+json",
      "Sec-Fetch-Site" => "same-origin",
      "Connection"     => "keep-alive",
    }

    post_body = {
      "data" => {
        "type"       => "notes",
        "attributes" => {
          "title"  => "Benchmark Created Note",
          "body"   => "Inserted during live JSON:API v1.1 write benchmark.",
          "status" => "published",
        },
        "relationships" => {
          "author" => {
            "data" => {
              "type" => "authors",
              "id"   => "2",
            },
          },
        },
      },
    }.to_json

    [
      ScenarioSpec.new(
        id: "healthz",
        label: "GET /healthz (Security + SQLite SELECT 1)",
        method: "GET",
        path: "/healthz",
        headers: HTTP::Headers{"Connection" => "keep-alive"},
      ),
      ScenarioSpec.new(
        id: "notes_compound",
        label: "GET /api/notes?include=author&page[size]=20",
        method: "GET",
        path: "/api/notes?include=author&page[number]=1&page[size]=20",
        headers: base_headers,
      ),
      ScenarioSpec.new(
        id: "notes_sparse",
        label: "GET /api/notes?fields[notes]=title,status,author&page[size]=20",
        method: "GET",
        path: "/api/notes?fields[notes]=title,status,author&page[number]=1&page[size]=20",
        headers: base_headers,
      ),
      ScenarioSpec.new(
        id: "static_brotli",
        label: "GET /build/assets/app-bench.js (Brotli static)",
        method: "GET",
        path: "/build/assets/app-bench.js",
        headers: brotli_headers,
      ),
      ScenarioSpec.new(
        id: "notes_create",
        label: "POST /api/notes (JSON:API write + SQLite INSERT)",
        method: "POST",
        path: "/api/notes",
        headers: post_headers,
        body: post_body,
      ),
    ]
  end

  def self.verify_security_headers(target_id : String, scenario_id : String, headers : HTTP::Headers) : Nil
    csp = headers["Content-Security-Policy"]? || ""
    unless csp.includes?("'nonce-") && headers["X-Content-Type-Options"]? == "nosniff" && headers["X-Frame-Options"]? == "DENY"
      raise "#{target_id} [#{scenario_id}]: missing/invalid security headers (CSP=#{csp.inspect})"
    end
  end

  def self.verify_scenario(
    target : TargetSpec,
    scenario : ScenarioSpec,
    expected_br_size : Int64,
  ) : Nil
    client = HTTP::Client.new("127.0.0.1", target.port)
    client.compress = false
    client.read_timeout = 5.seconds

    response = if body = scenario.body
                 client.exec(scenario.method, scenario.path, headers: scenario.headers, body: body)
               else
                 client.exec(scenario.method, scenario.path, headers: scenario.headers)
               end
    verify_security_headers(target.id, scenario.id, response.headers)

    case scenario.id
    when "healthz"        then verify_healthz(target.id, response)
    when "notes_compound" then verify_notes_compound(target.id, response)
    when "notes_sparse"   then verify_notes_sparse(target.id, response)
    when "static_brotli"  then verify_static_brotli(target.id, response, expected_br_size)
    when "notes_create"   then verify_notes_create(target.id, response)
    end
  ensure
    client.try(&.close)
  end

  def self.verify_healthz(target_id : String, response : HTTP::Client::Response) : Nil
    raise "#{target_id} healthz status=#{response.status_code}" unless response.status_code == 200
    ct = response.headers["Content-Type"]? || ""
    raise "#{target_id} healthz Content-Type=#{ct}" unless ct.includes?("application/json")
    json = JSON.parse(response.body)
    raise "#{target_id} healthz body=#{response.body}" unless json["status"]?.try(&.as_s?) == "ok"
  end

  def self.verify_notes_compound(target_id : String, response : HTTP::Client::Response) : Nil
    raise "#{target_id} notes_compound status=#{response.status_code}" unless response.status_code == 200
    ct = response.headers["Content-Type"]? || ""
    raise "#{target_id} notes_compound Content-Type=#{ct}" unless ct.includes?("application/vnd.api+json")
    json = JSON.parse(response.body)
    raise "#{target_id} notes_compound data.size=#{json["data"].as_a.size}" unless json["data"].as_a.size == 20
    included = json["included"]?.try(&.as_a?)
    raise "#{target_id} notes_compound missing included" if included.nil? || included.empty?
    total = json["meta"]?.try(&.["total"]?.try(&.as_i64?))
    raise "#{target_id} notes_compound meta.total=#{total.inspect}" unless total == 500_i64
    next_link = json["links"]?.try(&.["next"]?.try(&.as_s?))
    raise "#{target_id} notes_compound missing links.next" if next_link.nil?
  end

  def self.verify_notes_sparse(target_id : String, response : HTTP::Client::Response) : Nil
    raise "#{target_id} notes_sparse status=#{response.status_code}" unless response.status_code == 200
    ct = response.headers["Content-Type"]? || ""
    raise "#{target_id} notes_sparse Content-Type=#{ct}" unless ct.includes?("application/vnd.api+json")
    json = JSON.parse(response.body)
    raise "#{target_id} notes_sparse unexpected included" unless json["included"]?.nil?
    data = json["data"].as_a
    raise "#{target_id} notes_sparse data.size=#{data.size}" unless data.size == 20
    attr_keys = data.first["attributes"].as_h.keys.sort!
    raise "#{target_id} notes_sparse attr_keys=#{attr_keys}" unless attr_keys == ["status", "title"]
    rel_type = data.first["relationships"]["author"]["data"]["type"].as_s
    raise "#{target_id} notes_sparse rel_type=#{rel_type}" unless rel_type == "authors"
  end

  def self.verify_static_brotli(
    target_id : String,
    response : HTTP::Client::Response,
    expected_br_size : Int64,
  ) : Nil
    raise "#{target_id} static_brotli status=#{response.status_code}" unless response.status_code == 200
    raise "#{target_id} static_brotli encoding=#{response.headers["Content-Encoding"]?}" unless response.headers["Content-Encoding"]? == "br"
    cc = response.headers["Cache-Control"]? || ""
    raise "#{target_id} static_brotli Cache-Control=#{cc}" unless cc.includes?("immutable")
    raise "#{target_id} static_brotli Vary=#{response.headers["Vary"]?}" unless response.headers["Vary"]? == "Accept-Encoding"
    raise "#{target_id} static_brotli missing ETag" unless response.headers["ETag"]?
    unless response.body.bytesize.to_i64 == expected_br_size
      raise "#{target_id} static_brotli bytes=#{response.body.bytesize}, expected #{expected_br_size}"
    end
  end

  def self.verify_notes_create(target_id : String, response : HTTP::Client::Response) : Nil
    raise "#{target_id} notes_create status=#{response.status_code} body=#{response.body}" unless response.status_code == 201
    ct = response.headers["Content-Type"]? || ""
    raise "#{target_id} notes_create Content-Type=#{ct}" unless ct.includes?("application/vnd.api+json")
    json = JSON.parse(response.body)
    raise "#{target_id} notes_create type" unless json["data"]["type"].as_s == "notes"
    raise "#{target_id} notes_create title" unless json["data"]["attributes"]["title"].as_s == "Benchmark Created Note"
    included = json["included"]?.try(&.as_a?)
    raise "#{target_id} notes_create included" if included.nil? || included.size != 1
  end

  def self.execute_phase(
    port : Int32,
    scenario : ScenarioSpec,
    concurrency : Int32,
    seconds : Int32,
    record_latencies : Bool,
  ) : {Array(WorkerResult), Float64}
    done = Channel(WorkerResult).new(concurrency)
    start_instant = Time.instant
    stop_at = start_instant + seconds.seconds

    concurrency.times do
      spawn do
        client = HTTP::Client.new("127.0.0.1", port)
        client.compress = false
        client.read_timeout = 5.seconds

        requests = 0_i64
        bytes = 0_i64
        errors = 0_i64
        latencies = record_latencies ? Array(Float64).new(4096) : [] of Float64
        expected_status = scenario.method == "POST" ? 201 : 200

        while Time.instant < stop_at
          t0 = Time.instant
          begin
            response = if body = scenario.body
                         client.exec(scenario.method, scenario.path, headers: scenario.headers, body: body)
                       else
                         client.exec(scenario.method, scenario.path, headers: scenario.headers)
                       end
            dt_us = (Time.instant - t0).total_microseconds
            if response.status_code == expected_status
              requests += 1
              bytes += response.body.bytesize
              latencies << dt_us if record_latencies
            else
              errors += 1
            end
          rescue Exception
            errors += 1
            client.close
            client = HTTP::Client.new("127.0.0.1", port)
            client.compress = false
            client.read_timeout = 5.seconds
          end
        end

        client.close
        done.send(WorkerResult.new(requests, bytes, errors, latencies))
      end
    end

    results = Array(WorkerResult).new(concurrency) { done.receive }
    elapsed_s = (Time.instant - start_instant).total_seconds
    {results, elapsed_s}
  end

  def self.percentile(sorted : Array(Float64), pct : Float64) : Float64
    return 0.0 if sorted.empty?
    idx = ((sorted.size - 1) * pct).to_i
    sorted[idx] / 1000.0
  end

  def self.run_scenario(
    port : Int32,
    scenario : ScenarioSpec,
    concurrency : Int32,
    warmup_s : Int32,
    duration_s : Int32,
  ) : ScenarioMetrics
    if warmup_s > 0
      execute_phase(port, scenario, concurrency, warmup_s, record_latencies: false)
    end

    results, elapsed_s = execute_phase(port, scenario, concurrency, duration_s, record_latencies: true)
    total_requests = results.sum(&.requests)
    total_bytes = results.sum(&.bytes)
    total_errors = results.sum(&.errors)

    all_latencies = Array(Float64).new(total_requests.to_i32)
    results.each { |worker_result| all_latencies.concat(worker_result.latencies_us) }
    all_latencies.sort!

    req_per_sec = elapsed_s > 0 ? total_requests / elapsed_s : 0.0
    mb_per_sec = elapsed_s > 0 ? (total_bytes / (1024.0 * 1024.0)) / elapsed_s : 0.0

    ScenarioMetrics.new(
      scenario_id: scenario.id,
      scenario_label: scenario.label,
      requests: total_requests,
      errors: total_errors,
      elapsed_s: elapsed_s.round(3),
      req_per_sec: req_per_sec.round(1),
      p50_ms: percentile(all_latencies, 0.50).round(3),
      p95_ms: percentile(all_latencies, 0.95).round(3),
      p99_ms: percentile(all_latencies, 0.99).round(3),
      mb_per_sec: mb_per_sec.round(2),
    )
  end

  def self.wait_until_healthy(port : Int32, timeout_s : Int32 = 15) : Float64
    start = Time.instant
    deadline = start + timeout_s.seconds

    loop do
      if Time.instant > deadline
        raise "Server on port #{port} did not become healthy within #{timeout_s}s"
      end

      begin
        client = HTTP::Client.new("127.0.0.1", port)
        client.connect_timeout = 1.second
        client.read_timeout = 1.second
        res = client.get("/healthz")
        client.close
        if res.status_code == 200
          return (Time.instant - start).total_milliseconds.round(1)
        end
      rescue
        # Still starting up
      end

      sleep 2.milliseconds
    end
  end

  def self.sample_rss_mb(pid : Int64) : Float64
    raw = run_cmd("ps", ["-o", "rss=", "-p", pid.to_s])
    kb = raw.to_f64? || 0.0
    (kb / 1024.0).round(1)
  end

  def self.cleanup_db(db_path : String) : Nil
    ["", "-wal", "-shm"].each do |suffix|
      candidate = "#{db_path}#{suffix}"
      File.delete(candidate) if File.exists?(candidate)
    end
  end

  def self.run_target(
    target : TargetSpec,
    scenarios : Array(ScenarioSpec),
    root_dir : String,
    seed_db : String,
    build_dir : String,
    expected_br_size : Int64,
    concurrency : Int32,
    warmup_s : Int32,
    duration_s : Int32,
  ) : TargetReport
    data_dir = File.join(root_dir, "data")
    Dir.mkdir_p(data_dir)
    db_path = File.join(data_dir, "bench-#{target.id}.db")
    cleanup_db(db_path)
    FileUtils.cp(seed_db, db_path)

    log_path = File.join(data_dir, "server-#{target.id}.log")
    log_file = File.open(log_path, "w")

    env = {
      "HOST"             => "127.0.0.1",
      "PORT"             => target.port.to_s,
      "DB_PATH"          => db_path,
      "PUBLIC_BUILD_DIR" => build_dir,
    }

    puts "==> Benchmarking #{target.label} (#{target.runtime_version}) on :#{target.port}..."
    STDOUT.flush

    proc = Process.new(
      target.cmd,
      target.args,
      env: env,
      chdir: root_dir,
      output: log_file,
      error: log_file,
    )

    begin
      cold_start_ms = wait_until_healthy(target.port)
      puts "    Cold start: #{cold_start_ms} ms"

      # Verify GET scenarios first (exact 500-note dataset)
      get_scenarios = scenarios.reject { |scenario| scenario.method == "POST" }
      post_scenarios = scenarios.select { |scenario| scenario.method == "POST" }

      get_scenarios.each { |scenario| verify_scenario(target, scenario, expected_br_size) }
      puts "    Preflight GET checks passed (status, headers, CSP nonce, JSON:API v1.1 schema, Brotli)"

      metrics = [] of ScenarioMetrics
      get_scenarios.each do |scenario|
        metric = run_scenario(target.port, scenario, concurrency, warmup_s, duration_s)
        metrics << metric
        puts "    [#{scenario.id}] #{metric.req_per_sec} req/s | p50=#{metric.p50_ms}ms p95=#{metric.p95_ms}ms p99=#{metric.p99_ms}ms | errors=#{metric.errors}"
        STDOUT.flush
      end

      post_scenarios.each do |scenario|
        verify_scenario(target, scenario, expected_br_size)
        puts "    Preflight POST check passed (status=201, compound payload)"
        metric = run_scenario(target.port, scenario, concurrency, warmup_s, duration_s)
        metrics << metric
        puts "    [#{scenario.id}] #{metric.req_per_sec} req/s | p50=#{metric.p50_ms}ms p95=#{metric.p95_ms}ms p99=#{metric.p99_ms}ms | errors=#{metric.errors}"
        STDOUT.flush
      end

      rss_mb = sample_rss_mb(proc.pid)
      puts "    RSS memory after load: #{rss_mb} MB"

      TargetReport.new(
        id: target.id,
        label: target.label,
        runtime_version: target.runtime_version,
        cold_start_ms: cold_start_ms,
        rss_mb: rss_mb,
        scenarios: metrics,
      )
    ensure
      unless proc.terminated?
        proc.signal(Signal::TERM)
        deadline = Time.instant + 3.seconds
        until proc.terminated? || Time.instant > deadline
          sleep 20.milliseconds
        end
        proc.signal(Signal::KILL) unless proc.terminated?
      end
      proc.wait rescue nil
      log_file.close
      cleanup_db(db_path)
    end
  end

  def self.format_int(n : Number) : String
    digits = n.to_i64.to_s
    String.build do |io|
      digits.each_char_with_index do |digit, idx|
        rem = digits.size - idx
        io << ',' if idx > 0 && rem % 3 == 0
        io << digit
      end
    end
  end

  def self.render_markdown(report : FullReport) : String
    String.build do |io|
      io << "# crystal-vite-starter Stack Benchmark Results\n\n"
      io << "- **Machine:** #{report.cpu} (#{report.cpu_cores} cores, #{report.memory_gb.round(1)} GB RAM, #{report.os})\n"
      io << "- **Load Profile:** HTTP/1.1 keep-alive, `concurrency=#{report.concurrency}`, `warmup=#{report.warmup_s}s`, `duration=#{report.duration_s}s` per scenario\n"
      io << "- **Generated:** #{report.generated_at}\n\n"

      io << "## Runtime & Startup Footprint\n\n"
      io << "| Stack | Version | Cold Start (ms) | Post-Load RSS (MB) |\n"
      io << "| --- | --- | ---: | ---: |\n"
      report.targets.each do |target|
        io << "| **#{target.label}** | `#{target.runtime_version}` | #{target.cold_start_ms} ms | #{target.rss_mb} MB |\n"
      end
      io << "\n"

      io << "## Throughput (Requests / Second — higher is better)\n\n"
      io << "| Scenario |"
      report.targets.each { |target| io << " #{target.label} |" }
      if report.targets.size > 1
        report.targets[1..].each { |target| io << " Crystal vs #{target.label} |" }
      end
      io << "\n| --- |"
      report.targets.each { |_| io << " ---: |" }
      if report.targets.size > 1
        report.targets[1..].each { |_| io << " ---: |" }
      end
      io << "\n"

      scenario_order = report.targets.first.scenarios
      crystal_target = report.targets.find { |target| target.id == "crystal" } || report.targets.first

      scenario_order.each do |scenario|
        io << "| `#{scenario.scenario_id}` (#{scenario.scenario_label}) |"
        report.targets.each do |target|
          metric = target.scenarios.find! { |item| item.scenario_id == scenario.scenario_id }
          io << " **#{format_int(metric.req_per_sec.round)} req/s** |"
        end
        if report.targets.size > 1
          crystal_metric = crystal_target.scenarios.find! { |item| item.scenario_id == scenario.scenario_id }
          report.targets[1..].each do |target|
            target_metric = target.scenarios.find! { |item| item.scenario_id == scenario.scenario_id }
            ratio = target_metric.req_per_sec > 0 ? (crystal_metric.req_per_sec / target_metric.req_per_sec).round(2) : 0.0
            io << " #{ratio}x |"
          end
        end
        io << "\n"
      end
      io << "\n"

      io << "## Tail Latency p99 (Milliseconds — lower is better)\n\n"
      io << "| Scenario |"
      report.targets.each { |target| io << " #{target.label} p50 / p99 |" }
      io << "\n| --- |"
      report.targets.each { |_| io << " ---: |" }
      io << "\n"

      scenario_order.each do |scenario|
        io << "| `#{scenario.scenario_id}` |"
        report.targets.each do |target|
          metric = target.scenarios.find! { |item| item.scenario_id == scenario.scenario_id }
          io << " #{metric.p50_ms} ms / #{metric.p99_ms} ms |"
        end
        io << "\n"
      end
      io << "\n"

      total_errors = report.targets.sum { |target| target.scenarios.sum(&.errors) }
      io << "**Total HTTP/verification errors across all runs:** #{total_errors}\n"
    end
  end

  def self.main : Nil
    duration_s = 5
    warmup_s = 2
    concurrency = 32
    targets_arg = "crystal,node,python"

    OptionParser.parse do |parser|
      parser.banner = "Usage: run-benchmarks [options]"
      parser.on("--duration SECONDS", "Timed duration per scenario (default: 5)") { |v| duration_s = v.to_i }
      parser.on("--warmup SECONDS", "Warmup duration per scenario (default: 2)") { |v| warmup_s = v.to_i }
      parser.on("--concurrency N", "Concurrent keep-alive clients (default: 32)") { |v| concurrency = v.to_i }
      parser.on("--targets LIST", "Comma-separated targets: crystal,node,python") { |v| targets_arg = v }
    end

    root_dir = File.expand_path("..", __DIR__)
    seed_db = File.join(root_dir, "fixtures", "seed.db")
    build_dir = File.join(root_dir, "fixtures", "public", "build")
    br_file = File.join(build_dir, "assets", "app-bench.js.br")

    raise "Missing fixtures. Run `node fixtures/generate.mjs` first." unless File.exists?(seed_db) && File.exists?(br_file)
    expected_br_size = File.size(br_file).to_i64

    crystal_ver = run_cmd("crystal", ["--version"]).lines.first? || "Crystal"
    node_ver = "Node.js #{run_cmd("node", ["--version"])}"
    python_bin = File.join(root_dir, "python", ".venv", "bin", "python")
    uvicorn_bin = File.join(root_dir, "python", ".venv", "bin", "uvicorn")
    py_ver = File.exists?(python_bin) ? run_cmd(python_bin, ["--version"]) : "Python"

    available_targets = {
      "crystal" => TargetSpec.new(
        id: "crystal",
        label: "Crystal",
        runtime_version: crystal_ver,
        port: 4001,
        cmd: File.join(root_dir, "bin", "server-crystal"),
        args: [] of String,
      ),
      "node" => TargetSpec.new(
        id: "node",
        label: "Node.js",
        runtime_version: node_ver,
        port: 4002,
        cmd: "node",
        args: [File.join(root_dir, "node", "server.mjs")],
      ),
      "python" => TargetSpec.new(
        id: "python",
        label: "Python FastAPI",
        runtime_version: py_ver,
        port: 4003,
        cmd: uvicorn_bin,
        args: [
          "app:app",
          "--host", "127.0.0.1",
          "--port", "4003",
          "--app-dir", File.join(root_dir, "python"),
          "--no-access-log",
          "--loop", "uvloop",
          "--http", "httptools",
        ],
      ),
    }

    selected_ids = targets_arg.split(',').map(&.strip).reject(&.empty?)
    targets = selected_ids.map { |id| available_targets[id]? || raise "Unknown target: #{id}" }
    scenarios = build_scenarios

    cpu = run_cmd("sysctl", ["-n", "machdep.cpu.brand_string"])
    cpu_cores = (run_cmd("sysctl", ["-n", "hw.ncpu"]).to_i32? || 1)
    mem_bytes = (run_cmd("sysctl", ["-n", "hw.memsize"]).to_i64? || 0_i64)
    memory_gb = mem_bytes / (1024.0 * 1024.0 * 1024.0)
    os_ver = "macOS #{run_cmd("sw_vers", ["-productVersion"])}"

    target_reports = targets.map do |target|
      run_target(
        target,
        scenarios,
        root_dir,
        seed_db,
        build_dir,
        expected_br_size,
        concurrency,
        warmup_s,
        duration_s,
      )
    end

    report = FullReport.new(
      generated_at: Time.utc.to_rfc3339,
      cpu: cpu,
      cpu_cores: cpu_cores,
      memory_gb: memory_gb,
      os: os_ver,
      concurrency: concurrency,
      warmup_s: warmup_s,
      duration_s: duration_s,
      targets: target_reports,
    )

    results_dir = File.join(root_dir, "results")
    Dir.mkdir_p(results_dir)

    json_path = File.join(results_dir, "latest.json")
    md_path = File.join(results_dir, "latest.md")
    markdown = render_markdown(report)

    File.write(json_path, report.to_pretty_json)
    File.write(md_path, markdown)

    puts "\n"
    puts markdown
  end
end

BenchHarness.main
