import Algorithms
import Foundation
import Testing

@testable import Fuzzilli

@Suite(.enabled { JavaScriptExecutor() != nil })
struct WasmCustomDescriptorsTests {
    let config = Configuration(
        logLevel: .error, enableInspection: true, enableCustomDescriptors: true)

    @Test func testDescriptorAndDescribes() throws {
        let runner = JavaScriptExecutor(withArguments: ["--wasm-custom-descriptors"])!
        let jsProg = buildAndLiftProgram(config: config) { b in
            let types = b.wasmDefineTypeGroup {
                let described = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)],

                )
                let descriptor = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)],
                    describes: described
                )
                return [described, descriptor]
            }

            let module = b.buildWasmModule { wasmModule in
                let _ = wasmModule.addWasmFunction(with: [] => []) { function, _, _ in
                    for type in types {
                        _ = function.wasmRefNull(typeDef: type)
                    }
                    return []
                }
            }
            let _ = module.loadExports()
        }
        testForOutput(program: jsProg, runner: runner, outputString: "")
    }

    @Test func testSubtypeValidation() throws {
        let runner = JavaScriptExecutor(withArguments: ["--wasm-custom-descriptors"])!
        let jsProg = buildAndLiftProgram(config: config) { b in
            let types = b.wasmDefineTypeGroup {
                let described = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)],

                )
                let descriptor = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)],
                    describes: described
                )

                let describedSub = b.wasmDefineStructType(
                    fields: [
                        WasmStructTypeDescription.Field(type: .wasmi32, mutability: true),
                        WasmStructTypeDescription.Field(type: .wasmf64, mutability: false),
                    ],
                    superTypeDef: described
                )
                let descriptorSub = b.wasmDefineStructType(
                    fields: [
                        WasmStructTypeDescription.Field(type: .wasmi32, mutability: true),
                        WasmStructTypeDescription.Field(type: .wasmf64, mutability: false),
                    ],
                    superTypeDef: descriptor,
                    describes: describedSub
                )
                return [described, descriptor, describedSub, descriptorSub]
            }

            let module = b.buildWasmModule { wasmModule in
                let _ = wasmModule.addWasmFunction(with: [] => []) { function, _, _ in
                    for type in types {
                        _ = function.wasmRefNull(typeDef: type)
                    }
                    return []
                }
            }
            let _ = module.loadExports()
        }
        testForOutput(program: jsProg, runner: runner, outputString: "")
    }

    @Test func testGenerateSubtypeOnDescribed() throws {
        let runner = JavaScriptExecutor(withArguments: ["--wasm-custom-descriptors"])!
        let jsProg = buildAndLiftProgram(config: config) { b in
            let types = b.wasmDefineTypeGroup {
                let described = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)],

                )
                let descriptor = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)],
                    describes: described
                )

                let describedSub = b.generateSubtype(for: described)
                return [described, descriptor, describedSub]
            }

            let module = b.buildWasmModule { wasmModule in
                let _ = wasmModule.addWasmFunction(with: [] => []) { function, _, _ in
                    for type in types {
                        _ = function.wasmRefNull(typeDef: type)
                    }
                    return []
                }
            }
            let _ = module.loadExports()
        }
        testForOutput(program: jsProg, runner: runner, outputString: "")
    }

    @Test func testGenerateSubtypeOnDescriptor() throws {
        let runner = JavaScriptExecutor(withArguments: ["--wasm-custom-descriptors"])!
        let jsProg = buildAndLiftProgram(config: config) { b in
            let types = b.wasmDefineTypeGroup {
                let described = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)],

                )
                let descriptor = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)],
                    describes: described
                )

                let descriptorSub = b.generateSubtype(for: descriptor)

                let describedSubDesc =
                    (b.type(of: descriptorSub).wasmTypeDefinition?.description
                    as! WasmStructTypeDescription).describes!
                let describedSub = b.findVariable {
                    b.type(of: $0).wasmTypeDefinition?.description == describedSubDesc
                }!

                return [described, descriptor, descriptorSub, describedSub]
            }

            let module = b.buildWasmModule { wasmModule in
                let _ = wasmModule.addWasmFunction(
                    with: [] => [.wasmi32, .wasmi32, .wasmi32, .wasmi32]
                ) { function, _, _ in
                    let val42 = function.consti32(42)
                    let val43 = function.consti32(43)
                    let val44 = function.consti32(44)

                    let descriptorInst = function.wasmStructNew(
                        structType: types[1], fields: [val43])
                    let describedInst = function.wasmStructNewDesc(
                        structType: types[0], descriptor: descriptorInst, fields: [val42])
                    let fetchedDesc = function.wasmRefGetDesc(theStruct: describedInst)

                    let v0 = function.wasmStructGet(theStruct: describedInst, fieldIndex: 0)
                    let v1 = function.wasmStructGet(theStruct: fetchedDesc, fieldIndex: 0)

                    let subDescInst = function.wasmStructNewDefault(structType: types[2])
                    function.wasmStructSet(theStruct: subDescInst, fieldIndex: 0, value: val44)
                    let defaultDescribedInst = function.wasmStructNewDefaultDesc(
                        structType: types[3], descriptor: subDescInst)

                    let v2 = function.wasmStructGet(theStruct: defaultDescribedInst, fieldIndex: 0)
                    let fetchedSubDesc = function.wasmRefGetDesc(theStruct: defaultDescribedInst)
                    let v3 = function.wasmStructGet(theStruct: fetchedSubDesc, fieldIndex: 0)

                    return [v0, v1, v2, v3]
                }
            }
            let exports = module.loadExports()
            let res = b.callMethod(module.getExportedMethod(at: 0), on: exports)
            let outputFunc = b.createNamedVariable(forBuiltin: "output")
            b.callFunction(outputFunc, withArgs: [b.arrayToStringForTesting(res)])
        }
        testForOutput(program: jsProg, runner: runner, outputString: "42,43,0,44\n")
    }

    @Test func testExactTypeOutputs() throws {
        let runner = JavaScriptExecutor(withArguments: ["--wasm-custom-descriptors"])!
        let jsProg = buildAndLiftProgram(config: config) { b in
            let types = b.wasmDefineTypeGroup {
                let structType = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)],

                )
                let arrayType = b.wasmDefineArrayType(
                    elementType: .wasmi32,
                    mutability: true
                )
                return [structType, arrayType]
            }
            let structType = types[0]
            let arrayType = types[1]

            let module = b.buildWasmModule { wasmModule in
                let funcRef = wasmModule.addWasmFunction(with: [] => []) { function, _, _ in
                    let i32 = function.consti32(42)

                    let structInst = function.wasmStructNew(structType: structType, fields: [i32])
                    #expect(b.type(of: structInst).wasmReferenceType?.kind.isExact == true)

                    let structInstDefault = function.wasmStructNewDefault(structType: structType)
                    #expect(b.type(of: structInstDefault).wasmReferenceType?.kind.isExact == true)

                    let nonNullRef = function.wasmRefAsNonNull(structInstDefault)
                    #expect(b.type(of: nonNullRef).wasmReferenceType?.kind.isExact == true)

                    let arrayInst = function.wasmArrayNew(
                        arrayType: arrayType, element: i32, size: i32)
                    #expect(b.type(of: arrayInst).wasmReferenceType?.kind.isExact == true)

                    let arrayInstFixed = function.wasmArrayNewFixed(
                        arrayType: arrayType, elements: [i32, i32])
                    #expect(b.type(of: arrayInstFixed).wasmReferenceType?.kind.isExact == true)

                    let arrayInstDefault = function.wasmArrayNewDefault(
                        arrayType: arrayType, size: i32)
                    #expect(b.type(of: arrayInstDefault).wasmReferenceType?.kind.isExact == true)

                    return []
                }

                let _ = wasmModule.addWasmFunction(with: [] => []) { function, _, _ in
                    let ref = function.wasmRefFunc(funcRef)
                    #expect(b.type(of: ref).wasmReferenceType?.kind.isExact == true)

                    let nullRef = function.wasmRefNull(typeDef: structType)
                    #expect(b.type(of: nullRef).wasmReferenceType?.kind.isExact == true)

                    return []
                }
            }
            let _ = module.loadExports()
        }
        testForOutput(program: jsProg, runner: runner, outputString: "")
    }

    @Test func testGlobalIndexExactTyped() throws {
        let runner = JavaScriptExecutor(withArguments: ["--wasm-custom-descriptors"])!
        let fuzzer = makeMockFuzzer(config: config, environment: JavaScriptEnvironment())
        let jsProg = fuzzer.sync {
            let b = fuzzer.makeBuilder()

            let structType = b.wasmDefineTypeGroup {
                [
                    b.wasmDefineStructType(
                        fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)],
                        indexTypes: [],
                        isFinal: true
                    )
                ]
            }[0]

            let module = b.buildWasmModule { wasmModule in
                let global = wasmModule.addGlobal(
                    wasmGlobal: .indexExactRef, isMutable: true, typeDef: structType)

                wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, _, _ in
                    let i32 = function.consti32(42)
                    let structInst = function.wasmStructNew(structType: structType, fields: [i32])
                    function.wasmStoreGlobal(globalVariable: global, to: structInst)

                    let loadedStruct = function.wasmLoadGlobal(globalVariable: global)
                    let loadedI32 = function.wasmStructGet(theStruct: loadedStruct, fieldIndex: 0)
                    return [loadedI32]
                }
            }

            let exports = module.loadExports()
            let res = b.callMethod(module.getExportedMethod(at: 0), on: exports)

            let outputFunc = b.createNamedVariable(forBuiltin: "output")
            b.callFunction(outputFunc, withArgs: [res])

            let prog = b.finalize()
            return fuzzer.lifter.lift(prog)
        }

        testForOutput(program: jsProg, runner: runner, outputString: "42\n")
    }

    @Test func testRefCastDescEq() throws {
        let runner = JavaScriptExecutor(withArguments: ["--wasm-custom-descriptors"])!
        let jsProg = buildAndLiftProgram(config: config) { b in
            let types = b.wasmDefineTypeGroup {
                let superType = b.wasmDefineStructType(fields: [])
                let superTypeDescriptor = b.wasmDefineStructType(
                    fields: [],
                    describes: superType
                )
                let described = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)],
                    superTypeDef: superType
                )
                let descriptor = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)],
                    superTypeDef: superTypeDescriptor,
                    describes: described
                )
                return [described, descriptor, superType, superTypeDescriptor]
            }

            let module = b.buildWasmModule { wasmModule in
                let _ = wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, _, _ in
                    let i32 = function.consti32(42)

                    let descriptorInst = function.wasmStructNew(structType: types[1], fields: [i32])
                    let describedInst = function.wasmStructNewDesc(
                        structType: types[0], descriptor: descriptorInst, fields: [i32])
                    #expect(b.type(of: descriptorInst).wasmReferenceType?.kind.isExact == true)
                    #expect(b.type(of: describedInst).wasmReferenceType?.kind.isExact == true)

                    let castDescribed = function.wasmRefCastDescEq(
                        describedInst, descriptorRef: descriptorInst,
                        targetRefType: ILType.wasmRef(.Index(isExact: false), nullability: true))
                    #expect(b.type(of: castDescribed).wasmReferenceType?.kind.isExact == false)
                    let v0 = function.wasmStructGet(theStruct: castDescribed, fieldIndex: 0)

                    let castDescribedNonNull = function.wasmRefCastDescEq(
                        describedInst, descriptorRef: descriptorInst,
                        targetRefType: ILType.wasmRef(.Index(isExact: true), nullability: false))
                    #expect(
                        b.type(of: castDescribedNonNull).wasmReferenceType?.kind.isExact == true)
                    let v1 = function.wasmStructGet(
                        theStruct: castDescribedNonNull, fieldIndex: 0)

                    let abstractRef = function.wasmRefCast(
                        describedInst, refType: ILType.wasmRef(.WasmStruct, nullability: false))
                    let castFromAbstract = function.wasmRefCastDescEq(
                        abstractRef, descriptorRef: descriptorInst,
                        targetRefType: ILType.wasmRef(.Index(isExact: false), nullability: false))
                    #expect(b.type(of: castFromAbstract).wasmReferenceType?.kind.isExact == false)
                    let v2 = function.wasmStructGet(theStruct: castFromAbstract, fieldIndex: 0)

                    let superTypeRef = function.wasmRefCast(
                        describedInst, refType: ILType.anyNonNullableIndexRef,
                        typeDef: types[2])
                    let castFromSupertype = function.wasmRefCastDescEq(
                        superTypeRef, descriptorRef: descriptorInst,
                        targetRefType: ILType.wasmRef(.Index(isExact: false), nullability: false))
                    #expect(b.type(of: castFromSupertype).wasmReferenceType?.kind.isExact == false)
                    let v3 = function.wasmStructGet(theStruct: castFromSupertype, fieldIndex: 0)

                    let nullRef = function.wasmRefNull(typeDef: types[0])
                    let castNull = function.wasmRefCastDescEq(
                        nullRef, descriptorRef: descriptorInst,
                        targetRefType: ILType.wasmRef(.Index(isExact: true), nullability: true))
                    #expect(b.type(of: castNull).wasmReferenceType?.kind.isExact == true)
                    let isNull = function.wasmRefIsNull(castNull)

                    let inexactDesc = function.wasmRefCast(
                        descriptorInst,
                        refType: ILType.wasmRef(.Index(isExact: false), nullability: false),
                        typeDef: types[1]
                    )
                    #expect(b.type(of: inexactDesc).wasmReferenceType?.kind.isExact == false)
                    let castWithInexactDesc = function.wasmRefCastDescEq(
                        describedInst, descriptorRef: inexactDesc,
                        targetRefType: ILType.wasmRef(.Index(isExact: false), nullability: false)
                    )
                    #expect(
                        b.type(of: castWithInexactDesc).wasmReferenceType?.kind.isExact == false)

                    let sum1 = function.wasmi32BinOp(v0, v1, binOpKind: .Add)
                    let sum2 = function.wasmi32BinOp(sum1, v2, binOpKind: .Add)
                    let sum3 = function.wasmi32BinOp(sum2, v3, binOpKind: .Add)
                    let sum = function.wasmi32BinOp(sum3, isNull, binOpKind: .Add)
                    return [sum]
                }
            }
            let exports = module.loadExports()
            let res = b.callMethod(module.getExportedMethod(at: 0), on: exports)
            let outputFunc = b.createNamedVariable(forBuiltin: "output")
            b.callFunction(outputFunc, withArgs: [res])
        }
        testForOutput(program: jsProg, runner: runner, outputString: "169\n")
    }

    @Test func testRefCastDescEqNullTraps() throws {
        let runner = JavaScriptExecutor(withArguments: ["--wasm-custom-descriptors"])!
        let jsProg = buildAndLiftProgram(config: config) { b in
            let types = b.wasmDefineTypeGroup {
                let described = b.wasmDefineStructType(fields: [])
                let descriptor = b.wasmDefineStructType(
                    fields: [],
                    describes: described
                )
                return [described, descriptor]
            }

            let module = b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [] => []) { function, _, _ in
                    let descriptorInst = function.wasmStructNew(structType: types[1], fields: [])
                    let nullRef = function.wasmRefNull(typeDef: types[0])
                    _ = function.wasmRefCastDescEq(
                        nullRef, descriptorRef: descriptorInst,
                        targetRefType: ILType.anyNonNullableIndexRef)
                    return []
                }
            }
            let exports = module.loadExports()
            let outputFunc = b.createNamedVariable(forBuiltin: "output")

            b.buildTryCatchFinally {
                let _ = b.callMethod(module.getExportedMethod(at: 0), on: exports)
                b.callFunction(outputFunc, withArgs: [b.loadString("Not reached")])
            } catchBody: { e in
                b.callFunction(outputFunc, withArgs: [b.loadString("trapped")])
            }
        }
        testForOutput(program: jsProg, runner: runner, outputString: "trapped\n")
    }
    @Test func testBranchOnCastDescEq() throws {
        let runner = JavaScriptExecutor(withArguments: ["--wasm-custom-descriptors"])!
        let jsProg = buildAndLiftProgram(config: config) { b in
            let types = b.wasmDefineTypeGroup {
                let described = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)],
                )
                let descriptor = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmf64, mutability: true)],
                    describes: described
                )
                return [described, descriptor]
            }

            let module = b.buildWasmModule { wasmModule in
                let _ = wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, _, _ in
                    let structVal = function.consti32(42)
                    let descVal = function.constf64(13.37)
                    let fallbackStructVal = function.consti32(100)
                    let fallbackDescVal = function.constf64(200.0)

                    let descriptorInst = function.wasmStructNew(
                        structType: types[1], fields: [descVal])
                    let describedInst = function.wasmStructNewDesc(
                        structType: types[0], descriptor: descriptorInst, fields: [structVal])

                    let abstractRef = function.wasmRefCast(
                        describedInst, refType: ILType.wasmRef(.WasmStruct, nullability: false))

                    let structTypeDesc =
                        b.type(of: types[0]).wasmTypeDefinition!.description
                        as! WasmStructTypeDescription

                    // 1. Exact descriptor with exact target
                    let resultExact = function.wasmBuildBlockWithResults(
                        with: [] => [
                            ILType.wasmIndexRef(structTypeDesc, nullability: false, isExact: true)
                        ],
                        args: []
                    ) { blockLabel, _ in
                        let _ = function.wasmBranchOnCastDescEq(
                            abstractRef, descriptorRef: descriptorInst,
                            targetRefType: ILType.wasmRef(
                                .Index(isExact: true), nullability: false),
                            to: blockLabel, args: [])

                        let descriptorInst2 = function.wasmStructNew(
                            structType: types[1], fields: [fallbackDescVal])
                        let describedInst2 = function.wasmStructNewDesc(
                            structType: types[0], descriptor: descriptorInst2,
                            fields: [fallbackStructVal])
                        return [describedInst2]
                    }
                    #expect(b.type(of: resultExact[0]).wasmReferenceType?.kind.isExact == true)
                    let v0 = function.wasmStructGet(theStruct: resultExact[0], fieldIndex: 0)

                    // 2. Exact descriptor with inexact target
                    let resultInexactWithExactDesc = function.wasmBuildBlockWithResults(
                        with: [] => [
                            ILType.wasmIndexRef(structTypeDesc, nullability: false, isExact: false)
                        ],
                        args: []
                    ) { blockLabel, _ in
                        let _ = function.wasmBranchOnCastDescEq(
                            abstractRef, descriptorRef: descriptorInst,
                            targetRefType: ILType.wasmRef(
                                .Index(isExact: false), nullability: false),
                            to: blockLabel, args: [])

                        let descriptorInst2 = function.wasmStructNew(
                            structType: types[1], fields: [fallbackDescVal])
                        let describedInst2 = function.wasmStructNewDesc(
                            structType: types[0], descriptor: descriptorInst2,
                            fields: [fallbackStructVal])
                        return [describedInst2]
                    }
                    #expect(
                        b.type(of: resultInexactWithExactDesc[0]).wasmReferenceType?.kind.isExact
                            == false)
                    let v1 = function.wasmStructGet(
                        theStruct: resultInexactWithExactDesc[0], fieldIndex: 0)

                    // 3. Inexact descriptor with inexact target
                    let inexactDesc = function.wasmRefCast(
                        descriptorInst,
                        refType: ILType.wasmRef(.Index(isExact: false), nullability: false),
                        typeDef: types[1]
                    )
                    #expect(b.type(of: inexactDesc).wasmReferenceType?.kind.isExact == false)

                    let resultInexactWithInexactDesc = function.wasmBuildBlockWithResults(
                        with: [] => [
                            ILType.wasmIndexRef(structTypeDesc, nullability: false, isExact: false)
                        ],
                        args: []
                    ) { blockLabel, _ in
                        let _ = function.wasmBranchOnCastDescEq(
                            abstractRef, descriptorRef: inexactDesc,
                            targetRefType: ILType.wasmRef(
                                .Index(isExact: false), nullability: false),
                            to: blockLabel, args: [])

                        let descriptorInst2 = function.wasmStructNew(
                            structType: types[1], fields: [fallbackDescVal])
                        let describedInst2 = function.wasmStructNewDesc(
                            structType: types[0], descriptor: descriptorInst2,
                            fields: [fallbackStructVal])
                        return [describedInst2]
                    }
                    #expect(
                        b.type(of: resultInexactWithInexactDesc[0]).wasmReferenceType?.kind.isExact
                            == false)
                    let v2 = function.wasmStructGet(
                        theStruct: resultInexactWithInexactDesc[0], fieldIndex: 0)

                    let sum1 = function.wasmi32BinOp(v0, v1, binOpKind: .Add)
                    let sum2 = function.wasmi32BinOp(sum1, v2, binOpKind: .Add)

                    // 4. Exact descriptor with exact target, but inexact label
                    let resultInexactLabelWithExactTarget = function.wasmBuildBlockWithResults(
                        with: [] => [
                            ILType.wasmIndexRef(structTypeDesc, nullability: false, isExact: false)
                        ],
                        args: []
                    ) { blockLabel, _ in
                        let fallthroughOutputs = function.wasmBranchOnCastDescEq(
                            abstractRef, descriptorRef: descriptorInst,
                            targetRefType: ILType.wasmRef(
                                .Index(isExact: true), nullability: false),
                            to: blockLabel, args: [])
                        #expect(
                            b.type(of: fallthroughOutputs[0])
                                == ILType.wasmRef(.WasmStruct, nullability: false))

                        let descriptorInst2 = function.wasmStructNew(
                            structType: types[1], fields: [fallbackDescVal])
                        let describedInst2 = function.wasmStructNewDesc(
                            structType: types[0], descriptor: descriptorInst2,
                            fields: [fallbackStructVal])
                        return [describedInst2]
                    }
                    #expect(
                        b.type(of: resultInexactLabelWithExactTarget[0]).wasmReferenceType?.kind
                            .isExact == false)
                    let v3 = function.wasmStructGet(
                        theStruct: resultInexactLabelWithExactTarget[0], fieldIndex: 0)

                    // 5. Cast fails on nullable index-typed source with nullable target ->
                    // fallthrough preserves the struct heap type and refines nullability to false.
                    let nullableDescribed = function.wasmRefCast(
                        describedInst,
                        refType: ILType.wasmRef(.Index(isExact: false), nullability: true),
                        typeDef: types[0])
                    let otherDescInst = function.wasmStructNew(
                        structType: types[1], fields: [fallbackDescVal])
                    let resultFallthrough = function.wasmBuildBlockWithResults(
                        with: [] => [
                            ILType.wasmIndexRef(structTypeDesc, nullability: true, isExact: false)
                        ],
                        args: []
                    ) { blockLabel, _ in
                        let fallthroughOutputs = function.wasmBranchOnCastDescEq(
                            nullableDescribed, descriptorRef: otherDescInst,
                            targetRefType: ILType.wasmRef(
                                .Index(isExact: false), nullability: true),
                            to: blockLabel, args: [])
                        #expect(
                            b.type(of: fallthroughOutputs[0])
                                == ILType.wasmIndexRef(
                                    structTypeDesc, nullability: false, isExact: false))
                        return fallthroughOutputs
                    }
                    let v4 = function.wasmStructGet(
                        theStruct: resultFallthrough[0], fieldIndex: 0)

                    let sum3 = function.wasmi32BinOp(sum2, v3, binOpKind: .Add)
                    let sum = function.wasmi32BinOp(sum3, v4, binOpKind: .Add)
                    return [sum]
                }
            }
            let exports = module.loadExports()
            let res = b.callMethod(module.getExportedMethod(at: 0), on: exports)
            let outputFunc = b.createNamedVariable(forBuiltin: "output")
            b.callFunction(outputFunc, withArgs: [res])
        }
        testForOutput(program: jsProg, runner: runner, outputString: "210\n")
    }
    @Test func testBranchOnCastDescEqFail() throws {
        let runner = JavaScriptExecutor(withArguments: ["--wasm-custom-descriptors"])!
        let jsProg = buildAndLiftProgram(config: config) { b in
            let types = b.wasmDefineTypeGroup {
                let described = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)],
                )
                let descriptor = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmf32, mutability: true)],
                    describes: described
                )
                return [described, descriptor]
            }

            let module = b.buildWasmModule { wasmModule in
                let structTypeDesc =
                    b.type(of: types[0]).wasmTypeDefinition!.description
                    as! WasmStructTypeDescription
                let _ = wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, _, _ in
                    let i32 = function.consti32(42)
                    let f32 = function.constf32(13.37)

                    let descriptorInst = function.wasmStructNew(structType: types[1], fields: [f32])
                    let describedInst = function.wasmStructNewDesc(
                        structType: types[0], descriptor: descriptorInst, fields: [i32])

                    let abstractRef = function.wasmRefCast(
                        describedInst, refType: ILType.wasmRef(.WasmStruct, nullability: false))

                    // 1. Exact descriptor with exact target (cast succeeds -> fallthrough)
                    let resultExact = function.wasmBuildBlockWithResults(
                        with: [] => [.wasmi32, ILType.wasmRef(.WasmAny, nullability: false)],
                        args: []
                    ) { blockLabel, _ in
                        let i32_100 = function.consti32(100)
                        let casted = function.wasmBranchOnCastDescEqFail(
                            abstractRef, descriptorRef: descriptorInst,
                            targetRefType: ILType.wasmRef(
                                .Index(isExact: true), nullability: false),
                            to: blockLabel, args: [i32_100])

                        #expect(b.type(of: casted[1]).wasmReferenceType?.kind.isExact == true)
                        let v = function.wasmStructGet(theStruct: casted[1], fieldIndex: 0)
                        return [v, abstractRef]
                    }
                    let v0 = resultExact[0]

                    // 2. Exact descriptor with inexact target (cast succeeds -> fallthrough)
                    let resultInexactWithExactDesc = function.wasmBuildBlockWithResults(
                        with: [] => [.wasmi32, ILType.wasmRef(.WasmAny, nullability: false)],
                        args: []
                    ) { blockLabel, _ in
                        let i32_100 = function.consti32(100)
                        let casted = function.wasmBranchOnCastDescEqFail(
                            abstractRef, descriptorRef: descriptorInst,
                            targetRefType: ILType.wasmRef(
                                .Index(isExact: false), nullability: false),
                            to: blockLabel, args: [i32_100])

                        #expect(b.type(of: casted[1]).wasmReferenceType?.kind.isExact == false)
                        let v = function.wasmStructGet(theStruct: casted[1], fieldIndex: 0)
                        return [v, abstractRef]
                    }
                    let v1 = resultInexactWithExactDesc[0]

                    // 3. Inexact descriptor with inexact target (cast succeeds -> fallthrough)
                    let inexactDesc = function.wasmRefCast(
                        descriptorInst,
                        refType: ILType.wasmRef(.Index(isExact: false), nullability: false),
                        typeDef: types[1]
                    )
                    #expect(b.type(of: inexactDesc).wasmReferenceType?.kind.isExact == false)

                    let resultInexactWithInexactDesc = function.wasmBuildBlockWithResults(
                        with: [] => [.wasmi32, ILType.wasmRef(.WasmAny, nullability: false)],
                        args: []
                    ) { blockLabel, _ in
                        let i32_100 = function.consti32(100)
                        let casted = function.wasmBranchOnCastDescEqFail(
                            abstractRef, descriptorRef: inexactDesc,
                            targetRefType: ILType.wasmRef(
                                .Index(isExact: false), nullability: false),
                            to: blockLabel, args: [i32_100])

                        #expect(b.type(of: casted[1]).wasmReferenceType?.kind.isExact == false)
                        let v = function.wasmStructGet(theStruct: casted[1], fieldIndex: 0)
                        return [v, abstractRef]
                    }
                    let v2 = resultInexactWithInexactDesc[0]

                    // 4. Cast fails -> branch taken to blockLabel (with struct-typed source
                    // branching to a block label expecting the struct type rather than anyref)
                    let otherDescInst = function.wasmStructNew(structType: types[1], fields: [f32])

                    let resultBranchTaken = function.wasmBuildBlockWithResults(
                        with: [] => [
                            .wasmi32,
                            ILType.wasmIndexRef(structTypeDesc, nullability: false, isExact: false),
                        ],
                        args: []
                    ) { blockLabel, _ in
                        let i32_100 = function.consti32(100)
                        let casted = function.wasmBranchOnCastDescEqFail(
                            describedInst, descriptorRef: otherDescInst,
                            targetRefType: ILType.wasmRef(
                                .Index(isExact: true), nullability: false),
                            to: blockLabel, args: [i32_100])

                        let fallback = function.consti32(999)
                        return [fallback, casted[1]]
                    }
                    let v3 = resultBranchTaken[0]
                    let v4 = function.wasmStructGet(
                        theStruct: resultBranchTaken[1], fieldIndex: 0)

                    let sum1 = function.wasmi32BinOp(v0, v1, binOpKind: .Add)
                    let sum2 = function.wasmi32BinOp(sum1, v2, binOpKind: .Add)
                    let sum3 = function.wasmi32BinOp(sum2, v3, binOpKind: .Add)
                    let sum = function.wasmi32BinOp(sum3, v4, binOpKind: .Add)
                    return [sum]
                }
            }
            let exports = module.loadExports()
            let res = b.callMethod(module.getExportedMethod(at: 0), on: exports)
            let outputFunc = b.createNamedVariable(forBuiltin: "output")
            b.callFunction(outputFunc, withArgs: [res])
        }
        testForOutput(program: jsProg, runner: runner, outputString: "268\n")
    }

    @Test func testSplicingCustomDescriptorSubtypeIntoTypeGroup() throws {
        let fuzzer = makeMockFuzzer(config: config, environment: JavaScriptEnvironment())
        fuzzer.sync {
            let b = fuzzer.makeBuilder()
            var splicePoint = -1

            b.wasmDefineTypeGroup {
                let described = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)]
                )
                let descriptor = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)],
                    describes: described
                )

                splicePoint = b.indexOfNextInstruction()
                let describedSub = b.wasmDefineStructType(
                    fields: [
                        WasmStructTypeDescription.Field(type: .wasmi32, mutability: true),
                        WasmStructTypeDescription.Field(
                            type: .anyIndexRef, mutability: false),
                    ],
                    indexTypes: [descriptor],
                    superTypeDef: described
                )
                let descriptorSub = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)],
                    superTypeDef: descriptor,
                    describes: describedSub
                )
                return [described, descriptor, describedSub, descriptorSub]
            }

            let donor = b.finalize()

            let hostBuilder = fuzzer.makeBuilder()
            hostBuilder.wasmDefineTypeGroup(recursiveGenerator: {
                #expect(hostBuilder.splice(from: donor, at: splicePoint, mergeDataFlow: false))
            })
            _ = hostBuilder.finalize()
        }
    }

    @Test func testSplicingDownstreamConsumerOfCustomDescriptor() throws {
        let fuzzer = makeMockFuzzer(config: config, environment: JavaScriptEnvironment())
        fuzzer.sync {
            let b = fuzzer.makeBuilder()
            let types = b.wasmDefineTypeGroup {
                let described = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)]
                )
                let descriptor = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)],
                    describes: described
                )
                return [described, descriptor]
            }

            b.buildWasmModule { wasmModule in
                _ = wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, _, _ in
                    let i32 = function.consti32(42)
                    let descriptorInst = function.wasmStructNew(structType: types[1], fields: [i32])
                    _ = function.wasmStructNewDesc(
                        structType: types[0], descriptor: descriptorInst, fields: [i32])
                    return [i32]
                }
            }
            let splicePoint = b.indexOfNextInstruction() - 1

            let donor = b.finalize()

            let hostBuilder = fuzzer.makeBuilder()
            #expect(hostBuilder.splice(from: donor, at: splicePoint))
            _ = hostBuilder.finalize()
        }
    }

    @Test func testConfigureAllCounter() throws {
        let runner = JavaScriptExecutor(withArguments: ["--wasm-js-interop"])!
        let jsProg = buildAndLiftProgram(config: config) { b in
            let protosType = b.wasmDefineTypeGroup {
                [
                    b.wasmDefineArrayType(
                        elementType: .wasmExternRef(), mutability: true, isFinal: true)
                ]
            }[0]
            let funcsType = b.wasmDefineTypeGroup {
                [
                    b.wasmDefineArrayType(
                        elementType: .wasmFuncRef(), mutability: true, isFinal: true)
                ]
            }[0]
            let dataType = b.wasmDefineTypeGroup {
                [b.wasmDefineArrayType(elementType: .wasmPackedI8, mutability: true, isFinal: true)]
            }[0]

            let types = b.wasmDefineTypeGroup {
                let counter = b.wasmDefineStructType(
                    fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)])
                let counterDesc = b.wasmDefineStructType(
                    fields: [
                        WasmStructTypeDescription.Field(type: .wasmExternRef(), mutability: false)
                    ],
                    describes: counter)
                return [counter, counterDesc]
            }
            let counterType = types[0]
            let counterDescType = types[1]

            let counterProto = b.createObject(with: [:])
            let constructors = b.createObject(with: [:])
            let protoGlobal = b.createWasmGlobal(value: .externref, isMutable: true)
            b.setProperty("value", of: protoGlobal, to: counterProto)
            let ctorsGlobal = b.createWasmGlobal(value: .externref, isMutable: true)
            b.setProperty("value", of: ctorsGlobal, to: constructors)

            b.emit(BeginWasmModule())
            let wasmModule = b.currentWasmModule

            let descGlobal = wasmModule.addGlobal(
                wasmGlobal: .indexExactRef, isMutable: true, typeDef: counterDescType)

            let counterRefType = ILType.wasmIndexRef(
                b.type(of: counterType).wasmTypeDefinition!.description!, nullability: true)
            let counterNonNullType = ILType.wasmIndexRef(
                b.type(of: counterType).wasmTypeDefinition!.description!, nullability: false)

            let counterNew = wasmModule.addWasmFunction(with: [.wasmi32] => [counterNonNullType]) {
                function, _, args in
                let desc = function.wasmRefAsNonNull(
                    function.wasmLoadGlobal(globalVariable: descGlobal))
                let inst = function.wasmStructNewDesc(
                    structType: counterType, descriptor: desc, fields: [args[0]])
                return [inst]
            }

            let counterAnswer = wasmModule.addWasmFunction(with: [] => [.wasmi32]) {
                function, _, _ in
                return [function.consti32(42)]
            }

            let counterGet = wasmModule.addWasmFunction(with: [counterRefType] => [.wasmi32]) {
                function, _, args in
                return [function.wasmStructGet(theStruct: args[0], fieldIndex: 0)]
            }

            let counterInc = wasmModule.addWasmFunction(with: [counterRefType] => []) {
                function, _, args in
                let cur = function.wasmStructGet(theStruct: args[0], fieldIndex: 0)
                let next = function.wasmi32BinOp(cur, function.consti32(1), binOpKind: .Add)
                function.wasmStructSet(theStruct: args[0], fieldIndex: 0, value: next)
                return []
            }

            let funcsElem = wasmModule.addElementSegment(
                elements: [counterNew, counterAnswer, counterGet, counterInc],
                elementType: .wasmFuncRef())

            // 1 protoconfig:
            //   parentidx = -1 (0x7f)
            //   1 constructor "Counter" with 1 static method "answer"
            //   2 instance methods: getter "val", method "inc"
            var configBytes: [UInt8] = [
                0x01,  // 1 protoconfig
                0x7F,  // parentidx = -1
                0x01,  // 1 constructor
                0x07,  // "Counter"
            ]
            configBytes += Array("Counter".utf8)
            configBytes += [0x01, 0x00, 0x06]  // 1 static method "answer"
            configBytes += Array("answer".utf8)
            configBytes += [0x02]  // 2 instance methods
            configBytes += [0x01, 0x03] + Array("val".utf8)  // getter "val"
            configBytes += [0x00, 0x03] + Array("inc".utf8)  // method "inc"
            let dataSeg = wasmModule.addDataSegment(segment: configBytes)

            let startFunc = wasmModule.addWasmFunction(with: [] => []) { function, _, _ in
                let proto = function.wasmLoadGlobal(globalVariable: protoGlobal)
                let desc = function.wasmStructNew(structType: counterDescType, fields: [proto])
                function.wasmStoreGlobal(globalVariable: descGlobal, to: desc)

                let protosArr = function.wasmArrayNewFixed(
                    arrayType: protosType, elements: [proto])
                let funcsArr = function.wasmArrayNewElem(
                    arrayType: funcsType, elementSegment: funcsElem,
                    offset: function.consti32(0), size: function.consti32(4))
                let dataArr = function.wasmArrayNewData(
                    arrayType: dataType, dataSegment: dataSeg,
                    offset: function.consti32(0), size: function.consti32(Int32(configBytes.count)))
                let ctors = function.wasmLoadGlobal(globalVariable: ctorsGlobal)
                function.wasmJSPrototypesConfigureAll(
                    prototypes: protosArr, functions: funcsArr, data: dataArr, constructors: ctors)
                return []
            }

            b.emit(EndWasmModule(hasStartFunction: true), withInputs: [startFunc])

            let outputFunc = b.createNamedVariable(forBuiltin: "output")
            let counterCtor = b.getProperty("Counter", of: constructors)
            let c = b.construct(counterCtor, withArgs: [b.loadInt(10)])
            b.callFunction(outputFunc, withArgs: [b.getProperty("val", of: c)])
            b.callMethod("inc", on: c)
            b.callFunction(outputFunc, withArgs: [b.getProperty("val", of: c)])
            b.callFunction(outputFunc, withArgs: [b.testInstanceOf(c, counterCtor)])
            b.callFunction(outputFunc, withArgs: [b.callMethod("answer", on: counterCtor)])
        }
        testForOutput(program: jsProg, runner: runner, outputString: "10\n11\ntrue\n42\n")
    }

    @Test func testConfigureAllWithJSStringBuiltins() throws {
        let runner = JavaScriptExecutor(withArguments: ["--wasm-js-interop"])!
        let jsProg = buildAndLiftProgram(config: config) { b in
            let protosType = b.wasmDefineTypeGroup {
                [
                    b.wasmDefineArrayType(
                        elementType: .wasmExternRef(), mutability: true, isFinal: true)
                ]
            }[0]
            let funcsType = b.wasmDefineTypeGroup {
                [
                    b.wasmDefineArrayType(
                        elementType: .wasmFuncRef(), mutability: true, isFinal: true)
                ]
            }[0]
            let dataType = b.wasmDefineTypeGroup {
                [b.wasmDefineArrayType(elementType: .wasmPackedI8, mutability: true, isFinal: true)]
            }[0]

            let module = b.buildWasmModule { wasmModule in
                let helper = wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, _, _ in
                    let str = function.wasmStringConstant("hello")
                    return [function.wasmJSStringLength(str)]
                }

                wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, _, _ in
                    let protos = function.wasmArrayNewFixed(arrayType: protosType, elements: [])
                    let funcs = function.wasmArrayNewFixed(arrayType: funcsType, elements: [])
                    let data = function.wasmArrayNewFixed(
                        arrayType: dataType, elements: [function.consti32(0)])
                    let ctors = function.wasmRefNull(type: .wasmExternRef())
                    function.wasmJSPrototypesConfigureAll(
                        prototypes: protos, functions: funcs, data: data, constructors: ctors)
                    return function.wasmCallDirect(function: helper, functionArgs: [])
                }
            }

            let exports = module.loadExports()
            let res = b.callMethod(module.getExportedMethod(at: 1), on: exports)
            let outputFunc = b.createNamedVariable(forBuiltin: "output")
            b.callFunction(outputFunc, withArgs: [res])
        }
        testForOutput(program: jsProg, runner: runner, outputString: "5\n")
    }

    @Test func testPrototypeConfigurationEncoding() {
        let counterConfig = WasmPrototypeConfiguration(prototypes: [
            .init(
                constructor: .init(name: "Counter"),
                methods: [
                    .init(kind: .method, name: "get"),
                    .init(kind: .method, name: "inc"),
                ],
                parentIndex: -1)
        ])
        let expected: [UInt8] =
            [0x01, 0x7F, 0x01, 0x07] + Array("Counter".utf8) + [0x00, 0x02, 0x00, 0x03]
            + Array("get".utf8) + [0x00, 0x03] + Array("inc".utf8)
        #expect(counterConfig.encode() == expected)
        #expect(counterConfig.totalFunctionCount == 3)

        // Multi-prototype chain with static methods and getter/setter pair.
        let chainConfig = WasmPrototypeConfiguration(prototypes: [
            .init(
                constructor: .init(
                    name: "Base", staticMethods: [.init(kind: .getter, name: "s")]),
                methods: [
                    .init(kind: .getter, name: "x"),
                    .init(kind: .setter, name: "x"),
                ],
                parentIndex: -1),
            .init(constructor: nil, methods: [], parentIndex: 0),
        ])
        #expect(chainConfig.totalFunctionCount == 4)
        let encoded = chainConfig.encode()
        #expect(encoded.prefix(2) == [0x02, 0x7F])
        // Second protoconfig: parentIndex = 0, 0 constructors, 0 methods.
        #expect(encoded.suffix(3) == [0x00, 0x00, 0x00])
    }

    private func defineConfigureAllArrayTypes(in b: ProgramBuilder) -> (
        protos: Variable, funcs: Variable, data: Variable
    ) {
        let protos = b.wasmDefineTypeGroup {
            [b.wasmDefineArrayType(elementType: .wasmExternRef(), mutability: true, isFinal: true)]
        }[0]
        let funcs = b.wasmDefineTypeGroup {
            [b.wasmDefineArrayType(elementType: .wasmFuncRef(), mutability: true, isFinal: true)]
        }[0]
        let data = b.wasmDefineTypeGroup {
            [b.wasmDefineArrayType(elementType: .wasmPackedI8, mutability: true, isFinal: true)]
        }[0]
        return (protos, funcs, data)
    }

    @Test func testConfigureAllInheritanceAndAccessors() throws {
        let runner = JavaScriptExecutor(withArguments: ["--wasm-js-interop"])!
        let jsProg = buildAndLiftProgram(config: config) { b in
            let arrayTypes = defineConfigureAllArrayTypes(in: b)
            let baseProto = b.createObject(with: [:])
            let subProto = b.createObject(with: [:])
            let constructors = b.createObject(with: [:])

            let module = b.buildWasmModule { wasmModule in
                let valGlobal = wasmModule.addGlobal(wasmGlobal: .wasmi32(7), isMutable: true)
                let noopCtor = wasmModule.addWasmFunction(with: [] => []) { _, _, _ in [] }
                let getVal = wasmModule.addWasmFunction(with: [.wasmExternRef()] => [.wasmi32]) {
                    fn, _, _ in [fn.wasmLoadGlobal(globalVariable: valGlobal)]
                }
                let setVal = wasmModule.addWasmFunction(
                    with: [.wasmExternRef(), .wasmi32] => []
                ) { fn, _, args in
                    fn.wasmStoreGlobal(globalVariable: valGlobal, to: args[1])
                    return []
                }

                let protoConfig = WasmPrototypeConfiguration(prototypes: [
                    .init(
                        constructor: .init(name: "Base"),
                        methods: [
                            .init(kind: .getter, name: "v"),
                            .init(kind: .setter, name: "v"),
                        ],
                        parentIndex: -1),
                    .init(constructor: .init(name: "Sub"), methods: [], parentIndex: 0),
                ])
                let configBytes = protoConfig.encode()
                let dataSeg = wasmModule.addDataSegment(segment: configBytes)

                wasmModule.addWasmFunction(
                    with: [.wasmExternRef(), .wasmExternRef(), .wasmExternRef()] => []
                ) { fn, _, args in
                    let protosArr = fn.wasmArrayNewFixed(
                        arrayType: arrayTypes.protos, elements: [args[0], args[1]])
                    let funcsArr = fn.wasmArrayNewFixed(
                        arrayType: arrayTypes.funcs,
                        elements: [noopCtor, getVal, setVal, noopCtor].map(fn.wasmRefFunc))
                    let dataArr = fn.wasmArrayNewData(
                        arrayType: arrayTypes.data, dataSegment: dataSeg,
                        offset: fn.consti32(0), size: fn.consti32(Int32(configBytes.count)))
                    fn.wasmJSPrototypesConfigureAll(
                        prototypes: protosArr, functions: funcsArr, data: dataArr,
                        constructors: args[2])
                    return []
                }
            }

            let exports = module.loadExports()
            b.callMethod(
                module.getExportedMethod(at: 3), on: exports,
                withArgs: [baseProto, subProto, constructors])

            let outputFunc = b.createNamedVariable(forBuiltin: "output")
            let baseCtor = b.getProperty("Base", of: constructors)
            let subCtor = b.getProperty("Sub", of: constructors)
            let s = b.construct(subCtor)
            b.callFunction(outputFunc, withArgs: [b.getProperty("v", of: s)])
            b.setProperty("v", of: s, to: b.loadInt(99))
            b.callFunction(outputFunc, withArgs: [b.getProperty("v", of: s)])
            b.callFunction(outputFunc, withArgs: [b.testInstanceOf(s, baseCtor)])
            b.callFunction(outputFunc, withArgs: [b.testInstanceOf(s, subCtor)])
        }
        testForOutput(program: jsProg, runner: runner, outputString: "7\n99\ntrue\ntrue\n")
    }

    @Test func testConfiguredMethodOnDescribedStructFromJS() throws {
        let runner = JavaScriptExecutor(withArguments: ["--wasm-js-interop"])!
        let jsProg = buildAndLiftProgram(config: config) { b in
            let arrayTypes = defineConfigureAllArrayTypes(in: b)
            let types = b.wasmDefineTypeGroup {
                let described = b.wasmDefineStructType(
                    fields: [.init(type: .wasmi32, mutability: false)])
                let descriptor = b.wasmDefineStructType(
                    fields: [.init(type: .wasmExternRef(), mutability: false)],
                    describes: described)
                return [described, descriptor]
            }
            let structType = types[0]
            let descriptorType = types[1]
            let structRefType = ILType.wasmIndexRef(
                b.type(of: structType).wasmTypeDefinition!.description!, nullability: false)
            let protoGlobal = b.createWasmGlobal(
                value: .externref, isMutable: false, initialValue: b.createObject(with: [:]))

            b.emit(BeginWasmModule())
            let module = b.currentWasmModule
            let method = module.addWasmFunction(with: [.wasmExternRef()] => [.wasmi32]) {
                f, _, _ in [f.consti32(42)]
            }
            // Returns a struct whose descriptor holds the JS prototype.
            module.addWasmFunction(with: [] => [structRefType]) { f, _, _ in
                let descriptor = f.wasmStructNew(
                    structType: descriptorType,
                    fields: [f.wasmLoadGlobal(globalVariable: protoGlobal)])
                return [
                    f.wasmStructNewDesc(
                        structType: structType, descriptor: descriptor, fields: [f.consti32(7)])
                ]
            }
            // Installs `method` as method "m" on the prototype when the module is instantiated.
            let configBytes = WasmPrototypeConfiguration(prototypes: [
                .init(methods: [.init(kind: .method, name: "m")])
            ]).encode()
            let dataSegment = module.addDataSegment(segment: configBytes)
            let start = module.addWasmFunction(with: [] => []) { f, _, _ in
                let prototypes = f.wasmArrayNewFixed(
                    arrayType: arrayTypes.protos,
                    elements: [f.wasmLoadGlobal(globalVariable: protoGlobal)])
                let functions = f.wasmArrayNewFixed(
                    arrayType: arrayTypes.funcs, elements: [f.wasmRefFunc(method)])
                let data = f.wasmArrayNewData(
                    arrayType: arrayTypes.data, dataSegment: dataSegment,
                    offset: f.consti32(0), size: f.consti32(Int32(configBytes.count)))
                f.wasmJSPrototypesConfigureAll(
                    prototypes: prototypes, functions: functions, data: data,
                    constructors: f.wasmRefNull(type: .wasmExternRef()))
                return []
            }
            b.emit(EndWasmModule(hasStartFunction: true), withInputs: [start])

            let instance = b.callMethod(module.getExportedMethod(at: 1), on: module.loadExports())
            // JS code treats described structs as objects that may have the custom methods.
            #expect(b.type(of: instance).methods.contains("m"))
            b.callFunction(
                b.createNamedVariable(forBuiltin: "output"),
                withArgs: [b.callMethod("m", on: instance)])
        }
        testForOutput(program: jsProg, runner: runner, outputString: "42\n")
    }

    @Test func testConfigureAllExternRefSegmentAndStackElision() throws {
        let runner = JavaScriptExecutor(withArguments: ["--wasm-js-interop"])!
        let configBytes = WasmPrototypeConfiguration(prototypes: [
            .init(methods: [.init(kind: .method, name: "m")])
        ]).encode()
        let jsProg = buildAndLiftProgram(config: config) { b in
            let arrayTypes = defineConfigureAllArrayTypes(in: b)
            let proto = b.createObject(with: [:])
            let protoGlobal = b.createWasmGlobal(
                value: .externref, isMutable: false, initialValue: proto)
            let ctorsGlobal = b.createWasmGlobal(
                value: .externref, isMutable: false, initialValue: b.createObject(with: [:]))

            b.emit(BeginWasmModule())
            let module = b.currentWasmModule
            let method = module.addWasmFunction(with: [.wasmExternRef()] => [.wasmi32]) {
                f, _, _ in [f.consti32(42)]
            }
            let protosSeg = module.addElementSegment(
                elements: [protoGlobal], elementType: .wasmExternRef())
            let funcsSeg = module.addElementSegment(
                elements: [method], elementType: .wasmFuncRef())
            let dataSeg = module.addDataSegment(segment: configBytes)
            let start = module.addWasmFunction(with: [] => []) { f, _, _ in
                let protos = f.wasmArrayNewElem(
                    arrayType: arrayTypes.protos, elementSegment: protosSeg,
                    offset: f.consti32(0), size: f.consti32(1))
                let funcs = f.wasmArrayNewElem(
                    arrayType: arrayTypes.funcs, elementSegment: funcsSeg,
                    offset: f.consti32(0), size: f.consti32(1))
                let data = f.wasmArrayNewData(
                    arrayType: arrayTypes.data, dataSegment: dataSeg,
                    offset: f.consti32(0), size: f.consti32(Int32(configBytes.count)))
                let ctors = f.wasmLoadGlobal(globalVariable: ctorsGlobal)
                f.wasmJSPrototypesConfigureAll(
                    prototypes: protos, functions: funcs, data: data, constructors: ctors)
                return []
            }
            b.emit(EndWasmModule(hasStartFunction: true), withInputs: [start])

            b.callFunction(
                b.createNamedVariable(forBuiltin: "output"),
                withArgs: [b.callMethod("m", on: proto)])
        }
        // Verify zero local.set/local.get spills between the array.new_* and call instructions
        // so V8 Liftoff's PrototypeSetupSequenceDetector matches the start function body.
        let flatBytes = jsProg.components(separatedBy: .whitespacesAndNewlines).joined()
        let dataLenHex = String(format: "0x%02X", configBytes.count)
        let fastPathRegex = try Regex(
            "0x41,0x00,0x41,0x01,0xFB,0x0A,0x[0-9A-F]{2},0x00,"
                + "0x41,0x00,0x41,0x01,0xFB,0x0A,0x[0-9A-F]{2},0x01,"
                + "0x41,0x00,0x41,\(dataLenHex),0xFB,0x09,0x[0-9A-F]{2},0x00,"
                + "0x23,0x01,0x10,0x00,0x0B")
        #expect(flatBytes.contains(fastPathRegex))
        testForOutput(program: jsProg, runner: runner, outputString: "42\n")
    }
}
