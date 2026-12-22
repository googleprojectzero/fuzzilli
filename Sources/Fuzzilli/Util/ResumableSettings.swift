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

/// The settings of a fuzzing session that are decided once at start-up and that a session that
/// resumes it can keep: decisions that are otherwise random, in Fuzzilli or in its caller.
///
/// The Storage module writes them to the settings file in the storage directory. A later session
/// that resumes this one can then restore them as a whole instead of deciding anew.
///
/// The settings file of one version must stay readable by later versions. So a property that is
/// added later must be optional, and the names in `CodingKeys` must not change.
public struct ResumableSettings: Codable, Equatable {
    /// The name of the profile that made the decisions.
    public let profile: String

    /// Whether Wasm is enabled.
    public let isWasmEnabled: Bool

    /// Whether swarm testing is enabled. Only this is restored: the random weights of the code
    /// generators are chosen anew in each session.
    public let swarmTesting: Bool

    /// The arguments for the target engine that argument randomization chose, i.e. the randomized
    /// arguments of the profile. These exclude the fixed arguments of the profile and the
    /// additional arguments from the commandline, which are those of the current session also
    /// when resuming. A restored argument can so be one that the profile or the engine of the
    /// current session no longer knows.
    public let randomizedArguments: [String]

    enum CodingKeys: String, CodingKey {
        case profile = "profile"
        case isWasmEnabled = "isWasmEnabled"
        case swarmTesting = "swarmTesting"
        case randomizedArguments = "randomizedArguments"
    }

    public init(
        profile: String, isWasmEnabled: Bool, swarmTesting: Bool, randomizedArguments: [String]
    ) {
        self.profile = profile
        self.isWasmEnabled = isWasmEnabled
        self.swarmTesting = swarmTesting
        self.randomizedArguments = randomizedArguments
    }

    /// Loads the settings that the previous session wrote to the given storage directory.
    ///
    /// Returns nil if the session stored none: the directory has no settings file, or the file was
    /// written by a version that didn't store these settings. Throws if there is a settings file
    /// that can't be read or decoded.
    public static func load(fromStorageDir storageDir: String) throws -> ResumableSettings? {
        let path = "\(storageDir)/\(StoredSettings.filename)"
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return try JSONDecoder().decode(StoredSettings.self, from: data).resumableSettings
    }
}
