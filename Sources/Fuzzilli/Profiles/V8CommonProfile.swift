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

import OrderedCollections

extension ILType {
    public static let jsD8 = ILType.object(ofGroup: "D8", withProperties: ["test"], withMethods: [])

    public static let jsD8Test = ILType.object(
        ofGroup: "D8Test", withProperties: ["FastCAPI"],
        withMethods: [
            "createInterceptorObject",
            "createAccessCheckedObject",
            "createAccessCheckedInterceptorObject",
            "setAccessPolicy",
        ])

    public static let jsD8FastCAPI = ILType.object(
        ofGroup: "D8FastCAPI", withProperties: [],
        withMethods: ["throw_no_fallback", "add_32bit_int"])

    public static let jsD8FastCAPIConstructor = ILType.constructor([] => .jsD8FastCAPI)

    public static let gcTypeEnum = ILType.enumeration(
        ofName: "gcType", withValues: ["minor", "major"])
    public static let gcExecutionEnum = ILType.enumeration(
        ofName: "gcExecution", withValues: ["async", "sync"])

    public static let jsD8AccessPolicyEnum = ILType.enumeration(
        ofName: "d8AccessPolicy", withValues: ["same-context", "security-token"])
    public static let jsD8AccessCheckedObject = object(ofGroup: "D8AccessCheckedObject")

    public static let jsWorker = object(
        ofGroup: "Worker",
        withMethods: ["postMessage", "getMessage", "terminate", "terminateAndWait"])
    public static let jsWorkerConstructor =
        constructor([.jsAnything, .object()] => jsWorker)
        + object(ofGroup: "WorkerConstructor", withProperties: ["prototype"])

    // The Realm object (return value of Realm.create etc)
    public static let jsRealmObject = object(
        ofGroup: "RealmObject",
    )

    // The D8 Realm built-in
    public static let jsD8Realm = object(
        ofGroup: "D8Realm",
        // TODO(marja): Add the rest of the methods
        withProperties: ["shared"],
        withMethods: ["create", "createAllowCrossRealmAccess", "current", "eval", "global"],
    )
}

public let gcOptions = ObjectGroup(
    name: "GCOptions",
    instanceType: .object(
        ofGroup: "GCOptions", withProperties: ["type", "execution"], withMethods: []),
    properties: [
        "type": .gcTypeEnum,
        "execution": .gcExecutionEnum,
    ],
    methods: [:])

// This group has no properties or methods; it's only tracking which objects can
// be passed to d8.test.setAccessPolicy.
public let jsD8AccessCheckedObject = ObjectGroup(
    name: "D8AccessCheckedObject",
    instanceType: .jsD8AccessCheckedObject,
    properties: [:],
    methods: [:])

extension ObjectGroup {
    public static let jsWorkers = ObjectGroup(
        name: "Worker",
        instanceType: .jsWorker,
        properties: [:],
        methods: [
            "postMessage": [.jsAnything] => .undefined,
            "getMessage": [] => .jsAnything,
            "terminate": [] => .undefined,
            "terminateAndWait": [] => .undefined,
        ]
    )

    public static let jsWorkerPrototype =
        ObjectGroup.createPrototypeObjectGroup(jsWorkers, constructor: .jsWorkerConstructor)

    public static let jsWorkerConstructors = ObjectGroup(
        name: "WorkerConstructor",
        constructorPath: "Worker",
        instanceType: .jsWorkerConstructor,
        properties: [
            "prototype": jsWorkerPrototype.instanceType
        ],
        methods: [:]
    )
}

public let jsRealmObject = ObjectGroup(
    name: "RealmObject",
    instanceType: .jsRealmObject,
    properties: [:],
    methods: [:])

public let jsD8Realm = ObjectGroup(
    name: "D8Realm",
    instanceType: .jsD8Realm,
    properties: ["shared": .jsAnything],
    methods: [
        "create": [] => .jsRealmObject,
        "createAllowCrossRealmAccess": [] => .jsRealmObject,
        "current": [] => .jsRealmObject,
        "eval": [.plain(.jsRealmObject), .plain(.realmCodeString)] => .jsAnything,
        "global": [.plain(.jsRealmObject)] => .object(),
    ])

public let fastCallables: [(group: ILType, method: String)] = [
    (group: .jsD8FastCAPI, method: "throw_no_fallback"),
    (group: .jsD8FastCAPI, method: "add_32bit_int"),
]

// Insert random GC calls throughout our code.
public let V8GcGenerator = CodeGenerator("GcGenerator") { b in
    let gc = b.createNamedVariable(forBuiltin: "gc")

    // `gc()` takes a `type` parameter. If the value is 'async', gc() returns a
    // Promise. We currently do not really handle this other than typing the
    // return of gc to .undefined | .jsPromise. One could either chain a .then
    // or create two wrapper functions that are differently typed such that
    // fuzzilli always knows what the type of the return value is.
    b.callFunction(
        gc,
        withArgs: b.findOrGenerateArguments(
            forSignature: b.fuzzer.environment.type(ofBuiltin: "gc").signature!))
}

public let V8AllocationTimeoutGenerator = CodeGenerator("AllocationTimeoutGenerator") { b in
    // Repeated GCs are expensive, so only rarely use an interval.
    let interval = probability(0.1) ? Int64.random(in: 100...10000) : -1
    let timeout = Int64.random(in: 0...(Bool.random() ? 10 : 100))  // prefer small values
    b.v8Native.setAllocationTimeout(b.loadInt(interval), b.loadInt(timeout))
}

public let V8DispatchTableGCIntervalGenerator = CodeGenerator("DispatchTableGCIntervalGenerator") {
    b in
    let interval = Int64.random(in: 1...10)
    b.v8Native.setDispatchTableGCInterval(b.loadInt(interval))
}

public let V8MajorGcGenerator = CodeGenerator("MajorGcGenerator") { b in
    // Differently to `gc()`, this intrinsic is registered with less effects, preventing fewer
    // optimizations in V8's optimizing compilers.
    b.v8Native.majorGCForCompilerTesting()
}

// Simulates young generation (New Space) exhaustion, forcing subsequent allocations onto
// the runtime allocation slow path and triggering a scavenge (minor GC).
public let V8SimulateNewspaceFullGenerator = CodeGenerator("SimulateNewspaceFullGenerator") { b in
    b.v8Native.simulateNewspaceFull()
}

// Schedules a full GC on the next stack check interrupt, exercising safepoint and
// GC-during-stack-check paths (including OSR and Wasm stack checks) unreachable via synchronous
// `gc()` calls.
public let V8ScheduleGcInStackCheckGenerator = CodeGenerator("ScheduleGcInStackCheckGenerator") {
    b in
    b.v8Native.scheduleGCInStackCheck()
}

public let ForceJITCompilationThroughLoopGenerator = CodeGenerator(
    "ForceJITCompilationThroughLoopGenerator", inputs: .required(.function())
) { b, f in
    assert(b.type(of: f).Is(.function()))
    let (arguments, matches) = b.randomArguments(forCallingGuardableFunction: f)

    b.buildRepeatLoop(n: 100) { _ in
        b.callFunction(f, withArgs: arguments, guard: !matches)
    }
}

// Choose argument lists for four function calls of the same function with
// interesting optimization patterns.
func chooseArgumentLists(_ b: ProgramBuilder, forCalling f: Variable) -> (
    [Variable], [Variable], [Variable], [Variable]
) {
    var reusePool: [[Variable]] = [b.randomArguments(forCalling: f)]
    let reuseProbabilities = [1.0, 0.9, 0.9, 0.5]

    let argumentLists = reuseProbabilities.map { p in
        if probability(p) {
            return reusePool.randomElement()!
        } else {
            reusePool.append(b.randomArguments(forCalling: f))
            return reusePool.last!
        }
    }

    assert(argumentLists.count == 4)
    return (argumentLists[0], argumentLists[1], argumentLists[2], argumentLists[3])
}

private func forceCompilationGenerator(
    _ generatorName: String, optimize: @escaping (V8NativesBuilder, Variable) -> Void
) -> CodeGenerator {
    return CodeGenerator(generatorName, inputs: .required(.function())) { b, f in
        assert(b.type(of: f).Is(.function()))
        let (args1, args2, args3, args4) = chooseArgumentLists(b, forCalling: f)

        let guardCalls = probability(0.5)

        b.callFunction(f, withArgs: args1, guard: guardCalls)

        b.v8Native.prepareFunctionForOptimization(f)

        b.callFunction(f, withArgs: args2, guard: guardCalls)
        b.callFunction(f, withArgs: args3, guard: guardCalls)

        optimize(b.v8Native, f)

        b.callFunction(f, withArgs: args4, guard: guardCalls)
    }
}

public let ForceTurboFanCompilationGenerator = forceCompilationGenerator(
    "ForceTurboFanCompilationGenerator"
) { $0.optimizeFunctionOnNextCall($1) }

public let ForceMaglevCompilationGenerator = forceCompilationGenerator(
    "ForceMaglevCompilationGenerator"
) { $0.optimizeMaglevOnNextCall($1) }

// Builds a CodeGenerator that selects a random exported Wasm function from a `_fuzz_WasmExports0`
// object, calls it once with generated arguments to ensure it is compiled, and then invokes `body`
// with `(b, f, signature, initialArgs, guardCalls)`.
private func wasmExportFunctionGenerator(
    _ generatorName: String,
    body:
        @escaping (
            _ b: ProgramBuilder, _ f: Variable, _ signature: Signature, _ initialArgs: [Variable],
            _ guardCalls: Bool
        ) -> Void
) -> CodeGenerator {
    return CodeGenerator(
        generatorName,
        inputs: .required(.object(ofGroup: "_fuzz_WasmExports0"))
    ) { b, exports in
        guard let methodName = b.type(of: exports).randomMethod() else { return }
        let f = b.getProperty(methodName, of: exports)
        let signature = b.type(of: f).signature ?? Signature.forUnknownFunction
        let guardCalls = probability(0.5)
        let initialArgs = b.findOrGenerateArguments(forSignature: signature)
        b.callFunction(f, withArgs: initialArgs, guard: guardCalls)
        body(b, f, signature, initialArgs, guardCalls)
    }
}

public let ForceWasmTurboFanCompilationGenerator = wasmExportFunctionGenerator(
    "ForceWasmTurboFanCompilationGenerator"
) { b, f, signature, args1, guardCalls in
    b.v8Native.wasmTierUpFunction(f)
    let args2 = probability(0.5) ? args1 : b.findOrGenerateArguments(forSignature: signature)
    b.callFunction(f, withArgs: args2, guard: guardCalls)
}

public let ForceWasmDebuggingGenerator = wasmExportFunctionGenerator(
    "ForceWasmDebuggingGenerator"
) { b, f, signature, args1, guardCalls in
    // Occasionally tier up to TurboFan first to exercise TurboFan -> Liftoff debug tier-down
    // in addition to Liftoff -> Liftoff debug.
    if probability(0.5) {
        b.v8Native.wasmTierUpFunction(f)
    }
    // Generate call arguments before entering debugging so argument generation cannot throw
    // and skip the try/finally cleanup below.
    let args2 = probability(0.5) ? args1 : b.findOrGenerateArguments(forSignature: signature)
    b.v8Native.wasmEnterDebugging()
    // Wrap the debugged call in try/catch/finally so Wasm traps or exceptions still leave
    // debugging cleanly.
    b.buildTryCatchFinally {
        b.callFunction(f, withArgs: args2, guard: false)
    } catchBody: { _ in
    } finallyBody: {
        b.v8Native.wasmLeaveDebugging()
    }
    if probability(0.5) {
        // Exercise Wasm code GC on the freshly discarded debug code.
        b.v8Native.wasmTriggerCodeGC()
    }
    // Call the function again to exercise normal recompilation after debug code removal.
    let args3 = probability(0.5) ? args2 : b.findOrGenerateArguments(forSignature: signature)
    b.callFunction(f, withArgs: args3, guard: guardCalls)
}

public let WasmFlushAndCodeGcGenerator = wasmExportFunctionGenerator(
    "WasmFlushAndCodeGcGenerator"
) { b, f, signature, args1, guardCalls in
    withEqualProbability(
        {
            b.v8Native.flushLiftoffCode()
        },
        {
            b.v8Native.wasmTriggerCodeGC()
        },
        {
            b.v8Native.flushLiftoffCode()
            b.v8Native.wasmTriggerCodeGC()
        }
    )
    // Call the function again to force lazy recompilation and stress jump-table / Wasm code-GC
    // integrity.
    let args2 = probability(0.5) ? args1 : b.findOrGenerateArguments(forSignature: signature)
    b.callFunction(f, withArgs: args2, guard: guardCalls)
}

// Create a loop and force OSR in one of the iterations.
public let ForceOsrGenerator = CodeGenerator(
    "ForceOsrGenerator",
    [
        GeneratorStub(
            "ForceOsrBeginGenerator",
            inContext: .single(.javascript),
            provides: [.javascript]
        ) { b in
            let numIterations = Int.random(in: 2...50)
            let loopVar = b.emit(BeginRepeatLoop(iterations: numIterations)).innerOutput(0)
            let condition = b.compare(
                loopVar, with: b.loadInt(Int64.random(in: 0..<Int64(numIterations))),
                using: .equal)
            b.buildIf(condition) {
                if probability(0.2) {
                    b.v8Native.baselineOsr()
                } else if probability(0.8) {
                    b.v8Native.optimizeOsr()
                } else {
                    b.v8Native.optimizeOsr(b.loadInt(1))
                }
            }
        },
        GeneratorStub(
            "ForceOsrEndGenerator",
            inContext: .single([.javascript])
        ) { b in
            b.emit(EndRepeatLoop())
        },
    ])

// Marks a function so that V8's optimizing compilers will never optimize it.
public let NeverOptimizeFunctionGenerator = CodeGenerator(
    "NeverOptimizeFunctionGenerator", inputs: .required(.function())
) { b, f in
    b.v8Native.neverOptimizeFunction(f)
}

// Marks a function so that V8's optimizing compilers will not eagerly inline it.
public let DisableEagerInliningGenerator = CodeGenerator(
    "DisableEagerInliningGenerator", inputs: .required(.function())
) { b, f in
    b.v8Native.disableEagerInlining(f)
}

// Compiles the given function to Sparkplug baseline code.
public let CompileBaselineGenerator = CodeGenerator(
    "CompileBaselineGenerator", inputs: .required(.function())
) { b, f in
    b.v8Native.compileBaseline(f)
    let (arguments, matches) = b.randomArguments(forCallingGuardableFunction: f)
    b.callFunction(f, withArgs: arguments, guard: !matches)
}

// Deoptimizes the given function if it is currently optimized, or aborts its optimization.
public let DeoptimizeFunctionGenerator = CodeGenerator(
    "DeoptimizeFunctionGenerator", inputs: .required(.function())
) { b, f in
    b.v8Native.deoptimizeFunction(f)
    if probability(0.5) {
        let (arguments, matches) = b.randomArguments(forCallingGuardableFunction: f)
        b.callFunction(f, withArgs: arguments, guard: !matches)
    }
}

// Deoptimizes the currently executing function if it is optimized.
public let DeoptimizeNowGenerator = CodeGenerator("DeoptimizeNowGenerator") { b in
    if probability(0.5) {
        b.v8Native.deoptimizeNow()
    } else {
        b.v8Native.inlineDeoptimizeNow()
    }
}

// Toggles forcing slow paths in builtins and runtime functions.
public let SetForceSlowPathGenerator = CodeGenerator("SetForceSlowPathGenerator") { b in
    b.v8Native.setForceSlowPath(probability(0.5))
}

public let WorkerGenerator = CodeGenerator("WorkerGenerator") { b in
    let workerSignature = Signature(withParameterCount: Int.random(in: 0...3))

    let workerFunction = b.buildWorkerFunction(
        with: .parameters(workerSignature.parameters)
    ) { args in
        b.buildPrefix(n: 3)

        let this = b.loadThis()

        // Generate a random onmessage handler for incoming messages.
        let onmessageFunction = b.buildPlainFunction(
            with: .parameters(.object(withProperties: ["data"]))
        ) { args in
            // Encourage reading the object contained in the message.
            b.getProperty("data", of: args[0])
            b.buildRecursive(n: Int.random(in: 2...5))

            // Signal done in worker. This shouldn't be minified away, since it changes the program behavior (the main thread is waiting for it, and without this, it will timeout).
            let postMessage = b.createNamedVariable(forBuiltin: "postMessage")
            b.callFunction(postMessage, withArgs: [b.randomJsVariable()])
        }
        b.setProperty("onmessage", of: this, to: onmessageFunction)

        b.buildRecursive(n: Int.random(in: 3...10))
    }
    let workerConstructor = b.createNamedVariable(forBuiltin: "Worker")

    let functionString = b.loadString("function")
    let argumentsArray = b.createArray(with: b.randomArguments(forCalling: workerFunction))

    let configObject = b.createObject(with: ["type": functionString, "arguments": argumentsArray])

    let worker = b.construct(workerConstructor, withArgs: [workerFunction, configObject])

    // Send message to start worker.
    b.callMethod("postMessage", on: worker, withArgs: [b.randomJsVariable()])

    b.build(n: 10)

    // Wait for worker to finish. This might get minified away, but if having it is the only way the worker runs long enough, it shouldn't be.
    b.callMethod("getMessage", on: worker, withArgs: [])
}

public let RealmGenerator = CodeGenerator("RealmGenerator", produces: [.jsRealmObject]) { b in
    let d8Realm = b.createNamedVariable(forBuiltin: "Realm")
    withEqualProbability(
        {
            b.callMethod("create", on: d8Realm)
        },
        {
            b.callMethod("createAllowCrossRealmAccess", on: d8Realm)
        },
        {
            b.callMethod("current", on: d8Realm)
        })
}

private func setRealmShared(_ b: ProgramBuilder) {
    // Choose the value before creating a variable for the Realm built-in, to discourage
    // Realm.shared = Realm.
    let jsVar = b.randomVariable(ofType: .object()) ?? b.randomJsVariable()
    let d8Realm = b.createNamedVariable(forBuiltin: "Realm")
    b.setProperty("shared", of: d8Realm, to: jsVar)
}

private func getRealmShared(_ b: ProgramBuilder) {
    let d8Realm = b.createNamedVariable(forBuiltin: "Realm")
    b.getProperty("shared", of: d8Realm)
}

public let RealmEvalGenerator = CodeGenerator(
    "RealmEvalGenerator", inputs: .required(.jsRealmObject, .realmCodeString)
) { b, realm, code in
    withProbability(0.8) {
        setRealmShared(b)
    }

    let d8Realm = b.createNamedVariable(forBuiltin: "Realm")
    // If we evaluate the same code string twice, the second evaluation might throw. Add a guard
    // with a high probability.
    b.callMethod("eval", on: d8Realm, withArgs: [realm, code], guard: probability(0.9))

    withProbability(0.8) {
        getRealmShared(b)
    }
}

public let RealmGlobalGenerator = CodeGenerator(
    "RealmGlobalGenerator", inputs: .required(.jsRealmObject), produces: [.object()]
) { b, realm in
    let d8Realm = b.createNamedVariable(forBuiltin: "Realm")
    b.callMethod("global", on: d8Realm, withArgs: [realm])
}

public let RealmCodeStringGenerator = CodeGenerator(
    "RealmCodeStringGenerator",
    [
        GeneratorStub("RealmCodeStringBeginGenerator", provides: [.javascript]) { b in
            b.emit(BeginRealmCodeString())
            b.buildPrefix()
            withProbability(0.8) {
                // Read Realm.shared to encourage its use inside the code string.
                getRealmShared(b)
            }
        },
        GeneratorStub(
            "RealmCodeStringEndGenerator", inContext: .single([.javascript]),
            produces: [.realmCodeString]
        ) { b in
            withProbability(0.8) {
                // Write Realm.shared inside the code string, with the hope that it'll be used outside.
                setRealmShared(b)
            }
            b.emit(EndRealmCodeString())
        },
    ])

public let WasmStructGenerator = CodeGenerator("WasmStructGenerator") { b in
    b.v8Native.wasmStruct()
}

public let WasmArrayGenerator = CodeGenerator("WasmArrayGenerator") { b in
    b.v8Native.wasmArray()
}

public let SharedObjectGenerator = CodeGenerator("SharedObjectGenerator", inputs: .one) { b, v in
    b.v8Native.shareObject(v)
}

public let ArrayBufferDetachGenerator = CodeGenerator(
    "ArrayBufferDetachGenerator", inputs: .required(.jsArrayBuffer)
) { b, buffer in
    if probability(0.8) {
        b.v8Native.arrayBufferDetach(buffer)
    } else {
        // Setting a detach key overwrites JSArrayBuffer::views_or_detach_key_
        // with a Cell, which disables single-view tracking in AttachView and
        // TryDetachViews. Sometimes leave the buffer attached so subsequent
        // view creations or transfers observe has_detach_key().
        let key = b.randomJsVariable()
        b.v8Native.arrayBufferSetDetachKey(buffer, key)
        if probability(0.8) {
            b.v8Native.arrayBufferDetach(buffer, key)
        }
    }
}

public let HoleNanGenerator = CodeGenerator("HoleNanGenerator") { b in
    b.v8Native.getHoleNaN()
}

public let UndefinedNanGenerator = CodeGenerator("UndefinedNanGenerator") { b in
    b.v8Native.getUndefinedNaN()
}

public let UndetectableGenerator = CodeGenerator("UndetectableGenerator") { b in
    b.v8Native.getUndetectable()
}

public let HeapNumberGenerator = CodeGenerator("HeapNumberGenerator", inputs: .preferred(.integer))
{ b, value in
    // This generator prefers an integer input as these have a high chance of being representable as
    // a Smi, meaning that we often end up with a HeapNumber that didn't have to be materialized.
    b.v8Native.allocateHeapNumberWithValue(value)
}

public let StringShapeGenerator = CodeGenerator("StringShapeGenerator", produces: [.jsString]) {
    b in
    // Strictly ASCII letters so keys are never parsed as numeric array indices by `{[s]: v}`.
    let asciiLetters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
    // Genuine two-byte characters (> U+00FF): BMP snowman (U+2603) and astral rocket (U+1F680).
    let twoByteChars = ["\u{2603}", "\u{1F680}"]

    func randomAlpha(_ n: Int) -> String { String.random(ofLength: n, withCharSet: asciiLetters) }
    func randomString(twoByte: Bool, length: Int) -> String {
        guard twoByte else { return randomAlpha(length) }
        let half = length / 2
        return randomAlpha(half) + chooseUniform(from: twoByteChars)
            + randomAlpha(length - half - 1)
    }

    @discardableResult
    func hidden(_ v: Variable) -> Variable {
        b.hide(v)
        return v
    }

    // Computed-property object creation (`{[s]: v}`) triggers V8's in-place string
    // internalization (OldSpace Cons -> Thin, External -> ExternalInternalized, OldSpace Seq ->
    // Internalized) in pure JS without `%` intrinsics or `b.eval`, keeping static `.jsString`
    // typing and mutator/inliner compatibility.
    func internalizeInPlace(_ s: Variable) {
        hidden(b.buildObjectLiteral { $0.addComputedProperty(s, as: b.randomJsVariable()) })
    }

    func makeExternalizable(_ s: Variable, twoByte: Bool = false) -> Variable {
        let fn = hidden(
            b.createNamedVariable(
                forBuiltin: twoByte
                    ? "createExternalizableTwoByteString" : "createExternalizableString"))
        return b.callFunction(fn, withArgs: [s])
    }

    func externalize(_ s: Variable) {
        // Guard against already-externalized strings (e.g. if spliced into a loop).
        let ext = hidden(b.createNamedVariable(forBuiltin: "externalizeString"))
        hidden(b.callFunction(ext, withArgs: [s], guard: true))
    }

    // Use `.concat(...)` to prevent V8 parser constant-folding (`"a" + "b"` folds to a literal),
    // with a >= 13-char suffix to meet `ConsString::kMinLength`.
    func makeCons(twoByte: Bool, allowExisting: Bool = true) -> Variable {
        let lhs =
            (allowExisting && probability(0.5)
                ? b.randomVariable(ofType: .jsString) : nil)
            ?? hidden(
                b.loadString(randomString(twoByte: twoByte && probability(0.3), length: 6)))
        let rhs = hidden(b.loadString(randomString(twoByte: twoByte, length: 16)))
        return b.callMethod("concat", on: lhs, withArgs: [rhs])
    }

    withEqualProbability(
        {
            // 1. ConsString (1-byte, 2-byte, mixed, and optionally flattened in-place).
            let cons = makeCons(twoByte: Bool.random())
            if probability(0.25) {
                hidden(b.callMethod("charCodeAt", on: cons, withArgs: [hidden(b.loadInt(0))]))
            }
        },
        {
            // 2. SlicedString (1-byte, 2-byte, 2-byte containing only 1-byte chars, slices of
            //    ConsStrings via runtime flattening, and slices over ExternalString parents).
            let offset = Int64.random(in: 1...5)
            let parent: Variable = withEqualProbability(
                { hidden(b.loadString(randomAlpha(22))) },
                {
                    // Either keep the 2-byte char inside the slice or place a BMP 2-byte char
                    // before `offset` (`SLICED_TWO_BYTE` containing only 1-byte chars).
                    let str =
                        Bool.random()
                        ? randomString(twoByte: true, length: 22) : "\u{2603}" + randomAlpha(22)
                    return hidden(b.loadString(str))
                },
                { hidden(makeCons(twoByte: Bool.random())) },
                {
                    let ext = hidden(
                        makeExternalizable(
                            hidden(makeCons(twoByte: Bool.random(), allowExisting: false))))
                    externalize(ext)
                    return ext
                }
            )
            _ = b.callMethod("slice", on: parent, withArgs: [hidden(b.loadInt(offset))])
        },
        {
            // 3. OldSpace ThinString (survives minor GC via `createExternalizableString` promotion)
            //    with optional `Thin -> ExternalInternalized` transition of `s->actual()`.
            let s = makeExternalizable(hidden(makeCons(twoByte: Bool.random())))
            internalizeInPlace(s)
            if probability(0.3) {
                externalize(s)
            }
        },
        {
            // 4. Cached External & ExternalInternalized strings (1-byte, real 2-byte, and
            //    2-byte storage containing only 1-byte chars).
            switch Int.random(in: 0..<100) {
            case 0..<25:
                // Internalized -> ExternalInternalized.
                let lit = hidden(b.loadString(randomString(twoByte: Bool.random(), length: 20)))
                externalize(makeExternalizable(lit))
            case 25..<40:
                // Two-byte external string holding only one-byte characters.
                externalize(
                    makeExternalizable(hidden(b.loadString(randomAlpha(20))), twoByte: true))
            default:
                // Cons -> External, optionally followed by External -> ExternalInternalized.
                let twoByte = Bool.random()
                let s = makeExternalizable(
                    hidden(makeCons(twoByte: twoByte, allowExisting: twoByte)))
                externalize(s)
                if Bool.random() {
                    internalizeInPlace(s)
                }
            }
        },
        {
            // 5. Uncached External & Uncached ExternalInternalized strings (1-byte / 2-byte).
            //    Slice to `kExternalStringMin*CachedLength - 1` to stay below the cached threshold.
            let twoByte = Bool.random()
            let internalize = Bool.random()
            let forceTwoByteCopy = twoByte && !internalize && Bool.random()
            let baseStr: String
            if !twoByte || forceTwoByteCopy {
                baseStr = randomAlpha(18)
            } else if internalize {
                // Random BMP 2-byte char at index 1 avoids string-table collisions at length 2.
                let bmp = String(Unicode.Scalar(UInt32.random(in: 0x2600...0x26FF))!)
                baseStr = randomAlpha(1) + bmp + randomAlpha(16)
            } else {
                baseStr = randomAlpha(1) + chooseUniform(from: twoByteChars) + randomAlpha(16)
            }
            let limit = hidden(
                b.createNamedVariable(
                    forBuiltin: twoByte
                        ? "kExternalStringMinTwoByteCachedLength"
                        : "kExternalStringMinOneByteCachedLength"))
            let short = hidden(
                b.callMethod(
                    "slice", on: hidden(b.loadString(baseStr)),
                    withArgs: [hidden(b.loadInt(1)), limit]))
            let s = makeExternalizable(short, twoByte: forceTwoByteCopy)
            if internalize {
                // Must internalize before externalizing (externalizing first yields a ThinString).
                internalizeInPlace(s)
            }
            externalize(s)
        },
        {
            // 6. Seq & Internalized edge cases: SeqTwoByte with 1-byte chars, ill-formed UTF-16
            //    lone/reversed surrogates (SeqTwoByte & InternalizedTwoByte), fresh SeqOneByte,
            //    and dynamically internalized 1-byte strings.
            withEqualProbability(
                {
                    _ = makeExternalizable(hidden(b.loadString(randomAlpha(20))), twoByte: true)
                },
                {
                    // Ill-formed UTF-16 lone/reversed surrogates (`isWellFormed() === false`).
                    // Use >= 3 code units when promoting via `createExternalizableString` so
                    // length >= kExternalStringMinTwoByteLength on all builds.
                    let internalize = Bool.random()
                    let hi = Int64.random(in: 0xD800...0xDBFF)
                    let lo = Int64.random(in: 0xDC00...0xDFFF)
                    let a1 = Int64.random(in: 0x61...0x7A)
                    let a2 = Int64.random(in: 0x61...0x7A)
                    let units: [Int64] =
                        internalize
                        ? withEqualProbability(
                            { [hi, a1, a2] }, { [a1, lo, a2] }, { [lo, hi, a1] },
                            { [a1, hi, 0x2603, lo] })
                        : withEqualProbability(
                            { [hi] }, { [lo] }, { [lo, hi] }, { [a1, hi, 0x2603, lo, a2] })
                    let stringCtor = hidden(b.createNamedVariable(forBuiltin: "String"))
                    let surr = b.callMethod(
                        "fromCharCode", on: stringCtor,
                        withArgs: units.map { hidden(b.loadInt($0)) })
                    if internalize {
                        let s = makeExternalizable(hidden(surr))
                        internalizeInPlace(s)
                    }
                },
                {
                    // Short 1-byte slice (length 7: < 13 copies to SeqOneByte, >= max
                    // kExternalStringMinOneByteLength across all builds).
                    let short = b.callMethod(
                        "slice", on: hidden(b.loadString(randomAlpha(16))),
                        withArgs: [hidden(b.loadInt(1)), hidden(b.loadInt(8))])
                    if Bool.random() {
                        let s = makeExternalizable(hidden(short))
                        internalizeInPlace(s)
                    }
                }
            )
        }
    )
}

private func buildAccessCheck(_ b: ProgramBuilder) -> Variable {
    withEqualProbability(
        { b.loadBool(Bool.random()) },
        { b.loadEnum(.jsD8AccessPolicyEnum) }
    )
}

private func buildInterceptorCallback(_ b: ProgramBuilder) -> Variable {
    b.buildPlainFunction(with: ProgramBuilder.SubroutineDescriptor.parameters(n: 1)) { _ in
        b.build(n: Int.random(in: 1...5))
        b.doReturn(b.randomJsVariable())
    }
}

public let V8InterceptorObjectGenerator = CodeGenerator(
    "V8InterceptorObjectGenerator",
    // Interceptor objects don't have any special methods or properties, so they
    // can be typed just .object.
    produces: [.object()]
) { b in
    // Everything that can recursively generate code (the interceptor callback
    // body) must happen before we create the other variables, especially the
    // d8.test variable (v1 = d8.test). This is because recursive generation can
    // reassign already visible variables (v1 = ...) and destroy their type.
    let interceptor = buildInterceptorCallback(b)
    let d8 = b.createNamedVariable(forBuiltin: "d8")
    let d8Test = b.getProperty("test", of: d8)
    b.callMethod("createInterceptorObject", on: d8Test, withArgs: [interceptor])
}

public let V8AccessCheckedObjectGenerator = CodeGenerator(
    "V8AccessCheckedObjectGenerator",
    produces: [.jsD8AccessCheckedObject]
) { b in
    // Everything that can recursively generate code (the interceptor callback
    // body) must happen before we create the other variables, especially the
    // d8.test variable (v1 = d8.test). This is because recursive generation can
    // reassign already visible variables (v1 = ...) and destroy their type.
    if probability(0.5) {
        // Emit an access check but no interceptor
        let accessCheck = buildAccessCheck(b)
        let d8Test = b.getProperty("test", of: b.createNamedVariable(forBuiltin: "d8"))
        b.callMethod("createAccessCheckedObject", on: d8Test, withArgs: [accessCheck])
    } else {
        // Emit an access check and an interceptor
        let interceptor = buildInterceptorCallback(b)
        let accessCheck = buildAccessCheck(b)
        let d8Test = b.getProperty("test", of: b.createNamedVariable(forBuiltin: "d8"))
        b.callMethod(
            "createAccessCheckedInterceptorObject", on: d8Test,
            withArgs: [accessCheck, interceptor])
    }
}

public let V8SetAccessPolicyGenerator = CodeGenerator(
    "V8SetAccessPolicyGenerator", inputs: .required(.jsD8AccessCheckedObject)
) { b, s in
    let accessCheck = buildAccessCheck(b)
    let d8Test = b.getProperty("test", of: b.createNamedVariable(forBuiltin: "d8"))
    b.callMethod("setAccessPolicy", on: d8Test, withArgs: [s, accessCheck])
}

public let MapTransitionFuzzer = ProgramTemplate("MapTransitionFuzzer") { b in
    // This template is meant to stress the v8 Map transition mechanisms.
    // Basically, it generates a bunch of CreateObject, GetProperty, SetProperty, FunctionDefinition,
    // and CallFunction operations operating on a small set of objects and property names.

    let propertyNames = b.fuzzer.environment.customProperties
    assert(Set(propertyNames).isDisjoint(with: b.fuzzer.environment.customMethods))

    // Use this as base object type. For one, this ensures that the initial map is stable.
    // Moreover, this guarantees that when querying for this type, we will receive one of
    // the objects we created and not e.g. a function (which is also an object).
    assert(propertyNames.contains("a"))
    let objType = ILType.object(withProperties: ["a"])

    // Helper function to pick random properties and values.
    func randomProperties(in b: ProgramBuilder) -> ([String], [Variable]) {
        if !b.hasVisibleJsVariables {
            // Use integer values if there are no visible variables, which should be a decent fallback.
            b.loadInt(b.randomInt())
        }

        var properties = ["a"]
        var values = [b.randomJsVariable()]
        for _ in 0..<3 {
            let property = chooseUniform(from: propertyNames)
            guard !properties.contains(property) else { continue }
            properties.append(property)
            values.append(b.randomJsVariable())
        }
        assert(Set(properties).count == values.count)
        return (properties, values)
    }

    // Temporarily overwrite the active code generators with the following generators...
    let primitiveCodeGenerator = CodeGenerator(
        "PrimitiveValue", produces: [.primitive], useInPrefix: true
    ) { b in
        // These should roughly correspond to the supported property representations of the engine.
        withEqualProbability(
            {
                b.loadInt(b.randomInt())
            },
            {
                b.loadFloat(b.randomFloat())
            },
            {
                b.loadString(b.randomString())
            })
    }
    let createObjectGenerator = CodeGenerator(
        "CreateObject", produces: [.object()], useInPrefix: true
    ) { b in
        let (properties, values) = randomProperties(in: b)
        let obj = b.createObject(
            with: OrderedDictionary(uniqueKeysWithValues: zip(properties, values)))
        assert(b.type(of: obj).Is(objType))
    }
    let objectMakerGenerator = CodeGenerator("ObjectMaker") { b in
        let f = b.buildPlainFunction(with: b.randomParameters()) { args in
            let (properties, values) = randomProperties(in: b)
            let o = b.createObject(
                with: OrderedDictionary(uniqueKeysWithValues: zip(properties, values)))
            b.doReturn(o)
        }
        for _ in 0..<3 {
            let obj = b.callFunction(f, withArgs: b.randomArguments(forCalling: f))
            assert(b.type(of: obj).Is(objType))
        }
    }
    let objectConstructorGenerator = CodeGenerator("ObjectConstructor") { b in
        let c = b.buildConstructor(with: b.randomParameters()) { args in
            let this = args[0]
            let (properties, values) = randomProperties(in: b)
            for (p, v) in zip(properties, values) {
                b.setProperty(p, of: this, to: v)
            }
        }
        for _ in 0..<3 {
            let obj = b.construct(c, withArgs: b.randomArguments(forCalling: c))
            assert(b.type(of: obj).Is(objType))
        }
    }
    let objectClassGenerator = CodeGenerator("ObjectClassGenerator") { b in
        let superclass =
            b.hasVisibleJsVariables && probability(0.5)
            ? b.randomVariable(ofType: .constructor()) : nil
        let (properties, values) = randomProperties(in: b)
        let cls = b.buildClassDefinition(withSuperclass: superclass) { cls in
            for (p, v) in zip(properties, values) {
                cls.addInstanceProperty(p, value: v)
            }
        }
        for _ in 0..<3 {
            let obj = b.construct(cls)
            assert(b.type(of: obj).Is(objType))
        }
    }
    let propertyLoadGenerator = CodeGenerator("PropertyLoad", inputs: .required(objType)) {
        b, obj in
        assert(b.type(of: obj).Is(objType))
        b.getProperty(chooseUniform(from: propertyNames), of: obj)
    }
    let propertyStoreGenerator = CodeGenerator("PropertyStore", inputs: .required(objType)) {
        b, obj in
        assert(b.type(of: obj).Is(objType))
        let numProperties = Int.random(in: 1...3)
        for _ in 0..<numProperties {
            b.setProperty(chooseUniform(from: propertyNames), of: obj, to: b.randomJsVariable())
        }
    }
    let propertyConfigureGenerator = CodeGenerator("PropertyConfigure", inputs: .required(objType))
    { b, obj in
        assert(b.type(of: obj).Is(objType))
        b.configureProperty(
            chooseUniform(from: propertyNames), of: obj, usingFlags: PropertyFlags.random(),
            as: .value(b.randomJsVariable()))
    }
    let functionDefinitionGenerator = CodeGenerator("FunctionDefinition") { b in
        // We use either a randomly generated signature or a fixed on that ensures we use our object type frequently.
        var parameters = b.randomParameters()
        let haveVisibleObjects = b.visibleVariables.contains(where: { b.type(of: $0).Is(objType) })
        if probability(0.5) && haveVisibleObjects {
            parameters = .parameters(.plain(objType), .plain(objType), .jsAnything, .jsAnything)
        }

        let f = b.buildPlainFunction(with: parameters) { params in
            b.buildRecursive(n: Int.random(in: 3...10))
            b.doReturn(b.randomJsVariable())
        }

        for _ in 0..<3 {
            let (arguments, matches) = b.randomArguments(forCallingGuardableFunction: f)
            b.callFunction(f, withArgs: arguments, guard: !matches)
        }
    }
    let functionCallGenerator = CodeGenerator("FunctionCall", inputs: .required(.function())) {
        b, f in
        assert(b.type(of: f).Is(.function()))
        let (arguments, matches) = b.randomArguments(forCallingGuardableFunction: f)
        let rval = b.callFunction(f, withArgs: arguments, guard: !matches)
    }
    let constructorCallGenerator = CodeGenerator(
        "ConstructorCall", inputs: .required(.constructor())
    ) { b, c in
        assert(b.type(of: c).Is(.constructor()))
        let (arguments, matches) = b.randomArguments(forCallingGuardableFunction: c)
        let rval = b.construct(c, withArgs: arguments, guard: !matches)
    }
    let functionJitCallGenerator = CodeGenerator("FunctionJitCall", inputs: .required(.function()))
    { b, f in
        assert(b.type(of: f).Is(.function()))
        let args = b.randomArguments(forCalling: f)
        b.buildRepeatLoop(n: 100) { _ in
            let (arguments, matches) = b.randomArguments(forCallingGuardableFunction: f)
            b.callFunction(f, withArgs: arguments, guard: !matches)
        }
    }

    let prevCodeGenerators = b.fuzzer.codeGenerators
    b.fuzzer.setCodeGenerators(
        WeightedList<CodeGenerator>([
            (primitiveCodeGenerator, 2),
            (createObjectGenerator, 1),
            (objectMakerGenerator, 1),
            (objectConstructorGenerator, 1),
            (objectClassGenerator, 1),

            (propertyStoreGenerator, 10),
            (propertyLoadGenerator, 10),
            (propertyConfigureGenerator, 5),
            (functionDefinitionGenerator, 2),
            (functionCallGenerator, 3),
            (constructorCallGenerator, 2),
            (functionJitCallGenerator, 2),
        ]))

    // ... run some of the CodeGenerators to create some initial objects ...
    b.buildPrefix()
    // ... and generate a bunch of code.
    b.build(n: 100, by: .generating)

    // Now, restore the previous code generators and generate some more code.
    b.fuzzer.setCodeGenerators(prevCodeGenerators)
    b.build(n: 10)

    // Finally, run HeapObjectVerify on all our generated objects (that are still in scope).
    for obj in b.visibleVariables where b.type(of: obj).Is(objType) {
        b.v8Native.heapObjectVerify(obj)
    }
}

public let ValueSerializerFuzzer = ProgramTemplate("ValueSerializerFuzzer") { b in
    b.buildPrefix()

    // Create some random values that can be serialized below.
    b.build(n: 50)

    // Load necessary builtins
    let d8 = b.createNamedVariable(forBuiltin: "d8")
    let serializer = b.getProperty("serializer", of: d8)
    let Uint8Array = b.createNamedVariable(forBuiltin: "Uint8Array")

    // Serialize a random object
    let content = b.callMethod("serialize", on: serializer, withArgs: [b.randomJsVariable()])
    let u8 = b.construct(Uint8Array, withArgs: [content])

    // Choose a random byte to change
    let index = Int64.random(in: 0..<100)

    // Either flip or replace the byte
    let newByte: Variable
    if probability(0.5) {
        let bit = b.loadInt(1 << Int.random(in: 0..<8))
        let oldByte = b.getElement(index, of: u8)
        newByte = b.binary(oldByte, bit, with: .Xor)
    } else {
        newByte = b.loadInt(Int64.random(in: 0..<256))
    }
    b.setElement(index, of: u8, to: newByte)

    // Deserialize the resulting buffer
    let _ = b.callMethod("deserialize", on: serializer, withArgs: [content])

    // Generate some more random code to (hopefully) use the deserialized objects in some interesting way.
    b.build(n: 10)
}

// This template fuzzes the RegExp engine.
// It finds bugs like: crbug.com/1437346 and crbug.com/1439691.
public let V8RegExpFuzzer = ProgramTemplate("RegExpFuzzer") { b in
    // Taken from: https://source.chromium.org/chromium/chromium/src/+/refs/heads/main:v8/test/fuzzer/regexp-builtins.cc;l=212;drc=a61b95c63b0b75c1cfe872d9c8cdf927c226046e
    let twoByteSubjectString = "f\\uD83D\\uDCA9ba\\u2603"

    let stringReplacementPatterns = [
        "X",
        "$1$2$3",
        "$$$&$`$' $1",
    ]

    let lastIndexNumbers: [Int64] = [
        -1, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 50, 2_147_483_647, 2_147_483_648, 4_294_967_296,
    ]

    let f = b.buildPlainFunction(with: .parameters(n: 0)) { _ in
        let (pattern, flags) = b.randomRegExpPatternAndFlags()
        let regExpVar = b.loadRegExp(pattern, flags)

        let lastIndexVar = withProbability(
            0.9,
            do: {
                b.loadInt(chooseUniform(from: lastIndexNumbers))
            },
            else: {
                withEqualProbability(
                    { b.loadUndefined() },
                    { b.loadFloat(Double.nan) },
                    { b.loadString("Not a Number") }
                )
            })

        b.setProperty("lastIndex", of: regExpVar, to: lastIndexVar)

        let subjectVar: Variable

        if probability(0.1) {
            subjectVar = b.loadString(twoByteSubjectString)
        } else {
            subjectVar = b.loadString(b.randomString())
        }

        let resultVar = b.loadNull()

        b.buildTryCatchFinally(
            tryBody: {
                let symbol = b.createNamedVariable(forBuiltin: "Symbol")
                withEqualProbability(
                    {
                        let res = b.callMethod("exec", on: regExpVar, withArgs: [subjectVar])
                        b.reassign(variable: resultVar, value: res)
                    },
                    {
                        let prop = b.getProperty("match", of: symbol)
                        let res = b.callComputedMethod(prop, on: regExpVar, withArgs: [subjectVar])
                        b.reassign(variable: resultVar, value: res)
                    },
                    {
                        let prop = b.getProperty("matchAll", of: symbol)
                        var res = b.callComputedMethod(prop, on: regExpVar, withArgs: [subjectVar])
                        if probability(0.5) {
                            // Symbol.matchAll returns a lazy iterator, so spread it into an array
                            // half the time to eagerly execute the RegExp matching on fast/slow
                            // paths, while keeping the raw iterator object the other half.
                            res = b.createArray(with: [res], spreading: [true])
                        }
                        b.reassign(variable: resultVar, value: res)
                    },
                    {
                        let prop = b.getProperty("replace", of: symbol)
                        let replacement = withEqualProbability(
                            {
                                b.loadString(b.randomString())
                            },
                            {
                                b.loadString(chooseUniform(from: stringReplacementPatterns))
                            },
                            {
                                withEqualProbability(
                                    {
                                        b.buildArrowFunction(with: .parameters(n: 0)) { _ in
                                            b.doReturn(b.loadString("X"))
                                        }
                                    },
                                    {
                                        b.buildArrowFunction(with: .parameters(n: 5)) { _ in
                                            b.build(n: 5)
                                            b.doReturn(b.randomJsVariable())
                                        }
                                    },
                                    {
                                        b.buildArrowFunction(with: .parameters(n: 0)) { _ in
                                            b.doReturn(b.loadInt(42))
                                        }
                                    })
                            })
                        let res = b.callComputedMethod(
                            prop, on: regExpVar, withArgs: [subjectVar, replacement])
                        b.reassign(variable: resultVar, value: res)
                    },
                    {
                        let prop = b.getProperty("search", of: symbol)
                        let res = b.callComputedMethod(prop, on: regExpVar, withArgs: [subjectVar])
                        b.reassign(variable: resultVar, value: res)
                    },
                    {
                        let prop = b.getProperty("split", of: symbol)
                        let limit = withProbability(
                            0.9,
                            do: {
                                withEqualProbability(
                                    {
                                        // Tests default limit path: limit = 2^32 - 1
                                        b.loadUndefined()
                                    },
                                    {
                                        b.loadInt(b.randomInt())
                                    })
                            },
                            else: {
                                // Tests string coercion to 0: ToUint32("not a number") -> 0
                                b.loadString("not a number")
                            })
                        let res = b.callComputedMethod(
                            prop, on: regExpVar, withArgs: [subjectVar, limit])
                        b.reassign(variable: resultVar, value: res)
                    },
                    {
                        let res = b.callMethod("test", on: regExpVar, withArgs: [subjectVar])
                        b.reassign(variable: resultVar, value: res)
                    })
            },
            catchBody: { _ in
            })

        b.build(n: 7)

        b.doReturn(resultVar)
    }

    b.v8Native.setForceSlowPath(false)
    // compile the regexp once
    b.callFunction(f)
    let resFast = b.callFunction(f)
    b.v8Native.setForceSlowPath(true)
    let resSlow = b.callFunction(f)
    b.v8Native.setForceSlowPath(false)

    b.build(n: 15)
}

public let HomomorphicFeedbackFuzzer = ProgramTemplate("HomomorphicFeedbackFuzzer") { b in
    b.buildPrefix()
    b.build(n: 10)

    let numObjects = Int.random(in: 5...8)
    let commonProp = b.randomCustomPropertyName()

    // Add a different property to each object.
    var objects = (0..<numObjects).map { _ in
        b.createObject(with: [b.randomCustomPropertyName(): b.randomJsVariable()])
    }

    // Add the common property.
    for obj in objects {
        let value = b.randomJsVariable()
        b.setProperty(commonProp, of: obj, to: value)
    }

    // Again, add a different property to each object after the common one.
    for obj in objects {
        let finalProp = b.randomCustomPropertyName()
        let value = b.randomJsVariable()
        b.setProperty(finalProp, of: obj, to: value)
    }

    let f = b.buildPlainFunction(with: .parameters(.object())) { args in
        let o = args[0]

        // Eagerly load the target property (sometimes)
        if probability(0.7) {
            b.getProperty(commonProp, of: o)
        }
        b.build(n: 20)
        b.doReturn(b.randomJsVariable())
    }

    b.v8Native.prepareFunctionForOptimization(f)

    // Call the target function with 5 of the objects (but not all)
    let warmupObjects = Array(objects.prefix(5))
    let warmupArray = b.createArray(with: warmupObjects)

    b.buildForInOfLoop(warmupArray, type: .forOf, isAsync: false, header: .simple) { vars, _ in
        let obj = vars[0]
        b.callFunction(f, withArgs: [obj])
    }

    b.v8Native.optimizeFunctionOnNextCall(f)

    // Call the target function with all the objects
    let allObjectsArray = b.createArray(with: objects)
    b.buildForInOfLoop(allObjectsArray, type: .forOf, isAsync: false, header: .simple) { vars, _ in
        let obj = vars[0]
        b.callFunction(f, withArgs: [obj])
    }
}

// Creates a trigger function for lazy-deopting an optimized function,
// hoping that the trigger function will be used inside the optimized function
// in an interersting way (e.g., passing it as a callback).
public let IndirectLazyDeoptFuzzer = ProgramTemplate("IndirectLazyDeoptFuzzer") { b in
    b.buildPrefix()
    b.build(n: 30)

    let mainFunctionParams = b.randomParameters()
    let dummyFct = b.buildPlainFunction(with: mainFunctionParams) { args in
        b.loadString("Dummy function to be reassigned later")
    }

    let triggerFunctionParams = b.randomParameters()
    let triggerLazyDeopt = b.buildPlainFunction(with: triggerFunctionParams) { args in
        b.build(n: 10)
        b.v8Native.deoptimizeFunction(dummyFct)
    }
    let realFct = b.buildPlainFunction(with: mainFunctionParams) { args in
        // Hopefully this code will use `triggerLazyDeopt` somehow:
        b.build(n: 30)
        b.doReturn(b.randomJsVariable())
    }

    // Reassign so that `triggerLazyDeopt` will lazy deopt `realFct`
    b.reassign(variable: dummyFct, value: realFct)
    let args = b.randomArguments(forCalling: realFct)
    let guardCalls = probability(0.5)
    b.v8Native.prepareFunctionForOptimization(realFct)
    b.callFunction(realFct, withArgs: args, guard: guardCalls)
    b.v8Native.optimizeFunctionOnNextCall(realFct)
    b.callFunction(realFct, withArgs: args, guard: guardCalls)
}

// Emits calls with recursive calls of limited depth.
public let RecursiveLazyDeoptFuzzer = ProgramTemplate("RecursiveLazyDeoptFuzzer") { b in
    b.buildPrefix()
    b.build(n: 30)

    let counter = b.loadInt(0)
    let max = b.loadInt(Int64.random(in: 2...5))
    let params = b.randomParameters()
    let dummyFct = b.buildPlainFunction(with: params) { args in
        b.loadString("Dummy function for emitting recursive call")
    }
    let realFct = b.buildPlainFunction(with: params) { args in
        b.build(n: 10)

        b.buildIf(b.compare(counter, with: max, using: .lessThan)) {
            b.reassign(variable: counter, value: b.binary(counter, b.loadInt(1), with: .Add))
            b.callFunction(dummyFct, withArgs: b.randomArguments(forCalling: dummyFct))
        }
        // Mark the function for deoptimization. Due to the recursive pattern above, on the outer
        // stack frames this should trigger a lazy deoptimization.
        b.v8Native.deoptimizeNow()
        b.build(n: 30)
        b.doReturn(b.randomJsVariable())
    }

    // Turn the call into a recursive call.
    b.reassign(variable: dummyFct, value: realFct)
    let args = b.randomArguments(forCalling: realFct)
    let guardCalls = probability(0.5)
    b.v8Native.prepareFunctionForOptimization(realFct)
    b.callFunction(realFct, withArgs: args, guard: guardCalls)
    b.v8Native.optimizeFunctionOnNextCall(realFct)
    // Call the function.
    b.callFunction(realFct, withArgs: args, guard: guardCalls)
}

public let WasmDeoptFuzzer = WasmProgramTemplate("WasmDeoptFuzzer") { b in
    b.buildPrefix()
    b.build(n: 10)

    let calleeSignature = b.randomWasmSignature()
    // The main function takes the table slot index as an argument to call to a different callee one
    // after the other.
    let mainSignatureBase = b.randomWasmSignature()
    let useTable64 = Bool.random()
    let mainSignature =
        [useTable64 ? .wasmi64 : .wasmi32] + mainSignatureBase.parameterTypes
        => mainSignatureBase.outputTypes
    let numCallees = Int.random(in: 2...5)

    // Emit a TypeGroup to increase the chance for interesting wasm-gc cases.
    b.wasmDefineTypeGroup {
        b.build(n: 10)
    }

    let wasmModule = b.buildWasmModule(possiblyWithStartFunction: true) { wasmModule in
        b.build(n: 10)
        // Emit the callees for the call_indirect
        let callees = (0..<numCallees).map { _ in
            wasmModule.addWasmFunction(with: calleeSignature) { function, label, args in
                b.build(n: 10)
                return calleeSignature.outputTypes.map(function.findOrGenerateWasmVar)
            }
        }

        let calleeSignatureDef = b.wasmDefineAdHocSignatureType(signature: calleeSignature)
        let table = wasmModule.addTable(
            elementType: .wasmFuncRef(),
            minSize: numCallees,
            definedSignatures: callees.flatMap { [$0, calleeSignatureDef] },
            isTable64: useTable64)

        wasmModule.addWasmFunction(with: mainSignature) { function, label, args in
            b.build(n: 10)
            let callArgs = calleeSignature.parameterTypes.map(function.findOrGenerateWasmVar)
            function.wasmCallIndirect(
                signatureDef: calleeSignatureDef, table: table, functionArgs: callArgs,
                tableIndex: args[0])
            b.build(n: 10)
            return mainSignature.outputTypes.map(function.findOrGenerateWasmVar)
        }
    }

    let exports = wasmModule.loadExports()
    let mainFctName = wasmModule.getExportedMethods().last!.0
    let mainFct = b.getProperty(mainFctName, of: exports)
    let mainSignatureJS = ProgramBuilder.convertWasmSignatureToJsSignature(mainSignature)
    for index in (0..<numCallees).shuffled() {
        var args = b.findOrGenerateArguments(forSignature: mainSignatureJS)
        args[0] = useTable64 ? b.loadBigInt(Int64(index)) : b.loadInt(Int64(index))
        b.callFunction(mainFct, withArgs: args)
        b.v8Native.wasmTierUpFunction(mainFct)
        b.callFunction(mainFct, withArgs: args)
    }
}

public let WasmInJsInliningFuzzer = WasmProgramTemplate("WasmInJsInliningFuzzer") { b in
    b.buildPrefix()
    b.build(n: 10)

    // TODO(mliedtke): Be a bit more flexible while still preferring inlineable signatures?
    let allowedTypes: [ILType] = [.wasmi32, .wasmi64, .wasmf32, .wasmf64, .wasmExternRef()]
    let wasmSignature =
        (0..<Int.random(in: 0...3)).map { _ in allowedTypes.randomElement()! }
        => (0..<Int.random(in: 0...1)).map { _ in allowedTypes.randomElement()! }

    // Emit a TypeGroup to increase the chance for interesting wasm-gc cases.
    b.wasmDefineTypeGroup {
        b.build(n: 3)
    }

    // Create a Wasm function that we can call from JS.
    let wasmModule = b.buildWasmModule(possiblyWithStartFunction: true) { wasmModule in
        // Build some other functions, tags, globals, tables etc.
        b.build(n: 5)
        // Create the function we want to call from JS.
        wasmModule.addWasmFunction(with: wasmSignature) { function, label, args in
            // Use a small budget. This increases the chance of hitting cases that will try the body
            // inlining.
            b.build(n: Int.random(in: 1...10))
            return wasmSignature.outputTypes.map(function.findOrGenerateWasmVar)
        }
    }

    let exports = wasmModule.loadExports()
    let wasmFctName = wasmModule.getExportedMethods().last!.0
    let wasmFct = b.getProperty(wasmFctName, of: exports)

    // Add an object to the scope that if used as a numeric argument, triggers a lazy deopt of the
    // JS function inlining the Wasm function.
    let lazyDeoptTrigger = b.buildObjectLiteral { _ in }

    // Potentially adding some control-flow or trying to inline into try-catch blocks which require
    // wiring up of exception-continuations or other special cases.
    let possibleWrappers: [(@escaping () -> Void) -> Void] = [
        { f in f() },
        { f in
            b.buildIfElse(b.randomJsVariable()) {
                f()
            } elseBody: {
                b.build(n: 5)
            }
        },
        { f in b.buildRepeatLoop(n: 5, { f() }) },
        { f in
            b.buildTryCatchFinally {
                f()
            } catchBody: { _ in
                b.build(n: 5)
            }
        },
        { f in
            b.buildTryCatchFinally {
                b.throwException(b.randomJsVariable())
            } catchBody: { _ in
                f()
            }
        },
    ]

    // Create a JS function that calls the Wasm function.
    let params = ProgramBuilder.SubroutineDescriptor.parameters(n: 1)
    let body = { (args: [Variable]) in
        b.build(n: 5)
        let jsSig = ProgramBuilder.convertWasmSignatureToJsSignature(wasmSignature)
        possibleWrappers.randomElement()! {
            b.build(n: 5)
            let args = b.randomArguments(forCallingFunctionWithSignature: jsSig)
            b.callFunction(wasmFct, withArgs: args)
            b.build(n: 5)
        }
        b.build(n: 5)
        b.doReturn(b.randomJsVariable())
    }
    // Pick an arbitrary function "type".
    let jsFct = withEqualProbability(
        { b.buildPlainFunction(with: params, body) },
        { b.buildArrowFunction(with: params, body) },
        { b.buildGeneratorFunction(with: params, body) },
        { b.buildAsyncFunction(with: params, body) },
    )

    // Finish the deopt trigger now that the jsFct is in scope.
    b.setProperty(
        "valueOf", of: lazyDeoptTrigger,
        to: b.buildArrowFunction(with: .parameters(n: 0)) { _ in
            b.v8Native.deoptimizeFunction(jsFct)
        })

    // Collect feedback and tier-up the JS function, potentially triggering some wasm-into-js
    // inlining. Use two different arguments to increase the chance for differneces in behavior
    // between the feedback collection and the optimized run.
    b.v8Native.prepareFunctionForOptimization(jsFct)
    b.callFunction(jsFct, withArgs: [b.randomJsVariable()], guard: true)
    b.v8Native.optimizeFunctionOnNextCall(jsFct)
    b.callFunction(jsFct, withArgs: [b.randomJsVariable()], guard: true)
}

public let WasmTurbofanFuzzer = WasmProgramTemplate("WasmTurbofanFuzzer") { b in
    b.buildPrefix()
    b.build(n: 10)

    let wasmSignature = b.randomWasmSignature()

    // Emit a TypeGroup to increase the chance for interesting wasm-gc cases.
    b.wasmDefineTypeGroup {
        b.build(n: 10)
    }

    let wasmModule = b.buildWasmModule(possiblyWithStartFunction: true) { wasmModule in
        // Have some budget for tables, globals, memories, other functions that can be called, ...
        b.build(n: 30)

        // Add the function that we are going to call and optimize from JS.
        wasmModule.addWasmFunction(with: wasmSignature) { function, label, args in
            b.build(n: 20)
            return wasmSignature.outputTypes.map(function.findOrGenerateWasmVar)
        }
    }

    let exports = wasmModule.loadExports()
    let wasmFctName = wasmModule.getExportedMethods().last!.0
    let wasmFct = b.getProperty(wasmFctName, of: exports)
    let jsSignature = ProgramBuilder.convertWasmSignatureToJsSignature(wasmSignature)
    var args = b.findOrGenerateArguments(forSignature: jsSignature)
    b.callFunction(wasmFct, withArgs: args)
    // Force tier-up (Turbofan compilation).
    b.v8Native.wasmTierUpFunction(wasmFct)
    b.callFunction(wasmFct, withArgs: args)
}

public let jsD8 = ObjectGroup(
    name: "D8", instanceType: .jsD8, properties: ["test": .jsD8Test], methods: [:])

public let jsD8Test = ObjectGroup(
    name: "D8Test", instanceType: .jsD8Test, properties: ["FastCAPI": .jsD8FastCAPIConstructor],
    methods: [
        "createInterceptorObject": [.function()] => .object(),
        // Gotcha: below we have to use .either instead of .oneof, since the
        // union of an enum and something else gets rid of the enum-ness.
        "createAccessCheckedObject": [.either(.jsD8AccessPolicyEnum, .boolean)]
            => .jsD8AccessCheckedObject,
        "createAccessCheckedInterceptorObject": [
            .either(.jsD8AccessPolicyEnum, .boolean), .function(),
        ]
            => .jsD8AccessCheckedObject,
        "setAccessPolicy": [
            .plain(.jsD8AccessCheckedObject), .either(.jsD8AccessPolicyEnum, .boolean),
        ]
            => .undefined,
    ])

public let jsD8FastCAPI = ObjectGroup(
    name: "D8FastCAPI", instanceType: .jsD8FastCAPI, properties: [:],
    methods: [
        "throw_no_fallback": [] => .integer,
        "add_32bit_int": [.integer, .integer] => .integer,
    ])

public let WasmFastCallFuzzer = WasmProgramTemplate("WasmFastCallFuzzer") { b in
    b.buildPrefix()
    b.build(n: 10)
    let target = fastCallables.randomElement()!
    let apiObj = b.findOrGenerateType(target.group)

    // Bind the API function so that it can be called from WebAssembly.
    let wrapped = b.bindMethod(target.method, on: apiObj)

    let functionSig = chooseUniform(from: b.methodSignatures(of: target.method, on: target.group))
    let wrappedSig = [.plain(b.type(of: apiObj))] + functionSig.parameters => functionSig.outputType

    let m = b.buildWasmModule(possiblyWithStartFunction: true) { m in
        let allWasmTypes: WeightedList<ILType> = WeightedList([
            (.wasmi32, 1), (.wasmi64, 1), (.wasmf32, 1), (.wasmf64, 1), (.wasmExternRef(), 1),
            (.wasmFuncRef(), 1),
        ])
        let wasmSignature = ProgramBuilder.convertJsSignatureToWasmSignature(
            wrappedSig, availableTypes: allWasmTypes)
        m.addWasmFunction(with: wasmSignature) { fbuilder, _, _ in
            let args = b.randomWasmArguments(forWasmSignature: wasmSignature)
            if let args {
                let maybeRet = fbuilder.wasmJsCall(
                    function: wrapped, withArgs: args, withWasmSignature: wasmSignature)
                if let ret = maybeRet {
                    return [ret]
                }
            } else {
                Logger(withLabel: "V8CommonProfile").error("Arguments should have been generated")
            }
            return wasmSignature.outputTypes.map(fbuilder.findOrGenerateWasmVar)
        }
    }

    let exports = m.loadExports()

    for (methodName, _) in m.getExportedMethods() {
        let exportedMethod = b.getProperty(methodName, of: exports)
        b.v8Native.wasmTierUpFunction(exportedMethod)
        let args = b.findOrGenerateArguments(forSignature: wrappedSig)
        b.callMethod(methodName, on: exports, withArgs: args)
    }
}

public let FastApiCallFuzzer = ProgramTemplate("FastApiCallFuzzer") { b in
    b.buildPrefix()
    b.build(n: 20)
    let parameterCount = probability(0.5) ? 0 : Int.random(in: 1...4)

    let f = b.buildPlainFunction(with: .parameters(n: parameterCount)) { args in
        b.build(n: 10)
        let target = fastCallables.randomElement()!
        let apiObj = b.findOrGenerateType(target.group)
        let functionSig = chooseUniform(
            from: b.methodSignatures(of: target.method, on: target.group))
        let apiCall = b.callMethod(
            target.method, on: apiObj,
            withArgs: b.findOrGenerateArguments(forSignature: functionSig), guard: true)
        b.doReturn(apiCall)
    }

    let args = b.randomJsVariables(n: Int.random(in: 0...5))
    let guardCalls = probability(0.5)
    b.callFunction(f, withArgs: args, guard: guardCalls)

    b.v8Native.prepareFunctionForOptimization(f)

    b.callFunction(f, withArgs: args, guard: guardCalls)
    b.callFunction(f, withArgs: args, guard: guardCalls)

    b.v8Native.optimizeFunctionOnNextCall(f)

    b.callFunction(f, withArgs: args, guard: guardCalls)

    b.build(n: 10)
}

public let ProtoAssignSeqOptFuzzer = ProgramTemplate("ProtoAssignSeqOptFuzzer") { b in
    b.buildPrefix()

    let containingFct = b.buildPlainFunction(with: b.randomParameters()) { args in
        // The function to install the prototypes on.
        let params = b.randomParameters()
        let body = { (args: [Variable]) in
            b.build(n: 20)
            b.doReturn(b.randomVariable(forUseAs: .object()))
        }
        let fct = withEqualProbability(
            { b.buildPlainFunction(with: params, body) },
            { b.buildArrowFunction(with: params, body) },
            { b.buildGeneratorFunction(with: params, body) },  // not a valid constructor
            { b.buildAsyncFunction(with: params, body) },  // not a valid constructor
            { b.buildConstructor(with: params, body) },
            {
                b.buildClassDefinition(withSuperclass: b.randomVariable(forUseAs: .object())) { _ in
                    b.build(n: 30)
                }
            }
        )
        // Explicitly expose the prototype property to make modifications of it more likely.
        b.getProperty("prototype", of: fct)
        // Allow further modifications on the function.
        b.build(n: 10)
        // Perform the prototype assignments.
        for _ in 0..<Int.random(in: 2...10) {
            let val = b.randomVariable(forUseAs: .primitive)
            let name = b.randomCustomPropertyName()
            // TODO(mliedtke): This should be a setProperty(getProperty("prototype")) instead of
            // treating `prototype.name` as a single property.
            b.setProperty("prototype.\(name)", of: fct, to: val)
        }
        // Allow further modifications after the optimized sequence.
        b.build(n: 10)
        // Construct the object with the `new` keyword. Add a guard because not all chosen functions
        // are valid constructors.
        b.construct(fct, withArgs: b.randomArguments(forCalling: fct), guard: true)
        // Generate arbitrary code that could also use the constructed object.
        b.build(n: 30)
        b.doReturn(b.randomJsVariable())
    }
    let sig = b.type(of: containingFct).signature ?? Signature.forUnknownFunction
    b.callFunction(containingFct, withArgs: b.randomArguments(forCalling: containingFct))
    b.build(n: 10)
}

private func turbofanTierUpCallFuzzer(
    _ name: String, prepareCallee: @escaping (ProgramBuilder, Variable) -> Void
)
    -> ProgramTemplate
{
    return ProgramTemplate(name) { b in
        b.buildPrefix()
        b.build(n: 50)
        // Find a function (or generate a new one) to be called from the optimized function.
        let callee =
            b.randomVariable(ofType: .function())
            ?? b.buildPlainFunction(with: .parameters(n: 2)) { _ in
                b.build(n: 20)
                b.doReturn(b.randomJsVariable())
            }
        prepareCallee(b, callee)
        // Create another function that calls the target function.
        let optimizedFunction = b.buildPlainFunction(with: .parameters(n: 2)) { _ in
            // This should be able to generate interesting things including calls to the target
            // function in all kinds of control flow.
            b.build(n: 30)
            // Also explicitly emit a call to the target function.
            b.callFunction(
                callee, withArgs: b.randomArguments(forCalling: callee))
            b.build(n: 10)
        }
        // Collect feedback and optimize the function.
        // Guard all calls. The path where they throw is still interesting as there are
        // optimizations that affect the unwinding logic which we'd like to get coverage for as well.
        b.v8Native.prepareFunctionForOptimization(optimizedFunction)
        b.callFunction(
            optimizedFunction, withArgs: b.randomArguments(forCalling: optimizedFunction),
            guard: true)
        b.callFunction(
            optimizedFunction, withArgs: b.randomArguments(forCalling: optimizedFunction),
            guard: true)
        b.v8Native.optimizeFunctionOnNextCall(optimizedFunction)
        b.callFunction(
            optimizedFunction, withArgs: b.randomArguments(forCalling: optimizedFunction),
            guard: true)
    }

}

// Mark the callee as "never optimize" so that calling it from the optimized function always
// creates a real call instead of inlining it.
public let TurbofanTierUpNonInlinedCallFuzzer = turbofanTierUpCallFuzzer(
    "TurbofanTierUpNonInlinedCallFuzzer"
) { b, unoptimizedFunction in
    b.v8Native.neverOptimizeFunction(unoptimizedFunction)
}

// Mark the callee as "don't eager inline" and gather feedback on it so that calling it from the
// optimized function either creates a non-inlined call or a non-eagerly inlined call.
public let TurbofanTierUpNotEagerInlinedCallFuzzer = turbofanTierUpCallFuzzer(
    "TurbofanTierUpNotEagerInlinedCallFuzzer"
) { b, notEagerlyInlinedFunction in
    b.v8Native.prepareFunctionForOptimization(notEagerlyInlinedFunction)
    b.v8Native.disableEagerInlining(notEagerlyInlinedFunction)
}

// The probability with which the V8 profiles enable Wasm if the decision is left to the profile.
public let v8WasmProbability = 0.7

// The fixed V8 invocation arguments. `forSandbox` is used by the V8SandboxProfile.
public func v8ProcessArgs(config: ProcessArgsConfig, forSandbox: Bool) -> [String] {
    var args = [
        "--expose-gc",
        "--expose-externalize-string",
        "--omit-quit",
        "--allow-natives-syntax",
        "--fuzzing",
        "--harmony",
        "--experimental-fuzzing",
        "--js-staging",
        "--wasm-staging",
        "--wasm-js-interop",
        "--wasm-fast-api",
        "--expose-fast-api",
        "--wasm-test-streaming",  // WebAssembly.compileStreaming & WebAssembly.instantiateStreaming()
    ]
    if forSandbox {
        args.append("--sandbox-fuzzing")
        // This is so that we get an ASan splat directly in the reproducer file.
        args.append("--disable-in-process-stack-traces")
    }

    return args
}

// The V8 invocation arguments that are chosen randomly with argument randomization, in addition to
// the fixed ones above. `forSandbox` is used by the V8SandboxProfile. As the sandbox fuzzer does
// not crash on regular assertions, most validation flags do not make sense in that configuraiton.
public func v8RandomizedProcessArgs(config: ProcessArgsConfig, forSandbox: Bool) -> [String] {
    var args = [String]()

    func chooseBooleanFlagRandomly(_ flag: String) {
        assert(!flag.starts(with: "--"))
        args.append(probability(0.5) ? "--\(flag)" : "--no-\(flag)")
    }

    // Prioritize fuzzing "future" logic as it is more likely to have bugs but keep some basic
    // coverage for the shipping non-future logic.
    if probability(0.8) {
        args.append("--future")
    }

    //
    // Existing features that should sometimes be disabled.
    //
    if probability(0.1) {
        args.append("--no-turbofan")
        if probability(0.5) {
            args.append("--maglev-as-top-tier")
        }
    } else if probability(0.1) {
        args.append(
            probability(0.5)
                ? "--turbo-instruction-scheduling"
                : "--turbo-stress-instruction-scheduling")
    }

    if probability(0.1) {
        args.append("--no-flush-bytecode")
    }

    if !args.contains("--maglev-as-top-tier") && probability(0.1) {
        args.append("--no-maglev")
    }

    if probability(0.1) {
        args.append("--no-sparkplug")
    }

    if probability(0.1) {
        args.append("--no-short-builtin-calls")
    }

    if probability(0.8) {
        args.append("--jit-fuzzing")
    }

    // Disabling Liftoff enables "direct" coverage for the optimizing compiler, though some
    // features (like speculative inlining) require a combination of Liftoff and Turbofan.
    // Note that this flag only affects WebAssembly.
    if probability(0.5) {
        args.append("--no-liftoff")
        if probability(0.3) && !forSandbox {
            args.append("--wasm-assert-types")
        }
    } else if probability(0.2) {
        args.append("--wasm-sync-tier-up")
    }

    // This greatly helps the fuzzer to decide inlining wasm functions into each other when
    // %WasmTierUpFunction() is used as in most cases the call counts will be way too low to
    // align with V8's current inlining heuristics (which uses absolute call counts as a
    // deciding factor).
    if probability(0.5) {
        args.append("--wasm-inlining-ignore-call-counts")
    }

    // Force compiled Wasm wrappers.
    if probability(0.3) {
        args.append("--no-wasm-generic-wrapper")
    }

    if probability(0.2) {
        args.append("--no-wasm-native-module-cache")
    }

    if probability(0.2) {
        args.append("--wasm-caching-threshold=\(Int.random(in: 1...1000))")
    }

    if probability(0.2) {
        args.append("--wasm-random-rescheduling")
    }

    if probability(0.4) {
        // This flag tells the engine it should assume that partial OOB writes do not write
        // anything on this architecture and trap immediately, which allows using implicit bounds
        // checks for multi-byte Wasm linear memory stores on arm64 (and for arm64, this is
        // otherwise only enabled on MacOS hardware by default).
        args.append("--wasm-partial-oob-writes-are-noops")
    }

    // Disabling batching allows the fuzzer to reach higher JIT tiers faster; sometimes test the
    // production configuration too.
    if probability(0.8) {
        args.append("--no-baseline-batch-compilation")
    }

    // Disabling lazy feedback allocation allows the fuzzer to reach higher JIT tiers faster;
    // sometimes test with the production configuration too.
    if probability(0.8) {
        args.append("--no-lazy-feedback-allocation")
    }

    //
    // Future features that should sometimes be enabled.
    //

    // Enable the shared heap.
    if probability(0.25) {
        args.append("--shared-strings")
    }

    if !args.contains("--no-maglev") {
        if probability(0.1) {
            args.append("--no-maglev-untagged-phis")
        }
        if probability(0.1) {
            args.append("--no-maglev-loop-peeling")
        }
        if probability(0.25) {
            args.append("--maglev-future")
        }
        if probability(0.1) {
            args.append("--maglev-assert")
        }
        if probability(0.05) {
            args.append("--maglev-assert-stack-size")
        }
        if probability(0.2) {
            args.append("--maglev-non-eager-inlining")
            if probability(0.35) {
                args.append("--max-maglev-eager-inlined-bytecode-size=0")
            }
            if probability(0.4) {  // TODO: @tacet decrease this probability to max 0.2
                args.append("--max-maglev-inlined-bytecode-size-small=0")
            }
        }
        if !args.contains("--no-turbofan") && probability(0.1) {
            args.append("--always-osr-from-maglev")
        }
    }

    if !args.contains("--no-turbofan") && probability(0.7) {
        args.append("--turbolev")
        if probability(0.82) {
            args.append("--turbolev-future")
            if probability(0.3) {  // TODO: @tacet change to 0.15
                args.append("--max-inlined-bytecode-size-small=0")
            }
        }
        if probability(0.1) {
            args.append("--maglev-disable-builtin-reducers")
        }
        if probability(0.1) {
            args.append("--no-turbolev-untagged-phis")
        }
        if probability(0.1) {
            args.append("--no-turbolev-truncated-int32-phis")
        }
        if probability(0.1) {
            args.append("--no-turbolev-non-eager-inlining")
        }
        if probability(0.1) {
            args.append("--no-turbolev-non-eager-loop-peeling")
        }
        if probability(0.1) {
            args.append("--no-turbolev-eager-loop-peeling-osr")
        }
        if probability(0.1) {
            let maxInlinedSize = Int.random(in: 0...920)
            args.append("--max-inlined-bytecode-size=\(maxInlinedSize)")
            args.append(
                "--max-inlined-bytecode-size-cumulative=\(maxInlinedSize + Int.random(in: 0...920))"
            )
        }
        if !args.contains("--max-inlined-bytecode-size-small=0") && probability(0.1) {
            args.append("--max-inlined-bytecode-size-small=\(Int.random(in: 0...54))")
        }
        if probability(0.1) {
            args.append(
                "--max-inlined-bytecode-size-small-with-heapnum-in-out=\(Int.random(in: 0...150))")
        }
    }

    // Optimized code coverage is only produced by Maglev and Turbolev (not by TurboFan).
    let maglevEnabled = !args.contains("--no-maglev")
    let turbolevEnabled = args.contains("--turbolev")
    if !forSandbox && (maglevEnabled || turbolevEnabled)
        && probability(config.isWasmEnabled ? 0.1 : 0.2)
    {
        args.append("--fuzzilli-enable-optimized-code-coverage")
    }

    if probability(0.1) {
        args.append("--efficiency-mode")
    }

    if probability(0.1) {
        args.append("--battery-saver-mode")
    }

    if probability(0.1) {
        args.append("--stress-scavenger-conservative-object-pinning-random")
    }

    if probability(0.1) {
        args.append("--precise-object-pinning")
    }

    if probability(0.1) {
        args.append("--scavenger-chaos-mode")
        let threshold = Int.random(in: 0...100)
        args.append("--scavenger-chaos-mode-threshold=\(threshold)")
    }

    if probability(0.1) {
        args.append("--stress-descriptor-array-trimming")
    }

    if probability(0.1) {
        let stackSize = Int.random(in: 54...863)
        args.append("--stack-size=\(stackSize)")
    }

    // Temporarily enable the three flags below with high probability to
    // stress-test JSPI.
    // Lower the probabilities once we have enough coverage.
    if probability(0.5) {
        let stackSwitchingSize = Int.random(in: 1...300)
        args.append("--wasm-stack-switching-stack-size=\(stackSwitchingSize)")
    }
    if probability(0.5) {
        args.append("--wasm-growable-stacks")
    }
    if probability(0.5) {
        args.append("--stress-wasm-stack-switching")
    }

    if config.enableCustomDescriptors {
        chooseBooleanFlagRandomly("wasm-merged-descriptors")
    }

    if probability(0.5) {
        args.append("--proto-assign-seq-lazy-func-opt")
        if probability(0.5) {
            args.append("--proto-assign-seq-opt-count=1")
        }
    }

    if probability(0.5) {
        args.append("--private-field-bytecodes")
    }

    // Choose the bytecode verification level: default (currently none), light or full.
    if probability(0.67) {
        args.append(probability(0.5) ? "--verify-bytecode-light" : "--verify-bytecode-full")
    }

    if probability(0.1) {
        args.append("--disable-loop-stack-checks")
    }

    //
    // Sometimes enable additional verification/stressing logic (which may be fairly expensive).
    //
    if !forSandbox {
        if probability(0.1) {
            args.append("--verify-heap")
        }
        if probability(0.1) {
            args.append("--turbo-verify")
        }
        if probability(0.1) {
            args.append("--turbo-verify-allocation")
        }
        if probability(0.1) {
            args.append("--assert-types")
        }
        if (!args.contains("--no-maglev") || args.contains("--turbolev")) && probability(0.1) {
            // TODO(tacet): update the Turbolev conditions to !args.contains("--no-turbolev") after Turbolev trial
            args.append("--maglev-assert-types")
        }
        if args.contains("--turbolev") && probability(0.2) {
            args.append("--maglev-range-verification")
        }
        if probability(0.2) {
            args.append("--verify-turboshaft")
        }
        if probability(0.2) {
            args.append("--turboshaft-verify-load-elimination")
        }
        if probability(0.1) {
            args.append("--turboshaft-verify-reductions")
        }
        if probability(0.2) {
            args.append("--turboshaft-verify-load-store-taggedness")
        }
        // This stressing is only reasonable for non-sandbox fuzzing, since it might trigger benign
        // CHECKs that could mask actual sandbox violations. The stressing also happens to break
        // some reproducers because of slightly changing memory layouts, hence this "medium"
        // probability.
        if probability(0.5) {
            args.append("--stress-lazy-source-positions")
        }
        // This stressing is usually useful, but also run with the production configuration
        // sometimes too. Similarly to the above, in sandbox fuzzers it'd trigger benign CHECKs
        // hence avoided.
        if probability(0.9) {
            args.append("--stress-lazy")
        }
    }

    if probability(0.1) {
        args.append(
            "--deopt-every-n-times=\(chooseUniform(from: [100, 250, 500, 1000, 2500, 5000, 10000]))"
        )
    }
    if probability(0.1) {
        args.append("--stress-ic")
    } else if probability(0.1) {
        args.append("--no-use-ic")
    }
    if probability(0.1) {
        args.append("--invocation-count-for-feedback-allocation=\(Int.random(in: 0...8))")
    }
    if probability(0.1) {
        args.append("--no-additive-safe-int-feedback")
    }
    if probability(0.1) {
        args.append("--optimize-on-next-call-optimizes-to-maglev")
    }
    if !args.contains("--no-turbofan") && probability(0.2) {
        args.append("--optimize-maglev-optimizes-to-turbofan")
    }
    if !args.contains("--no-turbofan") && !args.contains("--assert-types") {
        if probability(0.25) {
            args.append("--stress-concurrent-inlining")
            if probability(0.2) {
                args.append("--stress-concurrent-inlining-attach-code")
            }
        }
    }

    //
    // A gc-stress session with some fairly expensive flags.
    //
    if probability(0.1) {
        if probability(0.4) {
            args.append("--stress-marking=\(Int.random(in: 1...100))")
        }
        if probability(0.4) {
            args.append("--stress-scavenge=\(Int.random(in: 1...100))")
        }
        if probability(0.5) {
            args.append("--stress-flush-code")
        }
        if probability(0.5) {
            args.append("--wasm-code-gc")
            args.append("--stress-wasm-code-gc")
        }
        if probability(0.5) {
            args.append("--stress-wasm-memory-moving")
        }
        if probability(0.4) {
            args.append(
                chooseUniform(
                    from: [
                        "--gc-interval=\(Int.random(in: 100...10000))",
                        "--random-gc-interval=\(Int.random(in: 1000...10000))",
                    ]))
        }
        if probability(0.4) {
            args.append("--concurrent-recompilation-queue-length=\(Int.random(in: 4...64))")
            args.append("--concurrent-recompilation-delay=\(Int.random(in: 1...500))")
        }
        if probability(0.6) {
            args.append(
                chooseUniform(
                    from: ["--stress-compaction", "--stress-compaction-random"]))
        }
    }

    //
    // More exotic configuration changes.
    //
    if probability(0.05) {
        if probability(0.5) { args.append("--stress-gc-during-compilation") }
        if probability(0.5) { args.append("--lazy-new-space-shrinking") }
        if probability(0.5) { args.append("--stress-wasm-memory-moving") }
        if probability(0.5) { args.append("--stress-background-compile") }

        chooseBooleanFlagRandomly("always-sparkplug")
        chooseBooleanFlagRandomly("always-osr")
        chooseBooleanFlagRandomly("concurrent-osr")
        chooseBooleanFlagRandomly("force-slow-path")
        chooseBooleanFlagRandomly("lazy")
        chooseBooleanFlagRandomly("lazy-eval")

        // Maglev related flags
        chooseBooleanFlagRandomly("maglev-inline-api-calls")
        chooseBooleanFlagRandomly("maglev-inlining")
        chooseBooleanFlagRandomly("maglev-optimistic-peeled-loops")
        chooseBooleanFlagRandomly("maglev-poly-calls")
        chooseBooleanFlagRandomly("maglev-truncation")
        chooseBooleanFlagRandomly("maglev-cse")
        chooseBooleanFlagRandomly("maglev-range-analysis")
        chooseBooleanFlagRandomly("maglev-escape-analysis")

        // Compiler related flags
        chooseBooleanFlagRandomly("turbo-move-optimization")
        chooseBooleanFlagRandomly("turbo-jt")  // jump threading
        chooseBooleanFlagRandomly("turbo-loop-peeling")
        chooseBooleanFlagRandomly("turbo-loop-variable")
        chooseBooleanFlagRandomly("turbo-loop-rotation")
        chooseBooleanFlagRandomly("turbo-cf-optimization")
        chooseBooleanFlagRandomly("turbo-escape")
        chooseBooleanFlagRandomly("turbo-allocation-folding")
        chooseBooleanFlagRandomly("turbo-instruction-scheduling")
        chooseBooleanFlagRandomly("turbo-stress-instruction-scheduling")
        chooseBooleanFlagRandomly("turbo-store-elimination")
        chooseBooleanFlagRandomly("turbo-rewrite-far-jumps")
        chooseBooleanFlagRandomly("turbo-optimize-apply")
        chooseBooleanFlagRandomly("turbo-load-elimination")
        chooseBooleanFlagRandomly("turbo-inlining")
        args.append(
            chooseUniform(from: [
                "--no-enable-sse3", "--no-enable-ssse3", "--no-enable-sse4-1", "--no-enable-sse4-2",
                "--no-enable-avx", "--no-enable-avx2", "--no-enable-sahf", "--no-enable-fma3",
                "--no-enable-bmi1", "--no-enable-bmi2", "--no-enable-lzcnt", "--no-enable-popcnt",
            ]))

        chooseBooleanFlagRandomly("turboshaft-loop-unrolling")
        chooseBooleanFlagRandomly("turboshaft-load-elimination")
        chooseBooleanFlagRandomly("turboshaft-string-concat-escape-analysis")

        // Wasm related flags
        chooseBooleanFlagRandomly("wasm-loop-peeling")
        chooseBooleanFlagRandomly("turboshaft-wasm-load-elimination")
        chooseBooleanFlagRandomly("wasm-loop-unrolling")
        chooseBooleanFlagRandomly("wasm-inlining")
        chooseBooleanFlagRandomly("wasm-opt")
        chooseBooleanFlagRandomly("wasm-deopt")
        chooseBooleanFlagRandomly("wasm-enforce-bounds-checks")
        chooseBooleanFlagRandomly("wasm-math-intrinsics")
        chooseBooleanFlagRandomly("wasm-bulkmem-inlining")
        chooseBooleanFlagRandomly("wasm-lazy-compilation")
    }

    return args
}

// Code generators shared with identical weights across all V8 profiles.
public let commonV8CodeGenerators: [(CodeGenerator, Int)] = [
    (ForceJITCompilationThroughLoopGenerator, 5),
    (ForceTurboFanCompilationGenerator, 15),
    (ForceMaglevCompilationGenerator, 15),
    (CompileBaselineGenerator, 10),
    (ForceOsrGenerator, 10),
    (NeverOptimizeFunctionGenerator, 5),
    (DisableEagerInliningGenerator, 5),
    (DeoptimizeFunctionGenerator, 5),
    (DeoptimizeNowGenerator, 5),
    (SetForceSlowPathGenerator, 5),
    (V8DispatchTableGCIntervalGenerator, 5),
    (V8SimulateNewspaceFullGenerator, 5),
    (V8GcGenerator, 10),
    (V8MajorGcGenerator, 5),
    (V8ScheduleGcInStackCheckGenerator, 5),
    (UndetectableGenerator, 1),
    (ArrayBufferDetachGenerator, 5),
    (V8InterceptorObjectGenerator, 5),
    (V8AccessCheckedObjectGenerator, 5),
    (V8SetAccessPolicyGenerator, 5),
    (WasmStructGenerator, 10),
    (WasmArrayGenerator, 10),
    (HeapNumberGenerator, 5),
    (StringShapeGenerator, 5),
]

// Wasm code generators shared across V8 profiles that enable Wasm fuzzing.
public let v8WasmCodeGenerators: [(CodeGenerator, Int)] = [
    (ForceWasmTurboFanCompilationGenerator, 5),
    (ForceWasmDebuggingGenerator, 5),
    (WasmFlushAndCodeGcGenerator, 5),
]

// Realm code generators shared across V8 profiles that expose the d8 `Realm` builtin.
public let v8RealmCodeGenerators: [(CodeGenerator, Int)] = [
    (RealmEvalGenerator, 5),
    (RealmGlobalGenerator, 5),
    (RealmGenerator, 1),
    (RealmCodeStringGenerator, 1),
]
