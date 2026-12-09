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

@Suite struct ResumableSettingsTests {
    private func makeSettings(
        isWasmEnabled: Bool = true, swarmTesting: Bool = true,
        randomizedArguments: [String] = ["--no-maglev"]
    ) -> ResumableSettings {
        return ResumableSettings(
            profile: "v8", isWasmEnabled: isWasmEnabled, swarmTesting: swarmTesting,
            randomizedArguments: randomizedArguments)
    }

    /// Creates an empty storage directory, passes it to the given closure and deletes it again.
    private func withStorageDir(_ body: (URL) throws -> Void) throws {
        let storageDir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "fuzzilli_resumable_settings_test_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: storageDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: storageDir) }
        try body(storageDir)
    }

    private func writeSettingsFile(_ content: String, to storageDir: URL) throws {
        try content.write(
            to: storageDir.appendingPathComponent("settings.json"), atomically: false,
            encoding: .utf8)
    }

    /// Initializes a fuzzer with a Storage module that stores the given settings.
    private func initializeStorage(in storageDir: URL, with settings: ResumableSettings?) {
        let runner = MockScriptRunner()
        runner.processArguments = ["d8", "--fuzzing", "--no-maglev"]
        let fuzzer = makeMockFuzzer(
            config: Configuration(logLevel: .error, tag: "some tag"), runner: runner,
            initialize: false)
        fuzzer.sync {
            fuzzer.addModule(
                Storage(for: fuzzer, storageDir: storageDir.path, resumableSettings: settings))
            fuzzer.initialize()
        }
    }

    @Test(arguments: [false, true])
    func testStorageStoresSettingsThatCanBeLoaded(swarmTesting: Bool) throws {
        try withStorageDir { storageDir in
            let settings = makeSettings(
                isWasmEnabled: !swarmTesting, swarmTesting: swarmTesting,
                randomizedArguments: ["--no-maglev", "--stack-size=100"])
            initializeStorage(in: storageDir, with: settings)

            #expect(try ResumableSettings.load(fromStorageDir: storageDir.path) == settings)

            // The other content of the settings file is still there.
            let data = try Data(contentsOf: storageDir.appendingPathComponent("settings.json"))
            let json = try #require(
                JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(json["processArguments"] as? [String] == ["--fuzzing", "--no-maglev"])
            #expect(json["tag"] as? String == "some tag")
        }
    }

    @Test func testStorageWithoutSettings() throws {
        try withStorageDir { storageDir in
            initializeStorage(in: storageDir, with: nil)

            let data = try Data(contentsOf: storageDir.appendingPathComponent("settings.json"))
            let json = try #require(
                JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(json["processArguments"] as? [String] == ["--fuzzing", "--no-maglev"])
            #expect(try ResumableSettings.load(fromStorageDir: storageDir.path) == nil)
        }
    }

    // The format of the file must stay readable, as a session can be resumed by a newer version.
    // If this test needs to change, sessions of older versions can no longer be restored.
    @Test func testLoadStoredFormat() throws {
        try withStorageDir { storageDir in
            try writeSettingsFile(
                """
                {
                  "processArguments" : ["--fuzzing", "--no-maglev", "--single-threaded"],
                  "resumableSettings" : {
                    "isWasmEnabled" : true,
                    "profile" : "v8",
                    "randomizedArguments" : ["--no-maglev"],
                    "someSettingOfANewerVersion" : 42,
                    "swarmTesting" : true
                  },
                  "tag" : "some tag"
                }
                """, to: storageDir)

            #expect(try ResumableSettings.load(fromStorageDir: storageDir.path) == makeSettings())
        }
    }

    @Test func testLoadWithoutStoredSettings() throws {
        try withStorageDir { storageDir in
            // There is no settings file.
            #expect(try ResumableSettings.load(fromStorageDir: storageDir.path) == nil)

            // The file was written by a version that didn't store these settings.
            try writeSettingsFile(
                """
                {"processArguments" : ["--fuzzing"], "tag" : "some tag"}
                """, to: storageDir)
            #expect(try ResumableSettings.load(fromStorageDir: storageDir.path) == nil)
        }
    }

    @Test func testLoadFailsForUnreadableSettings() throws {
        try withStorageDir { storageDir in
            // The file is truncated.
            try writeSettingsFile("{\"processArguments\" : [\"--fuz", to: storageDir)
            #expect(throws: (any Error).self) {
                try ResumableSettings.load(fromStorageDir: storageDir.path)
            }

            // The file has settings, but not all of them.
            try writeSettingsFile(
                """
                {"processArguments" : [], "resumableSettings" : {"isWasmEnabled" : true}}
                """, to: storageDir)
            #expect(throws: DecodingError.self) {
                try ResumableSettings.load(fromStorageDir: storageDir.path)
            }
        }
    }
}
