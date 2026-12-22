// Copyright 2019 Google LLC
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

public struct ProcessArgsConfig {
    public let isWasmEnabled: Bool
    public let enableCustomDescriptors: Bool

    public init(
        isWasmEnabled: Bool = false,
        enableCustomDescriptors: Bool = false
    ) {
        self.isWasmEnabled = isWasmEnabled
        self.enableCustomDescriptors = enableCustomDescriptors
    }
}

public struct Profile {
    // The fixed arguments for the target engine. These must not depend on random choices: the
    // same config always gives the same arguments.
    public let processArgs: (_ config: ProcessArgsConfig) -> [String]
    // The arguments that are chosen randomly with argument randomization. They are passed after
    // the fixed arguments above, and only these may depend on random choices.
    // This is a `var` with a default value so that it is an optional argument of the memberwise
    // initializer.
    public var randomizedProcessArgs: (_ config: ProcessArgsConfig) -> [String] = { _ in [] }
    // if not nil, then this is profile for differential fuzzing
    public let processArgsReference: [String]?
    public let processEnv: [String: String]
    public let maxExecsBeforeRespawn: Int
    // Timeout either by value or interval in milliseconds.
    public let timeout: Timeout
    public let codePrefix: String
    public let codeSuffix: String
    public let ecmaVersion: ECMAScriptVersion

    // JavaScript code snippets that are executed at startup time to ensure that Fuzzilli and the target engine are configured correctly.
    public let startupTests: [(String, ExpectedStartupTestResult)]

    public let additionalCodeGenerators: [(CodeGenerator, Int)]
    public let additionalProgramTemplates: WeightedList<ProgramTemplate>

    public let disabledCodeGenerators: [String]
    public let disabledMutators: [String]

    public let additionalBuiltins: [String: ILType]
    public let additionalObjectGroups: [ObjectGroup]
    public let additionalEnumerations: [ILType]
    public let additionalOptionsBags: [OptionsBag]

    // An optional post-processor that is executed for every sample generated for fuzzing and can modify it.
    public let optionalPostProcessor: FuzzingPostProcessor?

    // The probability with which Wasm is enabled if the profile gets to decide (see
    // chooseWasmEnabled() below). Profiles with a probability of zero never enable Wasm on their
    // own, it then needs to be requested explicitly.
    // This is a `var` with a default value so that it is an optional argument of the memberwise
    // initializer.
    public var wasmProbability: Double = 0

    public var isDifferential: Bool {
        return processArgsReference != nil
    }

    /// Decides whether Wasm (code generators, program templates, corpus import) is enabled.
    ///
    /// - Parameters:
    ///   - override: An explicit request to enable or disable Wasm, which always wins.
    ///   - randomize: Whether the profile may decide randomly. If not, the result is
    ///     deterministic: Wasm is enabled iff the profile has a non-zero Wasm probability.
    public func chooseWasmEnabled(override: Bool?, randomize: Bool) -> Bool {
        if let override {
            return override
        }
        guard wasmProbability > 0 else {
            return false
        }
        guard randomize else {
            return true
        }
        return probability(wasmProbability)
    }
}

public let profiles = [
    "qtjs": qtjsProfile,
    "qjs": qjsProfile,
    "jsc": jscProfile,
    "spidermonkey": spidermonkeyProfile,
    "v8": v8Profile,
    "v8Sandbox": v8SandboxProfile,
    "v8Dumpling": v8DumplingProfile,
    "duktape": duktapeProfile,
    "jerryscript": jerryscriptProfile,
    "xs": xsProfile,
    "v8holefuzzing": v8HoleFuzzingProfile,
    "serenity": serenityProfile,
    "njs": njsProfile,
    "workerd": workerdProfile,
]
