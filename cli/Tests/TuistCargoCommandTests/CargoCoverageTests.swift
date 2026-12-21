import FileSystem
import FileSystemTesting
import Foundation
import Path
import TestCoverageAttribution
import Testing
import TuistAlert
import TuistProcess
import TuistTestSupport
@testable import TuistCargoCommand

@Suite(.coverageAttribution)
struct CargoCoverageTests {
    @Test(arguments: [
        (["test"], false),
        (["test", "--workspace", "--no-fail-fast", "--features", "lib", "-j", "4"], false),
        (["test", "--release", "--", "--test-threads", "1", "--include-ignored"], false),
        (["+nightly", "test", "--target", "x86_64-unknown-linux-gnu"], false),
        (["nextest", "run", "--profile", "ci", "--retries", "2"], false),
        (["test", "cart"], true),
        (["test", "--", "cart::adds", "--exact"], true),
        (["test", "--", "--skip", "slow"], true),
        (["test", "--", "--ignored"], true),
        (["test", "-p", "store"], true),
        (["test", "-pstore"], true),
        (["test", "--package=store"], true),
        (["test", "--test", "api"], true),
        (["test", "--lib"], true),
        (["test", "--doc"], true),
        (["test", "--exclude", "store", "--workspace"], true),
        (["nextest", "run", "-E", "test(cart)"], true),
        (["nextest", "run", "--partition", "count:1/2"], true),
        (["nextest", "run", "--run-ignored", "only"], true),
        (["nextest", "run", "--run-ignored=default"], false),
        (["nextest", "run", "cart"], true),
    ])
    func narrowed(arguments: [String], expected: Bool) {
        #expect(CargoCoverage.narrowed(arguments) == expected)
    }

    @Test func dropsTheEvidenceOnlyWhenTheBranchRulesChoseTheRunScopeAndTheRunSetNone() {
        #expect(CargoCoverage.dropsEvidence(answeredScope: "run", explicit: false))
        #expect(!CargoCoverage.dropsEvidence(answeredScope: "run", explicit: true))
        #expect(!CargoCoverage.dropsEvidence(answeredScope: "test", explicit: false))
        #expect(!CargoCoverage.dropsEvidence(answeredScope: "line", explicit: false))
        #expect(!CargoCoverage.dropsEvidence(answeredScope: nil, explicit: false))
        #expect(CargoCoverage.scopeIsExplicit(configured: false, environment: ["TUIST_TEST_COVERAGE_SCOPE": "RUN"]))
        #expect(!CargoCoverage.scopeIsExplicit(configured: false, environment: ["TUIST_TEST_COVERAGE_SCOPE": "line"]))
        #expect(CargoCoverage.scopeIsExplicit(configured: true, environment: [:]))
    }

    @Test func partialWhenAFailureStoppedTheRun() {
        #expect(!CargoCoverage.partial(["test"], failed: false))
        #expect(CargoCoverage.partial(["test"], failed: true))
        #expect(!CargoCoverage.partial(["test", "--no-fail-fast"], failed: true))
        #expect(CargoCoverage.partial(["nextest", "run"], failed: true))
        #expect(!CargoCoverage.partial(["nextest", "run", "--max-fail", "all"], failed: true))
        #expect(CargoCoverage.partial(["test", "--no-fail-fast", "cart"], failed: false))
    }

    /// Coverage-based selection can leave every test of the run's binaries filtered out or ignored: the runner only
    /// lists them, no test process runs, and no profile is written, which instrumentation doesn't explain.
    @Test(.inTemporaryDirectory) func warnsAboutMissingProfilesOnlyWhenATestRan() async throws {
        let directory = URL(fileURLWithPath: try #require(FileSystem.temporaryTestDirectory).pathString)
        let processes = directory.appendingPathComponent("processes")
        try FileManager.default.createDirectory(at: processes, withIntermediateDirectories: true)
        let binary = directory.appendingPathComponent("store-0a1b2c").path
        func record(_ name: String, _ arguments: [String]) throws {
            try Data((arguments.joined(separator: "\0") + "\0").utf8).write(to: processes.appendingPathComponent(name))
        }
        let coverage = CargoCoverage(
            directory: directory, profdata: "/nonexistent/llvm-profdata", cov: "/nonexistent/llvm-cov",
            toolVersion: "", platform: "x86_64-unknown-linux-gnu", attributes: true
        )
        func warnings(executed: Bool) async -> Int {
            let alertController = AlertController()
            let result = await AlertController.$current.withValue(alertController) {
                await coverage.collect(
                    binaries: [binary: "store"], tests: [("store", "", "slow")], packages: [],
                    workspaceRoot: directory.path, repositoryRoot: directory.path, workingDirectory: directory.path,
                    partial: true, executed: executed
                )
            }
            #expect(result == nil)
            return alertController.warnings().count
        }

        try record("1", [binary, "--list", "--format", "terse"])
        // The report says a test ran (a doctest, say), but no process of the recorded binaries did.
        #expect(await warnings(executed: true) == 0)

        try record("2", [binary, "--exact", "slow"])
        // A test process ran and wrote nothing: its binary wasn't instrumented.
        #expect(await warnings(executed: false) == 1)
    }

    /// A selection that left every reported test unexecuted sends an empty partial result, so the server folds the
    /// commit with the skipped tests carried; a run that executed a test, or reported none, sends nothing.
    @Test func reportsEmptyPartialCoverageOnlyWhenTheSelectionRanNothing() throws {
        let result = try #require(CargoCoverage.unexecuted(selectionSkipped: true, tests: 7, ran: 0, paths: ["crates/**"]))
        #expect(result.files.isEmpty)
        #expect(result.partial)
        #expect(result.evidence == nil)
        #expect(result.paths == ["crates/**"])
        #expect(CargoCoverage.unexecuted(selectionSkipped: true, tests: 7, ran: 1, paths: []) == nil)
        #expect(CargoCoverage.unexecuted(selectionSkipped: false, tests: 7, ran: 0, paths: []) == nil)
        #expect(CargoCoverage.unexecuted(selectionSkipped: true, tests: 0, ran: 0, paths: []) == nil)
    }

    @Test func instrumentationKeepsTheProjectsFlags() {
        #expect(CargoCoverage.instrumented([:])["CARGO_BUILD_RUSTFLAGS"] == "-C instrument-coverage")
        #expect(
            CargoCoverage.instrumented(["CARGO_BUILD_RUSTFLAGS": "--cfg ci"])["CARGO_BUILD_RUSTFLAGS"]
                == "--cfg ci -C instrument-coverage"
        )
        // RUSTFLAGS replaces every configured flag, so the flag joins it rather than `build.rustflags`.
        let rustflags = CargoCoverage.instrumented(["RUSTFLAGS": "-D warnings"])
        #expect(rustflags["RUSTFLAGS"] == "-D warnings -C instrument-coverage")
        #expect(rustflags["CARGO_BUILD_RUSTFLAGS"] == nil)
        #expect(
            CargoCoverage.instrumented(["CARGO_ENCODED_RUSTFLAGS": "-D\u{1F}warnings"])["CARGO_ENCODED_RUSTFLAGS"]
                == "-D\u{1F}warnings\u{1F}-C\u{1F}instrument-coverage"
        )
        #expect(CargoCoverage
            .instrumented(["CARGO_ENCODED_RUSTFLAGS": ""])["CARGO_ENCODED_RUSTFLAGS"] == "-C\u{1F}instrument-coverage")
        #expect(
            CargoCoverage.instrumented(["RUSTFLAGS": "-C instrument-coverage"])["RUSTFLAGS"] == "-C instrument-coverage"
        )
    }

    @Test(.inTemporaryDirectory) func hookInstrumentsOnlyTheRepositorysCrates() throws {
        let directory = try #require(FileSystem.temporaryTestDirectory).pathString
        let deps = "\(directory)/repo/target/debug/deps"
        try FileManager.default.createDirectory(atPath: deps, withIntermediateDirectories: true)
        // Cargo's home inside the repository, as CI caches often put it: its registry crates are still dependencies.
        let environment = [
            CargoCoverage.rootVariable: "\(directory)/repo", "CARGO_HOME": "\(directory)/repo/.cargo",
            "CARGO_MANIFEST_DIR": "\(directory)/repo/crates/core",
        ]
        func compile(_ name: String, _ options: [String]) -> [String] {
            ["rustc", "--crate-name", name, "--edition=2021", "src/lib.rs", "--emit=dep-info,metadata,link"] + options
                + ["-C", "extra-filename=-0123456789abcdef", "--out-dir", deps]
        }
        let library = compile("core", ["--crate-type", "lib"])
        #expect(CargoCoverage.instruments(library, environment: environment))
        #expect(!CargoCoverage.instruments(library, environment: environment.filter { $0.key != CargoCoverage.rootVariable }))
        #expect(!CargoCoverage.instruments(library + ["--print", "cfg"], environment: environment))
        #expect(!CargoCoverage.instruments(
            ["rustc", "--crate-name", "core", "--crate-type", "lib", "--emit=dep-info,metadata", "--out-dir", deps],
            environment: environment
        ))
        #expect(CargoCoverage.instruments(compile("core", ["--test"]), environment: environment))
        #expect(CargoCoverage.instruments(compile("tool", ["--crate-type", "bin"]), environment: environment))
        var registry = environment
        registry["CARGO_MANIFEST_DIR"] = "\(directory)/repo/.cargo/registry/src/index-0/serde-1.0.0"
        #expect(!CargoCoverage.instruments(library, environment: registry))
        var outside = environment
        outside["CARGO_MANIFEST_DIR"] = "\(directory)/elsewhere/core"
        #expect(!CargoCoverage.instruments(library, environment: outside))

        // Build scripts and proc macros run during the build, not in the tests.
        #expect(!CargoCoverage.instruments(compile("build_script_build", ["--crate-type", "bin"]), environment: environment))
        #expect(!CargoCoverage.instruments(compile("macros", ["--crate-type", "proc-macro"]), environment: environment))
        #expect(CargoCoverage.marker(library)?.path == "\(deps)/core-0123456789abcdef.tuist-coverage")
    }

    @Test(.inTemporaryDirectory) func switchingVariantsSwapsOnlyTheRepositorysLinkedCrates() throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let repository = directory.appending(component: "repo")
        let profile = URL(fileURLWithPath: repository.pathString).appendingPathComponent("target/debug").path
        let cache = URL(fileURLWithPath: directory.pathString).appendingPathComponent("cache")
        let home = "\(directory.pathString)/home"
        let plain = ["CARGO_HOME": home]
        var coverage = plain
        coverage[CargoCoverage.rootVariable] = repository.pathString
        let fileManager = FileManager.default
        func write(_ path: String, _ text: String = "") {
            try? fileManager.createDirectory(
                atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true
            )
            fileManager.createFile(atPath: path, contents: Data(text.utf8))
        }
        func read(_ path: String) -> String? { (try? String(contentsOfFile: "\(profile)/\(path)", encoding: .utf8)) }
        // A unit's dep-info, outputs and Cargo fingerprint, whose content says which variant built it.
        func unit(_ stem: String, outputs: [String], source: String, variant: String?, in directory: String = "deps") {
            let fingerprint = directory == "deps" ? "\(profile)/.fingerprint/pkg-\(stem.split(separator: "-").last!)/lib"
                : "\(profile)/\(directory)/../fingerprint/lib"
            // rustc names outputs as Cargo spelled the target directory, which may differ from the profile's spelling
            // (`/private/var` and `/var` on macOS).
            let spelled = profile.hasPrefix("/private/") ? String(profile.dropFirst("/private".count)) : "/private" + profile
            var text = ""
            for output in outputs + ["\(stem).d"] {
                let path = fileManager.fileExists(atPath: spelled) ? spelled : profile
                text += "\(path)/\(directory)/\(output.replacingOccurrences(of: " ", with: "\\ ")): \(source)\n"
                write("\(profile)/\(directory)/\(output)", variant ?? "")
            }
            write("\(profile)/\(directory)/\(stem).d", text + "\n\(source):\n")
            if let variant {
                write(fingerprint, variant)
                if variant == "coverage" { write("\(profile)/\(directory)/\(stem).tuist-coverage") }
            }
        }
        func repositoryUnits(_ variant: String) {
            unit("core-0a", outputs: ["libcore-0a.rlib", "libcore-0a.rmeta"], source: "crates/core/src/lib.rs", variant: variant)
            unit("core-0b", outputs: ["core-0b"], source: "crates/core/src/lib.rs", variant: variant)
            // Cargo 1.100's build-directory layout: each unit in `build/<package>/<hash>`.
            unit(
                "grep-0c", outputs: ["libgrep-0c.rlib"], source: "crates/grep/src/lib.rs", variant: variant,
                in: "build/grep/0c/out"
            )
        }
        func reconcile(_ arguments: [String], _ environment: [String: String]) {
            CargoCoverage.reconcile(
                arguments: arguments, environment: environment,
                profile: environment == coverage ? URL(fileURLWithPath: profile) : nil, cacheDirectory: cache,
                directory: repository
            )
        }
        func registered() -> Bool {
            !((try? fileManager.contentsOfDirectory(atPath: cache.appendingPathComponent("coverage-profiles").path)) ?? [])
                .isEmpty
        }
        repositoryUnits("plain")
        unit("macros-0d", outputs: ["libmacros-0d.dylib"], source: "crates/macros/src/lib.rs", variant: "plain")
        unit("serde-0e", outputs: ["libserde-0e.rlib"], source: "\(home)/registry/src/i/serde-1/src/lib.rs", variant: "plain")
        unit("core-0f", outputs: ["libcore-0f.rmeta"], source: "crates/core/src/lib.rs", variant: "plain")
        unit(
            "build_script_build-10",
            outputs: ["build_script_build-10"],
            source: "crates/grep/build.rs",
            variant: "plain",
            in: "build/grep/10/out"
        )
        // A source file a build script generated in its `OUT_DIR`, and a unit without a fingerprint.
        unit("tables", outputs: ["tables"], source: "crates/grep/data.txt", variant: nil, in: "build/grep/11/out")
        unit("my tool-12", outputs: ["my tool-12"], source: "\(repository.pathString)/tools/src/main.rs", variant: nil)

        // With coverage, the repository's plain libraries, binaries and harnesses go aside with their fingerprints;
        // dependencies, proc macros, metadata and build scripts stay. A unit without a fingerprint is deleted.
        reconcile(["test"], coverage)
        #expect(read("deps/libcore-0a.rlib") == nil && read(".fingerprint/pkg-0a/lib") == nil && read("deps/core-0b") == nil)
        #expect(read("build/grep/0c/out/libgrep-0c.rlib") == nil && read("deps/my tool-12") == nil)
        #expect(read("deps/core-0a.d") == nil && read("deps/libmacros-0d.dylib") == "plain")
        #expect(read("deps/libserde-0e.rlib") == "plain" && read("deps/libcore-0f.rmeta") == "plain")
        #expect(read("build/grep/10/out/build_script_build-10") == "plain" && read("build/grep/11/out/tables") == "")
        #expect(registered())

        // Cargo builds the instrumented variant; without coverage, the plain one comes back, fingerprint included.
        repositoryUnits("coverage")
        reconcile(["check"], plain)
        reconcile(["test", "--release"], plain)
        #expect(read("deps/libcore-0a.rlib") == "coverage")
        reconcile(["build"], plain)
        #expect(read("deps/libcore-0a.rlib") == "plain" && read(".fingerprint/pkg-0a/lib") == "plain")
        #expect(read("deps/core-0b") == "plain" && read("deps/core-0a.tuist-coverage") == nil)
        #expect(read("build/grep/0c/out/libgrep-0c.rlib") == "plain" && read("build/grep/0c/fingerprint/lib") == "plain")
        #expect(read("deps/libserde-0e.rlib") == "plain" && read("deps/libmacros-0d.dylib") == "plain")
        // Nothing instrumented is left in the profile, so later builds stop looking.
        #expect(!registered())

        reconcile(["test"], coverage)
        #expect(read("deps/libcore-0a.rlib") == "coverage" && read(".fingerprint/pkg-0a/lib") == "coverage")
        #expect(read("deps/core-0a.tuist-coverage") == "" && read("build/grep/0c/fingerprint/lib") == "coverage")
    }

    @Test func requestedByConfigurationUnlessTheEnvironmentSaysOtherwise() {
        #expect(!CargoCoverage.requested(upload: false, environment: [:]))
        #expect(CargoCoverage.requested(upload: true, environment: [:]))
        #expect(!CargoCoverage.requested(upload: true, environment: ["TUIST_COVERAGE_UPLOAD": "0"]))
        #expect(CargoCoverage.requested(upload: false, environment: ["TUIST_COVERAGE_UPLOAD": "1"]))
    }

    @Test func identifiersEncodeSlashesInsideTheirParts() {
        #expect(
            CargoCoverage.identifier(module: "app::bin/tool", suite: "doctests", name: "src/lib.rs - add (line 4)")
                == "app::bin%2Ftool/doctests/src%2Flib.rs - add (line 4)"
        )
        #expect(CargoCoverage.identifier(module: "app", suite: "cart::tests", name: "adds_100%") == "app/cart::tests/adds_100%25")
    }

    @Test func rangesFlattenConsecutiveLines() {
        #expect(CargoCoverage.ranges([3, 4, 5, 9, 11, 12]) == [3, 5, 9, 9, 11, 12])
        #expect(CargoCoverage.ranges([]) == [])
    }

    @Test(arguments: [
        ("_RNvCshnd9XvarvH6_11cov_fixture3add", "cov_fixture::add", "cov_fixture::add"),
        ("_RINvCshnd9XvarvH6_11cov_fixture5applyppEB2_", "cov_fixture::apply::<_, _>", "cov_fixture::apply"),
        (
            "_RNvMNtCshnd9XvarvH6_11cov_fixture6shapesNtB2_6Square4area",
            "<cov_fixture::shapes::Square>::area",
            "<cov_fixture::shapes::Square>::area"
        ),
        (
            "_RINvCsk6n2xfjCQ68_11cov_fixture5applylNCNvNtCs5XdXOshBfAE_3api6common6helper0EBG_",
            "cov_fixture::apply::<i32, api::common::helper::{closure#0}>",
            "cov_fixture::apply"
        ),
        (
            // A closure in a closure: their empty names are `0` and `0`, not `00`.
            "_RNCNCNvMNtCseUI5hNHE9vl_16tuist_cas_plugin8endpointNtB6_16ResolvedEndpoint5lists00B8_",
            "<tuist_cas_plugin::endpoint::ResolvedEndpoint>::lists::{closure#0}::{closure#0}",
            "<tuist_cas_plugin::endpoint::ResolvedEndpoint>::lists::{closure#0}::{closure#0}"
        ),
        (
            "_RNvNtNtCshnd9XvarvH6_11cov_fixture6shapes5testss_4area",
            "cov_fixture::shapes::tests::area",
            "cov_fixture::shapes::tests::area"
        ),
        ("_ZN11cov_fixture3add17h0123456789abcdefE", "cov_fixture::add", "cov_fixture::add"),
        ("src/lib.rs;_RNvCshnd9XvarvH6_11cov_fixture3add", "cov_fixture::add", "cov_fixture::add"),
        ("not_a_rust_symbol", "not_a_rust_symbol", "not_a_rust_symbol"),
    ])
    func demangles(symbol: String, demangled: String, function: String) {
        #expect(CargoSymbol.demangle(symbol) == demangled)
        #expect(CargoSymbol.function(symbol) == function)
    }

    @Test(.inTemporaryDirectory) func filesMergeInstantiationsAndLeaveTestCodeOut() throws {
        let directory = try #require(FileSystem.temporaryTestDirectory).pathString
        for file in ["src/lib.rs", "tests/api.rs"] {
            try FileManager.default.createDirectory(
                atPath: directory + "/" + (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true
            )
            FileManager.default.createFile(atPath: directory + "/" + file, contents: Data())
        }
        // A relative path is the workspace's, as the compilation cache's remapping writes it.
        let lcov = """
        SF:src/lib.rs
        FN:3,_RINvCshnd9XvarvH6_11cov_fixture5applyppEB2_
        FN:3,_RINvCsk6n2xfjCQ68_11cov_fixture5applylNCNvNtCs5XdXOshBfAE_3api6common6helper0EBG_
        FN:8,_RNvCshnd9XvarvH6_11cov_fixture3add
        FNDA:0,_RINvCshnd9XvarvH6_11cov_fixture5applyppEB2_
        FNDA:2,_RINvCsk6n2xfjCQ68_11cov_fixture5applylNCNvNtCs5XdXOshBfAE_3api6common6helper0EBG_
        FNDA:0,_RNvCshnd9XvarvH6_11cov_fixture3add
        DA:1,7
        DA:3,2
        DA:4,2
        DA:8,0
        DA:9,0
        end_of_record
        SF:\(directory)/tests/api.rs
        DA:2,1
        end_of_record
        SF:/rustc/58cf8f9c35b355199727627d07ae34a4e2846d67/library/core/src/option.rs
        DA:1,1
        end_of_record
        """
        let resolver = CargoCoverage.Resolver(
            packages: [CargoCoverage.Package(name: "cov-fixture", directory: directory, testSources: [])],
            workspaceRoot: directory, repositoryRoot: directory, workingDirectory: "/"
        )
        let files = CargoCoverage.files(CargoCoverage.LCOVFile.parse(Data(lcov.utf8)), resolver: resolver)

        #expect(files.map { $0["path"] as? String } == ["src/lib.rs", "tests/api.rs"])
        let library = files[0]
        #expect(library["targets"] as? [String] == ["cov-fixture"])
        #expect(library["is_test"] as? Bool == false)
        #expect(library["covered_lines"] as? Int == 3)
        #expect(library["executable_lines"] as? Int == 5)
        #expect(library["line_numbers"] as? [Int] == [1, 3, 4, 8, 9])
        #expect(library["execution_counts"] as? [Int] == [7, 2, 2, 0, 0])
        let functions = try #require(library["functions"] as? [[String: Any]])
        // Line 1 starts before any function, so no function owns it.
        #expect(functions.map { $0["name"] as? String } == ["cov_fixture::apply", "cov_fixture::add"])
        #expect(functions.map { $0["execution_count"] as? Int } == [2, 0])
        #expect(functions.map { $0["covered_lines"] as? Int } == [2, 0])
        #expect(functions.map { $0["executable_lines"] as? Int } == [2, 2])

        let tests = files[1]
        #expect(tests["is_test"] as? Bool == true)
        #expect(tests["covered_lines"] as? Int == 1)
        #expect(tests["line_numbers"] as? [Int] == [])
    }

    @Test(.inTemporaryDirectory) func archiveBuiltInAnotherCheckoutResolvesToThisOne() throws {
        let temporary = URL(fileURLWithPath: try #require(FileSystem.temporaryTestDirectory).pathString).path
        // The build job's checkout, spelled as Cargo spells it (`/private/var/...` on macOS), and this worker's.
        let spelled = !temporary.hasPrefix("/private/") && FileManager.default.fileExists(atPath: "/private" + temporary)
            ? "/private" + temporary : temporary
        let build = spelled + "/build/ws"
        let directory = temporary + "/worker"
        for path in ["crates/a/src/lib.rs", "crates/b/src/lib.rs", "shared/util.rs"] {
            for root in [build, directory] {
                let url = URL(fileURLWithPath: "\(root)/\(path)")
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: url)
            }
        }
        let listing = """
        {"rust-suites": {
          "a": {"binary-id": "a", "binary-path": "/x/a-1", "package-id": "path+file://\(build)/crates/a#0.1.0",
                "cwd": "\(directory)/crates/a", "testcases": {}},
          "b::api": {"binary-id": "b::api", "binary-path": "/x/api-2", "package-id": "path+file://\(build)/crates/b#b@0.1.0",
                     "cwd": "\(directory)/crates/b", "testcases": {}}
        }}
        """
        let inventory = try JSONDecoder().decode(NextestInventory.self, from: Data(listing.utf8))
        #expect(inventory.sourceRemaps.map { "\($0.from) -> \($0.to)" } == ["\(build) -> \(directory)"])

        let lcov = """
        SF:\(build)/crates/a/src/lib.rs
        DA:1,1
        end_of_record
        SF:\(build)/crates/b/src/lib.rs
        DA:1,0
        end_of_record
        SF:\(build)/shared/util.rs
        DA:1,2
        end_of_record
        SF:/elsewhere/shared/util.rs
        DA:1,2
        end_of_record
        """
        let resolver = CargoCoverage.Resolver(
            packages: [
                CargoCoverage.Package(name: "a", directory: "\(directory)/crates/a", testSources: []),
                CargoCoverage.Package(name: "b", directory: "\(directory)/crates/b", testSources: []),
            ],
            workspaceRoot: directory, repositoryRoot: directory, workingDirectory: directory,
            remaps: inventory.sourceRemaps
        )
        let files = CargoCoverage.files(CargoCoverage.LCOVFile.parse(Data(lcov.utf8)), resolver: resolver)

        #expect(files.map { $0["path"] as? String } == ["crates/a/src/lib.rs", "crates/b/src/lib.rs", "shared/util.rs"])
        #expect(files.map { $0["targets"] as? [String] ?? [] } == [["a"], ["b"], []])
        #expect(files.map { $0["covered_lines"] as? Int } == [1, 0, 1])
    }

    @Test(.inTemporaryDirectory) func processesAreMatchedToTheBinariesTheRunReported() throws {
        let directory = URL(fileURLWithPath: try #require(FileSystem.temporaryTestDirectory).pathString)
        let processes = directory.appendingPathComponent("processes")
        try FileManager.default.createDirectory(at: processes, withIntermediateDirectories: true)
        func record(_ name: String, _ arguments: [String], profiles: Int = 1) throws {
            try Data(arguments.map { $0 + "\0" }.joined().utf8).write(to: processes.appendingPathComponent(name))
            for index in 0 ..< profiles {
                FileManager.default.createFile(
                    atPath: processes.appendingPathComponent("\(name)-\(index)-1_0.profraw").path,
                    contents: Data()
                )
            }
        }
        try record("aaaaaaaa", ["/other/target/debug/deps/api-1111", "--exact", "cart::adds", "--nocapture"], profiles: 2)
        try record("bbbbbbbb", ["/other/target/debug/deps/api-1111", "--list", "--format", "terse"])
        try record("cccccccc", ["/workspace/target/debug/deps/store-2222"])
        try record("dddddddd", ["/tmp/rustdoctest1/rust_out"])
        // Batches the test recorder watched: one recorded its tests, one left no record, so its tests ran again alone.
        let batch = ["/workspace/target/debug/deps/store-2222", "--exact", "--test-threads=1", "a", "b"]
        try record("eeeeeeee", batch)
        FileManager.default.createFile(atPath: processes.appendingPathComponent("eeeeeeee.tests").path, contents: Data())
        try record("ffffffff", batch)

        let found = CargoCoverage.processes(in: directory, binaries: [
            "/workspace/target/debug/deps/api-1111": "store::api",
            "/workspace/target/debug/deps/store-2222": "store",
        ])

        // An archive's binaries run from where it was extracted: the file name, hash included, identifies them.
        #expect(found.map(\.module) == ["store::api", "store", "store"])
        #expect(found.map(\.test) == ["cart::adds", nil, nil])
        #expect(found.map(\.binary) == [
            "/other/target/debug/deps/api-1111", "/workspace/target/debug/deps/store-2222",
            "/workspace/target/debug/deps/store-2222",
        ])
        #expect(found.map(\.profiles.count) == [2, 1, 1])
        #expect(found.map { $0.tests?.lastPathComponent } == [nil, nil, "eeeeeeee.tests"])
    }

    @Test(.inTemporaryDirectory) func executablesAreTheFilesInTheProfileDirectory() throws {
        let profile = URL(fileURLWithPath: try #require(FileSystem.temporaryTestDirectory).pathString)
            .appendingPathComponent("target/debug")
        func executable(_ path: String) throws {
            let url = profile.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: Data())
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        // Cargo 1.100's layout: the package's build directory is named like its binary.
        try executable("build/foo/1111/out/cli-1111")
        try executable("foo")
        let packages = [CargoCoverage.Package(name: "foo", directory: "/workspace", testSources: [], executables: ["foo"])]

        let found = CargoCoverage.executables(
            beside: [profile.appendingPathComponent("build/foo/1111/out/cli-1111").path], packages: packages
        )

        #expect(found == [profile.appendingPathComponent("foo").path])
    }

    @Test func executablesAreBuiltOnlyForPackagesWithIntegrationTestsOrBenchmarks() {
        let built = CargoCoverage.builtPackages([
            "/t/deps/cli-1": "app::cli",
            "/t/deps/bench-2": "perf::bench/speed",
            "/t/deps/core-3": "core",
            "/t/deps/tool-4": "tools::bin/tool",
            "/t/deps/demo-5": "docs::example/demo",
        ])

        // Cargo builds `bin` targets for integration tests and benchmarks (`CARGO_BIN_EXE_<name>`), never for a
        // library's, a binary's or an example's own tests, which leave an earlier build's executable in place.
        #expect(built == ["app", "perf"])
    }

    @Test func storedDeflateBlocksSpanLargeInputs() throws {
        let data = Data((0 ..< 150_000).map { UInt8($0 % 251) })
        let deflated = CargoCoverage.deflate(data)
        #expect(!deflated.isEmpty)
        #expect(deflated != data)
    }

    // MARK: - Real Cargo

    static let hasLLVMTools: Bool = {
        let process = Foundation.Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["rustc", "--print", "sysroot"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        let sysroot = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        process.waitUntilExit()
        let rustlib = URL(fileURLWithPath: sysroot).appendingPathComponent("lib/rustlib")
        let hosts = (try? FileManager.default.contentsOfDirectory(atPath: rustlib.path)) ?? []
        return hosts
            .contains { FileManager.default.isExecutableFile(atPath: rustlib.appendingPathComponent("\($0)/bin/llvm-cov").path) }
    }()

    @Test(.inTemporaryDirectory, .enabled(if: hasLLVMTools)) func collectsRealCargoAndNextestCoverage() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let root = URL(fileURLWithPath: directory.pathString)
        let fixture = TestPaths.fixturesDirectory.appending(component: "CargoCoverage")
        for item in ["Cargo.toml", "src", "tests"] {
            try FileManager.default.copyItem(
                atPath: fixture.appending(component: item).pathString, toPath: root.appendingPathComponent(item).path
            )
        }
        let canonical = CargoCoverage.Resolver.canonical(directory.pathString)
        let runner = CommandRunner()
        let process = CargoProcess(runner: runner)
        var environment = ProcessInfo.processInfo.environment
        environment["TUIST_CARGO_ACTIVE"] = "1"
        for name in ["RUSTFLAGS", "CARGO_ENCODED_RUSTFLAGS", "CARGO_BUILD_RUSTFLAGS", "LLVM_PROFILE_FILE"] {
            environment[name] = nil
        }
        let executable = try await process.executable(
            invocation: CargoInvocation(["test"]),
            environment: environment,
            directory: directory
        )
        environment["RUSTUP_TOOLCHAIN"] = executable.toolchain ?? environment["RUSTUP_TOOLCHAIN"]
        let reporting = CargoReporting(
            process: process, directory: directory, environment: environment, handle: "test/project",
            serverURL: URL(string: "https://tuist.dev")!
        )
        let packages = [CargoCoverage.Package(
            name: "cov-fixture", directory: directory.pathString,
            testSources: [root.appendingPathComponent("tests/api.rs").path, root.appendingPathComponent("tests/cli.rs").path],
            executables: ["tool", "cov-fixture"]
        )]

        // Plain `cargo test` without Tuist's test runner: a binary's tests share its process, so none gets evidence.
        let session = root.appendingPathComponent("session")
        let prepared = await CargoCoverage.prepare(
            invocation: CargoInvocation(["test"]), environment: environment, directory: directory, root: session,
            cacheDirectory: session, hooked: false, process: process
        )
        let coverage = try #require(prepared.coverage)
        #expect(coverage.attributes)
        var result: CargoTestResult?
        try await CargoTestService(runner: runner).execute(CargoExecutionContext(
            executable: executable.path, directory: directory, arguments: ["test"], environment: prepared.environment,
            reporting: reporting
        )) { result = $0 }
        let report = try #require(result?.report)
        #expect(Set(report.binaries.values) == ["cov-fixture", "cov-fixture::bin/tool", "cov-fixture::api", "cov-fixture::cli"])
        let collected = try #require(await coverage.collect(
            binaries: report.binaries,
            tests: [("cov-fixture::api", "", "grows"), ("cov-fixture::api", "", "applies"), ("cov-fixture", "tests", "adds")],
            packages: packages, workspaceRoot: directory.pathString, repositoryRoot: canonical,
            workingDirectory: directory.pathString, partial: false
        ))
        let files = Dictionary(uniqueKeysWithValues: collected.files.map { ($0["path"] as! String, $0) })
        let library = try #require(files["src/lib.rs"])
        let counts = Dictionary(
            uniqueKeysWithValues: zip(library["line_numbers"] as! [Int], library["execution_counts"] as! [Int])
        )
        // `classify` ran for a negative number (the library's tests) and zero (the binary's), never a positive one.
        #expect(counts[13] == 1)
        #expect(counts[15] == 1)
        #expect(counts[17] == 0)
        let functions = (library["functions"] as! [[String: Any]]).map { $0["name"] as! String }
        #expect(functions.filter { $0 == "cov_fixture::apply" }.count == 1)
        #expect(files["tests/api.rs"]?["is_test"] as? Bool == true)
        #expect(files["tests/common/mod.rs"]?["is_test"] as? Bool == true)
        #expect(files["src/shapes.rs"]?["targets"] as? [String] == ["cov-fixture"])
        // A test ran the binary named like its package. Since Cargo 1.100 a walk up from the test binaries passes
        // `target/debug/build/cov-fixture`, a directory, which `llvm-cov` can't read: only the file counts.
        let main = try #require(files["src/main.rs"])
        #expect(Dictionary(uniqueKeysWithValues: zip(main["line_numbers"] as! [Int], main["execution_counts"] as! [Int]))[2] == 1)

        let evidence = try #require(collected.evidence)
        #expect(evidence["status"] as? String == "collected")
        // A binary's tests share its process, so no test has evidence of its own and no scope is sent.
        #expect((evidence["scopes"] as! [[String: Any]]).isEmpty)
        let overlapped = (evidence["overlapped_tests"] as? [[String: Any]] ?? []).map { $0["name"] as! String }
        #expect(Set(overlapped) == ["grows", "applies", "adds"])

        // A run that skipped every test of the integration test binaries, as a coverage-based selection does, records
        // no process for them. Its files keep the full run's executable lines, the code only those binaries reached
        // with no executions, so a skipped binary never takes lines out of an unchanged file.
        let processes = coverage.directory.appendingPathComponent("processes")
        for record in try FileManager.default.contentsOfDirectory(atPath: processes.path) where !record.contains("-") {
            let binary = try String(contentsOf: processes.appendingPathComponent(record), encoding: .utf8)
                .split(separator: "\0").first.map { URL(fileURLWithPath: String($0)).lastPathComponent } ?? ""
            guard binary.hasPrefix("api-") || binary.hasPrefix("cli-") else { continue }
            for entry in try FileManager.default.contentsOfDirectory(atPath: processes.path)
                where entry == record || entry.hasPrefix(record + "-")
            {
                try FileManager.default.removeItem(at: processes.appendingPathComponent(entry))
            }
        }
        let selective = try #require(await coverage.collect(
            binaries: report.binaries, tests: [("cov-fixture", "tests", "adds")], packages: packages,
            workspaceRoot: directory.pathString, repositoryRoot: canonical, workingDirectory: directory.pathString,
            partial: true
        ))
        func layout(_ files: [[String: Any]]) -> [String: [Int]] {
            Dictionary(uniqueKeysWithValues: files.filter { $0["is_test"] as? Bool == false }
                .map { ($0["path"] as! String, $0["line_numbers"] as! [Int]) })
        }
        #expect(layout(selective.files) == layout(collected.files))
        let selectiveFiles = Dictionary(uniqueKeysWithValues: selective.files.map { ($0["path"] as! String, $0) })
        let selectiveMain = try #require(selectiveFiles["src/main.rs"])
        #expect((selectiveMain["execution_counts"] as! [Int]).allSatisfy { $0 == 0 })

        // Nextest: each test runs in its own process, so each test gets evidence of its own.
        guard (try? await process.capture(
            executable.path,
            arguments: ["nextest", "--version"],
            environment: environment,
            directory: directory
        )) != nil
        else { return }
        let nextestSession = root.appendingPathComponent("nextest-session")
        let nextestPrepared = await CargoCoverage.prepare(
            invocation: CargoInvocation(["nextest", "run"]), environment: environment, directory: directory,
            root: nextestSession, cacheDirectory: nextestSession, hooked: false, process: process
        )
        let nextestCoverage = try #require(nextestPrepared.coverage)
        let context = CargoExecutionContext(
            executable: executable.path, directory: directory, arguments: ["nextest", "run"],
            environment: nextestPrepared.environment, reporting: reporting
        )
        let run = try await CargoNextestService(runner: runner).prepare(context, root: nextestSession)
        try await process.execute(
            executable.path,
            arguments: run.arguments,
            environment: context.environment,
            directory: directory
        )
        let inventory = try #require(run.inventory)
        let nextestCollected = try #require(await nextestCoverage.collect(
            binaries: inventory.binaries, executables: inventory.executables, tests: [], packages: packages,
            workspaceRoot: directory.pathString, repositoryRoot: canonical, workingDirectory: directory.pathString,
            partial: false
        ))
        let nextestEvidence = try #require(nextestCollected.evidence)
        let nextestPaths = nextestEvidence["paths"] as! [String]
        let nextestScopes = nextestEvidence["scopes"] as! [[String: Any]]
        func testLines(_ name: String, suite: String = "", module: String, in file: String) -> Set<Int>? {
            guard let scope = nextestScopes.first(where: {
                $0["kind"] as? String == "test" && $0["module"] as? String == module && $0["suite"] as? String == suite
                    && $0["name"] as? String == name
            }), let index = nextestPaths.firstIndex(of: file),
            let position = (scope["files"] as! [Int]).firstIndex(of: index)
            else { return nil }
            let ranges = (scope["lines"] as! [[Int]])[position]
            return Set(stride(from: 0, to: ranges.count, by: 2).flatMap { ranges[$0] ... ranges[$0 + 1] })
        }
        #expect(testLines("grows", module: "cov-fixture::api", in: "src/shapes.rs")?.contains(9) == true)
        #expect(testLines("applies", module: "cov-fixture::api", in: "src/shapes.rs") == nil)
        #expect(testLines("applies", module: "cov-fixture::api", in: "src/lib.rs")?.contains(22) == true)
        #expect(testLines("classifies_negative", suite: "tests", module: "cov-fixture", in: "src/lib.rs")?.contains(13) == true)
        #expect(testLines("classifies_negative", suite: "tests", module: "cov-fixture", in: "src/lib.rs")?.contains(15) == false)
        // The test runs the package's executable, whose code only that binary's coverage map holds.
        #expect(testLines("runs_tool", module: "cov-fixture::cli", in: "src/bin/tool.rs")?.contains(2) == true)
        #expect(testLines("runs_main", module: "cov-fixture::cli", in: "src/main.rs")?.contains(2) == true)
        #expect(testLines("runs_main", module: "cov-fixture::cli", in: "src/bin/tool.rs") == nil)
        #expect(nextestEvidence["overlapped_tests"] == nil)
        #expect(Set(nextestScopes.map { $0["kind"] as! String }) == ["test"])
    }

    @Test(.inTemporaryDirectory, .enabled(if: hasLLVMTools)) func batchedTestsGetTheEvidenceOfTestsRunApart() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let root = URL(fileURLWithPath: directory.pathString)
        let fixture = TestPaths.fixturesDirectory.appending(component: "CargoCoverage")
        for item in ["Cargo.toml", "src", "tests"] {
            try FileManager.default.copyItem(
                atPath: fixture.appending(component: item).pathString, toPath: root.appendingPathComponent(item).path
            )
        }
        let canonical = CargoCoverage.Resolver.canonical(directory.pathString)
        let runner = CommandRunner()
        let process = CargoProcess(runner: runner)
        var environment = ProcessInfo.processInfo.environment
        environment["TUIST_CARGO_ACTIVE"] = "1"
        for name in ["RUSTFLAGS", "CARGO_ENCODED_RUSTFLAGS", "CARGO_BUILD_RUSTFLAGS", "LLVM_PROFILE_FILE"] {
            environment[name] = nil
        }
        let executable = try await process.executable(
            invocation: CargoInvocation(["test"]), environment: environment, directory: directory
        )
        environment["RUSTUP_TOOLCHAIN"] = executable.toolchain ?? environment["RUSTUP_TOOLCHAIN"]
        let reporting = CargoReporting(
            process: process, directory: directory, environment: environment, handle: "test/project",
            serverURL: URL(string: "https://tuist.dev")!
        )
        let packages = [CargoCoverage.Package(
            name: "cov-fixture", directory: directory.pathString,
            testSources: [root.appendingPathComponent("tests/api.rs").path, root.appendingPathComponent("tests/cli.rs").path],
            executables: ["tool", "cov-fixture"]
        )]
        func prepare(_ name: String) async throws -> (CargoCoverage, [String: String]) {
            let session = root.appendingPathComponent(name)
            let prepared = await CargoCoverage.prepare(
                invocation: CargoInvocation(["test"]), environment: environment, directory: directory, root: session,
                cacheDirectory: session, hooked: false, process: process
            )
            return (try #require(prepared.coverage), prepared.environment)
        }
        // The build, and the binaries it reported with their modules.
        let (_, buildEnvironment) = try await prepare("build")
        var result: CargoTestResult?
        try await CargoTestService(runner: runner).execute(CargoExecutionContext(
            executable: executable.path, directory: directory, arguments: ["test"], environment: buildEnvironment,
            reporting: reporting
        )) { result = $0 }
        let binaries = try #require(result?.report).binaries

        func run(_ environment: [String: String]) -> [String] {
            let specs = binaries.sorted { $0.key < $1.key }.enumerated().map { index, entry in
                CargoTestScheduler.Spec(
                    key: "\(index)", sequence: UInt64(index), binary: entry.key, arguments: [], environment: environment,
                    directory: directory.pathString, module: entry.value, next: ["/runner/\(CargoCoverage.runnerName)"]
                )
            }
            var outputs: [String] = []
            let scheduler = CargoTestScheduler(plan: nil, failFast: false) { outputs.append(String(
                decoding: $1.stdout,
                as: UTF8.self
            )) }
            var handed = false
            scheduler.run(intake: {
                defer { handed = true }
                return handed ? [] : specs
            }, done: { handed })
            return outputs
        }
        func scopes(_ coverage: CargoCoverage) async throws -> [String: [String: [Int]]] {
            let collected = try #require(await coverage.collect(
                binaries: binaries, tests: [], packages: packages, workspaceRoot: directory.pathString,
                repositoryRoot: canonical, workingDirectory: directory.pathString, partial: false
            ))
            let evidence = try #require(collected.evidence)
            let paths = evidence["paths"] as! [String]
            var result: [String: [String: [Int]]] = [:]
            for scope in evidence["scopes"] as! [[String: Any]] {
                let key = "\(scope["module"]!)/\(scope["suite"]!)/\(scope["name"]!)"
                let files = (scope["files"] as! [Int]).map { paths[$0] }
                result[key] = Dictionary(uniqueKeysWithValues: zip(files, scope["lines"] as! [[Int]]))
            }
            return result
        }

        // Together: the recorder watches each binary's tests run one after another in one process.
        let (together, togetherEnvironment) = try await prepare("together")
        try #require(togetherEnvironment[CargoTestRecorder.libraryVariable] != nil)
        let togetherOutput = run(togetherEnvironment).joined()
        let records = try FileManager.default
            .contentsOfDirectory(atPath: together.directory.appendingPathComponent("processes").path)
        #expect(records.contains { $0.hasSuffix(".\(CargoTestRecorder.recordExtension)") })
        // Each test is reported with how long it ran, from the recorder.
        #expect(togetherOutput.contains("test applies ... ok <"))
        #expect(togetherOutput.contains("test runs_tool ... ok <"))

        // Apart: one process per test.
        let (apart, prepared) = try await prepare("apart")
        var apartEnvironment = prepared
        apartEnvironment[CargoTestRecorder.libraryVariable] = nil
        _ = run(apartEnvironment)

        let recorded = try await scopes(together)
        #expect(!recorded.isEmpty)
        #expect(recorded == (try await scopes(apart)))
        // The test runs the package's executable, whose lines the executable's own profile holds.
        #expect(recorded["cov-fixture::cli//runs_tool"]?["src/bin/tool.rs"] != nil)
    }
}
