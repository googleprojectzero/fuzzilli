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

struct V8NativesTests {
    @Test(.enabled(if: JavaScriptExecutor(type: .user) != nil))
    func testAllV8NativesEnabledInD8() throws {
        // Check default natives (`nil`) and `--hole-fuzzing`. `--sandbox-fuzzing` is skipped
        // because `%InstallBytecode` is disabled under `--fuzzing` and `%GetBytecode` requires
        // a `v8_enable_memory_corruption_api` build.
        for flag in [nil, "--hole-fuzzing"] as [String?] {
            let args =
                ["--fuzzing", "--allow-natives-syntax", "--print-fuzzing-natives"]
                + (flag.map { [$0] } ?? [])
            guard let executor = JavaScriptExecutor(type: .user, withArguments: args) else {
                return
            }
            let result = try executor.executeScript("", withTimeout: 10)
            try #require(result.isSuccess, "d8 failed with stderr: \(result.error)")
            try #require(!result.output.isEmpty, "d8 produced no --print-fuzzing-natives output")

            let enabled = Set(
                result.output.split(whereSeparator: \.isNewline).compactMap { line -> String? in
                    guard line.hasPrefix("%"), let openParen = line.firstIndex(of: "(") else {
                        return nil
                    }
                    return String(line[line.index(after: line.startIndex)..<openParen])
                })
            try #require(!enabled.isEmpty, "Failed to parse --print-fuzzing-natives output")

            for native in V8RuntimeNative.allCases where native.requiredFlag == flag {
                #expect(
                    enabled.contains(native.rawValue),
                    "V8 native %\(native.rawValue) is not enabled in d8 with \(args)")
            }
        }
    }
}
