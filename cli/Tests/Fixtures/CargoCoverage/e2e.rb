#!/usr/bin/ruby
# Public CLI -> real Cargo and nextest with code coverage -> loopback receiver.
# Checks the request fields against OpenAPI and what they say about coverage, not Phoenix/database persistence.
require "fileutils"
require "json"
require "open3"
require "securerandom"
require "shellwords"
require "timeout"
require "tmpdir"
require "webrick"
require "yaml"
require "zlib"


def check(condition, message)
  raise message unless condition
end


def validate(value, schema, spec, path = "request")
  if schema["$ref"]
    schema = schema["$ref"].delete_prefix("#/").split("/").reduce(spec) do |node, key|
      node.fetch(key.gsub("~1", "/").gsub("~0", "~"))
    end
  end
  return if value.nil? && schema["nullable"]

  valid = case schema["type"]
          when "object" then value.is_a?(Hash)
          when "array" then value.is_a?(Array)
          when "string" then value.is_a?(String)
          when "integer" then value.is_a?(Integer)
          when "number" then value.is_a?(Numeric)
          when "boolean" then value == true || value == false
          when nil then true
          else raise "Unsupported schema type at #{path}"
          end
  check(valid, "Invalid #{schema['type']} at #{path}")
  check(schema["enum"].include?(value), "Invalid enum at #{path}") if schema["enum"]
  if value.is_a?(Hash)
    schema.fetch("required", []).each { |key| check(value.key?(key), "Missing #{path}.#{key}") }
    schema.fetch("properties", {}).each do |key, property|
      validate(value[key], property, spec, "#{path}.#{key}") if value.key?(key)
    end
  elsif value.is_a?(Array) && schema["items"]
    value.each_with_index { |item, index| validate(item, schema["items"], spec, "#{path}[#{index}]") }
  end
end


def command(arguments, directory, environment, root, label)
  stdout = File.join(root, "#{label}.stdout")
  stderr = File.join(root, "#{label}.stderr")
  pid = Process.spawn(environment, *arguments, chdir: directory, out: stdout, err: stderr,
                      unsetenv_others: true, pgroup: true)
  begin
    _, status = Timeout.timeout(300) { Process.wait2(pid) }
  rescue Timeout::Error
    Process.kill("KILL", -pid)
    Process.wait(pid)
    raise "Timed out: #{arguments.join(' ')}"
  end
  [status.exitstatus || 128 + status.termsig, File.binread(stdout), File.binread(stderr)]
end


def inflate(data)
  inflater = Zlib::Inflate.new(-Zlib::MAX_WBITS)
  begin
    inflater.inflate(data) + inflater.finish
  ensure
    inflater.close
  end
end


# The lines a scope of `coverage_evidence` executed in a file, or nil when it executed none there.
def scope_lines(evidence, kind, mod, suite, name, path)
  index = evidence.fetch("paths").index(path)
  scope = evidence.fetch("scopes").find do |item|
    item["kind"] == kind && item["module"] == mod && item["suite"] == suite && item["name"] == name
  end
  return nil if index.nil? || scope.nil?

  position = scope.fetch("files").index(index)
  return nil if position.nil?

  scope.fetch("lines")[position].each_slice(2).flat_map { |first, last| (first..last).to_a }
end


fixture = File.dirname(File.realpath(__FILE__))
repository = File.expand_path("../../../..", fixture)
cli = File.realpath(ENV.fetch("TUIST_CLI_BINARY"))
spec = YAML.safe_load(File.read(File.join(repository, "cli/Sources/TuistServer/OpenAPI/server.yml")), aliases: true)
test_schema = nil
spec.fetch("paths").each_value do |methods|
  operation = methods.fetch("post", {})
  next unless operation["operationId"] == "createTest"

  test_schema = operation.fetch("requestBody").fetch("content").fetch("application/json").fetch("schema")
end
check(test_schema, "Missing the createTest request schema")
root = Dir.mktmpdir("tuist-cargo-coverage-e2e-")
puts "Artifacts: #{root}"
$stdout.sync = true
requests = []
uploads = {}
inline_threshold = 5_000_000
# The most bytes a test run's body may inflate to, as the server's `Plug.Parsers` length after `DeflateBodyReader`.
body_limit = nil
completion_pending = false
# The commit's `reported.gap_reasons` the completion answers with, or nil for a whole figure.
completion_gap_reasons = nil
quarantine = { "muted" => [], "skipped" => [] }
# The coverage-based selection the receiver answers with, or nil for a project that hasn't enabled it.
impact = nil
plan_id = SecureRandom.uuid
assignments = []
token = "cargo-coverage-e2e-loopback-only"
prefix = "/api/projects/e2e/cargo"
server = WEBrick::HTTPServer.new(BindAddress: "127.0.0.1", Port: 0,
                                Logger: WEBrick::Log.new(File::NULL, WEBrick::Log::FATAL), AccessLog: [])
port = server.listeners.first.addr[1]
server.mount_proc("/") do |request, response|
  begin
    response["Content-Type"] = "application/json"
    if request.request_method == "PUT"
      check(request.path.start_with?("/coverage-blob/"), "Unexpected PUT #{request.path}")
      uploads[request.path.split("/").last] = request.body
      response.status = 200
      response.body = ""
    elsif request.request_method == "GET"
      case request.path
      when "/api/cache/endpoint"
        response.body = JSON.generate(endpoint: nil)
      when "/api/metadata/limits"
        response.status = 404
        response.body = JSON.generate(message: "Use legacy metadata limits")
      when "#{prefix}/tests/test-cases"
        state = request.query.fetch("state")
        page = Integer(request.query.fetch("page"))
        entries = quarantine.fetch(state)
        response.body = JSON.generate(test_cases: entries.slice((page - 1), 1) || [],
                                      pagination_metadata: { has_next_page: page < entries.length,
                                                             has_previous_page: page > 1, page_size: 1 })
      when "#{prefix}/tests/coverage/settings"
        response.body = JSON.generate(inline_threshold_bytes: inline_threshold)
      when "#{prefix}/tests/git-history/settings"
        response.body = JSON.generate(window_days: 30, window_commits: 100, deepen_budget_seconds: 5,
                                      upload_batch_size: 500, commit_file_limit: 100_000)
      else
        check(request.path.start_with?("#{prefix}/tests/shards/"), "Unexpected GET #{request.path}")
        index = Integer(request.path.split("/").last)
        response.body = JSON.generate(shard_plan_id: plan_id, modules: assignments.fetch(index), suites: {},
                                      download_urls: [])
      end
    else
      check(request.request_method == "POST", "Unexpected method")
      check(request["Authorization"] == "Bearer #{token}", "Wrong authorization header")
      data = request["Content-Encoding"] == "deflate" ? inflate(request.body) : request.body
      payload = data.to_s.empty? ? {} : JSON.parse(data)
      case request.path
      when "#{prefix}/tests/shards"
        modules = payload.fetch("modules")
        assignments = [modules.select.with_index { |_, i| i.even? }, modules.select.with_index { |_, i| i.odd? }]
        response.body = JSON.generate(id: plan_id, reference: payload.fetch("reference"), shard_count: 2,
                                      shards: assignments.each_with_index.map { |mods, i| { index: i, test_targets: mods, estimated_duration_ms: 1 } })
      when "#{prefix}/tests/git-history/commits/missing", "#{prefix}/tests/git-history/listings/missing"
        requests << { "kind" => "#{request.path.split('/')[-2]}-missing", "payload" => payload }
        response.body = JSON.generate(missing: payload.fetch("shas"))
      when "#{prefix}/tests/git-history/commits", "#{prefix}/tests/git-history/listings"
        requests << { "kind" => request.path.split("/").last, "payload" => payload }
        response.status = 204
        response.body = ""
      when %r{\A#{prefix}/tests/coverage/commits/([0-9a-f]+)/complete\z}
        sha = Regexp.last_match(1)
        requests << { "kind" => "complete", "payload" => { "sha" => sha } }
        if completion_pending
          response.status = 202
          response.body = JSON.generate(message: "No run of the commit has reported coverage yet")
        elsif completion_gap_reasons
          # A commit only dirty runs measured: partial, with nothing measured.
          response.body = JSON.generate(git_commit_sha: sha, covered_lines: 0, executable_lines: 0, coverage: 0.0,
                                        measured_files_count: 0, unmeasured_files_count: 0, schemes: ["cargo test"],
                                        partial_schemes: ["cargo test"], partial: true, complete: true,
                                        completeness: "signal", test_run_ids: [], targets: [],
                                        reported: { kind: "partial", coverage: 0.0, covered_lines: 0, executable_lines: 0,
                                                    skipped_tests_count: 0, carried_tests_count: 0, gap_files_count: 0,
                                                    carried_from: [], gap_reasons: completion_gap_reasons })
        else
          response.body = JSON.generate(git_commit_sha: sha, covered_lines: 9, executable_lines: 10, coverage: 90.0,
                                        measured_files_count: 3, unmeasured_files_count: 0, schemes: ["cargo test"],
                                        partial_schemes: [], partial: false, complete: true, completeness: "complete",
                                        test_run_ids: [], targets: [])
        end
      when "#{prefix}/tests/selective-testing/coverage/baseline"
        requests << { "kind" => "baseline", "payload" => payload }
        response.body = JSON.generate(impact ? { baseline_sha: payload.fetch("commit_sha"), diff_cached: true } : { reason: "not_enabled" })
      when "#{prefix}/tests/selective-testing/coverage/runs"
        requests << { "kind" => "impact-run", "payload" => payload }
        response.body = JSON.generate(id: impact.fetch(:id), outcome: "selected",
                                      counts: { requested: 9, selected: 5, skipped: 4 }, skipped_tests: impact.fetch(:skipped))
      when "#{prefix}/tests/coverage/uploads"
        key = SecureRandom.hex(8)
        requests << { "kind" => "coverage-upload", "payload" => payload }
        response.body = JSON.generate(storage_key: key, upload_url: "http://127.0.0.1:#{port}/coverage-blob/#{key}")
      when "#{prefix}/cargo/builds"
        response.status = 201
        response.body = JSON.generate(id: payload.fetch("id"))
      when "#{prefix}/tests"
        if body_limit && data.bytesize > body_limit
          requests << { "kind" => "rejected", "bytes" => data.bytesize }
          response.status = 413
          response.body = JSON.generate(message: "The request body is too large")
          next
        end
        validate(payload, test_schema, spec)
        requests << { "kind" => "tests", "payload" => payload, "bytes" => data.bytesize }
        cases = payload.fetch("test_modules").flat_map do |mod|
          mod.fetch("test_cases").map do |test|
            { id: SecureRandom.uuid, module_name: mod.fetch("name"),
              suite_name: test.fetch("test_suite_name", ""), name: test.fetch("name") }
          end
        end
        response.body = JSON.generate(type: "test", id: payload.fetch("id"), duration: payload.fetch("duration"),
                                      project_id: 1, url: "http://127.0.0.1:#{port}/tests/#{payload.fetch('id')}",
                                      test_case_runs: cases)
      else
        raise "Unexpected POST #{request.path}"
      end
    end
  rescue StandardError => error
    requests << { "error" => error.message, "path" => request.path }
    response.status = 400
    response.body = JSON.generate(message: error.message)
  end
end
thread = Thread.new { server.start }
begin
  environment = ENV.to_h.reject do |key, _|
    key.start_with?("TUIST_", "GITHUB_", "BUILDKITE_", "GITLAB_", "CARGO_", "RUST_TEST_", "NEXTEST_") ||
      ["CI", "RUSTC_WRAPPER", "RUSTC_WORKSPACE_WRAPPER", "RUSTFLAGS", "RUSTDOCFLAGS", "OUT_DIR", "LLVM_PROFILE_FILE"].include?(key)
  end
  cargo, cargo_status = Open3.capture2(environment, "rustup", "which", "cargo", unsetenv_others: true)
  check(cargo_status.success?, "Could not resolve Cargo")
  cargo = cargo.strip
  checkout = File.join(root, "checkout")
  FileUtils.mkdir_p(checkout)
  ["Cargo.toml", "src", "tests", ".gitignore"].each { |item| FileUtils.cp_r(File.join(fixture, item), checkout) }
  # Coverage is on through the project's configuration; TUIST_COVERAGE_UPLOAD=0 turns it off for one run.
  File.write(File.join(checkout, "tuist.toml"), "[test_insights.coverage]\nupload = true\n")
  git = lambda do |*arguments|
    output, status = Open3.capture2e(environment, "git", *arguments, chdir: checkout, unsetenv_others: true)
    check(status.success?, "git #{arguments.join(' ')}: #{output}")
    output.strip
  end
  remote = File.join(root, "remote.git")
  Open3.capture2e("git", "init", "--bare", "-q", remote)
  git.call("init", "-q", "-b", "main")
  git.call("-c", "user.name=E2E", "-c", "user.email=e2e@tuist.dev", "add", ".")
  git.call("-c", "user.name=E2E", "-c", "user.email=e2e@tuist.dev", "commit", "-q", "-m", "Fixture")
  git.call("remote", "add", "origin", remote)
  git.call("push", "-q", "-u", "origin", "main")
  head = git.call("rev-parse", "HEAD")
  environment.merge!("TUIST_PROJECT" => "e2e/cargo", "TUIST_URL" => "http://127.0.0.1:#{port}",
                     "TUIST_TOKEN" => token, "TUIST_DEBUG" => "1", "TUIST_CARGO_EXECUTABLE" => cargo,
                     "XDG_CACHE_HOME" => File.join(root, "cache"), "XDG_STATE_HOME" => File.join(root, "state"),
                     "XDG_CONFIG_HOME" => File.join(root, "config"))
  wrappers = File.join(root, "bin")
  FileUtils.mkdir_p(wrappers)
  File.write(File.join(wrappers, "cargo"), "#!/bin/sh\nexec #{Shellwords.escape(cli)} cargo \"$@\"\n")
  File.chmod(0700, File.join(wrappers, "cargo"))
  environment["PATH"] = wrappers + File::PATH_SEPARATOR + environment.fetch("PATH")
  summaries = []

  run = lambda do |name, arguments, code, env: {}, reports: 1, directory: checkout, leaves: ""|
    start = requests.length
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = command(["cargo", *arguments], directory, environment.merge(env), root, name)
    seconds = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round(3)
    received = requests.drop(start)
    File.write(File.join(root, "#{name}.requests.json"), JSON.pretty_generate(received))
    check(result[0] == code, "#{name}: exit #{result[0]} != #{code}\n#{result[2]}")
    check(received.none? { |item| item.key?("error") }, "#{name}: #{received.select { |item| item.key?('error') }.inspect}")
    # Profiles of build scripts, listings and doctests stay out of the checkout, so its runs stay clean.
    left = Open3.capture2e(environment, "git", "status", "--porcelain", chdir: directory, unsetenv_others: true)[0].strip
    check(left == leaves, "#{name}: the checkout holds #{left.inspect}, not #{leaves.inspect}")
    tests = received.select { |item| item["kind"] == "tests" }.map { |item| item.fetch("payload") }
    check(tests.length == reports, "#{name}: #{tests.length} test reports != #{reports}\n#{result[2]}")
    summaries << { scenario: name, exit_code: code, seconds: seconds,
                   request_bytes: received.select { |item| item.key?("bytes") }.sum { |item| item["bytes"] } }
    puts "PASS: #{name}"
    [tests.first, received, result]
  end

  # The `coverage` block's files, sent inline or uploaded first.
  files_of = lambda do |report|
    coverage = report.fetch("coverage")
    check(coverage["tool"] == "llvm-cov" && coverage["tool_version"].start_with?("rustc ") && !coverage["platform"].empty?,
          "Wrong coverage tool: #{coverage.reject { |key, _| key == 'files' }}")
    files = if coverage.key?("storage_key")
              check(!coverage.key?("files"), "Uploaded coverage was also sent inline")
              inflate(uploads.fetch(coverage["storage_key"])).split("\n").map { |line| JSON.parse(line) }
            else
              coverage.fetch("files")
            end
    files.map { |file| [file.fetch("path"), file] }.to_h
  end
  covered = lambda do |file|
    file.fetch("line_numbers").zip(file.fetch("execution_counts")).select { |_, count| count.positive? }.map(&:first)
  end
  count_at = lambda do |file, line|
    index = file.fetch("line_numbers").index(line)
    index && file.fetch("execution_counts")[index]
  end
  # The test binaries whose tests the run's evidence holds, each test in a scope of its own.
  targets_of = lambda do |report|
    report.fetch("coverage_evidence").fetch("scopes").select { |scope| scope["kind"] == "test" }.map { |scope| scope["module"] }.uniq.sort
  end
  tests_of = lambda do |report|
    report.fetch("coverage_evidence").fetch("scopes").select { |scope| scope["kind"] == "test" }
          .map { |scope| [scope["module"], scope["suite"], scope["name"]] }.sort
  end
  ran_of = lambda do |report|
    report.fetch("test_modules").reject { |mod| mod["name"].include?("::doctest/") }.flat_map do |mod|
      mod["test_cases"].reject { |test| test["status"] == "skipped" }.map { |test| [mod["name"], test.fetch("test_suite_name", ""), test["name"]] }
    end.sort
  end
  case_names = lambda do |report|
    report.fetch("test_modules").reject { |mod| mod["name"].include?("::doctest/") }
          .flat_map { |mod| mod.fetch("test_cases").map { |test| test["name"] } }.sort
  end
  library = "cov-fixture"
  api = "cov-fixture::api"
  tool = "cov-fixture::bin/tool"
  cli_tests = "cov-fixture::cli"

  # What every run that measured the whole suite says: the files, their counts and blobs, its functions.
  check_measured = lambda do |name, report|
    check(report["build_system"] == "cargo", "#{name}: wrong build system")
    check(report["coverage_enabled"] == true, "#{name}: coverage not enabled")
    check(report["coverage"]["partial"] == false, "#{name}: a full run was partial")
    check(!report.key?("only_test_identifiers") && !report.key?("skip_test_identifiers"), "#{name}: invented a selection")
    check(report["git_commit_sha"] == head && report["git_dirty"] == false, "#{name}: wrong commit or a dirty checkout")
    files = files_of.call(report)
    check((["src/lib.rs", "src/shapes.rs", "src/bin/tool.rs", "tests/api.rs", "tests/common/mod.rs"] - files.keys).empty?,
          "#{name}: missing files #{files.keys}")
    check(files.keys.none? { |path| path.start_with?("/") || path.include?("rustc") }, "#{name}: files outside the repository")
    files.each do |path, file|
      check(file["targets"] == [library], "#{name}: #{path} has targets #{file['targets']}")
      test_code = path.start_with?("tests/")
      check(file["is_test"] == test_code, "#{name}: #{path} is_test")
      check(file["line_numbers"].empty? == test_code, "#{name}: #{path} lines")
      check(file["git_blob_id"] == git.call("rev-parse", "HEAD:#{path}"), "#{name}: #{path} has the wrong blob")
    end
    lib = files.fetch("src/lib.rs")
    # `classify` ran for a negative number and zero, never a positive one; `add` ran in the unit test and the tool.
    check(count_at.call(lib, 13).to_i.positive? && count_at.call(lib, 15).to_i.positive? && count_at.call(lib, 17) == 0,
          "#{name}: wrong classify counts")
    functions = lib.fetch("functions").map { |function| function["name"] }
    check(functions.count("cov_fixture::apply") == 1 && functions.include?("cov_fixture::add"),
          "#{name}: wrong functions #{functions}")
    check(files.fetch("src/shapes.rs").fetch("functions").map { |function| function["name"] }.include?("<cov_fixture::shapes::Square>::grow"),
          "#{name}: missing a method")
    files
  end

  # Coverage off: the run says so, and sends neither coverage nor Git history.
  off, received, = run.call("coverage-off", ["test", "--offline"], 0, env: { "TUIST_COVERAGE_UPLOAD" => "0" })
  check(off["coverage_enabled"] == false, "coverage-off: coverage_enabled is not false")
  check(%w[coverage coverage_evidence only_test_identifiers skip_test_identifiers].none? { |key| off.key?(key) },
        "coverage-off: sent coverage")
  check(received.none? { |item| item["kind"] == "listings" }, "coverage-off: uploaded a listing")

  # A full `cargo test`: Tuist's test runner runs each test in a process of its own, so each test gets evidence of
  # its own, as under nextest, and none is overlapped.
  full, received, = run.call("cargo-test-full", ["test", "--offline"], 0)
  full_bytes = received.find { |item| item["kind"] == "tests" }.fetch("bytes")
  full_files = check_measured.call("cargo-test-full", full)
  evidence = full.fetch("coverage_evidence")
  check(evidence["status"] == "collected", "cargo-test-full: evidence #{evidence['status']}")
  check(!evidence.key?("overlapped_tests"), "cargo-test-full: tests overlapped")
  check(targets_of.call(full) == [library, api, tool, cli_tests].sort, "cargo-test-full: targets #{targets_of.call(full)}")
  check(tests_of.call(full) == ran_of.call(full) && ran_of.call(full).length == case_names.call(full).length,
        "cargo-test-full: tests with evidence #{tests_of.call(full)}")
  check(scope_lines(evidence, "test", api, "", "grows", "src/shapes.rs").include?(9), "cargo-test-full: grows")
  check(scope_lines(evidence, "test", api, "", "applies", "src/shapes.rs").nil?, "cargo-test-full: applies touched shapes")
  check(scope_lines(evidence, "test", api, "", "applies", "src/lib.rs").include?(22), "cargo-test-full: applies")
  negative = scope_lines(evidence, "test", library, "tests", "classifies_negative", "src/lib.rs")
  check(negative.include?(13) && !negative.include?(15), "cargo-test-full: classifies_negative")
  check(scope_lines(evidence, "test", tool, "", "tool_runs", "src/shapes.rs").nil?, "cargo-test-full: the tool touched shapes")
  listings = received.select { |item| item["kind"] == "listings" }
  check(listings.length == 1 && listings[0]["payload"]["sha"] == head, "cargo-test-full: the commit's listing was not uploaded")
  check(received.any? { |item| item["kind"] == "commits" }, "cargo-test-full: no Git history was uploaded")
  full_covered = full_files.map { |path, file| [path, covered.call(file)] }.to_h

  # A report over the inline threshold is uploaded first, as raw DEFLATE of one file per line.
  inline_threshold = 1
  uploaded, received, = run.call("cargo-test-uploaded", ["test", "--offline"], 0)
  inline_threshold = 5_000_000
  check(uploaded["coverage"].key?("storage_key"), "cargo-test-uploaded: coverage was not uploaded")
  check(received.any? { |item| item["kind"] == "coverage-upload" && item["payload"]["test_run_id"] == uploaded["id"] },
        "cargo-test-uploaded: the upload names another run")
  check(files_of.call(uploaded).map { |path, file| [path, covered.call(file)] }.to_h == full_covered,
        "cargo-test-uploaded: the uploaded coverage differs from the inline one")

  # The server holds a run's body to its limit after inflating it, and the threshold keeps coverage under that limit:
  # here the limit is the rest of the run plus the threshold. Coverage that compresses under the threshold but is
  # larger uncompressed is uploaded, rather than sent inline and rejected with a 413 that drops the run.
  ndjson = full.fetch("coverage").fetch("files").map { |file| JSON.generate(file) }.join("\n")
  between = (Zlib::Deflate.deflate(ndjson).bytesize + ndjson.bytesize) / 2
  inline_threshold = between
  body_limit = full_bytes - ndjson.bytesize + between
  inflating, = run.call("cargo-test-inflates-past-threshold", ["test", "--offline"], 0)
  inline_threshold = 5_000_000
  body_limit = nil
  check(inflating&.dig("coverage")&.key?("storage_key"),
        "cargo-test-inflates-past-threshold: about #{ndjson.bytesize} bytes of coverage were sent inline under a #{between}-byte threshold")

  # The caller's selection narrows the run: it names the tests it ran and is partial.
  narrowed, = run.call("cargo-test-narrowed", ["test", "--offline", "--test", "api"], 0)
  check(narrowed["coverage"]["partial"] == true, "cargo-test-narrowed: not partial")
  check(narrowed["only_test_identifiers"].sort == ["#{api}//applies", "#{api}//grows"], "cargo-test-narrowed: #{narrowed['only_test_identifiers']}")
  check(targets_of.call(narrowed) == [api], "cargo-test-narrowed: targets")
  skipped, = run.call("cargo-test-skip", ["test", "--offline", "--", "--skip", "grows"], 0)
  check(skipped["coverage"]["partial"] == true, "cargo-test-skip: not partial")
  check(!skipped["only_test_identifiers"].include?("#{api}//grows") && skipped["only_test_identifiers"].include?("#{api}//applies"),
        "cargo-test-skip: #{skipped['only_test_identifiers']}")

  # Only integration tests make Cargo build a package's executables. After `src/main.rs` changes, a run of the
  # library's tests leaves the executable an earlier run built, whose lines are the old file's: it must not be read
  # as the changed file's coverage. The change is committed so the checkout stays clean, and dropped afterwards.
  File.write(File.join(checkout, "src/main.rs"), File.read(File.join(checkout, "src/main.rs")) + "\npub fn added() -> i32 {\n    1\n}\n")
  git.call("-c", "user.name=E2E", "-c", "user.email=e2e@tuist.dev", "commit", "-q", "-am", "Change the executable")
  begin
    stale, = run.call("cargo-test-stale-executable", ["test", "--offline", "--lib"], 0)
  ensure
    git.call("reset", "-q", "--hard", "HEAD~1")
  end
  check(!files_of.call(stale).key?("src/main.rs"),
        "cargo-test-stale-executable: reported src/main.rs from a stale executable: #{files_of.call(stale)['src/main.rs']&.slice('line_numbers', 'git_blob_id')}")

  # Fail-fast stops at the first failing binary: the run is partial, though its caller selected nothing.
  failed, = run.call("cargo-test-fail-fast", ["test", "--offline"], 101, env: { "TUIST_FIXTURE_FAIL" => "1" })
  check(failed["coverage"]["partial"] == true && !failed.key?("only_test_identifiers"), "cargo-test-fail-fast: partial")
  check(targets_of.call(failed) == [library], "cargo-test-fail-fast: targets #{targets_of.call(failed)}")
  unstopped, = run.call("cargo-test-no-fail-fast", ["test", "--offline", "--no-fail-fast"], 101, env: { "TUIST_FIXTURE_FAIL" => "1" })
  check(unstopped["coverage"]["partial"] == false && targets_of.call(unstopped) == [library, api, tool, cli_tests].sort,
        "cargo-test-no-fail-fast: every binary ran")

  # A quarantined test is left out on purpose: the run is not partial and names nothing.
  test_case = lambda do |mod, suite, name, state|
    { id: SecureRandom.uuid, name: name, module: { id: SecureRandom.uuid, name: mod },
      suite: { id: SecureRandom.uuid, name: suite }, avg_duration: 0, is_flaky: true,
      is_quarantined: true, state: state, url: "http://127.0.0.1:#{port}/case" }
  end
  quarantine["skipped"] = [test_case.call(api, "", "grows", "skipped")]
  quarantined, = run.call("cargo-test-quarantine", ["test", "--offline"], 0)
  quarantine["skipped"] = []
  check(quarantined["coverage"]["partial"] == false, "cargo-test-quarantine: partial")
  check(!quarantined.key?("only_test_identifiers") && !quarantined.key?("skip_test_identifiers"), "cargo-test-quarantine: named the skip")
  grows = quarantined.fetch("test_modules").find { |mod| mod["name"] == api }.fetch("test_cases").find { |test| test["name"] == "grows" }
  check(grows["status"] == "skipped" && grows["is_quarantined"], "cargo-test-quarantine: grows was not a quarantined skip")
  check(count_at.call(files_of.call(quarantined).fetch("src/shapes.rs"), 9) == 0, "cargo-test-quarantine: grows ran")
  check(!tests_of.call(quarantined).include?([api, "", "grows"]) && tests_of.call(quarantined).include?([api, "", "applies"]),
        "cargo-test-quarantine: evidence holds the skipped test")

  # Shards: each runs its share without being partial, and together they measure what the full run did.
  run.call("cargo-test-shard-plan", ["test", "--offline", "--no-run", "--shard-total", "2"], 0, reports: 0,
           env: { "TUIST_SHARD_REFERENCE" => "coverage-e2e" })
  check(assignments.flatten.sort == [library, api, tool, cli_tests, "#{library}::doctest/cov_fixture"].sort, "Wrong plan #{assignments}")
  shard_covered = Hash.new { |hash, key| hash[key] = [] }
  assignments.each_with_index do |mods, index|
    shard, = run.call("cargo-test-shard-#{index}", ["test", "--offline"], 0,
                      env: { "TUIST_SHARD_PLAN_ID" => plan_id, "TUIST_SHARD_INDEX" => index.to_s })
    check(shard["shard_plan_id"] == plan_id && shard["shard_index"] == index, "shard #{index}: attribution")
    check(shard["coverage"]["partial"] == false && !shard.key?("only_test_identifiers"), "shard #{index}: partial or narrowed")
    check(targets_of.call(shard) == (mods - ["#{library}::doctest/cov_fixture"]).sort, "shard #{index}: targets #{targets_of.call(shard)}")
    files_of.call(shard).each { |path, file| shard_covered[path] |= covered.call(file) }
  end
  check(shard_covered.reject { |_, lines| lines.empty? }.transform_values(&:sort) == full_covered.reject { |_, lines| lines.empty? },
        "The shards together measured something else than the full run")

  # Coverage-based selection on plain `cargo test`: the server's skip list reaches Tuist's test runner through a plan
  # file, not Cargo's command line. 100,000 entries, some megabytes, are past the command line's limit, so the run
  # only succeeds when the list stays off it. The project opts in through `tuist.toml`, committed so the checkout
  # stays clean, and the commit is dropped afterwards.
  File.write(File.join(checkout, "tuist.toml"), File.read(File.join(checkout, "tuist.toml")) + "\n[selective_testing]\nstrategy = \"coverage\"\n")
  git.call("-c", "user.name=E2E", "-c", "user.email=e2e@tuist.dev", "commit", "-q", "-am", "Select by coverage")
  filler = (0...100_000).map { |index| { module: library, suite: "unknown::suite#{index}", name: "test_#{index}" } }
  impact_id = SecureRandom.uuid
  impact = { id: impact_id,
             skipped: [{ module: api, suite: "", name: "grows" }, { module: cli_tests },
                       { module: library, suite: "shapes" }] + filler }
  begin
    selected, received, selected_result = run.call("cargo-test-selected", ["test", "--offline"], 0)
  ensure
    impact = nil
    git.call("reset", "-q", "--hard", "HEAD~1")
  end
  check(selected_result[2].include?("coverage-based test selection: 5 of 9 tests selected, 4 skipped"),
        "cargo-test-selected: no selection summary\n#{selected_result[2]}")
  impact_runs = received.select { |item| item["kind"] == "impact-run" }
  check(impact_runs.length == 1 && impact_runs[0]["payload"]["build_system"] == "cargo" &&
        impact_runs[0]["payload"]["scope"] == "cargo test" &&
        impact_runs[0]["payload"]["modules"].map { |mod| mod["name"] }.sort == [library, api, tool, cli_tests].sort,
        "cargo-test-selected: impact run #{impact_runs.map { |item| item['payload'].reject { |key, _| key == 'tracked_files' } }}")
  check(selected["test_impact_run_id"] == impact_id, "cargo-test-selected: the run doesn't name its impact run")
  check(ran_of.call(selected) == [[library, "tests", "adds"], [library, "tests", "classifies_negative"],
                                  [library, "tests", "fails_on_request"], [api, "", "applies"], [tool, "", "tool_runs"]].sort,
        "cargo-test-selected: ran #{ran_of.call(selected)}")
  check(tests_of.call(selected) == ran_of.call(selected), "cargo-test-selected: evidence #{tests_of.call(selected)}")
  check(selected["coverage"]["partial"] == true, "cargo-test-selected: a selection's coverage was not partial")
  # The cli binary ran none of its tests, yet the files keep the full run's executable lines: what only that binary
  # and the executables it starts reach counts with no executions, so carried coverage keeps one layout per file.
  layout_of = ->(report) { files_of.call(report).reject { |_, file| file["is_test"] }.transform_values { |file| file["line_numbers"] } }
  check(layout_of.call(selected) == layout_of.call(full),
        "cargo-test-selected: executable lines #{layout_of.call(selected)} differ from the full run's #{layout_of.call(full)}")
  check(selected_result[1].include?("test result: ok. 0 passed; 0 failed; 0 ignored; 0 measured; 2 filtered out"),
        "cargo-test-selected: the cli binary's tests were not filtered out\n#{selected_result[1]}")
  check(!selected_result[1].include?("test grows ") && !selected_result[1].include?("shapes::tests::area"),
        "cargo-test-selected: a skipped test ran")

  # Once every test job of a commit has finished, CI marks its coverage complete: the checkout's commit by default.
  # `tuist cargo coverage-complete` is an alias of `tuist coverage complete`.
  _, received, completed = run.call("coverage-complete", ["coverage-complete"], 0, reports: 0)
  check(received.map { |item| item["kind"] } == ["complete"] && received[0]["payload"]["sha"] == head,
        "coverage-complete: #{received.inspect}")
  check(completed[1].include?("Coverage of commit #{head[0, 7]} is complete: 90.0% over cargo test."),
        "coverage-complete: #{completed[1]}")
  check(completed[1].include?("See the commit's coverage at http://127.0.0.1:#{port}/e2e/cargo/tests/coverage/commits/#{head}"),
        "coverage-complete: no link to the commit's page: #{completed[1]}")
  _, received, = run.call("coverage-complete-commit", ["coverage-complete", "--commit", "0123abc"], 0, reports: 0)
  check(received[0]["payload"]["sha"] == "0123abc", "coverage-complete-commit: #{received.inspect}")
  # No run of the commit has been processed yet: the signal is kept, and the output says which commit it named and
  # links the commits list, since the commit's own page is a 404 until then.
  completion_pending = true
  _, received, pending = run.call("coverage-complete-pending", ["coverage-complete"], 0, reports: 0)
  _, _, pending_commit = run.call("coverage-complete-pending-commit", ["coverage-complete", "--commit", "0123abc"], 0, reports: 0)
  completion_pending = false
  check(received[0]["payload"]["sha"] == head, "coverage-complete-pending: #{received.inspect}")
  check(pending[1].include?("No run of commit #{head[0, 7]}, the checkout's HEAD, has reported coverage yet"),
        "coverage-complete-pending: #{pending[1]}")
  check(pending[1].include?("tuist coverage complete --commit <sha>"), "coverage-complete-pending: #{pending[1]}")
  check(pending[1].include?("See the commits your runs reported coverage for at http://127.0.0.1:#{port}/e2e/cargo/tests/coverage/commits\n"),
        "coverage-complete-pending: no link to the commits list: #{pending[1]}")
  check(pending_commit[1].include?("No run of commit 0123abc has reported coverage yet"),
        "coverage-complete-pending-commit: #{pending_commit[1]}")
  # Only dirty runs measured the commit: the output says why they don't count and links the commit's page once.
  completion_gap_reasons = ["dirty_run_excluded"]
  _, _, dirty_complete = run.call("coverage-complete-dirty-runs", ["coverage-complete"], 0, reports: 0)
  completion_gap_reasons = nil
  page = "http://127.0.0.1:#{port}/e2e/cargo/tests/coverage/commits/#{head}"
  check(dirty_complete[1].include?("Coverage of commit #{head[0, 7]} is complete: 0.0% over cargo test") &&
        dirty_complete[1].include?("Some runs came from a checkout with uncommitted changes and don't count"),
        "coverage-complete-dirty-runs: #{dirty_complete[1]}")
  check(!dirty_complete[1].include?("The figure is incomplete"), "coverage-complete-dirty-runs: #{dirty_complete[1]}")
  check(dirty_complete[1].scan(page).length == 1,
        "coverage-complete-dirty-runs: the commit's page isn't linked once: #{dirty_complete[1]}")
  check(dirty_complete[1].include?("tuist coverage runs --commit #{head}"),
        "coverage-complete-dirty-runs: #{dirty_complete[1]}")

  # Files a CI job writes next to the sources leave the run on its commit; a changed tracked file doesn't, and the
  # run warns with the changed paths, which stay on the machine.
  dirty_checkout = File.join(root, "dirty-checkout")
  Open3.capture2e(environment, "git", "clone", "-q", remote, dirty_checkout, unsetenv_others: true)
  File.write(File.join(dirty_checkout, "coverage.lcov"), "TN:\n")
  untracked, _, untracked_result = run.call("cargo-test-untracked-files", ["test", "--offline"], 0,
                                            directory: dirty_checkout, leaves: "?? coverage.lcov")
  check(untracked["git_dirty"] == false && untracked["git_commit_sha"] == head,
        "cargo-test-untracked-files: dirty #{untracked['git_dirty']}, commit #{untracked['git_commit_sha']}")
  check(!untracked_result[2].include?("won't count toward commit"),
        "cargo-test-untracked-files: warned\n#{untracked_result[2]}")
  File.write(File.join(dirty_checkout, ".gitignore"), "\n# Local\n", mode: "a")
  dirty, dirty_received, dirty_result = run.call("cargo-test-dirty-checkout", ["test", "--offline"], 0,
                                                 directory: dirty_checkout, leaves: "M .gitignore\n?? coverage.lcov")
  check(dirty["git_dirty"] == true && dirty["git_commit_sha"] == head,
        "cargo-test-dirty-checkout: dirty #{dirty['git_dirty']}, commit #{dirty['git_commit_sha']}")
  warning = dirty_result[2][/^warning: Tuist: This run's coverage won't count toward commit #{head[0, 7]} because the checkout has uncommitted changes.*?out of the checkout\./m]
  check(warning, "cargo-test-dirty-checkout: no dirty-checkout warning\n#{dirty_result[2]}")
  check(warning.to_s.include?("- .gitignore") && !warning.to_s.include?("coverage.lcov"), "cargo-test-dirty-checkout: #{warning}")
  check(!JSON.generate(dirty_received).include?(".gitignore"), "cargo-test-dirty-checkout: sent the changed paths")

  # On a pull request's merge checkout, the run and the completion signal name the commit the run measured, the
  # checkout's HEAD (the merge commit), not the pull request's head (HEAD^2).
  merge_checkout = File.join(root, "merge-checkout")
  Open3.capture2e(environment, "git", "clone", "-q", remote, merge_checkout, unsetenv_others: true)
  in_merge = lambda do |*arguments|
    output, status = Open3.capture2e(environment, "git", "-c", "user.name=E2E", "-c", "user.email=e2e@tuist.dev",
                                     *arguments, chdir: merge_checkout, unsetenv_others: true)
    check(status.success?, "git #{arguments.join(' ')}: #{output}")
    output.strip
  end
  in_merge.call("checkout", "-q", "-b", "feature")
  File.write(File.join(merge_checkout, "NOTES.md"), "A pull request's change.\n")
  in_merge.call("add", "NOTES.md")
  in_merge.call("commit", "-q", "-m", "Feature")
  pull_request_head = in_merge.call("rev-parse", "HEAD")
  in_merge.call("checkout", "-q", "--detach", "main")
  in_merge.call("merge", "-q", "--no-ff", "-m", "Merge feature into main", "feature")
  merge_commit = in_merge.call("rev-parse", "HEAD")
  pull_request = { "GITHUB_REF" => "refs/pull/1/merge", "GITHUB_HEAD_REF" => "feature", "GITHUB_BASE_REF" => "main" }
  merged, = run.call("cargo-test-merge-checkout", ["test", "--offline"], 0, directory: merge_checkout, env: pull_request)
  check(merged&.dig("git_commit_sha") == merge_commit && merged&.dig("pull_request_number") == 1,
        "cargo-test-merge-checkout: #{merged&.dig('git_commit_sha')} != merge #{merge_commit} (head #{pull_request_head})")
  _, received, = run.call("coverage-complete-merge-checkout", ["coverage-complete"], 0,
                          reports: 0, directory: merge_checkout, env: pull_request)
  check(received[0]["payload"]["sha"] == merge_commit,
        "coverage-complete-merge-checkout: signalled #{received[0]['payload']['sha']}, not merge #{merge_commit}")

  nextest, nextest_status = Open3.capture2e(environment, cargo, "nextest", "--version", unsetenv_others: true)
  if nextest_status.success?
    puts "Using #{nextest.lines.first.strip}"
    # Nextest runs each test in its own process, so each test gets evidence of its own.
    full_nextest, = run.call("nextest-full", ["nextest", "run", "--offline"], 0)
    check_measured.call("nextest-full", full_nextest)
    evidence = full_nextest.fetch("coverage_evidence")
    check(!evidence.key?("overlapped_tests"), "nextest-full: tests overlapped")
    check(targets_of.call(full_nextest) == [library, api, tool, cli_tests].sort, "nextest-full: targets")
    tests = evidence["scopes"].select { |scope| scope["kind"] == "test" }.map { |scope| [scope["module"], scope["suite"], scope["name"]] }
    check(tests.sort == full_nextest.fetch("test_modules").flat_map { |mod| mod["test_cases"].map { |test| [mod["name"], test.fetch("test_suite_name", ""), test["name"]] } }.sort,
          "nextest-full: tests with evidence #{tests}")
    check(scope_lines(evidence, "test", api, "", "grows", "src/shapes.rs").include?(9), "nextest-full: grows")
    check(scope_lines(evidence, "test", api, "", "applies", "src/shapes.rs").nil?, "nextest-full: applies touched shapes")
    check(scope_lines(evidence, "test", api, "", "applies", "src/lib.rs").include?(22), "nextest-full: applies")
    negative = scope_lines(evidence, "test", library, "tests", "classifies_negative", "src/lib.rs")
    check(negative.include?(13) && !negative.include?(15), "nextest-full: classifies_negative")
    nextest_covered = files_of.call(full_nextest).map { |path, file| [path, covered.call(file)] }.to_h

    filtered, = run.call("nextest-narrowed", ["nextest", "run", "--offline", "-E", "test(grows)"], 0)
    check(filtered["coverage"]["partial"] == true && filtered["only_test_identifiers"] == ["#{api}//grows"],
          "nextest-narrowed: #{filtered['only_test_identifiers']}")
    check(filtered["coverage_evidence"]["scopes"].select { |scope| scope["kind"] == "test" }.map { |scope| scope["name"] } == ["grows"],
          "nextest-narrowed: evidence of tests that did not run")

    # A shard runs from the archive its plan built, extracted where its binaries outlive the run.
    archive = File.join(root, "tests.tar.zst")
    run.call("nextest-shard-plan", ["test-build", "--offline", "--shard-total", "2"], 0, reports: 0,
             env: { "TUIST_SHARD_REFERENCE" => "coverage-e2e-nextest", "TUIST_TEST_SHARD_ARCHIVE_PATH" => archive })
    check(assignments.flatten.sort == [library, api, tool, cli_tests].sort, "Wrong nextest plan #{assignments}")
    shard_covered = Hash.new { |hash, key| hash[key] = [] }
    assignments.each_with_index do |mods, index|
      # Each shard runs in a clone of its own, as a CI worker does: the archive's binaries name the planning
      # checkout's sources, which coverage maps to the worker's.
      worker = File.join(root, "worker-#{index}")
      Open3.capture2e(environment, "git", "clone", "-q", remote, worker, unsetenv_others: true)
      Open3.capture2e(environment, "git", "remote", "set-url", "origin", git.call("remote", "get-url", "origin"),
                      chdir: worker, unsetenv_others: true)
      # An archive run builds nothing, and nextest rejects Cargo's network options beside `--archive-file`.
      shard, = run.call("nextest-shard-#{index}", ["nextest", "run"], 0, directory: worker,
                        env: { "TUIST_SHARD_PLAN_ID" => plan_id, "TUIST_SHARD_INDEX" => index.to_s,
                               "TUIST_TEST_SHARD_ARCHIVE_PATH" => archive })
      check(shard["shard_plan_id"] == plan_id && shard["coverage"]["partial"] == false, "nextest shard #{index}: partial")
      check(targets_of.call(shard) == mods.sort, "nextest shard #{index}: targets #{targets_of.call(shard)}")
      check(shard["coverage_evidence"]["scopes"].any? { |scope| scope["kind"] == "test" }, "nextest shard #{index}: no test evidence")
      files_of.call(shard).each { |path, file| shard_covered[path] |= covered.call(file) }
    end
    check(shard_covered.reject { |_, lines| lines.empty? }.transform_values(&:sort) == nextest_covered.reject { |_, lines| lines.empty? },
          "The nextest shards together measured something else than the full run")
  else
    puts "SKIP: nextest scenarios (cargo-nextest is not installed)"
  end
  File.write(File.join(root, "summary.json"), JSON.pretty_generate(summaries))
  puts "PASS: all #{summaries.length} public-CLI coverage scenarios"
  puts "Not exercised: Phoenix authorization, database persistence, or dashboard rendering."
ensure
  server.shutdown
  thread.join
end
