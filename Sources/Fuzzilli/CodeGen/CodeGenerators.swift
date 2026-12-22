// Copyright 2020 Google LLC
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
import OrderedCollections

// Generator stubs for disposable and async-disposable object variables.
func disposableObjVariableGeneratorStubs(
    inContext contextRequirement: Context,
    withSymbol symbolProperty: String,
    genDisposableVariable: @escaping (ProgramBuilder, Variable) -> Void
) -> [GeneratorStub] {
    return [
        GeneratorStub(
            "DisposableObjectLiteralBeginGenerator",
            inContext: .single(contextRequirement),
            provides: [.objectLiteral]
        ) { b in
            // Ensure we have the desired symbol below.
            let symbol = b.createSymbolProperty(symbolProperty)
            b.hide(symbol)
            b.runtimeData.push("symbol", symbol)
            b.emit(BeginObjectLiteral())
        },
        GeneratorStub(
            "DisposableObjectLiteralComputedMethodBeginGenerator",
            inContext: .single(.objectLiteral),
            provides: [.javascript, .subroutine, .method]
        ) { b in
            let symbol = b.runtimeData.pop("symbol")
            let parameters = b.randomParameters()
            b.setParameterTypesForNextSubroutine(parameters.parameterTypes)
            b.emit(
                BeginObjectLiteralComputedMethod(
                    parameters: parameters.parameters),
                withInputs: [symbol])
        },
        GeneratorStub(
            "DisposableObjectLiteralComputedMethodEndGenerator",
            inContext: .single([.javascript, .subroutine, .method]),
            provides: [.objectLiteral]
        ) { b in
            b.maybeReturnRandomJsVariable(0.9)
            b.emit(EndObjectLiteralComputedMethod())
        },
        GeneratorStub(
            "DisposableObjectLiteralEndGenerator",
            inContext: .single(.objectLiteral)
        ) { b in
            let disposableVariable = b.emit(EndObjectLiteral()).output
            genDisposableVariable(b, disposableVariable)
        },
    ]
}

// Generator stubs for disposable and async-disposable class variables.
func disposableClassVariableGeneratorStubs(
    inContext contextRequirement: Context,
    withSymbol symbolProperty: String,
    genDisposableVariable: @escaping (ProgramBuilder, Variable) -> Void
) -> [GeneratorStub] {
    return [
        GeneratorStub(
            "DisposableClassDefinitionBeginGenerator",
            inContext: .single(contextRequirement),
            provides: [.classDefinition]
        ) { b in
            // Ensure we have the desired symbol below.
            let symbol = b.createSymbolProperty(symbolProperty)
            b.hide(symbol)
            b.runtimeData.push("symbol", symbol)

            // Possibly pick a superclass.
            // The superclass must be a constructor (or null).
            var superclass: Variable? = nil
            if probability(0.5) && b.hasVisibleJsVariables {
                superclass = b.randomVariable(ofType: .constructor())
            }
            let inputs = superclass != nil ? [superclass!] : []
            let cls = b.emit(
                BeginClassDefinition(
                    hasSuperclass: superclass != nil,
                    isExpression: probability(0.3)),
                withInputs: inputs
            ).output
            b.runtimeData.push("class", cls)
        },
        GeneratorStub(
            "DisposableClassInstanceComputedMethodBeginGenerator",
            inContext: .single(.classDefinition),
            provides: [.javascript, .subroutine, .method, .classMethod]
        ) { b in
            let symbol = b.runtimeData.pop("symbol")
            let parameters = b.randomParameters()
            b.setParameterTypesForNextSubroutine(parameters.parameterTypes)
            b.emit(
                BeginClassComputedMethod(
                    parameters: parameters.parameters,
                    isStatic: false),
                withInputs: [symbol])
        },
        GeneratorStub(
            "DisposableClassInstanceComputedMethodEndGenerator",
            inContext: .single([.javascript, .subroutine, .method, .classMethod]),
            provides: [.classDefinition]
        ) { b in
            b.maybeReturnRandomJsVariable(0.9)
            b.emit(EndClassComputedMethod())
        },
        GeneratorStub(
            "DisposableClassDefinitionEndGenerator",
            inContext: .single(.classDefinition)
        ) { b in
            b.emit(EndClassDefinition())
            let cls = b.runtimeData.pop("class")
            let disposableVariable = b.construct(
                cls, withArgs: b.randomArguments(forCalling: cls))
            genDisposableVariable(b, disposableVariable)
        },
    ]
}

func makeForInOfLoopGenerator(
    prefix: String,
    type: ForInOfLoopType,
    isAsyncIteration: Bool,
    requiresAsyncContext: Bool = false,
    usingType: UsingType = .none,
    body: @escaping (ProgramBuilder, Variable) -> Void
) -> CodeGenerator {
    let generatorName = "\(prefix)Generator"
    let beginStubName = "\(prefix)BeginGenerator"
    let endStubName = "\(prefix)EndGenerator"

    // 'await using' requires an async function context, even inside a standard (non-async) for-of loop.
    let context: GeneratorStub.ContextRequirement =
        (isAsyncIteration || requiresAsyncContext) ? .single(.async) : .single(.javascript)

    let requiredType: ILType
    switch type {
    case .forIn:
        assert(!isAsyncIteration, "async for in is invalid")
        requiredType = .object()
    case .forOf:
        let elementType: ILType =
            switch usingType {
            case .awaitUsing:
                .asyncDisposable
            case .using:
                .disposable
            case .none:
                .jsAnything
            }

        if isAsyncIteration {
            requiredType = .asyncIterable(ofElementType: elementType)
        } else {
            requiredType = .iterable(ofElementType: elementType)
        }
    }

    return CodeGenerator(
        generatorName,
        [
            GeneratorStub(
                beginStubName,
                inContext: context,
                inputs: .preferred(requiredType),
                provides: [.loop, .javascript]
            ) { b, obj in
                body(b, obj)
            },
            GeneratorStub(
                endStubName,
                inContext: .single([.loop, .javascript])
            ) { b in
                b.emit(EndForLoop())
            },
        ]
    )
}

func makeArrayDestructForOfLoopGenerator(
    prefix: String,
    isAsyncIteration: Bool
) -> CodeGenerator {
    return makeForInOfLoopGenerator(
        prefix: prefix, type: .forOf, isAsyncIteration: isAsyncIteration
    ) { b, obj in
        var indices: [Int64] = []
        for idx in 0..<Int64.random(in: 1..<5) {
            withProbability(0.8) { indices.append(idx) }
        }
        if indices.isEmpty { indices = [0] }
        let hasRestElement = probability(0.2)
        let op = ForLoop(
            type: .forOf, isAsync: isAsyncIteration,
            header: .destruct(
                pattern: .array(
                    DestructuringPattern.ArrayPattern(
                        elements: (0...(indices.max() ?? 0)).map { i in
                            let target: DestructuringPattern.Target? =
                                indices.contains(Int64(i)) ? .flatBinding : nil
                            return DestructuringPattern.ArrayElement(target: target)
                        },
                        restTarget: hasRestElement ? .flatBinding : .none))))
        let vars = b.emit(op, withInputs: [obj]).innerOutputs
        if hasRestElement && probability(0.2) {
            b.getProperty("length", of: vars.dropLast().last!)
        }
    }
}

func makeObjectDestructForOfLoopGenerator(
    prefix: String,
    isAsyncIteration: Bool
) -> CodeGenerator {
    return makeForInOfLoopGenerator(
        prefix: prefix, type: .forOf, isAsyncIteration: isAsyncIteration
    ) { b, obj in
        let elementType = b.type(of: obj).iterableElementType ?? .jsAnything
        var properties = Set<String>()
        for _ in 0..<Int.random(in: 1...3) {
            if let prop = elementType.randomProperty(), !properties.contains(prop) {
                properties.insert(prop)
            } else {
                properties.insert(b.randomCustomPropertyName())
            }
        }
        let hasRestElement = probability(0.2)
        let op = ForLoop(
            type: .forOf, isAsync: isAsyncIteration,
            header: .destruct(
                pattern: .object(
                    DestructuringPattern.ObjectPattern(
                        properties: properties.map {
                            DestructuringPattern.ObjectProperty(
                                key: .string($0), target: .flatBinding)
                        },
                        hasRestElement: hasRestElement))))
        b.emit(op, withInputs: [obj])
    }
}

private func makeIteratorGenerator(_ name: String, _ type: ILType) -> CodeGenerator {
    return CodeGenerator(
        name,
        // The input has to be .required to be the correct type, otherwise the "produces"
        // of this code generator would not be correct, and that's a fatalError.
        inputs: .required(type), produces: [.jsIterator]
    ) {
        b, obj in
        let method = chooseUniform(from: ["entries", "keys", "values"])
        b.callMethod(method, on: obj)
    }
}

private func makeIteratorFromIterableGenerator(_ name: String, _ type: ILType) -> CodeGenerator {
    return CodeGenerator(
        name, inputs: .preferred(type), produces: [.jsIterator]
    ) {
        b, obj in
        let iteratorConstructor = b.createNamedVariable(forBuiltin: "Iterator")
        b.hide(iteratorConstructor)
        b.callMethod("from", on: iteratorConstructor, withArgs: [obj])
    }
}

private func selectIterableAndConvertStrings(_ b: ProgramBuilder) -> Variable {
    var iterable = b.randomVariable(ofType: .iterable()) ?? b.createIntArray(with: [1, 2, 3])
    // String literals, like "foo", are typed as .iterable() but plain strings are not okay to pass
    // to Iterator.zip. Convert them to new String("foo"). The type check is relaxed and only
    // catches things which are surely strings.
    if b.type(of: iterable).Is(.string) {
        let stringConstructor = b.createNamedVariable(forBuiltin: "String")
        b.hide(stringConstructor)
        iterable = b.construct(stringConstructor, withArgs: [iterable])
    }
    return iterable
}

private func randomAsyncAndGeneratorFlags() -> (isAsync: Bool, isGenerator: Bool) {
    switch Int.random(in: 0..<20) {
    case 0: return (true, false)  // 5% async
    case 1: return (false, true)  // 5% generator
    case 2: return (true, true)  // 5% async generator
    default: return (false, false)  // 85% default
    }
}

// Code generators.
//
// These insert one or more instructions into a program.
//
// TODO(rherouart): Add CodeGenerators for the new private getter/setter and spread Operations.
public let CodeGenerators: [CodeGenerator] = [
    // Code generators with useInPrefix: true are used to "bootstrap" code generation by creating some initial variables
    // that following code can then operate on.
    //
    // These:
    //  - Must be able to run when there are no visible variables.
    //  - Together should cover all "interesting" types that generated programs should operate on.
    //  - Must only generate values whose types can be inferred statically.
    //  - Should generate |n| different values of the same type, but may generate fewer.
    //  - May be recursive, for example to fill bodies of newly created blocks.
    //
    CodeGenerator("IntegerGenerator", produces: [.integer], useInPrefix: true) { b in
        b.loadInt(b.randomInt())
    },

    CodeGenerator("BigIntGenerator", produces: [.bigint], useInPrefix: true) { b in
        b.loadBigInt(b.randomInt())
    },

    CodeGenerator("FloatGenerator", produces: [.float], useInPrefix: true) { b in
        b.loadFloat(b.randomFloat())
    },

    CodeGenerator("StringGenerator", produces: [.string], useInPrefix: true) { b in
        b.loadString(b.randomString())
    },

    CodeGenerator("ConcatenatedStringGenerator", inputs: .required(.string), produces: [.string]) {
        b, inputString in
        // Emit a dynamically concatenated string, e.g. something like:
        // let select = someVar ? "string a" : "string b";
        // let result = select + "other string";
        let selectLhs = inputString
        let selectRhs = b.randomVariable(ofType: .string)!
        let cond = b.randomJsVariable()
        let select = b.ternary(cond, selectLhs, selectRhs)
        let other = b.randomVariable(ofType: .string)!
        if Bool.random() {
            b.binary(select, other, with: .Add)
        } else {
            b.binary(other, select, with: .Add)
        }
    },

    CodeGenerator("BooleanGenerator", produces: [.boolean], useInPrefix: true) { b in
        // It's probably not too useful to generate multiple boolean values here.
        b.loadBool(Bool.random())
    },

    CodeGenerator("UndefinedGenerator", produces: [.undefined], useInPrefix: true) { b in
        // There is only one 'undefined' value, so don't generate it multiple times.
        b.loadUndefined()
    },

    CodeGenerator("NullGenerator", produces: [.undefined], useInPrefix: true) { b in
        // There is only one 'null' value, so don't generate it multiple times.
        b.loadNull()
    },

    CodeGenerator("ArrayGenerator", produces: [.jsArray], useInPrefix: true) { b in
        // If we can only generate empty arrays, then only create one such array.
        if !b.hasVisibleJsVariables {
            b.createArray(with: [])
        } else {
            let initialValues = (0..<Int.random(in: 1...5)).map({ _ in
                b.randomJsVariable()
            })
            b.createArray(with: initialValues)
        }
    },

    CodeGenerator("IntArrayGenerator", produces: [.jsArray], useInPrefix: true) { b in
        let values = (0..<Int.random(in: 1...10)).map({ _ in b.randomInt() })
        b.createIntArray(with: values)
    },

    CodeGenerator("FloatArrayGenerator", produces: [.jsArray], useInPrefix: true) { b in
        let values = (0..<Int.random(in: 1...10)).map({ _ in b.randomFloat() })
        b.createFloatArray(with: values)
    },

    CodeGenerator("HoleyArrayGenerator", inputs: .one, produces: [.jsArray]) { b, _ in
        let undefined = b.loadUndefined()
        // Hide 'undefined' so it is for sure inlined, allowing the lifter to produce holes [,,].
        // NOTE: undefineds are lifted to holes
        b.hide(undefined)

        var size = Int.random(in: 1...7)
        var elements = [Variable]()

        // Randomly select the type of elements to surround the holes with.
        let getElementOptions: [() -> Variable] = [
            // Holey Smi (in most cases)
            { b.randomVariable(ofType: .integer) ?? b.loadInt(b.randomInt()) },
            // Holey Double
            { b.randomVariable(ofType: .float) ?? b.loadFloat(b.randomFloat()) },
            // Holey Elements
            { b.randomJsVariable() },
        ]
        let getElement = getElementOptions.randomElement()!

        let guaranteeHole = Int.random(in: 0..<size)  // One element is always a hole.
        for i in 0..<size {
            elements.append(
                (probability(0.8) || i == guaranteeHole)
                    ? undefined : getElement())
        }

        let array = b.createArray(with: elements)

        // 50% chance to access a random element, increasing the chance of hole usage.
        if probability(0.5) {
            b.getElement(Int64.random(in: 0..<Int64(size)), of: array)
        }
    },

    CodeGenerator("MapGenerator", produces: [.jsMap]) { b in
        let constructor = b.createNamedVariable(forBuiltin: "Map")
        b.hide(constructor)
        let obj = b.construct(constructor)

        for _ in 0..<Int.random(in: 1...5) {
            let newMap = b.callMethod(
                "set", on: obj, withArgs: [b.randomJsVariable(), b.randomJsVariable()])
            // set() returns the Map itself; hide it so we don't end up with several variables
            // pointing to the same object.
            b.hide(newMap)
        }
    },

    CodeGenerator("SetGenerator", produces: [.jsSet]) { b in
        let constructor = b.createNamedVariable(forBuiltin: "Set")
        b.hide(constructor)
        let obj = b.construct(constructor)

        for value in b.randomJsVariables(n: Int.random(in: 1...5)) {
            let newSet = b.callMethod("add", on: obj, withArgs: [value])
            // add() returns the Set itself; hide it so we don't end up with several variables
            // pointing to the same object.
            b.hide(newSet)
        }
    },

    CodeGenerator("ObjectIntegrityLevelGenerator", inputs: .one) { b, obj in
        let Object = b.createNamedVariable(forBuiltin: "Object")
        b.hide(Object)

        let transitionMethod = chooseUniform(from: ["seal", "freeze", "preventExtensions"])
        b.callMethod(transitionMethod, on: Object, withArgs: [obj])
    },

    CodeGenerator("BuiltinObjectInstanceGenerator", produces: [.object()], useInPrefix: true) {
        b in
        let builtin = chooseUniform(from: [
            "Array", "Map", "WeakMap", "Set", "WeakSet", "Date",
        ])
        let constructor = b.createNamedVariable(forBuiltin: builtin)
        if builtin == "Array" {
            let size = b.loadInt(b.randomSize(upTo: 0x1000))
            b.construct(constructor, withArgs: [size])
        } else {
            // TODO could add arguments here if possible. Until then, just generate a single value.
            b.construct(constructor)
        }
    },

    CodeGenerator("BuiltinObjectPrototypeCallGenerator") { b in
        // TODO: It would be nice to type more prototypes and extend this list.
        let builtinName = chooseUniform(from: [
            "Promise", "Date", "Array", "ArrayBuffer", "SharedArrayBuffer", "String",
        ])
        let builtin = b.createNamedVariable(forBuiltin: builtinName)
        let prototype = b.getProperty("prototype", of: builtin)
        let prototypeType = b.type(of: prototype)
        let choiceCount = prototypeType.numProperties + prototypeType.numMethods
        guard choiceCount != 0 else {
            fatalError(
                "\(builtinName).prototype has no known properties or methods (type: \(prototypeType))"
            )
        }
        let useProperty = Int.random(in: 0..<choiceCount) < prototypeType.numProperties
        let fctName = (useProperty ? prototypeType.properties : prototypeType.methods)
            .randomElement()!
        let fct = b.getProperty(fctName, of: prototype)
        let fctType = b.type(of: fct)
        let (arguments, matches) = b.randomArguments(forCallingGuardableFunction: fct)
        let desiredReceiverType = fctType.receiver ?? prototypeType
        let receiver = b.randomVariable(forUseAs: desiredReceiverType)
        let needGuard =
            (!fctType.Is(.function()) && !fctType.Is(.unboundFunction()))
            || fctType.receiver == nil || !b.type(of: receiver).Is(fctType.receiver!) || !matches
        if Bool.random() {
            b.callMethod("call", on: fct, withArgs: [receiver] + arguments, guard: needGuard)
        } else {
            b.callMethod(
                "apply", on: fct, withArgs: [receiver, b.createArray(with: arguments)],
                guard: needGuard)
        }
    },

    CodeGenerator("BuiltinTemporalGenerator") { b in
        let _ = chooseUniform(from: [
            b.constructTemporalInstant, b.constructTemporalDuration,
            b.constructTemporalTime, b.constructTemporalYearMonth, b.constructTemporalMonthDay,
            b.constructTemporalDate, b.constructTemporalDateTime, b.constructTemporalZonedDateTime,
        ])()
    },
    CodeGenerator("TypedArrayGenerator", produces: [.object()], useInPrefix: true) { b in
        let size = b.loadInt(b.randomSize(upTo: 0x1000))
        let constructor = b.createNamedVariable(
            forBuiltin: chooseUniform(
                from: JavaScriptEnvironment.typedArrayConstructors
            )
        )
        b.construct(constructor, withArgs: [size])
    },

    CodeGenerator(
        "TypedArrayFromBufferGenerator",
        inContext: .single(.javascript),
        inputs: .required(.jsArrayBuffer | .jsSharedArrayBuffer)
    ) { b, buffer in
        let constructor = b.createNamedVariable(
            forBuiltin: chooseUniform(
                from: JavaScriptEnvironment.typedArrayConstructors
            )
        )
        b.construct(constructor, withArgs: [buffer])
        // TODO(tacet): add Fixed length view. withArgs: [buffer, offset, length]
    },

    CodeGenerator(
        "DataViewFromBufferGenerator",
        inContext: .single(.javascript),
        inputs: .required(.jsArrayBuffer | .jsSharedArrayBuffer),
        produces: [.jsDataView]
    ) { b, buffer in
        let constructor = b.createNamedVariable(forBuiltin: "DataView")
        b.construct(constructor, withArgs: [buffer])
        // TODO(tacet): add Fixed length view. withArgs: [buffer, offset, length]
    },

    CodeGenerator(
        "TypedArrayLastIndexGenerator",
        inContext: .single(.javascript),
        inputs: .required(.object(withProperties: ["buffer", "length"]))
    ) { b, view in
        let len = b.getProperty("length", of: view)
        let index = b.binary(len, b.loadInt(1), with: .Sub)
        b.getComputedProperty(index, of: view)
    },

    CodeGenerator("BuiltinIntlGenerator") { b in
        let _ = chooseUniform(from: [
            b.constructIntlDateTimeFormat,
            b.constructIntlCollator,
            b.constructIntlListFormat,
            b.constructIntlLocale,
            b.constructIntlNumberFormat,
            b.constructIntlPluralRules,
            b.constructIntlRelativeTimeFormat,
            b.constructIntlSegmenter,
            b.constructIntlDisplayNames,
            b.fuzzIntlDisplayNamesOf,
        ])()
    },

    CodeGenerator("HexGenerator") { b in
        let hexValues = [
            "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e", "f", "A",
            "B", "C", "D", "E", "F",
        ]

        let uint8ArrayBuiltin = b.createNamedVariable(forBuiltin: "Uint8Array")

        withEqualProbability(
            {
                // Generate Uint8Array construction from hex string.
                var s = ""
                for _ in 0..<Int.random(in: 1...40) {
                    s += chooseUniform(from: hexValues)
                    s += chooseUniform(from: hexValues)
                }
                let hex = b.loadString(s)

                if probability(0.5) {
                    b.callMethod("fromHex", on: uint8ArrayBuiltin, withArgs: [hex])
                } else {
                    let target = b.construct(
                        uint8ArrayBuiltin, withArgs: [b.loadInt(Int64.random(in: 0...0x100))])
                    b.callMethod("setFromHex", on: target, withArgs: [hex])
                }
            },
            {
                // Generate hex String construction from Uint8Array.
                let values = (0..<Int.random(in: 1...20)).map { _ in
                    b.loadInt(Int64.random(in: 0...0xFF))
                }
                let bytes = b.callMethod("of", on: uint8ArrayBuiltin, withArgs: values)
                b.callMethod("toHex", on: bytes, withArgs: [])
            }
        )
    },

    CodeGenerator("Base64Generator") { b in
        let base64Alphabet = [
            "A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L", "M", "N", "O", "P", "Q",
            "R", "S", "T", "U", "V", "W", "X", "Y", "Z", "a", "b", "c", "d", "e", "f", "g", "h",
            "i", "j", "k", "l", "m", "n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "y",
            "z", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "+", "/",
        ]
        let base64URLAlphabet = [
            "A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L", "M", "N", "O", "P", "Q",
            "R", "S", "T", "U", "V", "W", "X", "Y", "Z", "a", "b", "c", "d", "e", "f", "g", "h",
            "i", "j", "k", "l", "m", "n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "y",
            "z", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "-", "_",
        ]

        let uint8ArrayBuiltin = b.createNamedVariable(forBuiltin: "Uint8Array")

        withEqualProbability(
            {
                var options = OrderedDictionary<String, Variable>()
                let alphabet = chooseUniform(from: [base64Alphabet, base64URLAlphabet])

                options["alphabet"] = b.loadString(
                    (alphabet == base64Alphabet) ? "base64" : "base64url")
                options["lastChunkHandling"] = b.loadString(
                    chooseUniform(
                        from: ["loose", "strict", "stop-before-partial"]
                    )
                )

                var s = ""
                for _ in 0..<Int.random(in: 1...32) * 4 {
                    s += chooseUniform(from: alphabet)
                }

                // Extend by 0, 1, or 2 bytes.
                switch Int.random(in: 0...3) {
                case 1:
                    s += base64Alphabet[Int.random(in: 0...63)]
                    s += base64Alphabet[Int.random(in: 0...63) & 0x30]
                    s += "=="
                    break

                case 2:
                    s += base64Alphabet[Int.random(in: 0...63)]
                    s += base64Alphabet[Int.random(in: 0...63)]
                    s += base64Alphabet[Int.random(in: 0...63) & 0x3C]
                    s += "="
                    break

                default:
                    break
                }

                let base64 = b.loadString(s)

                let optionsObject = b.createObject(with: options)
                if probability(0.5) {
                    b.callMethod(
                        "fromBase64", on: uint8ArrayBuiltin, withArgs: [base64, optionsObject])
                } else {
                    let target = b.construct(
                        uint8ArrayBuiltin, withArgs: [b.loadInt(Int64.random(in: 0...0x100))])
                    b.callMethod("setFromBase64", on: target, withArgs: [base64, optionsObject])
                }
            },
            {
                let values = (0..<Int.random(in: 1...64)).map { _ in
                    b.loadInt(Int64.random(in: 0...0xFF))
                }
                let bytes = b.callMethod("of", on: uint8ArrayBuiltin, withArgs: values)
                b.callMethod("toBase64", on: bytes, withArgs: [])
            }
        )
    },

    CodeGenerator("RegExpGenerator", produces: [.jsRegExp], useInPrefix: true) { b in
        let (regexpPattern, flags) = b.randomRegExpPatternAndFlags()
        b.loadRegExp(regexpPattern, flags)
    },

    // TODO(cffsmith): If we had a way to pass variables to elements of a list of CodeGenerators, we could pass the `o` and the `f` variables.
    // We can pass the `f` variable right now with the `b.lastFunctionVariable` but we cannot pass `o`.
    CodeGenerator("ObjectBuilderFunctionGenerator") {
        b in
        var objType = ILType.object()
        let f = b.buildPlainFunction(with: b.randomParameters()) { args in
            if !b.hasVisibleJsVariables {
                // Just create some random number- or string values for the object to use.
                for _ in 0..<3 {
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
            }

            let o = b.buildObjectLiteral { obj in
                b.buildRecursive(n: Int.random(in: 0...10))
            }

            objType = b.type(of: o)

            b.doReturn(o)
        }

        assert(b.type(of: f).signature != nil)
        assert(b.type(of: f).signature!.outputType.Is(objType))

        for _ in 0..<Int.random(in: 5...10) {
            b.callFunction(f, withArgs: b.randomArguments(forCalling: f))
        }
    },

    CodeGenerator("ObjectConstructorGenerator", produces: [.constructor()], useInPrefix: true) {
        b in
        let maxProperties = 3
        assert(b.fuzzer.environment.customProperties.count >= maxProperties)
        let properties = Array(
            b.fuzzer.environment.customProperties.shuffled().prefix(
                Int.random(in: 1...maxProperties)))

        // Define a constructor function...
        let (randomParameters, defaultValues) = b.randomParameters()
            .withRandomDefaultParameters(
                probability: 0.1,
                randomVariable: { b.randomJsVariable() })
        let c = b.buildConstructor(with: randomParameters, defaultValues: defaultValues) { args in
            let this = args[0]

            // We don't want |this| to be used as property value, so hide it.
            b.hide(this)

            // Add a few random properties to the |this| object.
            for property in properties {
                let value =
                    b.hasVisibleJsVariables
                    ? b.randomJsVariable() : b.loadInt(b.randomInt())
                b.setProperty(property, of: this, to: value)
            }
        }

        assert(b.type(of: c).signature != nil)
        assert(
            b.type(of: c).signature!.outputType.Is(
                .object(withProperties: properties)))

        // and create a few instances with it.
        for _ in 0..<Int.random(in: 1...4) {
            b.construct(c, withArgs: b.randomArguments(forCalling: c))
        }
    },

    CodeGenerator(
        "ClassDefinitionGenerator",
        [
            GeneratorStub(
                "ClassDefinitionBeginGenerator",
                produces: [.constructor()],
                provides: [.classDefinition]
            ) { b in
                // Possibly pick a superclass.
                // The superclass must be a constructor (or null).
                var superclass: Variable? = nil
                if probability(0.4) && b.hasVisibleJsVariables {
                    superclass = b.randomVariable(ofType: .constructor())
                } else if probability(0.2) {
                    superclass = b.buildPlainFunction(with: .parameters(n: 1)) {
                        args in
                        b.doReturn(b.randomJsVariable())
                    }
                }
                let inputs = superclass != nil ? [superclass!] : []
                let cls = b.emit(
                    BeginClassDefinition(
                        hasSuperclass: superclass != nil,
                        isExpression: probability(0.3)),
                    withInputs: inputs
                ).output
                b.runtimeData.push("class", cls)
            },
            GeneratorStub(
                "ClassDefinitionEndGenerator",
                inContext: .single(.classDefinition)
            ) { b in
                b.emit(EndClassDefinition())

                // Construct a few instances of the class.
                let cls = b.runtimeData.pop("class")
                for _ in 0..<Int.random(in: 0...4) {
                    b.construct(cls, withArgs: b.randomArguments(forCalling: cls))
                }
            },
        ]
    ),

    CodeGenerator("TrivialFunctionGenerator", produces: [.function()], useInPrefix: true) { b in
        // Generating more than one function has a fairly high probability of generating
        // essentially identical functions, so we just generate one.
        let maybeReturnValue =
            b.hasVisibleJsVariables ? b.randomJsVariable() : nil
        b.buildPlainFunction(with: .parameters(n: 0)) { _ in
            if let returnValue = maybeReturnValue {
                b.doReturn(returnValue)
            }
        }
    },

    CodeGenerator("TimeZoneIdGenerator") { b in
        if Bool.random() {
            b.randomTimeZone()
        } else {
            b.randomUTCOffset(mayHaveSeconds: true)
        }
    },

    //
    // "Regular" Code Generators.
    //
    // These are used to generate all sorts of code constructs, from simple values to
    // complex control-flow. They can also perform recursive code generation, for
    // example to generate code to fill the bodies of generated blocks. Further, these
    // generators may fail and produce no code at all.
    //
    // Regular code generators can assume that there are visible variables that can
    // be used as inputs, and they can request to receive input variables of particular
    // types. These input types should be chosen in a way that leads to the generation
    // of "meaningful" code, but the generators should still be able to produce correct
    // code (i.e. code that doesn't result in a runtime exception) if they receive
    // input values of different types.
    // For example, when generating a property load, the input type should be .object()
    // (so that the property load is meaningful), but if the input type may be null or
    // undefined, the property load should be guarded (i.e. use `?.` instead of `.`) to
    // avoid raising an exception at runtime.
    //

    CodeGenerator("ThisGenerator") { b in
        b.loadThis()
    },

    CodeGenerator("ArgumentsAccessGenerator", inContext: .single(.subroutine)) { b in
        b.loadArguments()
    },

    CodeGenerator(
        "FunctionWithArgumentsAccessGenerator",
        [
            GeneratorStub(
                "FunctionWithArgumentsAccessBeginGenerator",
                provides: [.subroutine, .javascript]
            ) { b in
                let randomParameters = probability(0.5) ? .parameters(n: 0) : b.randomParameters()
                b.setParameterTypesForNextSubroutine(
                    randomParameters.parameterTypes)
                let f = b.emit(
                    BeginPlainFunction(parameters: randomParameters.parameters, functionName: nil)
                ).output
                b.runtimeData.push("functionArgsAccess", f)
                b.loadArguments()
            },
            GeneratorStub(
                "FunctionWithArgumentsAccessEndGenerator",
                inContext: .single([.javascript, .subroutine])
            ) { b in
                // Ideally we would like to return the arguments Variable from above here.
                b.doReturn(b.randomJsVariable())
                b.emit(EndPlainFunction())
                let f = b.runtimeData.pop("functionArgsAccess")
                let args = b.randomJsVariables(n: Int.random(in: 0...5))
                b.callFunction(f, withArgs: args)
            },
        ]),

    CodeGenerator(
        "DisposableObjVariableGenerator",
        disposableObjVariableGeneratorStubs(
            inContext: .subroutine,
            withSymbol: "dispose"
        ) { b, variable in
            b.loadDisposableVariable(variable)
        }),

    CodeGenerator(
        "AsyncDisposableObjVariableGenerator",
        disposableObjVariableGeneratorStubs(
            inContext: .async,
            withSymbol: "asyncDispose"
        ) { b, variable in
            b.loadAsyncDisposableVariable(variable)
        }),

    CodeGenerator(
        "DisposableClassVariableGenerator",
        disposableClassVariableGeneratorStubs(
            inContext: .subroutine,
            withSymbol: "dispose"
        ) { b, variable in
            b.loadDisposableVariable(variable)
        }),

    CodeGenerator(
        "AsyncDisposableClassVariableGenerator",
        disposableClassVariableGeneratorStubs(
            inContext: .async,
            withSymbol: "asyncDispose"
        ) { b, variable in
            b.loadAsyncDisposableVariable(variable)
        }),

    CodeGenerator(
        "ObjectLiteralGenerator",
        [
            GeneratorStub(
                "ObjectLiteralBeginGenerator", provides: [.objectLiteral]
            ) { b in
                b.emit(BeginObjectLiteral())
            },
            GeneratorStub(
                "ObjectLiteralEndGenerator", inContext: .single(.objectLiteral)
            ) { b in
                b.emit(EndObjectLiteral())
            },
        ]),

    CodeGenerator("ObjectLiteralPropertyGenerator", inContext: .single(.objectLiteral)) {
        b in

        // Try to find a property that hasn't already been added to this literal.
        let propertyName = b.generateString(
            b.randomCustomPropertyName,
            notIn: b.currentObjectLiteral.properties)
        b.currentObjectLiteral.addProperty(
            propertyName, as: b.randomJsVariable())
    },

    CodeGenerator(
        "ObjectLiteralElementGenerator", inContext: .single(.objectLiteral), inputs: .one
    ) { b, value in
        // Select an element that hasn't already been added to this literal.
        var index = b.randomIndex()
        while b.currentObjectLiteral.elements.contains(index) {
            // We allow integer overflows here since we could get Int64.max as index, and its not clear what should happen instead in that case.
            index &+= 1
        }

        b.currentObjectLiteral.addElement(index, as: value)
    },

    CodeGenerator(
        "ObjectLiteralComputedPropertyGenerator", inContext: .single(.objectLiteral),
        inputs: .one
    ) { b, value in
        // Try to find a computed property that hasn't already been added to this literal.
        let propertyName = b.randomJsVariable(
            notIn: b.currentObjectLiteral.computedProperties)
        b.currentObjectLiteral.addComputedProperty(propertyName, as: value)
    },

    CodeGenerator(
        "ObjectLiteralCopyPropertiesGenerator", inContext: .single(.objectLiteral),
        inputs: .preferred(.object())
    ) { b, object in
        b.currentObjectLiteral.copyProperties(from: object)
    },

    CodeGenerator("ObjectLiteralPrototypeGenerator", inContext: .single(.objectLiteral)) { b in
        // There should only be one __proto__ field in an object literal.
        guard !b.currentObjectLiteral.hasPrototype else { return }

        let proto = b.randomVariable(forUseAs: .object())
        b.currentObjectLiteral.setPrototype(to: proto)
    },

    CodeGenerator(
        "ObjectLiteralMethodGenerator",
        [
            GeneratorStub(
                "ObjectLiteralMethodBeginGenerator", inContext: .single(.objectLiteral),
                provides: [.javascript, .subroutine, .method]
            ) { b in
                // Try to find a method that hasn't already been added to this literal.
                let methodName = b.generateString(
                    b.randomCustomMethodName,
                    notIn: b.currentObjectLiteral.methods)

                let (randomParameters, defaultValues) = b.randomParameters()
                    .withRandomDefaultParameters(
                        probability: 0.1,
                        randomVariable: { b.randomJsVariable() })
                b.setParameterTypesForNextSubroutine(
                    randomParameters.parameterTypes)
                let (isAsync, isGenerator) = randomAsyncAndGeneratorFlags()
                b.emit(
                    BeginObjectLiteralMethod(
                        methodName: methodName,
                        parameters: randomParameters.parameters,
                        isGenerator: isGenerator,
                        isAsync: isAsync),
                    withInputs: defaultValues)
            },
            GeneratorStub(
                "ObjectLiteralMethodEndGenerator",
                inContext: .single([.javascript, .subroutine, .method])
            ) { b in
                b.emit(EndObjectLiteralMethod())
            },
        ]),

    CodeGenerator(
        "ObjectLiteralComputedMethodGenerator",
        [
            GeneratorStub(
                "ObjectLiteralComputedMethodBeginGenerator",
                inContext: .single(.objectLiteral),
                provides: [.javascript, .subroutine, .method]
            ) { b in
                // Try to find a computed method name that hasn't already been added to this literal.
                let methodName = b.randomJsVariable(
                    notIn: b.currentObjectLiteral.computedMethods)
                let (parameters, defaultValues) = b.randomParameters()
                    .withRandomDefaultParameters(
                        probability: 0.1,
                        randomVariable: { b.randomJsVariable() })
                b.setParameterTypesForNextSubroutine(parameters.parameterTypes)
                let (isAsync, isGenerator) = randomAsyncAndGeneratorFlags()
                b.emit(
                    BeginObjectLiteralComputedMethod(
                        parameters: parameters.parameters,
                        isGenerator: isGenerator,
                        isAsync: isAsync),
                    withInputs: [methodName] + defaultValues)
            },
            GeneratorStub(
                "ObjectLiteralComputedMethodEndGenerator",
                inContext: .single([.javascript, .subroutine, .method]),
                inputs: .one
            ) { b, inp in
                b.doReturn(inp)
                b.emit(EndObjectLiteralComputedMethod())
            },
        ]),

    CodeGenerator(
        "ObjectLiteralGetterGenerator",
        [
            GeneratorStub(
                "ObjectLiteralGetterBeginGenerator",
                inContext: .single(.objectLiteral),
                provides: [.javascript, .subroutine, .method]
            ) { b in
                // Try to find a property that hasn't already been added and for which a getter has not yet been installed.
                let propertyName = b.generateString(
                    b.randomCustomPropertyName,
                    notIn: b.currentObjectLiteral.properties + b.currentObjectLiteral.getters)
                b.emit(BeginObjectLiteralGetter(propertyName: propertyName))
            },
            GeneratorStub(
                "ObjectLiteralGetterEndGenerator",
                inContext: .single([.javascript, .subroutine, .method]),
                inputs: .one
            ) { b, inp in
                b.doReturn(inp)
                b.emit(EndObjectLiteralGetter())
            },
        ]),

    CodeGenerator(
        "ObjectLiteralSetterGenerator",
        [
            GeneratorStub(
                "ObjectLiteralSetterBeginGenerator",
                inContext: .single(.objectLiteral),
                provides: [.javascript, .subroutine, .method]
            ) { b in
                // Try to find a property that hasn't already been added and for which a setter has not yet been installed.
                let propertyName = b.generateString(
                    b.randomCustomPropertyName,
                    notIn: b.currentObjectLiteral.properties + b.currentObjectLiteral.setters)
                b.emit(BeginObjectLiteralSetter(propertyName: propertyName))
            },
            GeneratorStub(
                "ObjectLiteralSetterEndGenerator",
                inContext: .single([.javascript, .subroutine, .method])
            ) { b in
                b.emit(EndObjectLiteralSetter())
            },
        ]),

    CodeGenerator(
        "ObjectLiteralComputedGetterGenerator",
        [
            GeneratorStub(
                "ObjectLiteralComputedGetterBeginGenerator",
                inContext: .single(.objectLiteral),
                provides: [.javascript, .subroutine, .method]
            ) { b in
                let propertyName = b.randomJsVariable(notIn: b.currentObjectLiteral.computedGetters)
                b.emit(BeginObjectLiteralComputedGetter(), withInputs: [propertyName])
            },
            GeneratorStub(
                "ObjectLiteralComputedGetterEndGenerator",
                inContext: .single([.javascript, .subroutine, .method]),
                inputs: .one
            ) { b, inp in
                b.doReturn(inp)
                b.emit(EndObjectLiteralComputedGetter())
            },
        ]),

    CodeGenerator(
        "ObjectLiteralComputedSetterGenerator",
        [
            GeneratorStub(
                "ObjectLiteralComputedSetterBeginGenerator",
                inContext: .single(.objectLiteral),
                provides: [.javascript, .subroutine, .method]
            ) { b in
                let propertyName = b.randomJsVariable(notIn: b.currentObjectLiteral.computedSetters)
                b.emit(BeginObjectLiteralComputedSetter(), withInputs: [propertyName])
            },
            GeneratorStub(
                "ObjectLiteralComputedSetterEndGenerator",
                inContext: .single([.javascript, .subroutine, .method])
            ) { b in
                b.emit(EndObjectLiteralComputedSetter())
            },
        ]),

    CodeGenerator(
        "ClassConstructorGenerator",
        [
            GeneratorStub(
                "ClassConstructorBeginGenerator",
                inContext: .single(.classDefinition),
                provides: []
            ) { b in

                guard !b.currentClassDefinition.hasConstructor else {
                    // There must only be one constructor
                    // If we bail here, we are *not* in .javaScript context so we cannot provide it here for other chains.
                    return
                }

                let (randomParameters, defaultValues) = b.randomParameters()
                    .withRandomDefaultParameters(
                        probability: 0.1,
                        randomVariable: { b.randomJsVariable() })

                b.setParameterTypesForNextSubroutine(
                    randomParameters.parameterTypes)

                let args = b.emit(
                    BeginClassConstructor(
                        parameters: randomParameters.parameters),
                    withInputs: defaultValues
                ).innerOutputs

                if randomParameters.parameters.hasRestParameter && probability(0.2) {
                    b.getProperty("length", of: args.last!)
                }

                let this = args.first!
                // Derived classes must call `super()` before accessing this, but non-derived classes must not call `super()`.
                if b.currentClassDefinition.isDerivedClass {
                    b.hide(this)  // We need to hide |this| so it isn't used as argument for `super()`
                    let signature =
                        b.currentSuperConstructorType().signature
                        ?? Signature.forUnknownFunction
                    let args = b.randomArguments(
                        forCallingFunctionWithSignature: signature)
                    b.callSuperConstructor(withArgs: args)
                    b.unhide(this)
                }
            },
            GeneratorStub(
                "ClassConstructorEndGenerator",
                // This can run in either context and will do different things
                // depending on if the previous generator succeeded.
                inContext: .either([.javascript, .classDefinition])
            ) { b in
                if b.context.contains(.javascript) {
                    b.emit(EndClassConstructor())
                }
            },
        ]),

    CodeGenerator("ClassInstancePropertyGenerator", inContext: .single(.classDefinition)) { b in
        // Try to find a property that hasn't already been added to this literal.
        let propertyName = b.generateString(
            b.randomCustomPropertyName,
            notIn: b.currentClassDefinition.instanceProperties)

        var value: Variable? = probability(0.5) ? b.randomJsVariable() : nil
        b.currentClassDefinition.addInstanceProperty(propertyName, value: value)
    },

    CodeGenerator("ClassInstanceElementGenerator", inContext: .single(.classDefinition)) { b in
        // Select an element that hasn't already been added to this literal.
        var index = b.randomIndex()
        while b.currentClassDefinition.instanceElements.contains(index) {
            // We allow integer overflows here since we could get Int64.max as index, and its not clear what should happen instead in that case.
            index &+= 1
        }

        let value = probability(0.5) ? b.randomJsVariable() : nil
        b.currentClassDefinition.addInstanceElement(index, value: value)
    },

    CodeGenerator(
        "ClassInstanceComputedPropertyGenerator", inContext: .single(.classDefinition)
    ) { b in
        // Try to find a computed property that hasn't already been added to this literal.
        let propertyName = b.randomJsVariable(
            notIn: b.currentClassDefinition.instanceComputedProperties)
        let value = probability(0.5) ? b.randomJsVariable() : nil
        b.currentClassDefinition.addInstanceComputedProperty(
            propertyName, value: value)
    },

    CodeGenerator(
        "ClassInstanceMethodGenerator",
        [
            GeneratorStub(
                "ClassInstanceMethodBeginGenerator",
                inContext: .single(.classDefinition),
                provides: [.javascript, .subroutine, .method, .classMethod]
            ) { b in
                // Try to find a method that hasn't already been added to this class.
                let methodName = b.generateString(
                    b.randomCustomMethodName,
                    notIn: b.currentClassDefinition.instanceMethods)

                let (parameters, defaultValues) = b.randomParameters()
                    .withRandomDefaultParameters(
                        probability: 0.1,
                        randomVariable: { b.randomJsVariable() })
                b.setParameterTypesForNextSubroutine(parameters.parameterTypes)
                let (isAsync, isGenerator) = randomAsyncAndGeneratorFlags()
                b.emit(
                    BeginClassMethod(
                        methodName: methodName,
                        parameters: parameters.parameters,
                        isStatic: false,
                        isGenerator: isGenerator,
                        isAsync: isAsync),
                    withInputs: defaultValues)
            },
            GeneratorStub(
                "ClassInstanceMethodEndGenerator",
                inContext: .single([.javascript, .subroutine, .method, .classMethod])
            ) { b in
                b.maybeReturnRandomJsVariable(0.9)
                b.emit(EndClassMethod())
            },
        ]),

    CodeGenerator(
        "ClassInstanceComputedMethodGenerator",
        [
            GeneratorStub(
                "ClassInstanceComputedMethodBeginGenerator",
                inContext: .single(.classDefinition),
                provides: [.javascript, .subroutine, .method, .classMethod]
            ) { b in
                // Try to find a method that hasn't already been added to this class.
                let methodName = b.randomJsVariable(
                    notIn: b.currentClassDefinition.instanceComputedMethods)
                let (parameters, defaultValues) = b.randomParameters()
                    .withRandomDefaultParameters(
                        probability: 0.1,
                        randomVariable: { b.randomJsVariable() })
                b.setParameterTypesForNextSubroutine(parameters.parameterTypes)
                let (isAsync, isGenerator) = randomAsyncAndGeneratorFlags()
                b.emit(
                    BeginClassComputedMethod(
                        parameters: parameters.parameters,
                        isStatic: false,
                        isGenerator: isGenerator,
                        isAsync: isAsync),
                    withInputs: [methodName] + defaultValues)
            },
            GeneratorStub(
                "ClassInstanceComputedMethodEndGenerator",
                inContext: .single([.javascript, .subroutine, .method, .classMethod])
            ) { b in
                b.maybeReturnRandomJsVariable(0.9)
                b.emit(EndClassComputedMethod())
            },
        ]),

    CodeGenerator(
        "ClassInstanceGetterGenerator",
        [
            GeneratorStub(
                "ClassInstanceGetterBeginGenerator",
                inContext: .single(.classDefinition),
                provides: [.javascript, .subroutine, .method, .classMethod]
            ) { b in
                // Try to find a property that hasn't already been added and for which a getter has not yet been installed.
                let propertyName = b.generateString(
                    b.randomCustomPropertyName,
                    notIn: b.currentClassDefinition.instanceProperties
                        + b.currentClassDefinition.instanceGetters)
                b.emit(BeginClassGetter(propertyName: propertyName, isStatic: false))
            },
            GeneratorStub(
                "ClassInstanceGetterEndGenerator",
                inContext: .single([.javascript, .subroutine, .method, .classMethod])
            ) { b in
                b.doReturn(b.randomJsVariable())
                b.emit(EndClassGetter())
            },
        ]),

    CodeGenerator(
        "ClassInstanceSetterGenerator",
        [
            GeneratorStub(
                "ClassInstanceSetterBeginGenerator",
                inContext: .single(.classDefinition),
                provides: [.javascript, .subroutine, .method, .classMethod]
            ) { b in
                // Try to find a property that hasn't already been added and for which a setter has not yet been installed.
                let propertyName = b.generateString(
                    b.randomCustomPropertyName,
                    notIn: b.currentClassDefinition.instanceProperties
                        + b.currentClassDefinition.instanceSetters)
                b.emit(BeginClassSetter(propertyName: propertyName, isStatic: false))
            },
            GeneratorStub(
                "ClassInstanceSetterEndGenerator",
                inContext: .single([.javascript, .method, .subroutine, .classMethod])
            ) { b in
                b.emit(EndClassSetter())
            },

        ]),

    CodeGenerator("ClassStaticPropertyGenerator", inContext: .single(.classDefinition)) {
        b in
        // Try to find a property that hasn't already been added to this literal.
        let propertyName = b.generateString(
            b.randomCustomPropertyName,
            notIn: b.currentClassDefinition.staticProperties)

        var value: Variable? = probability(0.5) ? b.randomJsVariable() : nil
        b.currentClassDefinition.addStaticProperty(propertyName, value: value)
    },

    CodeGenerator("ClassStaticElementGenerator", inContext: .single(.classDefinition)) {
        b in
        // Select an element that hasn't already been added to this literal.
        var index = b.randomIndex()
        while b.currentClassDefinition.staticElements.contains(index) {
            // We allow integer overflows here since we could get Int64.max as index, and its not clear what should happen instead in that case.
            index &+= 1
        }

        let value = probability(0.5) ? b.randomJsVariable() : nil
        b.currentClassDefinition.addStaticElement(index, value: value)
    },

    CodeGenerator(
        "ClassStaticComputedPropertyGenerator", inContext: .single(.classDefinition)
    ) { b in
        // Try to find a computed property that hasn't already been added to this literal.
        let propertyName = b.randomJsVariable(
            notIn: b.currentClassDefinition.staticComputedProperties)
        let value = probability(0.5) ? b.randomJsVariable() : nil
        b.currentClassDefinition.addStaticComputedProperty(
            propertyName, value: value)
    },

    CodeGenerator(
        "ClassStaticInitializerGenerator",
        [
            GeneratorStub(
                "ClassStaticInitializerBeginGenerator",
                inContext: .single(.classDefinition),
                provides: [.javascript, .method, .classMethod]
            ) { b in
                b.emit(BeginClassStaticInitializer())
            },
            GeneratorStub(
                "ClassStaticInitializerEndGenerator",
                inContext: .single([.javascript, .method, .classMethod])
            ) { b in
                b.emit(EndClassStaticInitializer())
            },
        ]),

    CodeGenerator(
        "ClassStaticMethodGenerator",
        [
            GeneratorStub(
                "ClassStaticMethodBeginGenerator",
                inContext: .single(.classDefinition),
                provides: [.javascript, .method, .subroutine, .classMethod]
            ) { b in
                // Try to find a method that hasn't already been added to this class.
                let methodName = b.generateString(
                    b.randomCustomMethodName,
                    notIn: b.currentClassDefinition.staticMethods)
                let (parameters, defaultValues) = b.randomParameters()
                    .withRandomDefaultParameters(
                        probability: 0.1,
                        randomVariable: { b.randomJsVariable() })

                b.setParameterTypesForNextSubroutine(parameters.parameterTypes)
                let (isAsync, isGenerator) = randomAsyncAndGeneratorFlags()
                b.emit(
                    BeginClassMethod(
                        methodName: methodName,
                        parameters: parameters.parameters,
                        isStatic: true,
                        isGenerator: isGenerator,
                        isAsync: isAsync),
                    withInputs: defaultValues)

            },
            GeneratorStub(
                "ClassStaticMethodEndGenerator",
                inContext: .single([.javascript, .classMethod, .subroutine, .method])
            ) { b in
                b.maybeReturnRandomJsVariable(0.9)
                b.emit(EndClassMethod())
            },
        ]),

    CodeGenerator(
        "ClassStaticComputedMethodGenerator",
        [
            GeneratorStub(
                "ClassStaticComputedMethodBeginGenerator",
                inContext: .single(.classDefinition),
                provides: [.javascript, .subroutine, .method, .classMethod]
            ) { b in
                // Try to find a method that hasn't already been added to this class.
                let methodName = b.randomJsVariable(
                    notIn: b.currentClassDefinition.staticComputedMethods)
                let parameters = b.randomParameters()
                b.setParameterTypesForNextSubroutine(parameters.parameterTypes)
                let (isAsync, isGenerator) = randomAsyncAndGeneratorFlags()
                b.emit(
                    BeginClassComputedMethod(
                        parameters: parameters.parameters,
                        isStatic: true,
                        isGenerator: isGenerator,
                        isAsync: isAsync),
                    withInputs: [methodName])
            },
            GeneratorStub(
                "ClassStaticComputedMethodEndGenerator",
                inContext: .single([.javascript, .subroutine, .method, .classMethod])
            ) { b in
                b.maybeReturnRandomJsVariable(0.9)
                b.emit(EndClassComputedMethod())
            },
        ]),

    CodeGenerator(
        "ClassStaticGetterGenerator",
        [
            GeneratorStub(
                "ClassStaticGetterBeginGenerator",
                inContext: .single(.classDefinition),
                provides: [.javascript, .subroutine, .method, .classMethod]
            ) { b in
                // Try to find a property that hasn't already been added and for which a getter has not yet been installed.
                let propertyName = b.generateString(
                    b.randomCustomPropertyName,
                    notIn: b.currentClassDefinition.staticProperties
                        + b.currentClassDefinition.staticGetters)
                b.emit(BeginClassGetter(propertyName: propertyName, isStatic: true))
            },
            GeneratorStub(
                "ClassStaticGetterEndGenerator",
                inContext: .single([.javascript, .subroutine, .method, .classMethod])
            ) { b in
                b.doReturn(b.randomJsVariable())
                b.emit(EndClassGetter())
            },
        ]),

    CodeGenerator(
        "ClassStaticSetterGenerator",
        [
            GeneratorStub(
                "ClassStaticSetterBeginGenerator",
                inContext: .single(.classDefinition),
                provides: [.javascript, .subroutine, .method, .classMethod]
            ) { b in
                // Try to find a property that hasn't already been added and for which a setter has not yet been installed.
                let propertyName = b.generateString(
                    b.randomCustomPropertyName,
                    notIn: b.currentClassDefinition.staticProperties
                        + b.currentClassDefinition.staticSetters)
                b.emit(BeginClassSetter(propertyName: propertyName, isStatic: true))
            },
            GeneratorStub(
                "ClassStaticSetterEndGenerator",
                inContext: .single([.javascript, .subroutine, .method, .classMethod])
            ) { b in
                b.emit(EndClassSetter())
            },
        ]),

    CodeGenerator(
        "ClassComputedGetterGenerator",
        [
            GeneratorStub(
                "ClassComputedGetterBeginGenerator",
                inContext: .single(.classDefinition),
                provides: [.javascript, .subroutine, .method, .classMethod]
            ) { b in
                let isStatic = probability(0.3)
                let existing =
                    isStatic
                    ? b.currentClassDefinition.staticComputedGetters
                    : b.currentClassDefinition.instanceComputedGetters
                let propertyName = b.randomJsVariable(notIn: existing)
                b.emit(BeginClassComputedGetter(isStatic: isStatic), withInputs: [propertyName])
            },
            GeneratorStub(
                "ClassComputedGetterEndGenerator",
                inContext: .single([.javascript, .subroutine, .method, .classMethod])
            ) { b in
                b.doReturn(b.randomJsVariable())
                b.emit(EndClassComputedGetter())
            },
        ]),

    CodeGenerator(
        "ClassComputedSetterGenerator",
        [
            GeneratorStub(
                "ClassComputedSetterBeginGenerator",
                inContext: .single(.classDefinition),
                provides: [.javascript, .subroutine, .method, .classMethod]
            ) { b in
                let isStatic = probability(0.3)
                let existing =
                    isStatic
                    ? b.currentClassDefinition.staticComputedSetters
                    : b.currentClassDefinition.instanceComputedSetters
                let propertyName = b.randomJsVariable(notIn: existing)
                b.emit(BeginClassComputedSetter(isStatic: isStatic), withInputs: [propertyName])
            },
            GeneratorStub(
                "ClassComputedSetterEndGenerator",
                inContext: .single([.javascript, .subroutine, .method, .classMethod])
            ) { b in
                b.emit(EndClassComputedSetter())
            },
        ]),

    CodeGenerator(
        "ClassPrivateInstancePropertyGenerator", inContext: .single(.classDefinition)
    ) { b in
        // Try to find a private field that hasn't already been added to this literal.
        let propertyName = b.generateString(
            b.randomCustomIdentifierName,
            notIn: b.currentClassDefinition.allPrivateFields)

        var value = probability(0.5) ? b.randomJsVariable() : nil
        b.currentClassDefinition.addPrivateInstanceProperty(
            propertyName, value: value)
    },

    CodeGenerator(
        "ClassPrivateInstanceMethodGenerator",
        [
            GeneratorStub(
                "ClassPrivateInstanceMethodBeginGenerator",
                inContext: .single(.classDefinition),
                provides: [.javascript, .subroutine, .method, .classMethod]
            ) { b in
                // Try to find a private method that hasn't already been added to this class.
                let methodName = b.generateString(
                    b.randomCustomPrivateMethodName,
                    notIn: b.currentClassDefinition.allPrivateFields)
                let parameters = b.randomParameters()
                let (isAsync, isGenerator) = randomAsyncAndGeneratorFlags()
                b.emit(
                    BeginClassPrivateMethod(
                        methodName: methodName,
                        parameters: parameters.parameters,
                        isStatic: false,
                        isGenerator: isGenerator,
                        isAsync: isAsync))
            },
            GeneratorStub(
                "ClassPrivateInstanceMethodEndGenerator",
                inContext: .single([.javascript, .subroutine, .method, .classMethod])
            ) { b in
                b.maybeReturnRandomJsVariable(0.9)
                b.emit(EndClassPrivateMethod())
            },
        ]),

    CodeGenerator(
        "ClassPrivateStaticPropertyGenerator", inContext: .single(.classDefinition)
    ) { b in
        // Try to find a private field that hasn't already been added to this literal.
        let propertyName = b.generateString(
            b.randomCustomIdentifierName,
            notIn: b.currentClassDefinition.allPrivateFields)
        var value = probability(0.5) ? b.randomJsVariable() : nil
        b.currentClassDefinition.addPrivateStaticProperty(
            propertyName, value: value)
    },

    CodeGenerator(
        "ClassPrivateStaticMethodGenerator",
        [
            GeneratorStub(
                "ClassPrivateStaticMethodBeginGenerator",
                inContext: .single(.classDefinition),
                provides: [.javascript, .subroutine, .method, .classMethod]
            ) { b in
                // Try to find a private method that hasn't already been added to this class.
                let methodName = b.generateString(
                    b.randomCustomPrivateMethodName,
                    notIn: b.currentClassDefinition.allPrivateFields)
                let parameters = b.randomParameters()
                let (isAsync, isGenerator) = randomAsyncAndGeneratorFlags()
                b.emit(
                    BeginClassPrivateMethod(
                        methodName: methodName,
                        parameters: parameters.parameters,
                        isStatic: true,
                        isGenerator: isGenerator,
                        isAsync: isAsync))
            },
            GeneratorStub(
                "ClassPrivateStaticMethodEndGenerator",
                inContext: .single([.javascript, .subroutine, .method, .classMethod])
            ) { b in
                b.maybeReturnRandomJsVariable(0.9)
                b.emit(EndClassPrivateMethod())
            },

        ]),

    // Setting the input to one, makes this *not* a value generator, as we use b.randomJsVariable inside.
    CodeGenerator(
        "ArrayWithSpreadGenerator",
        inputs: .one,
        produces: [.jsArray]
    ) { b, _ in
        var initialValues = [Variable]()
        for _ in 0..<Int.random(in: 0...5) {
            initialValues.append(b.randomJsVariable())
        }

        // Pick some random inputs to spread.
        let spreads = initialValues.map({ el in
            probability(0.75) && b.type(of: el).Is(.iterable())
        })

        b.createArray(with: initialValues, spreading: spreads)
    },

    CodeGenerator(
        "TemplateStringGenerator",
        inputs: .one,
        produces: [.jsString]
    ) { b, _ in
        var interpolatedValues = [Variable]()
        for _ in 1..<Int.random(in: 1...5) {
            interpolatedValues.append(b.randomJsVariable())
        }

        var parts = [String]()
        for _ in 0...interpolatedValues.count {
            // For now we generate random strings
            parts.append(b.randomString())
        }
        b.createTemplateString(from: parts, interpolating: interpolatedValues)
    },

    CodeGenerator(
        "StringNormalizeGenerator",
        produces: [.jsString], useInPrefix: true
    ) { b in
        let form = b.loadString(
            chooseUniform(
                from: ["NFC", "NFD", "NFKC", "NFKD"]
            )
        )
        let string = b.loadString(b.randomString())
        b.callMethod("normalize", on: string, withArgs: [form])
    },

    CodeGenerator("BuiltinGenerator") { b in
        b.createNamedVariable(forBuiltin: b.randomBuiltin())
    },

    CodeGenerator("NamedVariableGenerator") { b in
        // We're using the custom identifier names set from the environment for named variables.
        // It's not clear if there's something better since that set should be relatively small
        // (increasing the probability that named variables will be reused), and it also makes
        // sense to use identifier names if we're inside a `with` statement.
        let name = b.randomCustomIdentifierName()
        let declarationMode = chooseUniform(
            from: NamedVariableDeclarationMode.allCases)
        if declarationMode != .none {
            b.createNamedVariable(
                name, declarationMode: declarationMode,
                initialValue: b.randomJsVariable())
        } else {
            b.createNamedVariable(name, declarationMode: declarationMode)
        }
    },

    CodeGenerator("BuiltinOverwriteGenerator", inputs: .one) { b, value in
        let builtin = b.createNamedVariable(
            b.randomBuiltin(), declarationMode: .none)
        b.reassign(variable: builtin, value: value)
    },

    CodeGenerator(
        "PlainFunctionGenerator",
        [
            GeneratorStub("PlainFunctionBeginGenerator", provides: [.javascript, .subroutine]) {
                b in
                let (randomParameters, defaultValues) = b.randomParameters()
                    .withRandomDefaultParameters(
                        probability: 0.1,
                        randomVariable: { b.randomJsVariable() })
                b.setParameterTypesForNextSubroutine(
                    randomParameters.parameterTypes)
                let instr = b.emit(
                    BeginPlainFunction(parameters: randomParameters.parameters, functionName: nil),
                    withInputs: defaultValues)
                if randomParameters.parameters.hasRestParameter && probability(0.2) {
                    b.getProperty("length", of: instr.innerOutputs.last!)
                }
                b.runtimeData.push("plainFunction", instr.output)
            },
            GeneratorStub(
                "PlainFunctionEndGenerator", inContext: .single([.javascript, .subroutine])
            ) { b in
                b.doReturn(b.randomJsVariable())
                b.emit(EndPlainFunction())
                let f = b.runtimeData.pop("plainFunction")
                let (arguments, matches) = b.randomArguments(forCallingGuardableFunction: f)
                b.callFunction(f, withArgs: arguments, guard: !matches)
            },
        ]),

    CodeGenerator(
        "StrictModeFunctionGenerator",
        [
            GeneratorStub("StrictModeFunctionBeginGenerator", provides: [.subroutine, .javascript])
            { b in
                // We could consider having a standalone DirectiveGenerator, but probably most of the time it won't do anything meaningful.
                // We could also consider keeping a list of known directives in the JavaScriptEnvironment, but currently we only use 'use strict'.
                // Functions with a 'use strict' directive must have a simple parameter list (no rest, default, or destructuring parameters).
                let randomParameters = b.randomParameters(withRestParameterProbability: 0)
                b.setParameterTypesForNextSubroutine(
                    randomParameters.parameterTypes)
                let instr = b.emit(
                    BeginPlainFunction(parameters: randomParameters.parameters, functionName: nil))
                b.runtimeData.push("strictFunction", instr.output)
                b.directive("use strict")
            },
            GeneratorStub(
                "StrictModeFunctionEndGenerator", inContext: .single([.javascript, .subroutine])
            ) { b in
                b.doReturn(b.randomJsVariable())
                b.emit(EndPlainFunction())
                let f = b.runtimeData.pop("strictFunction")
                let (arguments, matches) = b.randomArguments(forCallingGuardableFunction: f)
                b.callFunction(f, withArgs: arguments, guard: !matches)
            },
        ]),

    CodeGenerator(
        "ArrowFunctionGenerator",
        [
            GeneratorStub(
                "ArrowFunctionBeginGenerator",
                provides: [.subroutine, .javascript]
            ) { b in
                let (randomParameters, defaultValues) = b.randomParameters()
                    .withRandomDefaultParameters(
                        probability: 0.1,
                        randomVariable: { b.randomJsVariable() })
                b.setParameterTypesForNextSubroutine(
                    randomParameters.parameterTypes)
                let instr = b.emit(
                    BeginArrowFunction(parameters: randomParameters.parameters),
                    withInputs: defaultValues)
                if randomParameters.parameters.hasRestParameter && probability(0.2) {
                    b.getProperty("length", of: instr.innerOutputs.last!)
                }
            },
            GeneratorStub(
                "ArrowFunctionEndGenerator",
                inContext: .single([.javascript, .subroutine])
            ) { b in
                b.emit(EndArrowFunction())
                // These are "typically" used as arguments, so we don't directly generate a call operation here.
            },
        ]),

    CodeGenerator(
        "GeneratorFunctionGenerator",
        [
            GeneratorStub(
                "GeneratorFunctionBeginGenerator",
                provides: [.generatorFunction, .subroutine, .javascript]
            ) { b in
                let (randomParameters, defaultValues) = b.randomParameters()
                    .withRandomDefaultParameters(
                        probability: 0.1,
                        randomVariable: { b.randomJsVariable() })
                b.setParameterTypesForNextSubroutine(
                    randomParameters.parameterTypes)
                let instr = b.emit(
                    BeginGeneratorFunction(
                        parameters: randomParameters.parameters, functionName: nil),
                    withInputs: defaultValues)
                if randomParameters.parameters.hasRestParameter && probability(0.2) {
                    b.getProperty("length", of: instr.innerOutputs.last!)
                }
                // Hide the function inside its body, so that the body cannot reassign it. That
                // would lose the function's signature, and calling the function at the end would
                // no longer be typed as producing a generator object.
                b.hide(instr.output)
                b.runtimeData.push("generatorFunction", instr.output)
            },
            GeneratorStub(
                "GeneratorFunctionEndGenerator",
                inContext: .single([.generatorFunction, .subroutine, .javascript]),
                produces: [.jsGenerator]
            ) { b in
                if probability(0.5) {
                    b.yield(b.randomJsVariable())
                } else {
                    let randomVariables = b.randomJsVariables(
                        n: Int.random(in: 1...5))
                    let array = b.createArray(with: randomVariables)
                    b.yieldEach(array)
                }
                b.doReturn(b.randomJsVariable())
                b.emit(EndGeneratorFunction())
                let f = b.runtimeData.pop("generatorFunction")
                b.unhide(f)
                // Calling the generator function doesn't execute the body yet, so no guard needed.
                let generator = b.callFunction(f, withArgs: b.randomArguments(forCalling: f))
                guard b.type(of: generator).Is(.jsGenerator) else {
                    fatalError("Calling a generator function didn't produce a generator object")
                }
            },
        ]),

    CodeGenerator(
        "AsyncFunctionGenerator",
        [
            GeneratorStub(
                "AsyncFunctionBeginGenerator", provides: [.javascript, .subroutine, .async]
            ) { b in
                let (randomParameters, defaultValues) = b.randomParameters()
                    .withRandomDefaultParameters(
                        probability: 0.1,
                        randomVariable: { b.randomJsVariable() })
                b.setParameterTypesForNextSubroutine(
                    randomParameters.parameterTypes)
                let instr = b.emit(
                    BeginAsyncFunction(parameters: randomParameters.parameters, functionName: nil),
                    withInputs: defaultValues)
                if randomParameters.parameters.hasRestParameter && probability(0.2) {
                    b.getProperty("length", of: instr.innerOutputs.last!)
                }
                b.runtimeData.push("asyncFunction", instr.output)
            },
            GeneratorStub(
                "AsyncFunctionAwaitGenerator",
                inContext: .single([.javascript, .subroutine, .async]),
                inputs: .preferred(.thenable),
                provides: [.javascript, .subroutine, .async]
            ) { b, val in
                b.await(val)
            },
            GeneratorStub(
                "AsyncFunctionEndGenerator",
                inContext: .single([.javascript, .subroutine, .async]),
            ) { b in
                b.doReturn(b.randomJsVariable())
                b.emit(EndAsyncFunction())
                let f = b.runtimeData.pop("asyncFunction")
                // Calling the async function doesn't throw (exceptions are converted to Promise rejections), so no guard needed.
                b.callFunction(f, withArgs: b.randomArguments(forCalling: f))
            },
        ]),

    CodeGenerator(
        "AsyncArrowFunctionGenerator",
        [
            GeneratorStub(
                "AsyncArrowFunctionBeginGenerator",
                provides: [.javascript, .async]
            ) { b in
                let (randomParameters, defaultValues) = b.randomParameters()
                    .withRandomDefaultParameters(
                        probability: 0.1,
                        randomVariable: { b.randomJsVariable() })
                b.setParameterTypesForNextSubroutine(
                    randomParameters.parameterTypes)
                let instr = b.emit(
                    BeginAsyncArrowFunction(
                        parameters: randomParameters.parameters), withInputs: defaultValues)
                if randomParameters.parameters.hasRestParameter && probability(0.2) {
                    b.getProperty("length", of: instr.innerOutputs.last!)
                }
            },
            GeneratorStub(
                "AsyncArrowFunctionAwaitGenerator",
                inContext: .single([.javascript, .async]),
                inputs: .preferred(.thenable),
                provides: [.javascript, .async]
            ) { b, val in
                b.await(val)
            },
            GeneratorStub(
                "AsyncArrowFunctionEndGenerator",
                inContext: .single([.javascript, .async])
            ) { b in
                // These are "typically" used as arguments, so we don't directly generate a call operation here.
                b.doReturn(b.randomJsVariable())
                b.emit(EndAsyncArrowFunction())
            },
        ]),

    // This should likely be a Generator.
    // Cannot mark this as producing, as that would turn this into a value generator, but we call into .build.
    CodeGenerator(
        "AsyncGeneratorFunctionGenerator",
        [
            GeneratorStub(
                "AsyncGeneratorBeginGenerator",
                provides: [.javascript, .subroutine, .async, .generatorFunction]
            ) { b in
                let (randomParameters, defaultValues) = b.randomParameters()
                    .withRandomDefaultParameters(
                        probability: 0.1,
                        randomVariable: { b.randomJsVariable() })
                b.setParameterTypesForNextSubroutine(
                    randomParameters.parameterTypes)
                let instr = b.emit(
                    BeginAsyncGeneratorFunction(
                        parameters: randomParameters.parameters, functionName: nil),
                    withInputs: defaultValues)
                if randomParameters.parameters.hasRestParameter && probability(0.2) {
                    b.getProperty("length", of: instr.innerOutputs.last!)
                }
                b.runtimeData.push("asyncGeneratorFunction", instr.output)
            },
            GeneratorStub(
                "AsyncGeneratorAwaitGenerator",
                inContext: .single([.javascript, .subroutine, .generatorFunction, .async]),
                inputs: .preferred(.thenable),
                provides: [.javascript, .subroutine, .generatorFunction, .async]
            ) { b, val in
                b.await(val)
            },

            GeneratorStub(
                "AsyncGeneratorEndGenerator",
                inContext: .single([.javascript, .subroutine, .generatorFunction, .async]),
            ) { b in
                if probability(0.5) {
                    b.yield(b.randomJsVariable())
                } else {
                    let randomVariables = b.randomJsVariables(
                        n: Int.random(in: 1...5))
                    let array = b.createArray(with: randomVariables)
                    b.yieldEach(array)
                }
                b.doReturn(b.randomJsVariable())
                b.emit(EndAsyncGeneratorFunction())
                let f = b.runtimeData.pop("asyncGeneratorFunction")
                // Calling the generator function doesn't execute the body yet, so no guard needed.
                b.callFunction(f, withArgs: b.randomArguments(forCalling: f))
            },
        ]),

    CodeGenerator("PropertyRetrievalGenerator", inputs: .preferred(.object())) {
        b, obj in
        let propertyName =
            b.type(of: obj).randomProperty() ?? b.randomCustomPropertyName()
        let isReceiverOptional = b.type(of: obj).MayBe(.nullish)
        b.getProperty(propertyName, of: obj, isReceiverOptional: isReceiverOptional)
    },

    // Tries to return a "method" as a function via a property access.
    // A method can always also just be retrieved without calling it, however, note that this has
    // implications on the receiver:
    //   let x = {f() { return this; }};
    //   console.log(x.f() === x); // true
    //   let y = x.f;
    //   console.log(y() === x); // false
    CodeGenerator("MethodAsPropertyRetrievalGenerator", inputs: .preferred(.object())) { b, obj in
        let type = b.type(of: obj)
        let propertyName =
            type.randomMethod() ?? type.randomProperty() ?? b.randomCustomPropertyName()
        let isReceiverOptional = b.type(of: obj).MayBe(.nullish)
        b.getProperty(propertyName, of: obj, isReceiverOptional: isReceiverOptional)
    },

    CodeGenerator("PropertyAssignmentGenerator", inputs: .preferred(.object())) { b, obj in
        let propertyName: String
        // Either change an existing property or define a new one
        if probability(0.5) {
            propertyName =
                b.type(of: obj).randomProperty() ?? b.randomCustomPropertyName()
        } else {
            propertyName = b.randomCustomPropertyName()
        }

        // If this is an existing property with a specific type, try to find a variable with a matching type.
        var propertyType = b.type(ofProperty: propertyName, on: obj)
        assert(
            propertyType == .jsAnything
                || b.type(of: obj).properties.contains(propertyName))
        let value = b.randomVariable(forUseAs: propertyType)

        let needGuard = b.type(of: obj).MayBe(.nullish)

        b.setProperty(propertyName, of: obj, to: value, guard: needGuard)
    },

    CodeGenerator("PropertyUpdateGenerator", inputs: .preferred(.object())) {
        b, obj in
        let propertyName: String
        // Change an existing property
        propertyName =
            b.type(of: obj).randomProperty() ?? b.randomCustomPropertyName()

        // TODO: for now we simply look for numbers, since those probably make the most sense for binary operations. But we may also want BigInts or strings sometimes.
        let rhs = b.randomVariable(forUseAs: .number)
        let needGuard = b.type(of: obj).MayBe(.nullish)
        b.updateProperty(
            propertyName, of: obj, with: rhs,
            using: chooseUniform(from: BinaryOperator.allCases),
            guard: needGuard)
    },

    CodeGenerator("PropertyRemovalGenerator", inputs: .preferred(.object())) {
        b, obj in
        let propertyName =
            b.type(of: obj).randomProperty() ?? b.randomCustomPropertyName()
        let isReceiverOptional = b.type(of: obj).MayBe(.nullish)
        b.deleteProperty(propertyName, of: obj, isReceiverOptional: isReceiverOptional)
    },

    CodeGenerator(
        "PropertyConfigurationGenerator", inputs: .preferred(.object())
    ) { b, obj in
        let propertyName: String
        // Either change an existing property or define a new one
        if probability(0.25) {
            propertyName =
                b.type(of: obj).randomProperty() ?? b.randomCustomPropertyName()
        } else {
            propertyName = b.randomCustomPropertyName()
        }

        // Getter/Setters must be functions or else a runtime exception will be raised.
        withEqualProbability(
            {
                b.configureProperty(
                    propertyName, of: obj, usingFlags: PropertyFlags.random(),
                    as: .value(b.randomJsVariable()))
            },
            {
                guard let getterFunc = b.randomVariable(ofType: .function())
                else { return }
                b.configureProperty(
                    propertyName, of: obj, usingFlags: PropertyFlags.randomWithoutWritable(),
                    as: .getter(getterFunc))
            },
            {
                guard let setterFunc = b.randomVariable(ofType: .function())
                else { return }
                b.configureProperty(
                    propertyName, of: obj, usingFlags: PropertyFlags.randomWithoutWritable(),
                    as: .setter(setterFunc))
            },
            {
                guard let getterFunc = b.randomVariable(ofType: .function())
                else { return }
                guard let setterFunc = b.randomVariable(ofType: .function())
                else { return }
                b.configureProperty(
                    propertyName, of: obj, usingFlags: PropertyFlags.randomWithoutWritable(),
                    as: .getterSetter(getterFunc, setterFunc))
            })
    },

    CodeGenerator("ElementRetrievalGenerator", inputs: .preferred(.object())) {
        b, obj in
        let index = b.randomIndex()
        let isReceiverOptional = b.type(of: obj).MayBe(.nullish)
        b.getElement(index, of: obj, isReceiverOptional: isReceiverOptional)
    },

    CodeGenerator("ElementAssignmentGenerator", inputs: .preferred(.object())) {
        b, obj in
        let index = b.randomIndex()
        let value = b.randomJsVariable()
        let needGuard = b.type(of: obj).MayBe(.nullish)
        b.setElement(index, of: obj, to: value, guard: needGuard)
    },

    CodeGenerator("ElementUpdateGenerator", inputs: .preferred(.object())) {
        b, obj in
        let index = b.randomIndex()
        // TODO: for now we simply look for numbers, since those probably make the most sense for binary operations. But we may also want BigInts or strings sometimes.
        let rhs = b.randomVariable(forUseAs: .number)
        let needGuard = b.type(of: obj).MayBe(.nullish)
        b.updateElement(
            index, of: obj, with: rhs,
            using: chooseUniform(from: BinaryOperator.allCases),
            guard: needGuard)
    },

    CodeGenerator("ElementRemovalGenerator", inputs: .preferred(.object())) {
        b, obj in
        let index = b.randomIndex()
        let isReceiverOptional = b.type(of: obj).MayBe(.nullish)
        b.deleteElement(index, of: obj, isReceiverOptional: isReceiverOptional)
    },

    CodeGenerator(
        "ElementConfigurationGenerator", inputs: .preferred(.object())
    ) { b, obj in
        let index = b.randomIndex()
        withEqualProbability(
            {
                b.configureElement(
                    index, of: obj, usingFlags: PropertyFlags.random(),
                    as: .value(b.randomJsVariable()))
            },
            {
                guard let getterFunc = b.randomVariable(ofType: .function())
                else { return }
                b.configureElement(
                    index, of: obj, usingFlags: PropertyFlags.randomWithoutWritable(),
                    as: .getter(getterFunc))
            },
            {
                guard let setterFunc = b.randomVariable(ofType: .function())
                else { return }
                b.configureElement(
                    index, of: obj, usingFlags: PropertyFlags.randomWithoutWritable(),
                    as: .setter(setterFunc))
            },
            {
                guard let getterFunc = b.randomVariable(ofType: .function())
                else { return }
                guard let setterFunc = b.randomVariable(ofType: .function())
                else { return }
                b.configureElement(
                    index, of: obj, usingFlags: PropertyFlags.randomWithoutWritable(),
                    as: .getterSetter(getterFunc, setterFunc))
            })
    },

    CodeGenerator(
        "ComputedPropertyRetrievalGenerator", inputs: .preferred(.object())
    ) { b, obj in
        let propertyName = b.randomJsVariable()
        let isReceiverOptional = b.type(of: obj).MayBe(.nullish)
        b.getComputedProperty(propertyName, of: obj, isReceiverOptional: isReceiverOptional)
    },

    CodeGenerator(
        "ComputedPropertyAssignmentGenerator", inputs: .preferred(.object())
    ) { b, obj in
        let propertyName = b.randomJsVariable()
        let value = b.randomJsVariable()
        let needGuard = b.type(of: obj).MayBe(.nullish)
        b.setComputedProperty(propertyName, of: obj, to: value, guard: needGuard)
    },

    CodeGenerator(
        "ComputedPropertyUpdateGenerator", inputs: .preferred(.object())
    ) { b, obj in
        let propertyName = b.randomJsVariable()
        // TODO: for now we simply look for numbers, since those probably make the most sense for binary operations. But we may also want BigInts or strings sometimes.
        let rhs = b.randomVariable(forUseAs: .number)
        let needGuard = b.type(of: obj).MayBe(.nullish)
        b.updateComputedProperty(
            propertyName, of: obj, with: rhs,
            using: chooseUniform(from: BinaryOperator.allCases),
            guard: needGuard)
    },

    CodeGenerator(
        "ComputedPropertyRemovalGenerator", inputs: .preferred(.object())
    ) { b, obj in
        let propertyName = b.randomJsVariable()
        let isReceiverOptional = b.type(of: obj).MayBe(.nullish)
        b.deleteComputedProperty(propertyName, of: obj, isReceiverOptional: isReceiverOptional)
    },

    CodeGenerator(
        "ComputedPropertyConfigurationGenerator", inputs: .preferred(.object())
    ) { b, obj in
        let propertyName = b.randomJsVariable()
        withEqualProbability(
            {
                b.configureComputedProperty(
                    propertyName, of: obj, usingFlags: PropertyFlags.random(),
                    as: .value(b.randomJsVariable()))
            },
            {
                guard let getterFunc = b.randomVariable(ofType: .function())
                else { return }
                b.configureComputedProperty(
                    propertyName, of: obj, usingFlags: PropertyFlags.randomWithoutWritable(),
                    as: .getter(getterFunc))
            },
            {
                guard let setterFunc = b.randomVariable(ofType: .function())
                else { return }
                b.configureComputedProperty(
                    propertyName, of: obj, usingFlags: PropertyFlags.randomWithoutWritable(),
                    as: .setter(setterFunc))
            },
            {
                guard let getterFunc = b.randomVariable(ofType: .function())
                else { return }
                guard let setterFunc = b.randomVariable(ofType: .function())
                else { return }
                b.configureComputedProperty(
                    propertyName, of: obj, usingFlags: PropertyFlags.randomWithoutWritable(),
                    as: .getterSetter(getterFunc, setterFunc))
            })
    },

    CodeGenerator("TypeTestGenerator", inputs: .one) { b, val in
        let type = b.typeof(val)
        // Also generate a comparison here, since that's probably the only interesting thing you can do with the result.
        let rhs = b.loadString(
            chooseUniform(from: JavaScriptEnvironment.jsTypeNames))
        b.compare(type, with: rhs, using: .strictEqual)
    },

    CodeGenerator("VoidGenerator", inputs: .one) { b, val in
        b.void(val)
    },

    makeIteratorGenerator("ArrayIteratorGenerator", .jsArray),
    makeIteratorGenerator("MapIteratorGenerator", .jsMap),
    makeIteratorGenerator("SetIteratorGenerator", .jsSet),

    makeIteratorFromIterableGenerator("StringIteratorGenerator", .jsString),
    makeIteratorFromIterableGenerator("IteratorFromIterableGenerator", .iterable()),

    CodeGenerator("ManualIterationGenerator", inputs: .preferred(.jsIterator)) {
        b, it in
        let steps = Int.random(in: 1...5)
        for _ in 0..<steps {
            // Call either "next" or "return". Always guard the "return" calls, since not all
            // iterators have "return".
            withEqualProbability(
                {
                    b.callMethod("next", on: it, guard: probability(0.5))
                },
                {
                    b.callMethod("return", on: it, guard: true)
                })
        }
    },

    CodeGenerator("ManualGeneratorIterationGenerator", inputs: .required(.jsGenerator)) {
        b, generator in
        let steps = Int.random(in: 1...5)
        for _ in 0..<steps {
            // The argument of next() becomes the value of the yield expression inside the
            // generator, the arguments of return() and throw() are returned or thrown at it.
            let arguments = probability(0.5) ? [b.randomJsVariable()] : []
            // Mostly call next(), since return() and throw() complete the generator, after which
            // the remaining steps operate on a completed generator.
            if probability(0.8) {
                // Resuming the generator runs its body, which might throw.
                b.callMethod(
                    "next", on: generator, withArgs: arguments, guard: probability(0.5))
            } else if probability(0.5) {
                // return() runs the finally blocks, which might throw.
                b.callMethod(
                    "return", on: generator, withArgs: arguments, guard: probability(0.5))
            } else {
                // throw() rethrows the exception unless the generator catches it, so always
                // guard it.
                b.callMethod("throw", on: generator, withArgs: arguments, guard: true)
            }
        }
    },

    CodeGenerator(
        "ArrayOfIterablesGenerator", inputs: .preferred(.iterable()),
        produces: [.iterable(ofElementType: .iterable())]
    ) { b, _ in
        // The input variable is intentionally unused; declaring one just improves the probability
        // that selectIterableAndConvertStrings will find an existing iterable.

        // Potential sizes start from 1 since the empty array won't have the correct type.
        let topLevelIterableSize = Int.random(in: 1...10)
        let iterables = (0..<topLevelIterableSize).map { _ in
            selectIterableAndConvertStrings(b)
        }
        b.createArray(with: iterables)
    },

    CodeGenerator("IteratorZipGenerator", inputs: .preferred(.iterable(ofElementType: .iterable())))
    { b, iterable in
        let iteratorConstructor = b.createNamedVariable(forBuiltin: "Iterator")
        b.hide(iteratorConstructor)
        let arguments =
            probability(0.5)
            ? [iterable]
            : [
                iterable,
                b.createOptionsBag(
                    .jsIteratorZipSettings,
                    predefined: ["padding": selectIterableAndConvertStrings(b)]),
            ]
        // Always guard the call, since it's still somewhat likely that there's at least one wrong input.
        b.callMethod("zip", on: iteratorConstructor, withArgs: arguments, guard: true)
    },

    CodeGenerator("IteratorZipKeyedGenerator", inputs: .preferred(.iterable())) { b, _ in
        // The input variable is intentionally unused; declaring one just improves the probability
        // that selectIterableAndConvertStrings will find an existing iterable.

        let topLevelIterableSize = Int.random(in: 0...10)

        // Create the values before opening the object literal, since this might produce more code:
        let iterables = (0..<topLevelIterableSize).map { _ in
            selectIterableAndConvertStrings(b)
        }

        // Create an object whose values are iterables
        var propertyNames: [String] = []
        let keyedIterables = b.buildObjectLiteral { obj in
            for iterable in iterables {
                let propertyName = b.randomPropertyName()
                propertyNames.append(propertyName)
                obj.addProperty(propertyName, as: iterable)
            }
        }

        let iteratorConstructor = b.createNamedVariable(forBuiltin: "Iterator")
        b.hide(iteratorConstructor)
        var arguments = [keyedIterables]
        if probability(0.5) {
            // Iterator.zipKeyed reads the padding values by key, so the padding is an object with
            // some of the keys of the zipped object.
            let padding = b.buildObjectLiteral { obj in
                for propertyName in Set(propertyNames) where probability(0.5) {
                    obj.addProperty(propertyName, as: b.randomJsVariable())
                }
            }
            arguments.append(
                b.createOptionsBag(.jsIteratorZipSettings, predefined: ["padding": padding]))
        }
        // Always guard the call, since it's still somewhat likely that there's at least one wrong input.
        b.callMethod("zipKeyed", on: iteratorConstructor, withArgs: arguments, guard: true)
    },

    CodeGenerator("IteratorChunkingGenerator", inputs: .one) { b, val in
        // Pick (size, count) to cover V8's fast path (size == 1), double-capacity buffer
        // shift/reallocation (size <= 10, count <= 40), circular buffer wrap-around
        // (size == 1025, count == 1030), and undersized/clamped sizes (count < size).
        let size: Int64 = chooseUniform(from: [1, Int64.random(in: 2...10), 1025, 0xffff_ffff])
        let count =
            size == 1025
            ? chooseUniform(from: [0, 42, 1030])
            : Int.random(in: 0...40)

        let genFn = b.buildGeneratorFunction(with: .parameters(n: 0)) { _ in
            let yieldSmi = Bool.random()
            b.buildRepeatLoop(n: count) { i in
                b.yield(yieldSmi ? i : val)
            }
        }
        let iteratorConstructor = b.createNamedVariable(forBuiltin: "Iterator")
        let iter = b.callMethod("from", on: iteratorConstructor, withArgs: [b.callFunction(genFn)])

        let sizeVar = b.loadInt(size)
        let helper =
            Bool.random()
            ? b.callMethod("chunks", on: iter, withArgs: [sizeVar])
            : b.callMethod(
                "windows", on: iter,
                withArgs: Bool.random()
                    ? [sizeVar]
                    : [sizeVar, b.loadEnum(ObjectGroup.jsIteratorWindowsUndersizedEnum)])

        if probability(0.8) {
            b.callMethod("toArray", on: helper)
        } else {
            b.callMethod("next", on: helper)
            b.callMethod("return", on: helper)
        }
    },

    CodeGenerator(
        "InstanceOfGenerator", inputs: .preferred(.jsAnything, .constructor())
    ) { b, val, cls in
        b.testInstanceOf(val, cls)
    },

    CodeGenerator("InGenerator", inputs: .preferred(.object())) { b, obj in
        let prop = b.randomJsVariable()
        b.testIn(prop, obj)
    },

    CodeGenerator("MethodCallGenerator", inputs: .preferred(.object())) {
        b, obj in
        let methodName: String
        let needGuard: Bool
        if let existingMethod = b.type(of: obj).randomMethod() {
            methodName = existingMethod
            needGuard = false
        } else {
            // Guard against runtime exceptions as there is a large probability that the method doesn't exist.
            methodName = b.randomMethodName()
            needGuard = true
        }
        // TODO: here and below, if we aren't finding arguments of compatible types, we probably still need a guard.
        let arguments = b.randomArguments(forCallingMethod: methodName, on: obj)
        let isReceiverOptional = b.type(of: obj).MayBe(.nullish)
        b.callMethod(
            methodName, on: obj, withArgs: arguments, guard: needGuard,
            isReceiverOptional: isReceiverOptional)
    },

    CodeGenerator(
        "MethodCallWithSpreadGenerator", inputs: .preferred(.object())
    ) { b, obj in
        guard let methodName = b.type(of: obj).randomMethod() else { return }
        let (arguments, spreads) = b.randomCallArgumentsWithSpreading(
            n: Int.random(in: 3...5))
        // Spreading requires the spread values to be iterable, otherwise an exception will be raised.
        var needGuard = false
        for (arg, spread) in zip(arguments, spreads) where spread == true {
            needGuard = needGuard || b.type(of: arg).MayNotBe(.iterable())
        }
        let isReceiverOptional = b.type(of: obj).MayBe(.nullish)
        b.callMethod(
            methodName, on: obj, withArgs: arguments, spreading: spreads,
            guard: needGuard, isReceiverOptional: isReceiverOptional)
    },

    CodeGenerator("ComputedMethodCallGenerator", inputs: .preferred(.object())) { b, obj in
        let methodName: String
        let needGuard: Bool
        if let existingMethod = b.type(of: obj).randomMethod() {
            methodName = existingMethod
            needGuard = false
        } else {
            methodName = b.randomMethodName()
            needGuard = true
        }
        let method = b.loadString(methodName)
        let arguments = b.randomArguments(forCallingMethod: methodName, on: obj)
        let isReceiverOptional = b.type(of: obj).MayBe(.nullish)
        b.callComputedMethod(
            method, on: obj, withArgs: arguments, guard: needGuard,
            isReceiverOptional: isReceiverOptional)
    },

    CodeGenerator(
        "ComputedMethodCallWithSpreadGenerator", inputs: .preferred(.object())
    ) { b, obj in
        guard let methodName = b.type(of: obj).randomMethod() else { return }

        let method = b.loadString(methodName)
        let (arguments, spreads) = b.randomCallArgumentsWithSpreading(
            n: Int.random(in: 3...5))
        // Spreading requires the spread values to be iterable, otherwise an exception will be raised.
        var needGuard = false
        for (arg, spread) in zip(arguments, spreads) where spread == true {
            needGuard = needGuard || b.type(of: arg).MayNotBe(.iterable())
        }
        let isReceiverOptional = b.type(of: obj).MayBe(.nullish)
        b.callComputedMethod(
            method, on: obj, withArgs: arguments, spreading: spreads,
            guard: needGuard, isReceiverOptional: isReceiverOptional)
    },

    CodeGenerator("FunctionCallGenerator", inputs: .preferred(.function())) { b, f in
        let (arguments, matches) = b.randomArguments(forCallingGuardableFunction: f)
        b.callFunction(f, withArgs: arguments, guard: !matches)
    },

    CodeGenerator("ConstructorCallGenerator", inputs: .preferred(.constructor())) { b, c in
        let (arguments, matches) = b.randomArguments(forCallingGuardableFunction: c)
        let needGuard = b.type(of: c).MayNotBe(.constructor()) || !matches
        b.construct(c, withArgs: arguments, guard: needGuard)
    },

    CodeGenerator(
        "FunctionCallWithSpreadGenerator", inputs: .preferred(.function())
    ) { b, f in
        let (arguments, spreads) = b.randomCallArgumentsWithSpreading(
            n: Int.random(in: 3...5))
        var needGuard = b.type(of: f).MayNotBe(.function())
        // Spreading requires the spread values to be iterable, otherwise an exception will be raised.
        for (arg, spread) in zip(arguments, spreads) where spread == true {
            needGuard = needGuard || b.type(of: arg).MayNotBe(.iterable())
        }
        b.callFunction(
            f, withArgs: arguments, spreading: spreads, guard: needGuard)
    },

    CodeGenerator(
        "ConstructorCallWithSpreadGenerator", inputs: .preferred(.constructor())
    ) { b, c in
        let (arguments, spreads) = b.randomCallArgumentsWithSpreading(
            n: Int.random(in: 3...5))
        var needGuard = b.type(of: c).MayNotBe(.constructor())
        // Spreading requires the spread values to be iterable, otherwise an exception will be raised.
        for (arg, spread) in zip(arguments, spreads) where spread == true {
            needGuard = needGuard || b.type(of: arg).MayNotBe(.iterable())
        }
        b.construct(
            c, withArgs: arguments, spreading: spreads, guard: needGuard)
    },

    CodeGenerator("UnboundFunctionCallGenerator", inputs: .preferred(.unboundFunction())) { b, f in
        let (arguments, argsMatch) = b.randomArguments(forCallingGuardableFunction: f)
        let fctType = b.type(of: f)
        let (receiver, recMatches) = b.randomVariable(
            forUseAsGuarded: fctType.receiver ?? .object())
        let needGuard =
            fctType.MayNotBe(.unboundFunction()) || !argsMatch || fctType.receiver == nil
            || !recMatches
        let isReceiverOptional = fctType.MayBe(.nullish)
        // For simplicity we just hard-code the call function. If this was a separate IL
        // instruction, the JSTyper could infer the result type.
        b.callMethod(
            "call", on: f, withArgs: [receiver] + arguments, guard: needGuard,
            isReceiverOptional: isReceiverOptional)
    },

    CodeGenerator("UnboundFunctionApplyGenerator", inputs: .preferred(.unboundFunction())) { b, f in
        let (arguments, argsMatch) = b.randomArguments(forCallingGuardableFunction: f)
        let fctType = b.type(of: f)
        let (receiver, recMatches) = b.randomVariable(
            forUseAsGuarded: fctType.receiver ?? .object())
        let needGuard =
            fctType.MayNotBe(.unboundFunction()) || !argsMatch || fctType.receiver == nil
            || !recMatches
        let isReceiverOptional = fctType.MayBe(.nullish)
        // For simplicity we just hard-code the apply function. If this was a separate IL
        // instruction, the JSTyper could infer the result type.
        b.callMethod(
            "apply", on: f, withArgs: [receiver, b.createArray(with: arguments)],
            guard: needGuard, isReceiverOptional: isReceiverOptional)
    },

    CodeGenerator("UnboundFunctionBindGenerator", inputs: .required(.unboundFunction())) { b, f in
        let arguments = b.randomArguments(forCalling: f)
        let fctType = b.type(of: f)
        let receiver = b.randomVariable(forUseAs: fctType.receiver ?? .object())
        let boundArgs = [receiver] + arguments
        b.bindFunction(f, boundArgs: Array(boundArgs[0..<Int.random(in: 0...boundArgs.count)]))
    },

    CodeGenerator("FunctionBindGenerator", inputs: .required(.function())) { b, f in
        let arguments = b.randomArguments(forCalling: f)
        let fctType = b.type(of: f)
        let receiver = b.randomVariable(forUseAs: .object())
        let boundArgs = [receiver] + arguments
        b.bindFunction(f, boundArgs: Array(boundArgs[0..<Int.random(in: 0...boundArgs.count)]))
    },

    CodeGenerator(
        "SubroutineReturnGenerator", inContext: .single(.subroutine), inputs: .one
    ) { b, val in
        if probability(0.9) {
            b.doReturn(val)
        } else {
            b.doReturn()
        }
    },

    CodeGenerator("YieldGenerator", inContext: .single(.generatorFunction), inputs: .one) {
        b, val in
        if probability(0.9) {
            b.yield(val)
        } else {
            b.yield()
        }
    },

    CodeGenerator(
        "YieldEachGenerator", inContext: .single(.generatorFunction),
        inputs: .required(.iterable())
    ) { b, val in
        b.yieldEach(val)
    },

    CodeGenerator(
        "AwaitGenerator", inContext: .single(.async),
        inputs: .preferred(.thenable)
    ) {
        b, val in
        b.await(val)
    },

    CodeGenerator("UnaryOperationGenerator", inputs: .one) { b, val in
        b.unary(chooseUniform(from: UnaryOperator.allCases), val)
    },

    CodeGenerator("BinaryOperationGenerator", inputs: .two) { b, lhs, rhs in
        b.binary(lhs, rhs, with: chooseUniform(from: BinaryOperator.allCases))
    },

    CodeGenerator("TernaryOperationGenerator", inputs: .two) { b, lhs, rhs in
        let condition = b.compare(
            lhs, with: rhs, using: chooseUniform(from: Comparator.allCases))
        b.ternary(condition, lhs, rhs)
    },

    CodeGenerator("UpdateGenerator", inputs: .one) { b, v in
        let newValue = b.randomVariable(forUseAs: b.type(of: v))
        b.reassign(
            variable: v, value: newValue, with: chooseUniform(from: BinaryOperator.allCases))
    },

    CodeGenerator("DupGenerator") { b in
        b.dup(b.randomJsVariable())
    },

    CodeGenerator("ReassignmentGenerator", inputs: .one) { b, v in
        let newValue = b.randomVariable(forUseAs: b.type(of: v))
        guard newValue != v else { return }
        b.reassign(variable: v, value: newValue)
    },

    CodeGenerator("DestructArrayGenerator", inputs: .preferred(.iterable())) {
        b, arr in
        // Fuzzilli generated arrays can have a length ranging from 0 to 10 elements,
        // We want to ensure that 1) when destructing arrays we are usually within this length range
        // and 2) the probability with which we select indices allows defining at least 2-3 variables.
        var indices: [Int64] = []
        for idx in 0..<Int64.random(in: 0..<5) {
            withProbability(0.7) {
                indices.append(idx)
            }
        }

        let lastIsRest = !indices.isEmpty && probability(0.33)
        let vars = b.destruct(arr, selecting: indices, lastIsRest: lastIsRest)

        if lastIsRest && probability(0.2) {
            b.getProperty("length", of: vars.last!)
        }
    },

    CodeGenerator(
        "DestructArrayAndReassignGenerator", inputs: .preferred(.iterable())
    ) { b, arr in
        var candidates: [Variable] = []
        var indices: [Int64] = []
        for idx in 0..<Int64.random(in: 0..<5) {
            withProbability(0.7) {
                indices.append(idx)
                candidates.append(b.randomJsVariable())
            }
        }
        let lastIsRest = !candidates.isEmpty && probability(0.33)
        b.destruct(
            arr, selecting: indices, into: candidates,
            lastIsRest: lastIsRest)

        if lastIsRest && probability(0.2) {
            b.getProperty("length", of: candidates.last!)
        }
    },

    CodeGenerator("DestructObjectGenerator", inputs: .preferred(.object())) {
        b, obj in
        var properties = Set<String>()
        for _ in 0..<Int.random(in: 1...3) {
            if let prop = b.type(of: obj).randomProperty(),
                !properties.contains(prop)
            {
                properties.insert(prop)
            } else {
                properties.insert(b.randomCustomPropertyName())
            }
        }

        b.destruct(
            obj, selecting: properties.sorted(),
            hasRestElement: probability(0.33))
    },

    CodeGenerator(
        "DestructObjectAndReassignGenerator", inputs: .preferred(.object())
    ) { b, obj in
        var properties = Set<String>()
        for _ in 0..<Int.random(in: 1...3) {
            if let prop = b.type(of: obj).randomProperty(),
                !properties.contains(prop)
            {
                properties.insert(prop)
            } else {
                properties.insert(b.randomCustomPropertyName())
            }
        }

        var candidates = properties.map { _ in
            b.randomJsVariable()
        }

        let hasRestElement = probability(0.33)
        if hasRestElement {
            candidates.append(b.randomJsVariable())
        }

        b.destruct(
            obj, selecting: properties.sorted(), into: candidates,
            hasRestElement: hasRestElement)
    },

    CodeGenerator("ComparisonGenerator", inputs: .two) { b, lhs, rhs in
        b.compare(
            lhs, with: rhs, using: chooseUniform(from: Comparator.allCases))
    },

    CodeGenerator("SuperMethodCallGenerator", inContext: .single(.method)) { b in
        let superType = b.currentSuperType()
        if let methodName = superType.randomMethod() {
            let arguments = b.randomArguments(
                forCallingMethod: methodName, on: superType)
            b.callSuperMethod(methodName, withArgs: arguments)
        } else {
            // Wrap the call into try-catch as there's a large probability that it will be invalid and cause an exception.
            let methodName = b.randomMethodName()
            let arguments = b.randomArguments(
                forCallingMethod: methodName, on: superType)
            b.buildTryCatchFinally(
                tryBody: {
                    b.callSuperMethod(methodName, withArgs: arguments)
                }, catchBody: { _ in })
        }
    },

    CodeGenerator(
        "PrivatePropertyRetrievalGenerator", inContext: .single(.classMethod),
        inputs: .preferred(.object())
    ) { b, obj in
        // Accessing a private class property that has not been declared in the active class definition is a syntax error (i.e. wrapping the access in try-catch doesn't help).
        // As such, we use the active class definition object to select names guaranteed to exist in the enclosing class. If none exist yet, we register a pending private property so it is automatically declared before EndClassDefinition().
        // Note: While declaring the property prevents parser SyntaxErrors, accessing a private property on an object that is not an instance of the declaring class throws a runtime TypeError. We wrap the access in try-catch so runtime TypeErrors are caught during fuzzing.
        let (receiver, propertyName) =
            b.currentClassDefinition.selectOrRegisterPendingPrivateProperty(
                forReceiver: obj, in: b)
        b.buildTryCatchFinally(
            tryBody: {
                b.getPrivateProperty(propertyName, of: receiver)
            }, catchBody: { e in })
    },

    CodeGenerator(
        "PrivatePropertyAssignmentGenerator", inContext: .single(.classMethod),
        inputs: .preferred(.object(), .jsAnything)
    ) { b, obj, value in
        let (receiver, propertyName) =
            b.currentClassDefinition.selectOrRegisterPendingPrivateProperty(
                forReceiver: obj, in: b)
        b.buildTryCatchFinally(
            tryBody: {
                b.setPrivateProperty(propertyName, of: receiver, to: value)
            }, catchBody: { e in })
    },

    CodeGenerator(
        "PrivatePropertyUpdateGenerator", inContext: .single(.classMethod),
        inputs: .preferred(.object(), .jsAnything)
    ) { b, obj, value in
        let (receiver, propertyName) =
            b.currentClassDefinition.selectOrRegisterPendingPrivateProperty(
                forReceiver: obj, in: b)
        b.buildTryCatchFinally(
            tryBody: {
                b.updatePrivateProperty(
                    propertyName, of: receiver, with: value,
                    using: chooseUniform(from: BinaryOperator.allCases))
            }, catchBody: { e in })
    },

    CodeGenerator(
        "PrivateMethodCallGenerator", inContext: .single(.classMethod),
        inputs: .preferred(.object())
    ) { b, obj in
        let (receiver, methodName) =
            b.currentClassDefinition.selectOrRegisterPendingPrivateMethod(
                forReceiver: obj, in: b)
        b.buildTryCatchFinally(
            tryBody: {
                let args = b.randomArguments(
                    forCallingFunctionWithSignature: Signature
                        .forUnknownFunction)
                b.callPrivateMethod(methodName, on: receiver, withArgs: args)
            }, catchBody: { e in })
    },

    CodeGenerator("SuperPropertyRetrievalGenerator", inContext: .single(.method)) { b in
        let superType = b.currentSuperType()
        // Emit a property load
        let propertyName =
            superType.randomProperty() ?? b.randomCustomPropertyName()
        b.getSuperProperty(propertyName)
    },

    CodeGenerator("SuperPropertyAssignmentGenerator", inContext: .single(.method)) { b in
        let superType = b.currentSuperType()
        let propertyName: String
        // Either change an existing property or define a new one
        if probability(0.5) {
            propertyName =
                superType.randomProperty() ?? b.randomCustomPropertyName()
        } else {
            propertyName = b.randomCustomPropertyName()
        }

        // TODO: we could try to determine if the type of this property is known and then try to find a compatible variable.
        b.setSuperProperty(propertyName, to: b.randomJsVariable())
    },

    CodeGenerator("ComputedSuperPropertyRetrievalGenerator", inContext: .single(.method)) { b in
        let superType = b.currentSuperType()
        let property = b.randomJsVariable()
        b.getComputedSuperProperty(property)
    },

    CodeGenerator(
        "ComputedSuperPropertyAssignmentGenerator", inContext: .single(.method)
    ) { b in
        let superType = b.currentSuperType()
        let property = b.randomJsVariable()
        b.setComputedSuperProperty(property, to: b.randomJsVariable())
    },

    CodeGenerator("SuperPropertyUpdateGenerator", inContext: .single(.method)) { b in
        let superType = b.currentSuperType()
        let propertyName =
            superType.randomProperty() ?? b.randomCustomPropertyName()

        // TODO: for now we simply look for numbers, since those probably make the most sense for binary operations. But we may also want BigInts or strings sometimes.
        let rhs = b.randomVariable(forUseAs: .number)
        b.updateSuperProperty(
            propertyName, with: rhs,
            using: chooseUniform(from: BinaryOperator.allCases))
    },

    CodeGenerator(
        "IfElseGenerator",
        [
            GeneratorStub("BeginIfGenerator", inputs: .preferred(.boolean)) {
                b, cond in
                b.emit(BeginIf(inverted: false), withInputs: [cond])
            },
            GeneratorStub("BeginElseGenerator") { b in
                b.emit(BeginElse())
            },
            GeneratorStub("EndIfGenerator") { b in
                b.emit(EndIf())
            },
        ]),

    CodeGenerator(
        "CompareWithIfElseGenerator",
        [
            GeneratorStub("CompareWithIfElseBeginGenerator", inputs: .two) {
                b, lhs, rhs in
                let cond = b.compare(
                    lhs, with: rhs,
                    using: chooseUniform(from: Comparator.allCases))
                b.emit(BeginIf(inverted: false), withInputs: [cond])
            },
            GeneratorStub("BeginElseGenerator") { b in
                b.emit(BeginElse())
            },
            GeneratorStub("EndIfGenerator") { b in
                b.emit(EndIf())
            },
        ]),

    CodeGenerator(
        "SwitchBlockGenerator",
        [
            GeneratorStub(
                "SwitchBlockBeginGenerator",
                inputs: .one,
                provides: [.switchBlock]
            ) { b, cond in
                b.emit(BeginSwitch(), withInputs: [cond])
            },
            GeneratorStub(
                "SwitchBlockEndGenerator",
                inContext: .single(.switchBlock)
            ) { b in
                b.emit(EndSwitch())
            },
        ]),

    CodeGenerator(
        "SwitchCaseGenerator",
        [
            GeneratorStub(
                "SwitchCaseBeginGenerator",
                inContext: .single(.switchBlock),
                inputs: .one, provides: [.switchCase, .javascript]
            ) { b, v in
                b.emit(BeginSwitchCase(), withInputs: [v])
            },
            GeneratorStub(
                "SwitchCaseEndGenerator",
                inContext: .single([.switchCase, .javascript])
            ) { b in
                b.emit(EndSwitchCase(fallsThrough: probability(0.1)))
            },
        ]),

    // TODO: this can produce an invalid sample if the switch case has a default case already.
    // Check if we can abort, but right now this isn't allowed to fail.
    CodeGenerator(
        "SwitchDefaultCaseGenerator",
        [
            GeneratorStub(
                "SwitchDefaultCaseBeginGenerator",
                inContext: .single(.switchBlock)
            ) { b in
                guard !b.currentSwitchBlock.hasDefaultCase else { return }
                b.emit(BeginSwitchDefaultCase())
            },
            GeneratorStub(
                "SwitchDefaultCaseEndGenerator",
                inContext: .either([[.switchBlock], [.switchCase, .javascript]])
            ) { b in
                // Since we can be in either context, we only close this default case if we need to.
                if b.context.contains(.switchCase) {
                    b.emit(EndSwitchCase(fallsThrough: probability(0.1)))
                }
            },
        ]),

    CodeGenerator("SwitchCaseBreakGenerator", inContext: .single(.switchCase)) { b in
        b.switchBreak()
    },

    CodeGenerator(
        "WhileLoopGenerator",
        [
            GeneratorStub(
                "WhileLoopBeginGenerator",
                provides: [.loop, .javascript]
            ) { b in
                let loopVar = b.loadInt(0)
                b.emit(BeginWhileLoopHeader())
                let cond = b.compare(
                    loopVar, with: b.loadInt(Int64.random(in: 0...10)),
                    using: .lessThan)
                b.emit(BeginWhileLoopBody(), withInputs: [cond])
                b.unary(.PostInc, loopVar)
            },
            GeneratorStub(
                "WhileLoopEndGenerator",
                inContext: .single([.loop, .javascript])
            ) { b in
                b.emit(EndWhileLoop())
            },
        ]),

    CodeGenerator("DoWhileLoopGenerator") { b in
        let loopVar = b.loadInt(0)
        b.buildDoWhileLoop(
            do: {
                b.buildRecursive(n: defaultCodeGenerationAmount)
                b.unary(.PostInc, loopVar)
            },
            while: {
                b.compare(
                    loopVar, with: b.loadInt(Int64.random(in: 0...10)),
                    using: .lessThan)
            })
    },

    CodeGenerator(
        "SimpleForLoopGenerator",
        [
            GeneratorStub(
                "SimpleForLoopBeginInitializerGenerator",
                provides: [.loop, .javascript]
            ) { b in
                b.emit(BeginForLoopInitializer())
                let i = b.loadInt(0)
                var loopVar = b.emit(
                    BeginForLoopCondition(numLoopVariables: 1), withInputs: [i]
                ).innerOutput
                let cond = b.compare(
                    loopVar, with: b.loadInt(Int64.random(in: 0...1)),
                    using: .lessThan)
                loopVar =
                    b.emit(
                        BeginForLoopAfterthought(numLoopVariables: 1),
                        withInputs: [cond]
                    ).innerOutput
                b.unary(.PostInc, loopVar)
                b.emit(BeginForLoopBody(numLoopVariables: 1))
            },
            // TODO(cffsmith): Clean up idea: wrap this in some static method on the GeneratorGenerator such that we can just do `.withEndGenerator(EndForLoopGenerator)` or something like that! :)
            GeneratorStub(
                "SimpleForLoopEndGenerator",
                inContext: .single([.javascript, .loop])
            ) { b in
                b.emit(EndForLoop())
            },
        ]),

    // TODO: rethink if we want to convert this into a CodeGenerator with multiple parts.
    CodeGenerator("ComplexForLoopGenerator") { b in
        if probability(0.5) {
            // Generate a for-loop without any loop variables.
            let counter = b.loadInt(10)
            b.buildForLoop({}, { b.unary(.PostDec, counter) }) {
                b.buildRecursive(n: 4)
            }
        } else {
            // Generate a for-loop with two loop variables.
            // TODO could also generate loops with even more loop variables?
            b.buildForLoop(
                { return [b.loadInt(0), b.loadInt(10)] },
                { vs in b.compare(vs[0], with: vs[1], using: .lessThan) },
                { vs in
                    b.unary(.PostInc, vs[0])
                    b.unary(.PostDec, vs[1])
                }
            ) { _ in
                b.buildRecursive(n: 4)
            }
        }
    },

    makeForInOfLoopGenerator(
        prefix: "ForInLoop",
        type: .forIn,
        isAsyncIteration: false
    ) { b, obj in
        b.emit(ForLoop(type: .forIn), withInputs: [obj])
    },

    makeForInOfLoopGenerator(
        prefix: "ForOfLoop",
        type: .forOf,
        isAsyncIteration: false
    ) { b, obj in
        b.emit(ForLoop(type: .forOf), withInputs: [obj])
    },

    makeForInOfLoopGenerator(
        prefix: "ForOfWithUsingLoop",
        type: .forOf,
        isAsyncIteration: false,
        usingType: .using
    ) { b, obj in
        b.emit(ForLoop(type: .forOf, usingType: .using), withInputs: [obj])
    },

    makeForInOfLoopGenerator(
        prefix: "ForOfWithAwaitUsingLoop",
        type: .forOf,
        isAsyncIteration: false,
        requiresAsyncContext: true,
        usingType: .awaitUsing
    ) { b, obj in
        b.emit(ForLoop(type: .forOf, isAsync: false, usingType: .awaitUsing), withInputs: [obj])
    },

    makeForInOfLoopGenerator(
        prefix: "ForAwaitOfLoop",
        type: .forOf,
        isAsyncIteration: true
    ) { b, obj in
        b.emit(ForLoop(type: .forOf, isAsync: true), withInputs: [obj])
    },

    makeForInOfLoopGenerator(
        prefix: "ForAwaitOfWithUsingLoop",
        type: .forOf,
        isAsyncIteration: true,
        usingType: .using
    ) { b, obj in
        b.emit(ForLoop(type: .forOf, isAsync: true, usingType: .using), withInputs: [obj])
    },

    makeForInOfLoopGenerator(
        prefix: "ForAwaitOfWithAwaitUsingLoop",
        type: .forOf,
        isAsyncIteration: true,
        usingType: .awaitUsing
    ) { b, obj in
        b.emit(ForLoop(type: .forOf, isAsync: true, usingType: .awaitUsing), withInputs: [obj])
    },

    makeArrayDestructForOfLoopGenerator(
        prefix: "ForOfWithArrayDestructLoop",
        isAsyncIteration: false
    ),

    makeArrayDestructForOfLoopGenerator(
        prefix: "ForAwaitOfWithArrayDestructLoop",
        isAsyncIteration: true
    ),

    makeObjectDestructForOfLoopGenerator(
        prefix: "ForOfWithObjectDestructLoop",
        isAsyncIteration: false
    ),

    makeObjectDestructForOfLoopGenerator(
        prefix: "ForAwaitOfWithObjectDestructLoop",
        isAsyncIteration: true
    ),

    CodeGenerator(
        "RepeatLoopGenerator",
        [
            GeneratorStub(
                "RepeatLoopBeginGenerator",
                produces: [.number], provides: [.loop, .javascript]
            ) { b in
                let numIterations = Int.random(in: 2...100)

                b.emit(BeginRepeatLoop(iterations: numIterations))
            },
            GeneratorStub(
                "RepeatLoopEndGenerator",
                inContext: .single([.loop, .javascript])
            ) { b in
                b.emit(EndRepeatLoop())
            },
        ]),

    CodeGenerator("ChainedReassignments") { b in
        // If we don't have enough existing variables, fewer assignments are created.
        let numReassignments = Int.random(in: 3...10)
        let vars = b.randomJsVariables(upTo: numReassignments + 1)

        if probability(0.5) {
            // Distributes one value in one go to all other variables via chained reassignments:
            // v[1] = v[0]
            // v[2] = v[1]
            // ...
            //
            // This is probably the less interesting case, however it creates a lot of aliasing
            // which might be interesting on its own,
            for (target, source) in zip(vars.dropFirst(), vars) {
                b.reassign(variable: target, value: source)
            }
        } else {
            // "Bubbles up" a value by one step meaning it needs many iterations inside a loop for
            // a value to reach all other variables.
            // v[0] = v[1]
            // v[1] = v[2]
            // ...
            //
            // This is especially interesting inside loops where this creates complex dependencies
            // between loop phis.
            for (target, source) in zip(vars, vars.dropFirst()) {
                b.reassign(variable: target, value: source)
            }
        }
    },

    CodeGenerator("LoopBreakGenerator", inContext: .single(.loop)) { b in
        let label = probability(0.2) ? b.randomVariable(ofType: .jsLoopLabel) : nil
        b.loopBreak(label)
    },

    CodeGenerator("ContinueGenerator", inContext: .single(.loop)) { b in
        let label = probability(0.2) ? b.randomVariable(ofType: .jsLoopLabel) : nil
        b.loopContinue(label)
    },

    CodeGenerator(
        "TryCatchFinallyGenerator",
        [
            GeneratorStub(
                "BeginTryGenerator",
                inContext: .single(.javascript),
                provides: [.javascript]
            ) { b in
                b.emit(BeginTry())
            },
            GeneratorStub(
                "BeginCatchGenerator",
                inContext: .single(.javascript),
                provides: [.javascript]
            ) { b in
                b.emit(BeginCatch())
            },
            GeneratorStub(
                "BeginFinallyGenerator",
                inContext: .single(.javascript),
                provides: [.javascript]
            ) { b in
                b.emit(BeginFinally())
            },
            GeneratorStub(
                "EndTryCatchFinallyGenerator",
                inContext: .single(.javascript)
            ) { b in
                b.emit(EndTryCatchFinally())
            },
        ]),

    CodeGenerator(
        "TryCatchGenerator",
        [
            GeneratorStub(
                "BeginTryGenerator",
                inContext: .single(.javascript),
                provides: [.javascript]
            ) { b in
                b.emit(BeginTry())
            },
            GeneratorStub(
                "BeginCatchGenerator",
                inContext: .single(.javascript),
                provides: [.javascript]
            ) { b in
                b.emit(BeginCatch())
            },
            GeneratorStub(
                "EndTryCatchFinallyGenerator",
                inContext: .single(.javascript)
            ) { b in
                b.emit(EndTryCatchFinally())
            },
        ]),

    CodeGenerator(
        "TryFinallyGenerator",
        [
            GeneratorStub(
                "BeginTryGenerator",
                inContext: .single(.javascript),
                provides: [.javascript]
            ) { b in
                b.emit(BeginTry())
            },
            GeneratorStub(
                "BeginFinallyGenerator",
                inContext: .single(.javascript),
                provides: [.javascript]
            ) { b in
                b.emit(BeginFinally())
            },
            GeneratorStub(
                "EndTryCatchFinallyGenerator",
                inContext: .single(.javascript)
            ) { b in
                b.emit(EndTryCatchFinally())
            },
        ]),

    CodeGenerator("ThrowGenerator") { b in
        let v = b.randomJsVariable()
        b.throwException(v)
    },

    CodeGenerator("ConditionalThrowGenerator", inputs: .preferred(.boolean)) { b, cond in
        let v = b.randomJsVariable()
        let condition = probability(0.5) ? cond : b.unary(.LogicalNot, cond)
        b.buildIf(condition) {
            b.throwException(v)
        }
    },

    //
    // Language-specific Generators
    //

    CodeGenerator(
        "WellKnownPropertyLoadGenerator", inputs: .preferred(.object())
    ) { b, obj in
        let propertyName = b.createSymbolProperty(
            chooseUniform(from: JavaScriptEnvironment.wellKnownSymbols))
        let isReceiverOptional = b.type(of: obj).MayBe(.nullish)
        b.getComputedProperty(propertyName, of: obj, isReceiverOptional: isReceiverOptional)
    },

    CodeGenerator(
        "WellKnownPropertyStoreGenerator", inputs: .preferred(.object())
    ) { b, obj in
        let propertyName = b.createSymbolProperty(
            chooseUniform(from: JavaScriptEnvironment.wellKnownSymbols))
        let val = b.randomJsVariable()
        b.setComputedProperty(propertyName, of: obj, to: val)
    },

    CodeGenerator("PrototypeAccessGenerator", inputs: .preferred(.object())) { b, obj in
        let isReceiverOptional = b.type(of: obj).MayBe(.nullish)
        b.getProperty("__proto__", of: obj, isReceiverOptional: isReceiverOptional)
    },

    CodeGenerator("PrototypeOverwriteGenerator", inputs: .preferred(.object(), .object())) {
        b, obj, proto in
        // Check for obj == proto to reduce the chance of cyclic prototype chains.
        let needGuard = b.type(of: obj).MayBe(.nullish) || obj == proto
        b.setProperty("__proto__", of: obj, to: proto, guard: needGuard)
    },

    CodeGenerator(
        "CallbackPropertyGenerator", inputs: .preferred(.object(), .function())
    ) { b, obj, callback in
        // TODO add new callbacks like Symbol.toPrimitive?
        let propertyName = chooseUniform(from: ["valueOf", "toString"])
        let needGuard = b.type(of: obj).MayBe(.nullish)
        b.setProperty(propertyName, of: obj, to: callback, guard: needGuard)
    },

    CodeGenerator(
        "MethodCallWithDifferentThisGenerator",
        inputs: .preferred(.object(), .object())
    ) { b, obj, this in
        guard let methodName = b.type(of: obj).randomMethod() else { return }
        let arguments = b.randomArguments(forCallingMethod: methodName, on: obj)
        let Reflect = b.createNamedVariable(forBuiltin: "Reflect")
        let args = b.createArray(with: arguments)
        b.callMethod(
            "apply", on: Reflect,
            withArgs: [b.getProperty(methodName, of: obj), this, args])
    },

    CodeGenerator(
        "ConstructWithDifferentNewTargetGenerator",
        inputs: .preferred(.constructor(), .constructor())
    ) { b, newTarget, constructor in
        let reflect = b.createNamedVariable(forBuiltin: "Reflect")
        let arguments = [
            constructor,
            b.createArray(with: b.randomArguments(forCalling: constructor)),
            newTarget,
        ]
        b.callMethod("construct", on: reflect, withArgs: arguments)
    },

    CodeGenerator("ProxyGenerator", inputs: .preferred(.object())) {
        b, target in
        var candidates = Set([
            "getPrototypeOf", "setPrototypeOf", "isExtensible",
            "preventExtensions", "getOwnPropertyDescriptor", "defineProperty",
            "has", "get", "set", "deleteProperty", "ownKeys", "apply", "call",
            "construct",
        ])

        let handler: Variable
        if probability(0.5),
            // To increase coverage we try to create multiple proxies with the same handler object. As a
            // heuristic to find interesting handlers we search for objects which have methods installed
            // with proxy trap names.
            let existing = b.findVariable(satisfying: { obj in
                let type = b.type(of: obj)
                guard type.Is(.object()) else { return false }
                let matchingMethods = type.methods.intersection(candidates)
                let matchingProperties = type.properties.intersection(candidates)
                guard !matchingMethods.isEmpty || !matchingProperties.isEmpty else { return false }
                // Ensure all matching trap candidates are callable functions to prevent runtime TypeErrors.
                return matchingProperties.allSatisfy {
                    b.type(ofProperty: $0, on: obj).Is(.function())
                }
            })
        {
            handler = existing
        } else {
            var handlerProperties = OrderedDictionary<String, Variable>()
            for _ in 0..<Int.random(in: 0..<candidates.count) {
                let hook = chooseUniform(from: candidates)
                candidates.remove(hook)
                handlerProperties[hook] = b.randomVariable(ofType: .function())
            }
            handler = b.createObject(with: handlerProperties)
        }

        let Proxy = b.createNamedVariable(forBuiltin: "Proxy")
        b.hide(Proxy)  // We want the proxy to be used by following code generators, not the Proxy constructor
        b.construct(Proxy, withArgs: [target, handler])
    },

    CodeGenerator(
        "PromiseGenerator",
        [
            GeneratorStub("PromiseBeginGenerator", provides: [.subroutine, .javascript]) { b in
                let randomParameters = b.randomParameters()
                b.setParameterTypesForNextSubroutine(
                    randomParameters.parameterTypes)
                let handler = b.emit(
                    BeginPlainFunction(parameters: randomParameters.parameters, functionName: nil)
                ).output
                b.runtimeData.push("promiseHandler", handler)
            },
            GeneratorStub(
                "PromiseEndGenerator", inContext: .single([.subroutine, .javascript]),
                produces: [.jsPromise()],
            ) {
                b in
                b.emit(EndPlainFunction())
                let handler = b.runtimeData.pop("promiseHandler")
                let Promise = b.createNamedVariable(forBuiltin: "Promise")
                b.hide(Promise)  // We want the promise to be used by following code generators, not the Promise constructor
                b.construct(Promise, withArgs: [handler])
            },
        ]),

    // Tries to change the length property of some object
    CodeGenerator("LengthChangeGenerator", inputs: .preferred(.object())) {
        b, obj in
        let newLength: Variable
        if probability(0.5) {
            // Shrink
            newLength = b.loadInt(Int64.random(in: 0..<3))
        } else {
            // (Probably) grow
            newLength = b.loadInt(b.randomIndex())
        }

        let needGuard = b.type(of: obj).MayBe(.nullish)
        b.setProperty("length", of: obj, to: newLength, guard: needGuard)
    },

    // Tries to change the element kind of an array
    CodeGenerator("ElementKindChangeGenerator", inputs: .one) { b, obj in
        let value = b.randomJsVariable()
        b.setElement(Int64.random(in: 0..<10), of: obj, to: value)
    },

    // Generates a JavaScript 'with' statement
    CodeGenerator(
        "WithStatementGenerator",
        [
            GeneratorStub(
                "WithStatementBeginGenerator",
                inputs: .preferred(.object())
            ) { b, obj in
                b.emit(BeginWith(), withInputs: [obj])
                for _ in 1...3 {
                    let propertyName: String
                    if let prop = b.type(of: obj).randomProperty(),
                        b.fuzzer.environment.isValidDotNotationName(prop)
                    {
                        propertyName = prop
                    } else {
                        propertyName = b.randomCustomIdentifierName()
                    }
                    b.createNamedVariable(propertyName, declarationMode: .none)
                }
            },
            GeneratorStub(
                "WithStatementEndGenerator"
            ) { b in
                b.emit(EndWith())
            },
        ]),

    CodeGenerator(
        "EvalGenerator",
        [
            GeneratorStub("EvalBeginGenerator", provides: [.javascript]) { b in
                let code = b.emit(BeginCodeString()).output
                b.runtimeData.push("codeToEval", code)
            },
            GeneratorStub("EvalEndGenerator") { b in
                b.emit(EndCodeString())
                let code = b.runtimeData.pop("codeToEval")
                let eval = b.createNamedVariable(forBuiltin: "eval")
                b.callFunction(eval, withArgs: [code])
            },
        ]),

    CodeGenerator(
        "BlockStatementGenerator",
        [
            GeneratorStub("BlockStatementBeginGenerator", provides: [.javascript]) { b in
                b.emit(BeginBlockStatement())
            },
            GeneratorStub(
                "BlockStatementEndGenerator", inContext: .single([.javascript])
            ) { b in
                b.emit(EndBlockStatement())
            },
        ]),

    CodeGenerator("BlockBreakGenerator", inputs: .required(.jsBlockLabel)) { b, label in
        b.blockBreak(label)
    },

    CodeGenerator("NumberComputationGenerator") { b in
        // Generate a sequence of 3-7 random number computations on a couple of existing variables and some newly created constants.
        let numComputations = Int.random(in: 3...7)

        // Common mathematical operations are exposed through the Math builtin in JavaScript.
        let Math = b.createNamedVariable(forBuiltin: "Math")
        b.hide(Math)  // Following code generators should use the numbers generated below, not the Math object.

        var values = b.randomJsVariables(upTo: Int.random(in: 1...3))
        for _ in 0..<Int.random(in: 1...2) {
            values.append(b.loadInt(b.randomInt()))
        }
        for _ in 0..<Int.random(in: 0...1) {
            values.append(b.loadFloat(b.randomFloat()))
        }

        for _ in 0..<numComputations {
            withEqualProbability(
                {
                    values.append(
                        b.binary(
                            chooseUniform(from: values),
                            chooseUniform(from: values),
                            with: chooseUniform(from: BinaryOperator.allCases)))
                },
                {
                    values.append(
                        b.unary(
                            chooseUniform(from: UnaryOperator.allCases),
                            chooseUniform(from: values)))
                },
                {
                    // This can fail in tests, which lack the full JavaScriptEnvironment
                    guard let method = b.type(of: Math).randomMethod() else {
                        return
                    }
                    var args = [Variable]()
                    let sig = chooseUniform(
                        from: b.methodSignatures(of: method, on: Math))
                    for _ in 0..<sig.numParameters {
                        args.append(chooseUniform(from: values))
                    }
                    b.callMethod(method, on: Math, withArgs: args)
                })
        }
    },

    CodeGenerator("ImitationGenerator", inputs: .one) { b, orig in
        // Build an object that imitates the given value.
        // The newly created object can be used in place of the original value, but may behave
        // differently in subtle (or less subtle) ways. For example it may behave like a primitive
        // value but execute arbitrary code when accessed via a valueOf/toPrimitive callback. Or it
        // may behave like a builtin object type (e.g. plain Array or TypedArray) but may use a
        // different internal representation.
        let imitation: Variable

        if b.type(of: orig).Is(.primitive) {
            // Create an object with either a 'valueOf' or '@@toPrimitive' callback returning the original value.
            if probability(0.5) {
                imitation = b.buildObjectLiteral { obj in
                    obj.addMethod("valueOf", with: .parameters(n: 0)) { _ in
                        b.buildRecursive(n: 3)
                        b.doReturn(orig)
                    }
                }
            } else {
                let toPrimitive = b.createSymbolProperty("toPrimitive")
                imitation = b.buildObjectLiteral { obj in
                    obj.addComputedMethod(toPrimitive, with: .parameters(n: 0)) { _ in
                        b.buildRecursive(n: 3)
                        b.doReturn(orig)
                    }
                }
            }
        } else if b.type(of: orig).Is(.function() | .constructor()) {
            // Wrap the original value in a proxy with no handlers. The ProbingMutator should be able to add relevant handlers later on.
            // A lot of functions are also objects, so we could handle them either way. However, it probably makes more sense to handle
            // them as a function since they would otherwise no longer be callable.
            let handler = b.createObject(with: [:])
            let Proxy = b.createNamedVariable(forBuiltin: "Proxy")
            imitation = b.construct(Proxy, withArgs: [orig, handler])
        } else if b.type(of: orig).Is(.object()) {
            // Either make a class that extends that object's constructor or make a new object with the original object as prototype.
            if probability(0.5) {
                let constructor = b.getProperty("constructor", of: orig)
                let cls = b.buildClassDefinition(
                    withSuperclass: constructor, isExpression: probability(0.3)
                ) {
                    _ in
                    b.buildRecursive(n: 3)
                }
                imitation = b.construct(
                    cls, withArgs: b.randomArguments(forCalling: cls))
            } else {
                imitation = b.buildObjectLiteral { obj in
                    obj.setPrototype(to: orig)
                    b.buildRecursive(n: 3)
                }
            }
        } else {
            // The type of the input value is probably unknown (or a weird union) that can anyway not be used very meaningfully,
            // so it's probably not worth trying to imitate it somehow.
            return
        }

        // TODO(cffsmith): Make the type inference strong enough such that the
        // inferred type is close enough to the original type.
        // assert(b.type(of: imitation) == b.type(of: orig))
    },

    CodeGenerator("ResizableArrayBufferGenerator", produces: [.jsArrayBuffer], useInPrefix: true) {
        b in
        let size = b.randomSize(upTo: 0x1000)
        var maxSize = b.randomSize()
        if maxSize < size {
            maxSize = size
        }
        let ArrayBuffer = b.createNamedVariable(forBuiltin: "ArrayBuffer")
        b.hide(ArrayBuffer)
        let options = b.createObject(with: ["maxByteLength": b.loadInt(maxSize)]
        )
        let ab = b.construct(ArrayBuffer, withArgs: [b.loadInt(size), options])

        let View = b.createNamedVariable(
            forBuiltin: chooseUniform(
                from: JavaScriptEnvironment.typedArrayConstructors
            )
        )
        b.construct(View, withArgs: [ab])
    },

    CodeGenerator(
        "GrowableSharedArrayBufferGenerator", produces: [.jsSharedArrayBuffer], useInPrefix: true
    ) { b in
        let size = b.randomSize(upTo: 0x1000)
        var maxSize = b.randomSize()
        if maxSize < size {
            maxSize = size
        }
        let ArrayBuffer = b.createNamedVariable(forBuiltin: "SharedArrayBuffer")
        b.hide(ArrayBuffer)
        let options = b.createObject(with: ["maxByteLength": b.loadInt(maxSize)]
        )
        let ab = b.construct(ArrayBuffer, withArgs: [b.loadInt(size), options])

        let View = b.createNamedVariable(
            forBuiltin: chooseUniform(
                from: JavaScriptEnvironment.typedArrayConstructors
            )
        )
        b.construct(View, withArgs: [ab])
    },

    CodeGenerator(
        "FastToSlowPropertiesGenerator", inputs: .preferred(.object())
    ) { b, o in
        // Build a loop that adds computed properties to an object which forces its
        // properties to transition from "fast properties" to "slow properties".
        // 32 seems to be enough for V8, which seems to be controlled by
        // kFastPropertiesSoftLimit.
        b.buildRepeatLoop(n: 32) { i in
            let prefixStr = b.loadString("p")
            let propertyName = b.binary(prefixStr, i, with: .Add)
            b.setComputedProperty(propertyName, of: o, to: i)
        }
    },

    // This code generator tries to build complex chains of similar objects. In V8 and other JS engines this will usually lead to
    // a tree of object shapes. This generator tries to emit code that helps to find bugs such as crbug.com/1412487 or crbug.com/1470668.
    // This generator could be generalized even further in the future.
    CodeGenerator("ObjectHierarchyGenerator", inputs: .four) {
        b, prop0, prop1, prop2, prop3 in
        var propertyNames = Array(b.fuzzer.environment.customProperties)
        assert(propertyNames.count >= 4)
        propertyNames.shuffle()

        let obj0 = b.createObject(with: [:])
        b.setProperty(propertyNames[0], of: obj0, to: prop0)

        let obj1 = b.createObject(with: [:])
        b.setProperty(propertyNames[0], of: obj1, to: prop0)
        b.setProperty(propertyNames[1], of: obj1, to: prop1)

        let obj2 = b.createObject(with: [:])
        b.setProperty(propertyNames[0], of: obj2, to: prop0)
        b.setProperty(propertyNames[1], of: obj2, to: prop1)
        b.setProperty(propertyNames[2], of: obj2, to: prop2)

        let obj3 = b.createObject(with: [:])
        b.setProperty(propertyNames[0], of: obj3, to: prop0)
        b.setProperty(propertyNames[1], of: obj3, to: prop1)

        // Either set the same property with a different type (compared to obj2),
        // or a different property than obj2.
        if probability(0.5) {
            b.setProperty(propertyNames[2], of: obj3, to: prop3)
        } else {
            b.setProperty(propertyNames[3], of: obj3, to: prop3)
        }
    },

    CodeGenerator("IteratorGenerator", produces: [.iterable()], useInPrefix: true) { b in
        let iteratorSymbol = b.createSymbolProperty("iterator")
        b.hide(iteratorSymbol)
        let iterableObject = b.buildObjectLiteral { obj in
            obj.addComputedMethod(iteratorSymbol, with: .parameters(n: 0)) {
                _ in
                let counter = b.loadInt(10)
                let iterator = b.buildObjectLiteral { obj in
                    obj.addMethod("next", with: .parameters(n: 0)) { _ in
                        b.unary(.PostDec, counter)
                        let done = b.compare(
                            counter, with: b.loadInt(0), using: .lessThanOrEqual)
                        let result = b.buildObjectLiteral { obj in
                            obj.addProperty("done", as: done)
                            obj.addProperty("value", as: counter)
                        }
                        b.doReturn(result)
                    }
                }
                b.doReturn(iterator)
            }
        }
    },

    CodeGenerator("DisposableGenerator", produces: [.disposable], useInPrefix: true) { b in
        let disposeSymbol = b.createSymbolProperty("dispose")
        b.hide(disposeSymbol)
        b.buildObjectLiteral { obj in
            obj.addComputedMethod(disposeSymbol, with: .parameters(n: 0)) { _ in
            }
        }
    },

    CodeGenerator("AsyncDisposableGenerator", produces: [.asyncDisposable], useInPrefix: true) {
        b in
        let asyncDisposeSymbol = b.createSymbolProperty("asyncDispose")
        b.hide(asyncDisposeSymbol)
        b.buildObjectLiteral { obj in
            obj.addComputedMethod(asyncDisposeSymbol, with: .parameters(n: 0)) { _ in
            }
        }
    },

    CodeGenerator("LoadNewTargetGenerator", inContext: .single(.subroutine)) { b in
        b.loadNewTarget()
    },

    // TODO: think about merging this with the regular ConstructorCallGenerator.
    CodeGenerator(
        "ApiConstructorCallGenerator", inputs: .required(.constructor())
    ) { b, c in
        let signature = b.type(of: c).signature ?? Signature.forUnknownFunction

        b.buildTryCatchFinally(
            tryBody: {
                let args = b.findOrGenerateArguments(forSignature: signature)
                b.construct(c, withArgs: args)
            }, catchBody: { _ in })
    },

    // TODO: think about merging this with the regular MethodCallGenerator.
    CodeGenerator("ApiMethodCallGenerator", inputs: .required(.object())) {
        b, o in
        let methodName = b.type(of: o).randomMethod() ?? b.randomMethodName()

        let signature = chooseUniform(
            from: b.methodSignatures(of: methodName, on: o))

        b.buildTryCatchFinally(
            tryBody: {
                let args = b.findOrGenerateArguments(forSignature: signature)
                b.callMethod(methodName, on: o, withArgs: args)
            }, catchBody: { _ in })
    },

    CodeGenerator("ApiFunctionCallGenerator", inputs: .required(.function())) {
        b, f in
        let signature = b.type(of: f).signature ?? Signature.forUnknownFunction

        b.buildTryCatchFinally(
            tryBody: {
                let args = b.findOrGenerateArguments(forSignature: signature)
                b.callFunction(f, withArgs: args)
            }, catchBody: { _ in })
    },

    CodeGenerator(
        "ResizableBufferResizeGenerator",
        inContext: .single(.javascript),
        inputs: .required(.jsArrayBuffer)
    ) { b, buffer in
        let numPages = Int64.random(in: 0...256)
        let newSize: Variable
        // WebAssembly memories cannot shrink, and must be a multiple of the page size.
        if probability(0.5) {
            newSize = b.loadInt(numPages * Int64(WasmConstants.specWasmMemPageSize))
        } else {
            newSize = b.loadInt(Int64.random(in: 0...0x1000000))
        }
        b.callMethod("resize", on: buffer, withArgs: [newSize], guard: true)
    },

    CodeGenerator(
        "GrowableSharedBufferGrowGenerator",
        inContext: .single(.javascript),
        inputs: .required(.jsSharedArrayBuffer)
    ) { b, buffer in
        let currentByteLength = b.getProperty("byteLength", of: buffer)
        let numPages = Int64.random(in: 0...16)
        // WebAssembly memories must be a multiple of the page size.
        let delta: Variable
        if probability(0.5) {
            delta = b.loadInt(numPages * Int64(WasmConstants.specWasmMemPageSize))
        } else {
            delta = b.loadInt(Int64.random(in: 0...0x100000))
        }
        let newSize = b.binary(currentByteLength, delta, with: .Add)
        b.callMethod("grow", on: buffer, withArgs: [newSize], guard: true)
    },

    CodeGenerator(
        "BundleScriptGenerator",
        [
            GeneratorStub(
                "BundleScriptBeginGenerator",
                inContext: .single(.bundle),
                provides: [.javascript]
            ) { b in
                b.emit(BeginBundleScript())
                // TODO(marja): Make variables created to scripts visible to other scripts.
                b.buildPrefix()
            },
            GeneratorStub(
                "BundleScriptEndGenerator",
                inContext: .single([.javascript]),
            ) { b in
                b.emit(EndBundleScript())
            },
        ]),

    CodeGenerator(
        "BundleModuleEntryPointGenerator",
        [
            GeneratorStub(
                "BundleModuleEntryPointBeginGenerator",
                inContext: .single(.bundle),
                provides: [.moduleTopLevel, .javascript]
            ) { b in
                b.beginBundleModuleEntryPoint()
                b.buildPrefix()
                // Add at least one import to make the entry point more interesting.
                b.generateImport()
            },
            GeneratorStub(
                "BundleModuleEntryPointEndGenerator",
                inContext: .single([.moduleTopLevel, .javascript]),
            ) { b in
                b.endBundleModuleEntryPoint()
            },
        ]),

    CodeGenerator(
        "BundleModuleGenerator",
        [
            GeneratorStub(
                "BundleModuleBeginGenerator",
                inContext: .single(.bundle),
                provides: [.moduleTopLevel, .javascript]
            ) { b in
                let moduleName = "module_" + String.random(ofLength: 4) + ".mjs"
                b.beginBundleModule(name: moduleName)
                b.buildPrefix()
            },
            GeneratorStub(
                "BundleModuleEndGenerator",
                inContext: .single([.moduleTopLevel, .javascript]),
                produces: [.jsModule()]
            ) { b in
                // Generate one export at the end to ensure there are at least some exports.
                b.generateExport()
                _ = b.endBundleModule()
            },
        ]),

    CodeGenerator(
        "PendingBundleModuleGenerator",
        [
            GeneratorStub(
                "DeclarePendingModule",
                inContext: .single(.bundle),
                provides: [.bundle]
            ) { b in
                let name = "module_cyclic_" + String.random(ofLength: 4) + ".mjs"
                let numExports = Int.random(in: 1...2)
                let exports = (0..<numExports).map { "export_\($0)" }
                b.runtimeData.push(
                    "pendingModule", b.declarePendingBundleModule(name: name, exportNames: exports))
            },
            // Any arbitrary other modules can be generated here and can use the pending module.
            GeneratorStub(
                "DefinePendingModule",
                inContext: .single(.bundle)
            ) { b in
                let moduleVariable = b.runtimeData.pop("pendingModule")
                b.buildPendingBundleModule(moduleVariable: moduleVariable) {
                    b.buildPrefix()
                    // Force at least one import to increase the chance that cyclic imports are generated.
                    b.generateImport()
                    b.build(n: 20)
                    b.generatePendingModuleExports(moduleVariable: moduleVariable)
                }
            },
        ]),

    CodeGenerator("ModuleImportGenerator", inContext: .single(.moduleTopLevel)) { b in
        // TODO(marja): Add more complex imports:
        // - Importing the default export
        // - Non-named exports (import {v1})
        // - Dynamic imports (also in scripts)
        b.generateImport()
    },

    CodeGenerator("ModuleNamespaceImportGenerator", inContext: .single(.moduleTopLevel)) { b in
        if let module = b.randomVariable(ofType: .jsModule()) {
            b.importNamespace(module: module, isDeferred: probability(0.5))
        }
    },

    CodeGenerator(
        "DynamicImportGenerator", inputs: .required(.jsModule()), produces: [.jsPromise()]
    ) { b, module in
        b.dynamicImport(module, isDeferred: probability(0.5))
    },

    CodeGenerator("ModuleExportGenerator", inContext: .single(.moduleTopLevel)) { b in
        // TODO(marja): Add more complex exports:
        // - Default exports
        // - Non-named exports (export {v1, v2})
        // - Exports from another module
        // - Multiple modules exporting a variable with the same name
        b.generateExport()
    },

    CodeGenerator(
        "DisposableArrayGenerator",
        inputs: .required(.disposable),
        produces: [.createJsArrayType(ofElementType: .disposable)]
    ) { b, disposable in
        let array = b.createArray(with: [disposable])
    },

    CodeGenerator(
        "AsyncDisposableArrayGenerator",
        inputs: .required(.asyncDisposable),
        produces: [.createJsArrayType(ofElementType: .asyncDisposable)]
    ) { b, asyncDisposable in
        let array = b.createArray(with: [asyncDisposable])
    },

    CodeGenerator(
        "AsyncIterableDisposableGenerator",
        inputs: .required(.disposable),
        produces: [.asyncIterable(ofElementType: .disposable)]
    ) { b, disposable in
        let genFunc = b.buildAsyncGeneratorFunction(with: .parameters(n: 0)) { _ in
            b.yield(disposable)
        }
        let iterator = b.callFunction(genFunc)
    },

    CodeGenerator(
        "AsyncIterableAsyncDisposableGenerator",
        inputs: .required(.asyncDisposable),
        produces: [.asyncIterable(ofElementType: .asyncDisposable)]
    ) { b, asyncDisposable in
        let genFunc = b.buildAsyncGeneratorFunction(with: .parameters(n: 0)) { _ in
            b.yield(asyncDisposable)
        }
        let iterator = b.callFunction(genFunc)
    },

    CodeGenerator("HomomorphicObjectsGenerator") { b in
        let numObjects = Int.random(in: 5...8)
        let commonProp = b.randomCustomPropertyName()

        // Add a different property to each object.
        let objects = (0..<numObjects).map { _ in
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
    },
]
