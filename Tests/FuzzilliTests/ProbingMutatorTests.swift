// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
// https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import Foundation
import Testing

@testable import Fuzzilli

@Suite struct ProbingMutatorTests {
    @Test func testProbingMutatorSkipsWorkerFunctions() throws {
        let fuzzer = makeMockFuzzer()
        try fuzzer.sync {
            let b = fuzzer.makeBuilder()
            let f = b.buildWorkerFunction(with: .parameters(n: 1)) { args in
                let v1 = b.loadInt(1)
                b.binary(args[0], v1, with: .Add)
                b.buildPlainFunction(with: .parameters(n: 0)) { _ in
                    let v2 = b.loadInt(2)
                    b.binary(v2, b.loadInt(3), with: .Add)
                }
            }
            let afterObj = b.createObject(with: [:])
            b.callFunction(f, withArgs: [afterObj])
            let program = b.finalize()

            // Only variables used outside the worker function (f and afterObj) are candidates.
            let instrumented = try #require(ProbingMutator().instrument(program, for: fuzzer))
            let probes = instrumented.code.filter { $0.op is Probe }
            #expect(probes.count == 1)
            #expect(probes.allSatisfy { [f, afterObj].contains($0.input(0)) })
        }
    }

    @Test func testProbingMutatorOnlyWorkerFunctions() {
        let fuzzer = makeMockFuzzer()
        try fuzzer.sync {
            let b = fuzzer.makeBuilder()
            let _ = b.buildWorkerFunction(with: .parameters(n: 1)) { args in
                let v1 = b.loadInt(1)
                b.binary(args[0], v1, with: .Add)
                b.buildPlainFunction(with: .parameters(n: 0)) { _ in
                    let v2 = b.loadInt(2)
                    b.binary(v2, b.loadInt(3), with: .Add)
                }
            }
            let program = b.finalize()

            #expect(ProbingMutator().instrument(program, for: fuzzer) == nil)
        }
    }

    @Test func testProbingMutatorBasic() {
        let runner = MockScriptRunner()
        let config = Configuration(logLevel: .error)
        let fuzzer = makeMockFuzzer(config: config, runner: runner)

        fuzzer.sync {
            let mutator = ProbingMutator()

            let b = fuzzer.makeBuilder()
            let v0 = b.createObject(with: [:])
            let f = b.createNamedVariable(forBuiltin: "SomeBuiltin")
            b.callFunction(f, withArgs: [v0])
            let program = b.finalize()

            // Original program:
            // const v0 = {};
            // const v1 = SomeBuiltin;
            // v1(v0);

            // We might insert the probe in different places in the program:
            // const v0 = Probe({});
            // const v1 = SomeBuiltin;
            // v1(v0);
            // or:
            // const v0 = {};
            // const v1 = Probe(SomeBuiltin);
            // v1(v0);

            // Inject probing results: we tried to load "bar" which did not exist. (We insert the results for both v0 and v1, since the probe can be inserted in two different places.)
            let resultsJSON =
                "{\"v0\": {\"loads\": {\"bar\": 0}, \"stores\": {}}, \"v1\": {\"loads\": { \"bar\": 0}, \"stores\": {}}}"
            runner.fuzzoutToReturn = "PROBING_RESULTS: \(resultsJSON)\n"

            let mutatedProgram = mutator.mutate(program, using: b, for: fuzzer)
            #expect(mutatedProgram != nil)
            let lifted = fuzzer.lifter.lift(mutatedProgram!)

            // We inserted a line which assigns something to the property "bar".
            // There are several options how this could be done, e.g.,
            // const v0 = {};
            // function f1() { ... }
            // Object.defineProperty(v0, "bar", { ..., get: f1 });
            // or:
            // const v0 = {};
            // v0.bar = ...;
            #expect(lifted.contains("bar"))
        }
    }

    @Test func testProbingMutatorForBundle() {
        let runner = MockScriptRunner()
        let config = Configuration(logLevel: .error, generateBundle: true)
        let fuzzer = makeMockFuzzer(config: config, runner: runner)

        fuzzer.sync {
            let mutator = ProbingMutator()

            let b = fuzzer.makeBuilder()

            let module = b.buildBundleModule(name: "a.mjs") {
                let v0 = b.loadInt(83)
                b.exportVariables(variables: [v0], exportNames: ["exp0"])
            }

            b.buildBundleModuleEntryPoint {
                let _ = b.importVariables(module: module, importNames: ["exp0"])
            }

            let program = b.finalize()

            // Mutation failed since the program doesn't contain any JavaScript variables.
            #expect(mutator.mutate(program, using: b, for: fuzzer) == nil)
        }
    }

    @Test func testTruncateForLogging() {
        let mutator = ProbingMutator()
        let short = Substring("short error")
        #expect(mutator.truncateForLogging(short, maxLength: 50) == "short error")

        let long = Substring(String(repeating: "a", count: 200))
        let truncated = mutator.truncateForLogging(long, maxLength: 20)
        #expect(truncated.hasPrefix(String(repeating: "a", count: 20)))
        #expect(truncated.contains("truncated, 200 bytes"))
    }

    @Test(.enabled(if: JavaScriptExecutor() != nil))
    func testJavaScriptProbeLiftingCapsRecordedProperties() throws {
        let runner = try #require(JavaScriptExecutor())
        let script = """
            function fuzzilli(cmd, msg) {
                if (cmd === 'FUZZILLI_PRINT') console.log(msg);
            }
            \(JavaScriptProbeLifting.prefixCode)
            const obj0 = {};
            const obj1 = {};
            Probe.probe("v0", obj0);
            Probe.probe("v1", obj1);
            // Access 500 distinct missing indices on obj0 (exceeds per-probe cap of 100).
            for (let i = 0; i < 500; i++) {
                obj0[i];
            }
            // Repeatedly accessing the same key should only count once.
            for (let i = 0; i < 200; i++) {
                obj1.repeated;
            }
            obj1.other;

            // Exercise the global cap across many probes (60 probes * 100 keys = 6000 > 5000).
            for (let p = 0; p < 60; p++) {
                const o = {};
                Probe.probe("bulk" + p, o);
                for (let k = 0; k < 100; k++) {
                    o[k];
                }
            }
            \(JavaScriptProbeLifting.suffixCode)
            """

        let result = try runner.executeScript(script, withTimeout: 10)
        #expect(result.isSuccess, "\(result.output)\n\(result.error)")

        let prefix = "PROBING_RESULTS: "
        let resultLine = try #require(
            result.output.split(whereSeparator: \.isNewline).first { $0.hasPrefix(prefix) })
        let jsonData = Data(resultLine.dropFirst(prefix.count).utf8)
        let decoded = try JSONDecoder().decode(
            [String: [String: [String: Int]]].self, from: jsonData)

        let v0Loads = try #require(decoded["v0"]?["loads"])
        #expect(v0Loads.count == 100)

        let v1Loads = try #require(decoded["v1"]?["loads"])
        #expect(v1Loads["repeated"] == 0)
        #expect(v1Loads["other"] == 0)
        #expect(v1Loads.count == 2)

        let totalRecorded = decoded.values.reduce(0) { sum, entry in
            sum + (entry["loads"]?.count ?? 0) + (entry["stores"]?.count ?? 0)
        }
        #expect(totalRecorded == 5000)
    }
}
