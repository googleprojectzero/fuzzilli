// Copyright 2023 Google LLC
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

// This value generator inserts Hole leaks into the program.  Use this if you
// want to fuzz for Memory Corruption using holes, this should be used in
// conjunction with the --hole-fuzzing runtime flag.
private let HoleLeakGenerator = CodeGenerator(
    "HoleLeakGenerator", produces: [.jsAnything], useInPrefix: true
) { b in
    b.v8Native.leakHole()
}

let v8HoleFuzzingProfile = Profile(
    processArgs: { _ in
        var args = [
            "--expose-gc",
            "--expose-externalize-string",
            "--omit-quit",
            "--allow-natives-syntax",
            "--fuzzing",
            "--expose-fast-api",
            "--hole-fuzzing",
            "--jit-fuzzing",
            "--future",
            "--harmony",
            // As in v8ProcessArgs(): the Wasm code generators and the modeled builtins use staged
            // and experimental features, which V8 rejects without these flags.
            "--experimental-fuzzing",
            "--js-staging",
            "--wasm-staging",
            "--wasm-js-interop",
            "--wasm-fast-api",
            // For WebAssembly.compileStreaming() and WebAssembly.instantiateStreaming().
            "--wasm-test-streaming",
        ]
        return args
    },

    processArgsReference: nil,

    processEnv: [:],

    maxExecsBeforeRespawn: 1000,

    timeout: Timeout.interval(300, 900),

    codePrefix: """
        """,

    codeSuffix: """
        """,

    ecmaVersion: ECMAScriptVersion.es6,

    startupTests: [
        // Check that the fuzzilli integration is available.
        ("fuzzilli('FUZZILLI_PRINT', 'test')", .shouldSucceed),

        // Check that "hard" crashes are detected. This is a wild write.
        ("fuzzilli('FUZZILLI_CRASH', 7)", .shouldCrash),

        // Check that DEBUG is not defined. With DEBUG, this is an IMMEDIATE_CRASH(), which the
        // crash filter of V8 turns into a non-zero exit (see below). So the test must succeed.
        ("fuzzilli('FUZZILLI_CRASH', 8)", .shouldSucceed),

        // With --hole-fuzzing, V8 turns traps and CHECK failures into non-zero exits, as they are
        // harmless with a leaked hole.
        // This triggers an IMMEDIATE_CRASH().
        ("fuzzilli('FUZZILLI_CRASH', 0)", .shouldNotCrash),
        // This triggers a CHECK failure.
        ("fuzzilli('FUZZILLI_CRASH', 1)", .shouldNotCrash),

        // DCHECK failures should be ignored.
        ("fuzzilli('FUZZILLI_CRASH', 2)", .shouldNotCrash),
    ],

    additionalCodeGenerators: [
        (ForceJITCompilationThroughLoopGenerator, 5),
        (ForceTurboFanCompilationGenerator, 15),
        (ForceMaglevCompilationGenerator, 15),
        (ForceWasmTurboFanCompilationGenerator, 5),
        (ForceWasmDebuggingGenerator, 5),
        (CompileBaselineGenerator, 10),
        (ForceOsrGenerator, 10),
        (NeverOptimizeFunctionGenerator, 5),
        (DisableEagerInliningGenerator, 5),
        (DeoptimizeFunctionGenerator, 5),
        (DeoptimizeNowGenerator, 5),
        (SetForceSlowPathGenerator, 5),
        (V8GcGenerator, 10),
        (V8DispatchTableGCIntervalGenerator, 5),
        (V8SimulateNewspaceFullGenerator, 5),
        (HoleLeakGenerator, 25),
        (ArrayBufferDetachGenerator, 5),
        (UndetectableGenerator, 1),
        (V8InterceptorObjectGenerator, 5),
        (V8AccessCheckedObjectGenerator, 5),
        (V8SetAccessPolicyGenerator, 5),
        (RealmEvalGenerator, 5),
        (RealmGlobalGenerator, 5),
        (RealmGenerator, 1),
        (RealmCodeStringGenerator, 1),
    ],

    additionalProgramTemplates: WeightedList<ProgramTemplate>([]),

    disabledCodeGenerators: [],

    disabledMutators: [],

    additionalBuiltins: [
        "gc": .function([.opt(gcOptions.instanceType)] => (.undefined | .jsPromise())),
        "d8": .jsD8,
        "Worker": .jsWorkerConstructor,
        "Realm": .jsD8Realm,
        // via --expose-externalize-string:
        "externalizeString": .function([.plain(.jsString)] => .undefined),
        "isOneByteString": .function([.plain(.jsString)] => .boolean),
        "createExternalizableString": .function([.plain(.jsString)] => .jsString),
        "createExternalizableTwoByteString": .function([.plain(.jsString)] => .jsString),
        "kExternalStringMinOneByteLength": .integer,
        "kExternalStringMinTwoByteLength": .integer,
        "kExternalStringMinOneByteCachedLength": .integer,
        "kExternalStringMinTwoByteCachedLength": .integer,
    ],

    additionalObjectGroups: [
        jsD8, jsD8Test, jsD8FastCAPI, gcOptions,
        jsD8AccessCheckedObject, jsD8Realm,
        .jsWorkers, .jsWorkerPrototype,
        .jsWorkerConstructors,
        jsRealmObject,
    ],

    additionalEnumerations: [.gcTypeEnum, .gcExecutionEnum, .jsD8AccessPolicyEnum],

    additionalOptionsBags: [],

    optionalPostProcessor: nil,

    wasmProbability: v8WasmProbability
)
