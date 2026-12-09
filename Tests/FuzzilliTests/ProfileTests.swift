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

import Testing

@testable import Fuzzilli

@Suite struct ProfileTests {
    // The profiles that enable Wasm on their own. Note that Dumpling is incompatible with Wasm.
    private let wasmProfileNames: Set = ["v8", "v8Sandbox", "v8holefuzzing"]

    @Test func testWasmProbabilities() {
        for (name, profile) in profiles {
            let expected = wasmProfileNames.contains(name) ? 0.7 : 0.0
            #expect(profile.wasmProbability == expected, "Unexpected Wasm probability for \(name)")
        }
    }

    // The Wasm code generators and the modeled Wasm builtins use staged and experimental features.
    // V8 rejects these without the flags below, so each profile that enables Wasm on its own
    // must pass them.
    @Test func testWasmProfilesPassWasmFeatureFlags() {
        let requiredFlags = [
            "--experimental-fuzzing", "--wasm-staging", "--wasm-js-interop", "--wasm-fast-api",
            "--wasm-test-streaming",
        ]
        for name in wasmProfileNames {
            let args = profiles[name]!.processArgs(ProcessArgsConfig(isWasmEnabled: true))
            for flag in requiredFlags {
                #expect(args.contains(flag), "\(name) does not pass \(flag)")
            }
        }
    }

    private var processArgsConfigs: [ProcessArgsConfig] {
        return [false, true].flatMap { isWasmEnabled in
            [false, true].map { enableCustomDescriptors in
                ProcessArgsConfig(
                    isWasmEnabled: isWasmEnabled, enableCustomDescriptors: enableCustomDescriptors)
            }
        }
    }

    // Only randomizedProcessArgs may depend on random choices.
    @Test func testProcessArgsAreFixed() {
        for (name, profile) in profiles {
            for config in processArgsConfigs {
                let args = profile.processArgs(config)
                for _ in 0..<20 {
                    #expect(profile.processArgs(config) == args, "\(name)")
                }
            }
        }
    }

    @Test func testRandomizedProcessArgs() {
        // The profiles with argument randomization. All others have no randomized arguments.
        let randomizingProfileNames: Set = ["v8", "v8Sandbox", "jsc", "spidermonkey"]
        for (name, profile) in profiles {
            for config in processArgsConfigs {
                let argsOfRuns = (0..<20).map { _ in profile.randomizedProcessArgs(config) }
                if randomizingProfileNames.contains(name) {
                    #expect(argsOfRuns.allSatisfy { !$0.isEmpty }, "\(name)")
                    #expect(Set(argsOfRuns).count > 1, "\(name)")
                } else {
                    #expect(argsOfRuns.allSatisfy { $0.isEmpty }, "\(name)")
                }
            }
        }
    }

    @Test func testWasmOverrideAlwaysWins() {
        for (_, profile) in profiles {
            for randomize in [false, true] {
                for _ in 0..<20 {
                    #expect(profile.chooseWasmEnabled(override: true, randomize: randomize))
                    #expect(!profile.chooseWasmEnabled(override: false, randomize: randomize))
                }
            }
        }
    }

    @Test func testWasmDefaultWithoutRandomization() {
        for (name, profile) in profiles {
            let expected = wasmProfileNames.contains(name)
            for _ in 0..<20 {
                #expect(profile.chooseWasmEnabled(override: nil, randomize: false) == expected)
            }
        }
    }

    @Test func testWasmRandomization() {
        for (name, profile) in profiles {
            let numEnabled = (0..<1000).count {
                _ in profile.chooseWasmEnabled(override: nil, randomize: true)
            }
            if wasmProfileNames.contains(name) {
                // The expected value is 700 with a standard deviation of ~14.5.
                #expect((550...850).contains(numEnabled), "\(name): \(numEnabled)/1000")
            } else {
                #expect(numEnabled == 0, "\(name): \(numEnabled)/1000")
            }
        }
    }

    @Test func testProfileEnvironmentsInitialize() {
        let defaultTemplateNames = Set(ProgramTemplates.map { $0.name })
        for (name, profile) in profiles {
            let env = JavaScriptEnvironment(
                additionalBuiltins: profile.additionalBuiltins,
                additionalObjectGroups: profile.additionalObjectGroups,
                additionalEnumerations: profile.additionalEnumerations,
                additionalOptionsBags: profile.additionalOptionsBags)
            _ = makeMockFuzzer(
                environment: env, codeGenerators: profile.additionalCodeGenerators)
            for (builtin, type) in profile.additionalBuiltins {
                if let group = type.group {
                    #expect(
                        env.hasGroup(group),
                        "Missing object group \(group) for builtin \(builtin) in profile \(name)")
                }
            }
            let generatorNames = profile.additionalCodeGenerators.map { $0.0.name }
            #expect(
                Set(generatorNames).count == generatorNames.count,
                "Duplicate additionalCodeGenerators in profile \(name)")
            let templateNames = profile.additionalProgramTemplates.map { $0.name }
            #expect(
                Set(templateNames).count == templateNames.count,
                "Duplicate additionalProgramTemplates in profile \(name)")
            #expect(
                Set(templateNames).isDisjoint(with: defaultTemplateNames),
                "additionalProgramTemplates overlaps default ProgramTemplates in profile \(name)")
        }
    }
}
