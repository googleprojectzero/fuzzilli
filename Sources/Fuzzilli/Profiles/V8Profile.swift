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

public let v8Profile = Profile(
    processArgs: { config in
        v8ProcessArgs(config: config, forSandbox: false)
    },

    randomizedProcessArgs: { config in
        v8RandomizedProcessArgs(config: config, forSandbox: false)
    },

    processArgsReference: nil,

    // We typically fuzz without any sanitizer instrumentation, but if any sanitizers are active, "abort_on_error=1" must probably be set so that sanitizer errors can be detected.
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

        // Check that common crash types are detected.
        // IMMEDIATE_CRASH()
        ("fuzzilli('FUZZILLI_CRASH', 0)", .shouldCrash),
        // CHECK failure
        ("fuzzilli('FUZZILLI_CRASH', 1)", .shouldCrash),
        // DCHECK failure
        ("fuzzilli('FUZZILLI_CRASH', 2)", .shouldCrash),
        // Wild-write
        ("fuzzilli('FUZZILLI_CRASH', 3)", .shouldCrash),
        // Check that DEBUG is defined.
        ("fuzzilli('FUZZILLI_CRASH', 8)", .shouldCrash),
        // Check that abort_with_sandbox_violation works.
        ("fuzzilli('FUZZILLI_CRASH', 9)", .shouldCrash),

        // TODO we could try to check that OOM crashes are ignored here ( with.shouldNotCrash).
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

        (WorkerGenerator, 10),
        (V8GcGenerator, 5),
        (V8AllocationTimeoutGenerator, 5),
        (V8DispatchTableGCIntervalGenerator, 5),
        (V8MajorGcGenerator, 5),
        (V8SimulateNewspaceFullGenerator, 5),

        (WasmStructGenerator, 15),
        (WasmArrayGenerator, 15),
        (SharedObjectGenerator, 5),
        (HoleNanGenerator, 5),
        (UndefinedNanGenerator, 5),
        (UndetectableGenerator, 1),
        (StringShapeGenerator, 5),
        (HeapNumberGenerator, 5),
        (ArrayBufferDetachGenerator, 5),
        (V8InterceptorObjectGenerator, 5),
        (V8AccessCheckedObjectGenerator, 5),
        (V8SetAccessPolicyGenerator, 5),
        (RealmEvalGenerator, 5),
        (RealmGlobalGenerator, 5),
        (RealmGenerator, 1),
        (RealmCodeStringGenerator, 1),
    ],

    additionalProgramTemplates: WeightedList<ProgramTemplate>([
        (MapTransitionFuzzer, 1),
        (ValueSerializerFuzzer, 1),
        (V8RegExpFuzzer, 1),
        (WasmFastCallFuzzer, 1),
        (FastApiCallFuzzer, 1),
        (IndirectLazyDeoptFuzzer, 1),
        (RecursiveLazyDeoptFuzzer, 1),
        (HomomorphicFeedbackFuzzer, 1),
        (WasmDeoptFuzzer, 1),
        (WasmInJsInliningFuzzer, 1),
        (WasmTurbofanFuzzer, 1),
        (ProtoAssignSeqOptFuzzer, 1),
        (TurbofanTierUpNonInlinedCallFuzzer, 1),
        (TurbofanTierUpNotEagerInlinedCallFuzzer, 1),
    ]),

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
