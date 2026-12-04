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
}
