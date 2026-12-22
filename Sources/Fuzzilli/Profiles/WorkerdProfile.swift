// Copyright 2025 Google LLC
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

let workerdProfile = Profile(
    processArgs: { _ in
        ["fuzzilli"]
    },

    processArgsReference: nil,

    // Fuzzilli starts the target with only these variables (the caller's environment
    // is not inherited), and workerd doesn't set sanitizer defaults itself. Without
    // abort_on_error, ASan/UBSan exit with status 1 instead of raising a signal, so
    // Fuzzilli would not detect sanitizer findings as crashes.
    processEnv: [
        "ASAN_OPTIONS": "abort_on_error=1:symbolize=false",
        "UBSAN_OPTIONS": "abort_on_error=1:symbolize=false",
    ],

    maxExecsBeforeRespawn: 1000,

    timeout: Timeout.value(250),

    codePrefix: """
        """,

    codeSuffix: """
        """,

    ecmaVersion: ECMAScriptVersion.es6,

    startupTests: [
        // Check that the fuzzilli integration is available.
        ("fuzzilli('FUZZILLI_PRINT', 'test')", .shouldSucceed),

        // Check that common crash types are detected.
        ("fuzzilli('FUZZILLI_CRASH', 0)", .shouldCrash),
        ("fuzzilli('FUZZILLI_CRASH', 1)", .shouldCrash),
        ("fuzzilli('FUZZILLI_CRASH', 2)", .shouldCrash),
        ("fuzzilli('FUZZILLI_CRASH', 3)", .shouldCrash),
        ("fuzzilli('FUZZILLI_CRASH', 4)", .shouldCrash),
        // FUZZILLI_CRASH 5 does not crash in workerd.
        ("fuzzilli('FUZZILLI_CRASH', 6)", .shouldCrash),
    ],

    additionalCodeGenerators: [],

    additionalProgramTemplates: WeightedList<ProgramTemplate>([]),

    disabledCodeGenerators: [],

    disabledMutators: [],

    additionalBuiltins: [:],

    additionalObjectGroups: [],

    additionalEnumerations: [],

    additionalOptionsBags: [],

    optionalPostProcessor: nil
)
