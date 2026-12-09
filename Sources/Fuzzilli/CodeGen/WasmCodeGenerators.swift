// Copyright 2024 Google LLC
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

//
// Wasm Code generators.
//
// These Generators all relate to Wasm and either use the WebAssembly object or
// insert one or more instructions into a wasm module.
//
private func generateBranchOnCast(
    b: ProgramBuilder,
    sourceVar: Variable,
    targetRefType: ILType,
    typeDef: Variable?,
    to label: Variable,
    args: [Variable],
    branchOnCastFail: Bool
) {
    let function = b.currentWasmModule.currentWasmFunction

    let unlinkedTargetRefType: ILType
    if typeDef != nil && !targetRefType.wasmReferenceType!.isAbstract() {
        let isExact = targetRefType.wasmReferenceType!.kind.isExact
        unlinkedTargetRefType = ILType.wasmRef(
            .Index(isExact: isExact),
            nullability: targetRefType.wasmReferenceType!.nullability)
    } else {
        unlinkedTargetRefType = targetRefType
    }

    if branchOnCastFail {
        function.wasmBranchOnCastFail(
            sourceVar, targetRefType: unlinkedTargetRefType, to: label, args: args, typeDef: typeDef
        )
    } else {
        function.wasmBranchOnCast(
            sourceVar, targetRefType: unlinkedTargetRefType, to: label, args: args, typeDef: typeDef
        )
    }
}

private func chooseWasmFunctionSignatureDef(in b: ProgramBuilder) -> Variable {
    let isJsCompatible = probability(0.9)
    if probability(0.9),
        let typeGroupSignature = b.randomWasmFunctionSignatureTypeDef(
            isJsCompatible: isJsCompatible)
    {
        // Unlike ad hoc signatures, signature types defined in type groups can have
        // super and sub types.
        return typeGroupSignature
    } else {
        // TODO(mliedtke): If we want to allow non-nullable types, we'll need to ensure
        // that we are able to also generate them in all cases and contexts.
        let (signature, indexTypes) = b.randomWasmGcSignature(
            allowNonNullable: false, isJsCompatible: isJsCompatible)
        return b.wasmDefineAdHocSignatureType(
            signature: signature, indexTypes: indexTypes)
    }
}

public func wasmCodeGenerators(enableCustomDescriptors: Bool) -> [CodeGenerator] {
    return WasmCodeGenerators
        + [wasmTypeGroupWithAllTypesGenerator(withCustomDescriptors: enableCustomDescriptors)]
        + (enableCustomDescriptors ? wasmCustomDescriptorsCodeGenerators : [])
}

private func wasmTypeGroupWithAllTypesGenerator(withCustomDescriptors: Bool) -> CodeGenerator {
    let typeDefinitionGenerators: [GeneratorStub] =
        [
            wasmArrayTypeGenerator(),
            wasmStructTypeGenerator(),
            wasmSignatureTypeGenerator(),
        ] + (withCustomDescriptors ? [wasmCustomDescriptorsStructTypesGenerator()] : [])

    let producedTypes: [GeneratorStub.Constraint] =
        [
            .init(.wasmTypeDef(), .IsWasmArray),
            .init(.wasmTypeDef(), .IsWasmStruct),
            .init(.wasmTypeDef(), .IsWasmFunction),
        ]
        + (withCustomDescriptors
            ? [
                .init(.wasmTypeDef(), .IsWasmStructWithDescriptor),  // The described struct
                .init(.wasmTypeDef(), .IsWasmStruct),  // The descriptor struct
            ] : [])

    return CodeGenerator(
        "WasmTypeGroupWithAllTypesGenerator",
        useInPrefix: true,
        [
            GeneratorStub(
                "WasmTypeGroupBeginGenerator",
                provides: [.wasmTypeGroup]
            ) { b in
                b.emit(WasmBeginTypeGroup())
            }
        ] + typeDefinitionGenerators + [
            GeneratorStub(
                "WasmTypeGroupEndGenerator",
                inContext: .single(.wasmTypeGroup),
                producesComplex: producedTypes
            ) { b in
                b.wasmEndTypeGroup()
            }
        ])
}

public let WasmCodeGenerators: [CodeGenerator] = [

    /// Wasm related generators in JavaScript

    CodeGenerator(
        "WasmGlobalGenerator",
        inContext: .single(.javascript),
        produces: [ObjectGroup.jsWasmGlobal.instanceType], useInPrefix: true
    ) { b in
        let value = b.randomWasmGlobal(forContext: .javascript)
        var initialValue: Variable? = nil
        switch value {
        case .i31ref:
            if probability(0.5) {
                initialValue = b.loadInt(b.randomI31())
            }
        case .externref, .anyref:
            // Wrap JS objects in externref/anyref globals, so that Wasm can e.g. use them as
            // prototypes for structs with custom descriptors.
            if b.hasVisibleJsVariables && probability(0.8) {
                initialValue = b.randomVariable(forUseAs: .object())
            }
        case .wasmi32:
            if b.hasVisibleJsVariables && probability(0.5) {
                initialValue = b.randomVariable(ofType: .integer)
            }
        case .wasmf32, .wasmf64:
            if b.hasVisibleJsVariables && probability(0.5) {
                initialValue = b.randomVariable(ofType: .number)
            }
        case .wasmi64:
            if b.hasVisibleJsVariables && probability(0.5) {
                initialValue = b.randomVariable(ofType: .bigint)
            }
        default:
            break
        }
        b.createWasmGlobal(value: value, isMutable: probability(0.5), initialValue: initialValue)
    },

    CodeGenerator(
        "WasmMemoryGenerator",
        inContext: .single(.javascript),
        produces: [ObjectGroup.jsWasmMemory.instanceType], useInPrefix: true
    ) { b in
        let minPages = Int.random(in: 0..<10)
        let isShared = probability(0.5)
        let isMemory64 = probability(0.5)
        var maxPages: Int? = nil
        if isShared || probability(0.5) {
            maxPages = Int.random(
                in: minPages...WasmConstants.specMaxWasmMemPages(isMemory64: isMemory64))
        }
        b.createWasmMemory(
            minPages: minPages, maxPages: maxPages, isShared: isShared, isMemory64: isMemory64)
    },

    CodeGenerator(
        "WasmTableGenerator",
        inContext: .single(.javascript),
        produces: [ObjectGroup.wasmTable.instanceType], useInPrefix: true
    ) { b in
        let elementType: ILType = chooseUniform(from: [
            .wasmFuncRef(), .wasmExternRef(), .wasmI31Ref(), .wasmAnyRef(), .wasmEqRef(),
            .wasmStructRef(), .wasmArrayRef(),
        ])
        let minSize = Int.random(in: 0..<100)
        var maxSize: Int? = nil
        if probability(0.5) {
            maxSize = Int.random(in: minSize..<minSize + 1_000)
        }
        b.createWasmTable(
            elementType: elementType, limits: Limits(min: minSize, max: maxSize),
            isTable64: probability(0.5))
    },

    CodeGenerator(
        "WasmTagGenerator",
        inContext: .single(.javascript),
        produces: [.object(ofGroup: "WasmTag")], useInPrefix: true
    ) { b in
        if probability(0.5) {
            b.createWasmJSTag()
        } else {
            b.createWasmTag(parameterTypes: b.randomTagParametersJs())
        }
    },
    //
    // Wasm Module Generator, this is fairly important as it creates the context necessary to run the Wasm CodeGenerators.
    CodeGenerator(
        "WasmModuleGenerator",
        [
            GeneratorStub(
                "WasmModuleBeginGenerator",
                inContext: .single(.javascript),
                provides: [.wasm]
            ) { b in
                // Generate a type group if none is in scope so that WasmGC operations have type
                // definitions available if needed.
                if !b.hasVisibleVariables || b.randomWasmTypeDef() == nil {
                    b.wasmDefineTypeGroup {
                        b.buildRecursive(n: 5)
                    }
                }
                b.emit(BeginWasmModule())
            },
            GeneratorStub(
                "WasmModuleEndGenerator",
                inContext: .single(.wasm),
                produces: [.object(ofGroup: "_fuzz_WasmExports0")]
            ) { b in
                let module = b.currentWasmModule
                let shouldCallExports = probability(0.5)
                // Most modules should have at least one function.
                if (shouldCallExports || probability(0.5)) && module.getExportedMethods().isEmpty {
                    module.addWasmFunction(signature: chooseWasmFunctionSignatureDef(in: b)) {
                        function, _, _ in
                        b.buildRecursive(n: defaultWasmFunctionCodeGenerationAmount)
                        return function.signature.outputTypes.map(function.findOrGenerateWasmVar)
                    }
                }

                let startFunction =
                    module.preferredStartFunction
                    ?? (Bool.random() ? nil : b.randomWasmStartFunction())

                if let startFunction {
                    b.emit(EndWasmModule(hasStartFunction: true), withInputs: [startFunction])
                } else {
                    b.emit(EndWasmModule(hasStartFunction: false))
                }

                let exports = module.loadExports()
                if shouldCallExports,
                    let (methodName, signature) = module.getExportedMethods().randomElement()
                {
                    // Hide exports so recursive code generation during argument generation cannot
                    // reassign it and clobber its _fuzz_WasmExports type.
                    b.hide(exports)
                    let args = b.findOrGenerateArguments(forSignature: signature)
                    b.unhide(exports)
                    b.callMethod(methodName, on: exports, withArgs: args)
                }
            },
        ]),

    CodeGenerator(
        "WasmTypeGroupGenerator",
        [
            GeneratorStub(
                "WasmTypeGroupBeginGenerator",
                provides: [.wasmTypeGroup]
            ) { b in
                b.emit(WasmBeginTypeGroup())
            },
            GeneratorStub(
                "WasmTypeGroupEndGenerator",
                inContext: .single(.wasmTypeGroup)
            ) { b in
                b.wasmEndTypeGroup()
            },
        ]),

    CodeGenerator("WasmArrayTypeGenerator", [wasmArrayTypeGenerator()]),
    CodeGenerator("WasmStructTypeGenerator", [wasmStructTypeGenerator()]),
    CodeGenerator("WasmSignatureTypeGenerator", [wasmSignatureTypeGenerator()]),

    CodeGenerator(
        "WasmSelfReferenceGenerator", inContext: .single(.wasmTypeGroup),
        produces: [.wasmSelfReference()]
    ) { b in
        b.wasmDefineForwardOrSelfReference()
    },

    CodeGenerator("WasmForwardReferenceGenerator", inContext: .single(.wasmTypeGroup)) { b in
        // TODO(cffsmith): think about this.
        b.wasmDefineAndResolveForwardReference { b.buildRecursive(n: defaultCodeGenerationAmount) }
    },

    CodeGenerator(
        "WasmArrayNewGenerator",
        inContext: .single(.wasmFunction),
        inputs: .requiredComplex(.init(.wasmTypeDef(), .IsWasmArray)),
        producesComplex: [.init(.anyNonNullableIndexRef, .IsWasmArray)]
    ) { b, arrayType in
        if let typeDesc = b.type(of: arrayType).wasmTypeDefinition?.description
            as? WasmArrayTypeDescription
        {
            let function = b.currentWasmModule.currentWasmFunction
            let elementType = typeDesc.elementType.unpacked()
            var choices: [() -> Void] = []
            if let element = b.randomVariable(ofType: elementType) {
                choices.append {
                    let elements = (0..<Int.random(in: 0...10)).map { _ in
                        b.randomVariable(ofType: elementType)!
                    }
                    function.wasmArrayNewFixed(arrayType: arrayType, elements: elements)
                }
                choices.append {
                    let size = function.consti32(Int32(b.randomSize(upTo: 0x1000)))
                    function.wasmArrayNew(arrayType: arrayType, element: element, size: size)
                }
            }
            if typeDesc.elementType.isWasmDefaultable {
                choices.append {
                    let size = function.consti32(Int32(b.randomSize(upTo: 0x1000)))
                    function.wasmArrayNewDefault(arrayType: arrayType, size: size)
                }
            }
            if choices.isEmpty {
                // Not defaultable and doesn't have an element available, so construct empty array.
                function.wasmArrayNewFixed(arrayType: arrayType, elements: [])
            } else {
                chooseUniform(from: choices)()
            }
        }
    },

    CodeGenerator(
        "WasmArrayNewDataGenerator",
        inContext: .single(.wasmFunction),
        inputs: .requiredComplex(.init(.wasmTypeDef(), .IsWasmArray), .init(.wasmDataSegment()))
    ) { b, _, dataSegment in
        let dataSegmentTypeInfo = b.type(of: dataSegment).wasmDataSegmentType!
        if dataSegmentTypeInfo.isDropped {
            return
        }

        // array.new_data requires an array type with non-reference elements.
        let maybeArrayType = b.findVariable { v in
            let typeDesc =
                b.type(of: v).wasmTypeDefinition?.description as? WasmArrayTypeDescription
            return typeDesc?.elementType.isWasmReferenceType == false
        }
        guard let arrayType = maybeArrayType else { return }

        let typeDesc =
            b.type(of: arrayType).wasmTypeDefinition!.description as! WasmArrayTypeDescription
        let elementByteSize = typeDesc.elementType.wasmByteSize!
        let function = b.currentWasmModule.currentWasmFunction

        let segmentLength = Int64(dataSegmentTypeInfo.segmentLength)
        let offsetValue = b.randomNonNegativeIndex(upTo: segmentLength)
        let offset = function.consti32(Int32(offsetValue))

        let maxElements = max(0, (segmentLength - offsetValue) / Int64(elementByteSize))
        let size = function.consti32(Int32(b.randomSize(upTo: min(maxElements, 0x1000))))

        function.wasmArrayNewData(
            arrayType: arrayType, dataSegment: dataSegment, offset: offset, size: size)
    },

    CodeGenerator(
        "WasmArrayNewElemGenerator",
        inContext: .single(.wasmFunction),
        inputs: .requiredComplex(.init(.wasmTypeDef(), .IsWasmArray), .init(.wasmElementSegment()))
    ) { b, _, elementSegment in
        let elementSegmentTypeInfo = b.type(of: elementSegment).wasmElementSegmentType!
        if elementSegmentTypeInfo.isDropped {
            return
        }

        // Element segments currently only hold funcrefs, so the array's element type must also be funcref.
        // TODO(bettscheider): Support non-funcref element segments and arrays in array.new_elem.
        let maybeArrayType = b.findVariable { v in
            let typeDesc =
                b.type(of: v).wasmTypeDefinition?.description as? WasmArrayTypeDescription
            return typeDesc?.elementType == .wasmFuncRef()
        }
        guard let arrayType = maybeArrayType else { return }

        let function = b.currentWasmModule.currentWasmFunction

        let segmentLength = Int64(elementSegmentTypeInfo.segmentLength)
        let offsetValue = b.randomNonNegativeIndex(upTo: segmentLength)
        let offset = function.consti32(Int32(offsetValue))

        let maxElements = segmentLength - offsetValue
        let size = function.consti32(Int32(b.randomSize(upTo: min(maxElements, 0x1000))))

        function.wasmArrayNewElem(
            arrayType: arrayType, elementSegment: elementSegment, offset: offset, size: size)
    },

    // We use false nullability so we do not invoke null traps.
    // TODO(manoskouk): Express that only array types are .required (same with all relevant array and struct generators below).
    // TODO: make this produce an .wasmi32?
    CodeGenerator(
        "WasmArrayLengthGenerator", inContext: .single(.wasmFunction),
        inputs: .requiredComplex(.init(.anyNonNullableIndexRef, .IsWasmArray))
    ) { b, array in
        guard case .Index(let desc, _) = b.type(of: array).wasmReferenceType!.kind
        else {
            fatalError("unreachable: array.len input not an Index")
        }
        if !(desc.get() is WasmArrayTypeDescription) { return }
        let function = b.currentWasmModule.currentWasmFunction
        function.wasmArrayLen(array)
    },

    // We use false nullability so we do not invoke null traps.
    CodeGenerator(
        "WasmArrayGetGenerator", inContext: .single(.wasmFunction),
        inputs: .requiredComplex(.init(.anyNonNullableIndexRef, .IsWasmArray))
    ) { b, array in
        guard case .Index(let desc, _) = b.type(of: array).wasmReferenceType!.kind
        else {
            fatalError("unreachable: array.get input not an Index")
        }
        if !(desc.get() is WasmArrayTypeDescription) {
            fatalError("unreachable: array.get input not an array")
        }
        let function = b.currentWasmModule.currentWasmFunction
        // TODO(mliedtke): Track array length and use other indices as well.
        let index = function.consti32(0)
        function.wasmArrayGet(array: array, index: index, isSigned: Bool.random())
    },

    // We use false nullability so we do not invoke null traps.
    CodeGenerator(
        "WasmArraySetGenerator", inContext: .single(.wasmFunction),
        inputs: .requiredComplex(.init(.anyNonNullableIndexRef, .IsWasmArray))
    ) { b, array in
        guard case .Index(let desc, _) = b.type(of: array).wasmReferenceType!.kind
        else {
            fatalError("unreachable: array.set input not an Index")
        }
        guard let arrayType = desc.get()! as? WasmArrayTypeDescription else {
            fatalError("unreachable: array.set input not an array")
        }
        guard arrayType.mutability else { return }
        let inputType = arrayType.elementType.unpacked()
        let function = b.currentWasmModule.currentWasmFunction
        guard
            let element = b.randomVariable(ofType: inputType)
                ?? function.generateRandomWasmVar(ofType: inputType)
        else { return }
        // TODO(mliedtke): Track array length and use other indices as well.
        let index = function.consti32(0)
        function.wasmArraySet(array: array, index: index, element: element)
    },

    CodeGenerator(
        "WasmArrayInitDataGenerator", inContext: .single(.wasmFunction),
        inputs: .requiredComplex(
            .init(.anyNonNullableIndexRef, .IsWasmArray), .init(.wasmDataSegment()))
    ) { b, _, dataSegment in
        let dataSegmentTypeInfo = b.type(of: dataSegment).wasmDataSegmentType!
        if dataSegmentTypeInfo.isDropped {
            return
        }

        // array.init_data requires a mutable array with non-reference elements.
        let maybeArray = b.findVariable { v in
            guard
                let refType = b.type(of: v).wasmReferenceType,
                !refType.nullability,
                case .Index(let desc, _) = refType.kind,
                let arrayType = desc.get() as? WasmArrayTypeDescription
            else {
                return false
            }
            return arrayType.mutability && !arrayType.elementType.isWasmReferenceType
        }
        guard let array = maybeArray else { return }

        guard case .Index(let desc, _) = b.type(of: array).wasmReferenceType!.kind,
            let arrayType = desc.get() as? WasmArrayTypeDescription
        else {
            fatalError("unreachable: array.init_data input not an array")
        }

        let elementByteSize = arrayType.elementType.wasmByteSize!
        let function = b.currentWasmModule.currentWasmFunction

        // TODO(mliedtke): Track array length and use other indices as well.
        let arrayIndex = function.consti32(0)

        let segmentLength = Int64(dataSegmentTypeInfo.segmentLength)
        let dataOffsetValue = b.randomNonNegativeIndex(upTo: segmentLength)
        let dataOffset = function.consti32(Int32(dataOffsetValue))

        let maxElements = max(0, (segmentLength - dataOffsetValue) / Int64(elementByteSize))
        var size = function.consti32(Int32(b.randomSize(upTo: min(maxElements, 0x1000))))
        // The array length is not tracked statically, so in most cases clamp the size to the
        // array length at runtime to avoid traps.
        if probability(0.9) {
            let arrayLength = function.wasmArrayLen(array)
            let fits = function.wasmi32CompareOp(size, arrayLength, using: .Le_u)
            size = function.wasmSelect(on: fits, trueValue: size, falseValue: arrayLength)
        }

        function.wasmArrayInitData(
            array: array, arrayIndex: arrayIndex, dataSegment: dataSegment,
            dataOffset: dataOffset, size: size)
    },

    CodeGenerator(
        "WasmArrayInitElemGenerator", inContext: .single(.wasmFunction),
        inputs: .requiredComplex(
            .init(.anyNonNullableIndexRef, .IsWasmArray), .init(.wasmElementSegment()))
    ) { b, _, elementSegment in
        let elementSegmentTypeInfo = b.type(of: elementSegment).wasmElementSegmentType!
        if elementSegmentTypeInfo.isDropped {
            return
        }

        // array.init_elem requires a mutable array. Element segments currently only hold funcrefs,
        // so the array's element type must also be funcref.
        // TODO(bettscheider): Support non-funcref element segments and arrays in array.init_elem.
        let maybeArray = b.findVariable { v in
            guard
                let refType = b.type(of: v).wasmReferenceType,
                !refType.nullability,
                case .Index(let desc, _) = refType.kind,
                let arrayType = desc.get() as? WasmArrayTypeDescription
            else {
                return false
            }
            return arrayType.mutability && arrayType.elementType == .wasmFuncRef()
        }
        guard let array = maybeArray else { return }

        let function = b.currentWasmModule.currentWasmFunction

        // TODO(mliedtke): Track array length and use other indices as well.
        let arrayIndex = function.consti32(0)

        let segmentLength = Int64(elementSegmentTypeInfo.segmentLength)
        let elementOffsetValue = b.randomNonNegativeIndex(upTo: segmentLength)
        let elementOffset = function.consti32(Int32(elementOffsetValue))

        let maxElements = segmentLength - elementOffsetValue
        var size = function.consti32(Int32(b.randomSize(upTo: min(maxElements, 0x1000))))
        // The array length is not tracked statically, so in most cases clamp the size to the
        // array length at runtime to avoid traps.
        if probability(0.9) {
            let arrayLength = function.wasmArrayLen(array)
            let fits = function.wasmi32CompareOp(size, arrayLength, using: .Le_u)
            size = function.wasmSelect(on: fits, trueValue: size, falseValue: arrayLength)
        }

        function.wasmArrayInitElem(
            array: array, arrayIndex: arrayIndex, elementSegment: elementSegment,
            elementOffset: elementOffset, size: size)
    },

    CodeGenerator(
        "WasmStructNewGenerator", inContext: .single(.wasmFunction),
        inputs: .requiredComplex(.init(.wasmTypeDef(), .IsWasmStruct)),
        producesComplex: [.init(.anyNonNullableIndexRef, .IsWasmStruct)]
    ) { b, structType in
        guard
            let typeDesc = b.type(of: structType).wasmTypeDefinition?.description
                as? WasmStructTypeDescription
        else {
            fatalError("Invalid type description for \(b.type(of: structType))")
        }
        let function = b.currentWasmModule.currentWasmFunction
        var initial_fields: [Variable] = []
        for field in typeDesc.fields {
            let fieldType = field.type.unpacked()
            let fieldValue = function.findOrGenerateWasmVar(ofType: fieldType)
            initial_fields.append(fieldValue)
        }

        if let descriptorDesc = typeDesc.descriptor {
            let descriptorType = ILType.wasmIndexRef(
                descriptorDesc, nullability: false, isExact: true)
            let descriptorVar = function.findOrGenerateWasmVar(ofType: descriptorType)

            function.wasmStructNewDesc(
                structType: structType, descriptor: descriptorVar, fields: initial_fields)
        } else {
            function.wasmStructNew(structType: structType, fields: initial_fields)
        }
    },

    CodeGenerator(
        "WasmStructNewDefaultGenerator", inContext: .single(.wasmFunction),
        inputs: .requiredComplex(.init(.wasmTypeDef(), .IsWasmStruct)),
        producesComplex: [.init(.anyNonNullableIndexRef, .IsWasmStruct)]
    ) { b, structType in
        guard
            let typeDesc = b.type(of: structType).wasmTypeDefinition?.description
                as? WasmStructTypeDescription
        else {
            fatalError("Invalid type description for \(b.type(of: structType))")
        }
        let function = b.currentWasmModule.currentWasmFunction
        guard typeDesc.isDefaultable() else {
            fatalError("Non-defaultable type in Wasm struct fields \(typeDesc)")
        }

        if let descriptorDesc = typeDesc.descriptor {
            let descriptorType = ILType.wasmIndexRef(
                descriptorDesc, nullability: false, isExact: true)
            let descriptorVar = function.findOrGenerateWasmVar(ofType: descriptorType)

            function.wasmStructNewDefaultDesc(structType: structType, descriptor: descriptorVar)
        } else {
            function.wasmStructNewDefault(structType: structType)
        }
    },

    CodeGenerator(
        "WasmStructGetGenerator",
        inContext: .single(.wasmFunction),
        inputs: .requiredComplex(.init(.anyNonNullableIndexRef, .IsWasmStruct))
    ) { b, theStruct in
        guard case .Index(let desc, _) = b.type(of: theStruct).wasmReferenceType!.kind
        else {
            fatalError("unreachable: struct.get input not an Index")
        }
        guard let structType = desc.get()! as? WasmStructTypeDescription else {
            fatalError("input is not a struct type but \(b.type(of: theStruct))")
        }
        let function = b.currentWasmModule.currentWasmFunction

        if let fieldIndex = (0..<structType.fields.count).randomElement() {
            function.wasmStructGet(
                theStruct: theStruct, fieldIndex: fieldIndex, isSigned: Bool.random())
        }
    },

    CodeGenerator(
        "WasmStructSetGenerator", inContext: .single(.wasmFunction),
        inputs: .requiredComplex(.init(.anyNonNullableIndexRef, .IsWasmStruct)),
    ) { b, theStruct in
        guard case .Index(let desc, _) = b.type(of: theStruct).wasmReferenceType!.kind
        else {
            fatalError("unreachable: struct.set input not an Index")
        }
        guard let structType = desc.get()! as? WasmStructTypeDescription else {
            fatalError("Invalid type description for \(b.type(of: theStruct))")
        }
        guard
            let fieldWithIndex = structType.fields.enumerated().filter({ (offset, field) in
                field.mutability
            }).randomElement()
        else { return }
        let function = b.currentWasmModule.currentWasmFunction
        let inputType = fieldWithIndex.element.type.unpacked()
        guard
            let newValue = b.randomVariable(ofType: inputType)
                ?? function.generateRandomWasmVar(ofType: inputType)
        else { return }
        function.wasmStructSet(
            theStruct: theStruct, fieldIndex: fieldWithIndex.offset,
            value: newValue)
    },

    // TODO(pawkra): add shared variant.
    CodeGenerator("WasmRefNullGenerator", inContext: .single(.wasmFunction)) { b in
        let function = b.currentWasmModule.currentWasmFunction
        if let typeDef = (b.findVariable { b.type(of: $0).Is(.wasmTypeDef()) }),
            probability(0.5)
        {
            function.wasmRefNull(typeDef: typeDef)
        } else {
            function.wasmRefNull(
                type: .wasmRef(
                    .Abstract(
                        HeapTypeInfo(
                            chooseUniform(from: WasmAbstractHeapType.allCases), shared: false)),
                    nullability: true))
        }
    },

    CodeGenerator(
        "WasmRefIsNullGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmGenericRef)
    ) { b, ref in
        b.currentWasmModule.currentWasmFunction.wasmRefIsNull(ref)
    },

    CodeGenerator(
        "WasmRefAsNonNullGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmGenericRef)
    ) { b, ref in
        b.currentWasmModule.currentWasmFunction.wasmRefAsNonNull(ref)
    },

    CodeGenerator(
        "WasmRefFuncGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmFunctionDef())
    ) { b, function in
        b.currentWasmModule.currentWasmFunction.wasmRefFunc(function)
    },

    CodeGenerator(
        "WasmRefEqGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmEqRef(), .wasmEqRef()),
        produces: [.wasmi32]
    ) { b, lhs, rhs in
        b.currentWasmModule.currentWasmFunction.wasmRefEq(lhs, rhs)
    },

    // TODO(pawkra): add shared variant.
    CodeGenerator(
        "WasmRefI31Generator", inContext: .single(.wasmFunction), inputs: .required(.wasmi32),
        produces: [.wasmI31Ref()]
    ) { b, value in
        b.currentWasmModule.currentWasmFunction.wasmRefI31(value, shared: false)
    },

    // TODO(pawkra): add shared variant.
    CodeGenerator(
        "WasmI31GetGenerator", inContext: .single(.wasmFunction), inputs: .required(.wasmI31Ref())
    ) { b, ref in
        b.currentWasmModule.currentWasmFunction.wasmI31Get(ref, isSigned: Bool.random())
    },

    // TODO(pawkra): add shared variant.
    CodeGenerator(
        "WasmAnyConvertExternGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmExternRef())
    ) { b, ref in
        b.currentWasmModule.currentWasmFunction.wasmAnyConvertExtern(ref)
    },

    // TODO(pawkra): add shared variant.
    CodeGenerator(
        "WasmExternConvertAnyGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmAnyRef()), produces: [.wasmExternRef()]
    ) { b, ref in
        b.currentWasmModule.currentWasmFunction.wasmExternConvertAny(ref)
    },

    CodeGenerator(
        "WasmRefTestGenerator", inContext: .single(.wasmFunction),
        inputs: .requiredComplex(.init(.wasmTypeDef())),
        produces: [.wasmi32]
    ) { b, typeDef in
        guard
            let abstractType =
                b.type(of: typeDef).wasmTypeDefinition?.description?.abstractHeapSupertype?.heapType
                as? WasmAbstractHeapType
        else { fatalError("Invalid type description for \(b.type(of: typeDef))") }
        let function = b.currentWasmModule.currentWasmFunction
        let variable =
            switch abstractType {
            case .WasmFunc, .WasmNoFunc:
                function.findOrGenerateWasmVar(ofType: .wasmFuncRef())
            case .WasmArray, .WasmStruct:
                function.findOrGenerateWasmVar(ofType: .wasmAnyRef())
            default:
                fatalError("The type \(abstractType) shouldn't have a definition")
            }
        let isExact = b.fuzzer.config.enableCustomDescriptors && probability(0.5)
        let refType = ILType.wasmRef(.Index(isExact: isExact), nullability: Bool.random())
        function.wasmRefTest(variable, refType: refType, typeDef: typeDef)
    },

    CodeGenerator(
        "WasmRefTestAbstractGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmGenericRef),
        produces: [.wasmi32]
    ) { b, ref in
        let function = b.currentWasmModule.currentWasmFunction
        let abstractType =
            switch b.type(of: ref).wasmReferenceType!.kind {
            case .Abstract(let heapTypeInfo):
                heapTypeInfo.heapType
            case .Index(let desc, _):
                desc.get()!.abstractHeapSupertype!.heapType
            }
        let sameHierarchy = WasmAbstractHeapType.allCases.filter {
            $0 != abstractType && $0.inSameHierarchy(abstractType)
        }
        guard sameHierarchy.count > 0
        else { fatalError("The type \(abstractType) doesn't belong in any hierarchy") }

        let chosenType = chooseUniform(from: sameHierarchy)
        function.wasmRefTest(
            ref,
            refType: .wasmRef(
                .Abstract(HeapTypeInfo(chosenType, shared: false)), nullability: Bool.random())
        )
    },

    CodeGenerator(
        "WasmRefCastGenerator", inContext: .single(.wasmFunction),
        inputs: .requiredComplex(.init(.wasmTypeDef())),
        produces: [.wasmGenericRef]
    ) { b, typeDef in
        guard
            let abstractType =
                b.type(of: typeDef).wasmTypeDefinition?.description?.abstractHeapSupertype?.heapType
                as? WasmAbstractHeapType
        else { fatalError("Invalid type description for \(b.type(of: typeDef))") }
        let function = b.currentWasmModule.currentWasmFunction
        let variable =
            switch abstractType {
            case .WasmFunc, .WasmNoFunc:
                function.findOrGenerateWasmVar(ofType: .wasmFuncRef())
            case .WasmArray, .WasmStruct:
                function.findOrGenerateWasmVar(ofType: .wasmAnyRef())
            default:
                fatalError("The type \(abstractType) shouldn't have a definition")
            }

        let isExact = b.fuzzer.config.enableCustomDescriptors && probability(0.5)
        let refType = ILType.wasmRef(.Index(isExact: isExact), nullability: probability(0.5))
        function.wasmRefCast(variable, refType: refType, typeDef: typeDef)
    },

    CodeGenerator(
        "WasmRefCastAbstractGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmGenericRef),
        produces: [.wasmGenericRef]
    ) { b, ref in
        let function = b.currentWasmModule.currentWasmFunction
        let heapType =
            switch b.type(of: ref).wasmReferenceType!.kind {
            case .Abstract(let heapTypeInfo):
                heapTypeInfo.heapType
            case .Index(let desc, _):
                desc.get()!.abstractHeapSupertype!.heapType
            }
        let incompatible: [WasmAbstractHeapType] = [.WasmStruct, .WasmArray, .WasmI31]
        let chosenType = chooseUniform(
            from: WasmAbstractHeapType.allCases.filter {
                $0 != heapType && $0.inSameHierarchy(heapType)
                    && (  // 90% of the time it won't contain two incompatible types
                        probability(0.1)
                        || !(incompatible.contains($0) && incompatible.contains(heapType)))
            }
        )
        // TODO(pawkra): add shared variant.
        let newType = ILType.wasmRef(
            .Abstract(HeapTypeInfo(chosenType, shared: false)), nullability: Bool.random())
        function.wasmRefCast(ref, refType: newType)
    },

    // Primitive Value Generators

    CodeGenerator(
        "WasmLoadi32Generator",
        inContext: .single(.wasmFunction),
        produces: [.wasmi32]
    ) { b in
        let function = b.currentWasmModule.currentWasmFunction
        function.consti32(Int32(truncatingIfNeeded: b.randomInt()))
    },

    CodeGenerator(
        "WasmLoadi64Generator",
        inContext: .single(.wasmFunction),
        produces: [.wasmi64]
    ) { b in
        let function = b.currentWasmModule.currentWasmFunction
        function.consti64(b.randomInt())
    },

    CodeGenerator(
        "WasmLoadf32Generator",
        inContext: .single(.wasmFunction),
        produces: [.wasmf32]
    ) { b in
        let function = b.currentWasmModule.currentWasmFunction
        function.constf32(Float(b.randomFloat()))
    },

    CodeGenerator(
        "WasmLoadf64Generator",
        inContext: .single(.wasmFunction),
        produces: [.wasmf64]
    ) { b in
        let function = b.currentWasmModule.currentWasmFunction
        function.constf64(b.randomFloat())
    },

    CodeGenerator(
        "WasmLoadPrimitivesGenerator",
        inContext: .single(.wasmFunction),
        produces: [.wasmNumericalPrimitive]
    ) { b in
        let function = b.currentWasmModule.currentWasmFunction

        withEqualProbability(
            {
                function.consti32(Int32(truncatingIfNeeded: b.randomInt()))
            },
            {
                function.consti64(b.randomInt())
            },
            {
                function.constf32(Float32(b.randomFloat()))
            },
            {
                function.constf64(b.randomFloat())
            })
    },

    // Memory Generators

    // TODO: support shared memories.
    CodeGenerator(
        "WasmDefineMemoryGenerator",
        inContext: .single(.wasm),
        produces: [.object(ofGroup: "WasmMemory")]
    ) { b in
        let module = b.currentWasmModule

        let isShared = probability(0.5)
        let isMemory64 = probability(0.5)

        let minPages = Int.random(in: 1..<10)
        let maxPages: Int?
        // Shared memories always need to specify a maximum size.
        if !isShared && probability(0.5) {
            maxPages = nil
        } else {
            maxPages = Int.random(
                in: minPages...WasmConstants.specMaxWasmMemPages(isMemory64: isMemory64))
        }
        module.addMemory(
            minPages: minPages, maxPages: maxPages, isShared: isShared, isMemory64: isMemory64)
    },

    CodeGenerator(
        "WasmDefineDataSegmentGenerator", inContext: .single(.wasm), produces: [.wasmDataSegment()]
    ) { b in
        let dataSegment = b.randomBytes()
        b.currentWasmModule.addDataSegment(segment: dataSegment)
    },

    CodeGenerator(
        "WasmMemoryLoadGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmMemory"))
    ) { b, memory in
        if b.hasZeroPages(memory: memory) { return }

        let function = b.currentWasmModule.currentWasmFunction
        let (dynamicOffset, staticOffset) = b.generateMemoryIndexes(
            forMemory: memory)
        let loadType = chooseUniform(from: WasmMemoryLoadType.allCases)

        function.wasmMemoryLoad(
            memory: memory, dynamicOffset: dynamicOffset, loadType: loadType,
            staticOffset: staticOffset)
    },

    CodeGenerator(
        "WasmMemoryStoreGenerator",
        inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmMemory"))
    ) { b, memory in
        if b.hasZeroPages(memory: memory) { return }

        let function = b.currentWasmModule.currentWasmFunction
        let (dynamicOffset, staticOffset) = b.generateMemoryIndexes(
            forMemory: memory)

        // Choose a `WasmMemoryStoreType` for which there is an existing Variable with a matching number type.
        // Shuffle them so we don't have a bias in the ordering.
        let storeTypes = WasmMemoryStoreType.allCases.shuffled()
        for storeType in storeTypes {
            if let storeVar = b.randomVariable(ofType: storeType.numberType()) {
                function.wasmMemoryStore(
                    memory: memory, dynamicOffset: dynamicOffset,
                    value: storeVar, storeType: storeType,
                    staticOffset: staticOffset)
                return
            }
        }
    },

    CodeGenerator(
        "WasmAtomicLoadGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmMemory"))
    ) { b, memory in
        let function = b.currentWasmModule.currentWasmFunction
        let loadType = chooseUniform(from: WasmAtomicLoadType.allCases)
        let alignment = loadType.naturalAlignment()
        let ordering = chooseUniform(from: WasmMemoryOrdering.allCases)

        let (address, staticOffset) = b.generateAlignedMemoryIndexes(
            forMemory: memory, alignment: alignment)

        function.wasmAtomicLoad(
            memory: memory, address: address, loadType: loadType, offset: staticOffset,
            ordering: ordering)
    },

    CodeGenerator(
        "WasmAtomicStoreGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmMemory"))
    ) { b, memory in
        let function = b.currentWasmModule.currentWasmFunction
        let storeType = chooseUniform(from: WasmAtomicStoreType.allCases)
        let alignment = storeType.naturalAlignment()
        let ordering = chooseUniform(from: WasmMemoryOrdering.allCases)

        guard let value = b.randomVariable(ofType: storeType.numberType()) else { return }

        let (address, staticOffset) = b.generateAlignedMemoryIndexes(
            forMemory: memory, alignment: alignment)

        function.wasmAtomicStore(
            memory: memory, address: address, value: value, storeType: storeType,
            offset: staticOffset, ordering: ordering)
    },

    CodeGenerator(
        "WasmAtomicRMWGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmMemory"))
    ) { b, memory in
        let function = b.currentWasmModule.currentWasmFunction
        let op = chooseUniform(from: WasmAtomicRMWType.allCases)
        let valueType = op.type()
        let alignment = op.naturalAlignment()
        let ordering = chooseUniform(from: WasmMemoryOrdering.allCases)

        let rhs = function.findOrGenerateWasmVar(ofType: valueType)

        let (lhs, staticOffset) = b.generateAlignedMemoryIndexes(
            forMemory: memory, alignment: alignment)

        function.wasmAtomicRMW(
            memory: memory, lhs: lhs, rhs: rhs, op: op, offset: staticOffset, ordering: ordering)
    },

    CodeGenerator(
        "WasmAtomicCmpxchgGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmMemory"))
    ) { b, memory in
        let function = b.currentWasmModule.currentWasmFunction
        let op = chooseUniform(from: WasmAtomicCmpxchgType.allCases)
        let valueType = op.type()
        let alignment = op.naturalAlignment()
        let ordering = chooseUniform(from: WasmMemoryOrdering.allCases)

        let expected = function.findOrGenerateWasmVar(ofType: valueType)
        let replacement = function.findOrGenerateWasmVar(ofType: valueType)

        let (address, staticOffset) = b.generateAlignedMemoryIndexes(
            forMemory: memory, alignment: alignment)

        function.wasmAtomicCmpxchg(
            memory: memory, address: address, expected: expected, replacement: replacement, op: op,
            offset: staticOffset, ordering: ordering)
    },

    // We don't specify what type this produces as it could be a .wasmi64 or a .wasmi32, depending on the WasmMemory object.
    CodeGenerator(
        "WasmMemorySizeGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmMemory"))
    ) { b, memory in
        let function = b.currentWasmModule.currentWasmFunction
        function.wasmMemorySize(memory: memory)
    },

    CodeGenerator(
        "WasmMemoryGrowGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmMemory"))
    ) { b, memory in
        let function = b.currentWasmModule.currentWasmFunction
        let memoryTypeInfo = b.type(of: memory).wasmMemoryType!
        // Note that each wasm page has a size of 64KB. If we end up with a huge number (e.g. due to
        // input mutation), the memory.grow operation fails silently on allocation and returns -1.
        let growBy = function.memoryArgument(Int64.random(in: 0...10), memoryTypeInfo)
        function.wasmMemoryGrow(memory: memory, growByPages: growBy)
    },

    CodeGenerator(
        "WasmMemoryCopyGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmMemory"))
    ) { b, srcMemory in
        let function = b.currentWasmModule.currentWasmFunction
        let srcMemoryTypeInfo = b.type(of: srcMemory).wasmMemoryType!
        let dstMemory = b.findVariable { v in
            let type = b.type(of: v)
            return type.Is(.object(ofGroup: "WasmMemory"))
                && type.wasmMemoryType!.isMemory64 == srcMemoryTypeInfo.isMemory64
        }!
        let dstMemoryTypeInfo = b.type(of: dstMemory).wasmMemoryType!
        let memArg = { v in function.memoryArgument(v, dstMemoryTypeInfo) }

        let srcMemSize = srcMemoryTypeInfo.limits.min * WasmConstants.specWasmMemPageSize
        let dstMemSize = dstMemoryTypeInfo.limits.min * WasmConstants.specWasmMemPageSize
        let srcOffsetValue = b.randomNonNegativeIndex(upTo: Int64(srcMemSize))
        let srcOffset = memArg(srcOffsetValue)
        let dstOffsetValue = b.randomNonNegativeIndex(upTo: Int64(dstMemSize))
        let dstOffset = memArg(dstOffsetValue)

        let maxCopySize = min(
            Int64(srcMemSize) - srcOffsetValue, Int64(dstMemSize) - dstOffsetValue)
        let copySizeValue = b.randomSize(upTo: maxCopySize)
        let copySize = memArg(copySizeValue)

        function.wasmMemoryCopy(
            dstMemory: dstMemory, srcMemory: srcMemory, dstOffset: dstOffset, srcOffset: srcOffset,
            size: copySize)
    },

    CodeGenerator(
        "WasmMemoryFillGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmMemory"))
    ) { b, memory in
        if b.hasZeroPages(memory: memory) { return }

        let function = b.currentWasmModule.currentWasmFunction
        let memoryTypeInfo = b.type(of: memory).wasmMemoryType!
        let memSize = Int64(memoryTypeInfo.limits.min * WasmConstants.specWasmMemPageSize)

        let offsetValue = b.randomNonNegativeIndex(upTo: memSize)
        let offset = function.memoryArgument(offsetValue, memoryTypeInfo)
        let byteToSet = function.consti32(Int32.random(in: 0...255))
        let byteCount = function.memoryArgument(
            Int64.random(in: 0...(memSize - offsetValue)) + 1, memoryTypeInfo)

        function.wasmMemoryFill(
            memory: memory, offset: offset, byteToSet: byteToSet,
            byteCount: byteCount)
    },

    CodeGenerator(
        "WasmMemoryInitGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmMemory"), .wasmDataSegment())
    ) { b, memory, dataSegment in
        if b.hasZeroPages(memory: memory) || b.type(of: dataSegment).wasmDataSegmentType!.isDropped
        {
            return
        }

        let function = b.currentWasmModule.currentWasmFunction

        let memoryTypeInfo = b.type(of: memory).wasmMemoryType!
        let memSize = Int64(memoryTypeInfo.limits.min * WasmConstants.specWasmMemPageSize)
        let memoryOffsetValue = b.randomNonNegativeIndex(upTo: memSize)
        let memoryOffset = function.memoryArgument(memoryOffsetValue, memoryTypeInfo)

        let dataSegmentTypeInfo = b.type(of: dataSegment).wasmDataSegmentType!
        let dataSegmentOffsetValue = b.randomNonNegativeIndex(
            upTo: Int64(dataSegmentTypeInfo.segmentLength))
        let dataSegmentOffset = function.consti32(Int32(dataSegmentOffsetValue))

        let maxByteCount = min(
            memSize - memoryOffsetValue,
            Int64(dataSegmentTypeInfo.segmentLength) - dataSegmentOffsetValue)
        let byteCount = function.consti32(Int32(b.randomSize(upTo: maxByteCount)))

        function.wasmMemoryInit(
            dataSegment: dataSegment, memory: memory, memoryOffset: memoryOffset,
            dataSegmentOffset: dataSegmentOffset, byteCount: byteCount)
    },

    CodeGenerator(
        "WasmDropDataSegmentGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmDataSegment())
    ) { b, dataSegment in
        b.currentWasmFunction.wasmDropDataSegment(dataSegment: dataSegment)
    },

    // Global Generators

    CodeGenerator(
        "WasmDefineGlobalGenerator", inContext: .single(.wasm),
        produces: [.object(ofGroup: "WasmGlobal")]
    ) { b in
        let module = b.currentWasmModule

        let wasmGlobal: WasmGlobal = b.randomWasmGlobal(forContext: .wasm)
        module.addGlobal(wasmGlobal: wasmGlobal, isMutable: probability(0.5))
    },

    CodeGenerator(
        "WasmDefineIndexTypedGlobalGenerator", inContext: .single(.wasm),
        inputs: .required(.wasmTypeDef()),
        produces: [.object(ofGroup: "WasmGlobal")]
    ) { b, type in
        let module = b.currentWasmModule
        let isExact = b.fuzzer.config.enableCustomDescriptors && probability(0.5)
        let wasmGlobal: WasmGlobal = isExact ? .indexExactRef : .indexRef
        module.addGlobal(wasmGlobal: wasmGlobal, isMutable: probability(0.5), typeDef: type)
    },

    CodeGenerator(
        "WasmDefineTableGenerator", inContext: .single(.wasm),
        produces: [.object(ofGroup: "WasmTable")]
    ) { b in
        let module = b.currentWasmModule
        // TODO(manoskouk): Generalize these.
        let minSize = 10
        let maxSize: Int? = nil
        // TODO(mliedtke): Support more types including index types.
        let elementType = chooseUniform(from: [
            ILType.wasmFuncRef(), ILType.wasmExternRef(), ILType.wasmI31Ref(),
        ])

        let definedEntryIndices: [Int]
        var inputs: [Variable] = []

        // For funcref tables, we need to look for functions to populate the entries.
        // These are going to be either wasm function definitions (.wasmFunctionDef()) or JS functions (.function()).
        // TODO(manoskouk): When we have support for constant expressions, consider looking for .wasmFuncRef instead.
        let expectedEntryType = module.getEntryTypeForTable(elementType: elementType)

        // Currently, only generate entries for funcref tables.
        // TODO(manoskouk): Generalize this.
        if elementType == .wasmFuncRef() {
            var cachedSignatures = [Signature: Variable]()
            if b.randomVariable(ofType: expectedEntryType) != nil {
                // There is at least one function in scope. Add some initial entries to the table.
                // TODO(manoskouk): Generalize this.
                definedEntryIndices = [0, 1, 2, 3, 4]
                for index in definedEntryIndices {
                    let value = b.randomVariable(ofType: expectedEntryType)!
                    let actualEntryType = b.type(of: value)
                    let signature: Variable
                    if actualEntryType.Is(.wasmFunctionDef()) {
                        // Use the function's signature, not a sub type's: call_indirect would trap.
                        signature = b.getWasmTypeDef(
                            for: actualEntryType.wasmFunctionDef!.signatureType!)
                    } else if let cachedSignature = cachedSignatures[
                        actualEntryType.signature ?? Signature.forUnknownFunction]
                    {
                        signature = cachedSignature
                    } else {
                        // If it isn't a Wasm function (e.g. JS functions), create a signature
                        // that describes the JSTyper's current type knowledge about this
                        // function. Note that it is needed to add this extra information to the
                        // IL as the signature of JS functions are set manually during building
                        // meaning its type information is lost on subsequent runs.
                        let jsSignature = actualEntryType.signature ?? Signature.forUnknownFunction
                        signature = b.wasmDefineAdHocSignatureType(
                            signature:
                                ProgramBuilder.convertJsSignatureToWasmSignatureDeterministic(
                                    jsSignature))
                        cachedSignatures[jsSignature] = signature
                    }
                    inputs.append(value)
                    inputs.append(signature)
                }
            }
        }

        module.addTable(
            elementType: elementType, minSize: minSize, maxSize: maxSize,
            definedSignatures: inputs, isTable64: probability(0.5))
    },

    CodeGenerator(
        "WasmDefineElementSegmentGenerator", inContext: .single(.wasm),
        inputs: .required(.wasmFunctionDef()),
        produces: [.wasmElementSegment()]
    ) { b, _ in
        let elements: [Variable] = (0...Int.random(in: 0...8)).map { _ in
            b.findVariable { b.type(of: $0).Is(.wasmFunctionDef()) }!
        }
        b.currentWasmModule.addElementSegment(elements: elements)
    },

    CodeGenerator(
        "WasmDropElementSegmentGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmElementSegment())
    ) { b, elementSegment in
        b.currentWasmFunction.wasmDropElementSegment(elementSegment: elementSegment)
    },

    CodeGenerator(
        "WasmTableSizeGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmTable"))
    ) { b, table in
        let function = b.currentWasmModule.currentWasmFunction
        function.wasmTableSize(table: table)
    },

    CodeGenerator(
        "WasmTableGrowGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmTable"))
    ) { b, table in
        let function = b.currentWasmModule.currentWasmFunction
        let tableType = b.type(of: table).wasmTableType!
        let delta =
            tableType.isTable64
            ? function.consti64(Int64.random(in: 0...10))
            : function.consti32(Int32.random(in: 0...10))
        let initialValue = function.findOrGenerateWasmVar(ofType: tableType.elementType)
        function.wasmTableGrow(table: table, with: initialValue, by: delta)
    },

    CodeGenerator(
        "WasmTableGetGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmTable"))
    ) { b, table in
        let tableType = b.type(of: table).wasmTableType!
        let function = b.currentWasmModule.currentWasmFunction
        let index = Int.random(in: 0...tableType.limits.min)
        let indexVar =
            tableType.isTable64
            ? function.consti64(Int64(index))
            : function.consti32(Int32(index))
        function.wasmTableGet(tableRef: table, idx: indexVar)
    },

    CodeGenerator(
        "WasmTableSetGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmTable"))
    ) { b, table in
        let tableType = b.type(of: table).wasmTableType!
        let function = b.currentWasmModule.currentWasmFunction
        let index = Int.random(in: 0...tableType.limits.min)
        let indexVar =
            tableType.isTable64
            ? function.consti64(Int64(index))
            : function.consti32(Int32(index))
        guard
            let value = b.randomVariable(ofType: tableType.elementType)
                ?? function.generateRandomWasmVar(ofType: tableType.elementType)
        else {
            return
        }
        function.wasmTableSet(tableRef: table, idx: indexVar, to: value)
    },

    CodeGenerator(
        "WasmTableInitGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmTable"), .wasmElementSegment())
    ) { b, _, elementSegment in
        let elementSegmentTypeInfo = b.type(of: elementSegment).wasmElementSegmentType!
        if elementSegmentTypeInfo.isDropped {
            return
        }
        // Element segments currently only hold funcrefs, so the destination table must also be a funcref table.
        // TODO(bettscheider): Support non-funcref element segments and tables in table.init.
        let maybeTable = b.findVariable { v in
            let type = b.type(of: v)
            return type.Is(.object(ofGroup: "WasmTable"))
                && type.wasmTableType!.elementType == .wasmFuncRef()
        }
        guard let table = maybeTable else { return }

        let function = b.currentWasmModule.currentWasmFunction

        let tableTypeInfo = b.type(of: table).wasmTableType!
        let tableSize = Int64(tableTypeInfo.limits.min)
        let tableOffsetValue = b.randomNonNegativeIndex(upTo: tableSize)
        let tableOffset =
            tableTypeInfo.isTable64
            ? function.consti64(tableOffsetValue)
            : function.consti32(Int32(tableOffsetValue))

        let elementSegmentOffsetValue = b.randomNonNegativeIndex(
            upTo: Int64(elementSegmentTypeInfo.segmentLength))
        let elementSegmentOffset = function.consti32(Int32(elementSegmentOffsetValue))

        let maxElementCount = min(
            tableSize - tableOffsetValue,
            Int64(elementSegmentTypeInfo.segmentLength) - elementSegmentOffsetValue)
        let elementCount = function.consti32(
            Int32(b.randomSize(upTo: maxElementCount)))

        function.wasmTableInit(
            elementSegment: elementSegment, table: table, tableOffset: tableOffset,
            elementSegmentOffset: elementSegmentOffset, elementCount: elementCount)
    },

    CodeGenerator(
        "WasmTableCopyGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmTable"))
    ) { b, srcTable in
        let function = b.currentWasmModule.currentWasmFunction
        let srcTableTypeInfo = b.type(of: srcTable).wasmTableType!
        let dstTable = b.findVariable { v in
            let type = b.type(of: v)
            return type.Is(.object(ofGroup: "WasmTable"))
                && type.wasmTableType!.isTable64 == srcTableTypeInfo.isTable64
                && srcTableTypeInfo.elementType.Is(type.wasmTableType!.elementType)
        }!
        let dstTableTypeInfo = b.type(of: dstTable).wasmTableType!
        let tableArg = { (v: Int64) in
            dstTableTypeInfo.isTable64
                ? function.consti64(v)
                : function.consti32(Int32(v))
        }

        let srcTableSize = Int64(srcTableTypeInfo.limits.min)
        let dstTableSize = Int64(dstTableTypeInfo.limits.min)
        let srcOffsetValue = b.randomNonNegativeIndex(upTo: srcTableSize)
        let srcOffset = tableArg(srcOffsetValue)
        let dstOffsetValue = b.randomNonNegativeIndex(upTo: dstTableSize)
        let dstOffset = tableArg(dstOffsetValue)

        let maxCopySize = min(srcTableSize - srcOffsetValue, dstTableSize - dstOffsetValue)
        let copySizeValue = b.randomSize(upTo: maxCopySize)
        let copySize = tableArg(copySizeValue)

        function.wasmTableCopy(
            dstTable: dstTable, srcTable: srcTable, dstOffset: dstOffset, srcOffset: srcOffset,
            count: copySize)
    },

    CodeGenerator(
        "WasmTableFillGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmTable"))
    ) { b, table in
        let function = b.currentWasmModule.currentWasmFunction
        let tableTypeInfo = b.type(of: table).wasmTableType!
        let value = function.findOrGenerateWasmVar(ofType: tableTypeInfo.elementType)

        let tableArg = { (v: Int64) in
            tableTypeInfo.isTable64
                ? function.consti64(v)
                : function.consti32(Int32(v))
        }

        let tableSize = Int64(tableTypeInfo.limits.min)
        let offsetValue = b.randomNonNegativeIndex(upTo: tableSize)
        let offset = tableArg(offsetValue)

        let elementCountValue = b.randomSize(upTo: tableSize - offsetValue)
        let elementCount = tableArg(elementCountValue)

        function.wasmTableFill(
            table: table, offset: offset, value: value,
            elementCount: elementCount)
    },

    CodeGenerator(
        "WasmCallIndirectGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmTable"))
    ) { b, table in
        let tableType = b.type(of: table).wasmTableType!
        if !tableType.elementType.Is(.wasmFuncRef()) { return }
        guard !tableType.knownEntrySignatures.isEmpty else { return }
        let tableIndex = Int.random(in: 0..<tableType.knownEntrySignatures.count)

        let function = b.currentWasmModule.currentWasmFunction
        let indexVar =
            tableType.isTable64
            ? function.consti64(Int64(tableIndex))
            : function.consti32(Int32(tableIndex))
        let signatureDefType = tableType.knownEntrySignatures[tableIndex]
        var signatureDef = b.getWasmTypeDef(for: signatureDefType)
        // The signature check of call_indirect is a sub type check, so we can also call the
        // function through a super type of its signature.
        if probability(0.5), let superDef = b.randomWasmSupertypeDef(of: signatureDef) {
            signatureDef = superDef
        }
        let wasmSignature = b.type(of: signatureDef).wasmFunctionSignatureDefSignature

        guard
            let functionArgs = b.randomWasmArguments(
                forWasmSignature: wasmSignature, generate: true)
        else { return }

        function.wasmCallIndirect(
            signatureDef: signatureDef, table: table,
            functionArgs: functionArgs, tableIndex: indexVar)
    },

    // TODO(manoskouk): Find a way to generate recursive calls.
    CodeGenerator(
        "WasmCallDirectGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmFunctionDef())
    ) { b, functionVar in
        let signature = b.type(of: functionVar).wasmFunctionDefSignature!
        let functionArgs = b.randomWasmArguments(forWasmSignature: signature, generate: true)
        guard let functionArgs else { return }
        let function = b.currentWasmModule.currentWasmFunction
        function.wasmCallDirect(function: functionVar, functionArgs: functionArgs)
    },

    CodeGenerator(
        "WasmCallRefGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmFunctionDef())
    ) { b, functionVar in
        let function = b.currentWasmModule.currentWasmFunction
        let functionRef =
            b.findVariable {
                let varType = b.type(of: $0)
                return varType.Is(.wasmFuncRef())
                    && varType.Is(.anyNonNullableIndexRef)
            } ?? function.wasmRefFunc(functionVar)

        let signatureDef = b.getWasmTypeDef(for: b.type(of: functionRef))
        let signature = b.type(of: signatureDef).wasmFunctionSignatureDefSignature

        let functionArgs = b.randomWasmArguments(forWasmSignature: signature, generate: true)
        guard let functionArgs else { return }
        function.wasmCallRef(functionRef: functionRef, functionArgs: functionArgs)
    },

    CodeGenerator("WasmReturnCallRefGenerator", inContext: .single(.wasmFunction)) { b in
        let function = b.currentWasmModule.currentWasmFunction
        guard
            let functionVar =
                (b.findVariable { v in
                    let type = b.type(of: v)
                    return type.Is(.wasmFunctionDef())
                        && function.canReturnCall(type.wasmFunctionDefSignature!)
                })
        else { return }

        let signatureType = b.type(of: functionVar).wasmFunctionDef!.signatureType!
        let signatureDef = b.getWasmTypeDef(for: signatureType)
        let typeDef = b.type(of: signatureDef).wasmTypeDefinition!

        let refType = typeDef.getReferenceTypeTo(nullability: false)
        let functionRef = b.randomVariable(ofType: refType) ?? function.wasmRefFunc(functionVar)

        let signature = b.type(of: functionVar).wasmFunctionDefSignature!
        let functionArgs = b.randomWasmArguments(forWasmSignature: signature, generate: true)
        guard let functionArgs else { return }
        function.wasmReturnCallRef(functionRef: functionRef, functionArgs: functionArgs)
    },

    CodeGenerator("WasmReturnCallDirectGenerator", inContext: .single(.wasmFunction)) {
        b in
        let function = b.currentWasmModule.currentWasmFunction
        guard
            let functionVar =
                (b.findVariable { v in
                    let type = b.type(of: v)
                    return type.Is(.wasmFunctionDef())
                        && function.canReturnCall(type.wasmFunctionDefSignature!)
                })
        else { return }
        let signature = b.type(of: functionVar).wasmFunctionDefSignature!
        let functionArgs = b.randomWasmArguments(forWasmSignature: signature, generate: true)
        guard let functionArgs else { return }
        function.wasmReturnCallDirect(function: functionVar, functionArgs: functionArgs)
    },

    CodeGenerator(
        "WasmReturnCallIndirectGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmTable"))
    ) { b, table in
        let function = b.currentWasmModule.currentWasmFunction
        let tableType = b.type(of: table).wasmTableType!
        if !tableType.elementType.Is(.wasmFuncRef()) { return }

        let matchingIndices = tableType.knownEntrySignatures.enumerated().compactMap {
            (index, signatureDef) -> Int? in
            function.canReturnCall(signatureDef.wasmFunctionSignatureDefSignature) ? index : nil
        }

        guard let tableIndex = matchingIndices.randomElement() else { return }
        let signatureDefType = tableType.knownEntrySignatures[tableIndex]
        var signatureDef = b.getWasmTypeDef(for: signatureDefType)
        // Similar to the WasmCallIndirectGenerator, sometimes call the function through a super
        // type of its signature. The results of the super type signature need to be compatible
        // with the results of the current function.
        if probability(0.5),
            let superDef = b.randomWasmSupertypeDef(
                of: signatureDef,
                satisfying: {
                    function.canReturnCall(b.type(of: $0).wasmFunctionSignatureDefSignature)
                })
        {
            signatureDef = superDef
        }
        let wasmSignature = b.type(of: signatureDef).wasmFunctionSignatureDefSignature

        let indexVar =
            tableType.isTable64
            ? function.consti64(Int64(tableIndex))
            : function.consti32(Int32(tableIndex))
        guard
            let functionArgs = b.randomWasmArguments(
                forWasmSignature: wasmSignature, generate: true)
        else { return }
        function.wasmReturnCallIndirect(
            signatureDef: signatureDef, table: table,
            functionArgs: functionArgs, tableIndex: indexVar)
    },

    CodeGenerator(
        "WasmGlobalStoreGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmGlobal"))
    ) { b, global in
        let function = b.currentWasmModule.currentWasmFunction

        let type = b.type(of: global)

        if !type.wasmGlobalType!.isMutable {
            return
        }

        let globalType = type.wasmGlobalType!.valueType

        let storeVar = b.randomVariable(ofType: globalType)

        if let storeVar = storeVar {
            function.wasmStoreGlobal(globalVariable: global, to: storeVar)
        }
    },

    CodeGenerator(
        "WasmGlobalLoadGenerator", inContext: .single([.wasmFunction]),
        inputs: .required(.object(ofGroup: "WasmGlobal"))
    ) { b, global in
        let function = b.currentWasmModule.currentWasmFunction

        function.wasmLoadGlobal(globalVariable: global)
    },

    // Binary Operations Generators

    CodeGenerator(
        "Wasmi32BinOpGenerator",
        inContext: .single(.wasmFunction),
        inputs: .required(.wasmi32, .wasmi32),
        produces: [.wasmi32]
    ) { b, inputA, inputB in
        let op = chooseUniform(from: WasmIntegerBinaryOpKind.allCases)

        let function = b.currentWasmModule.currentWasmFunction
        function.wasmi32BinOp(inputA, inputB, binOpKind: op)
    },

    CodeGenerator(
        "Wasmi64BinOpGenerator",
        inContext: .single(.wasmFunction),
        inputs: .required(.wasmi64, .wasmi64),
        produces: [.wasmi64]
    ) { b, inputA, inputB in
        let op = chooseUniform(from: WasmIntegerBinaryOpKind.allCases)

        let function = b.currentWasmModule.currentWasmFunction
        function.wasmi64BinOp(inputA, inputB, binOpKind: op)
    },

    CodeGenerator(
        "Wasmf32BinOpGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmf32, .wasmf32),
        produces: [.wasmf32]
    ) { b, inputA, inputB in
        let op = chooseUniform(from: WasmFloatBinaryOpKind.allCases)

        let function = b.currentWasmModule.currentWasmFunction
        function.wasmf32BinOp(inputA, inputB, binOpKind: op)
    },

    CodeGenerator(
        "Wasmf64BinOpGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmf64, .wasmf64), produces: [.wasmf64]
    ) { b, inputA, inputB in
        let op = chooseUniform(from: WasmFloatBinaryOpKind.allCases)

        let function = b.currentWasmModule.currentWasmFunction
        function.wasmf64BinOp(inputA, inputB, binOpKind: op)
    },

    // Unary Operations Generators

    CodeGenerator(
        "Wasmi32UnOpGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmi32), produces: [.wasmi32]
    ) { b, input in
        let op = chooseUniform(from: WasmIntegerUnaryOpKind.allCases)

        let function = b.currentWasmModule.currentWasmFunction
        function.wasmi32UnOp(input, unOpKind: op)
    },

    CodeGenerator(
        "Wasmi64UnOpGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmi64), produces: [.wasmi64]
    ) { b, input in
        let op = chooseUniform(from: WasmIntegerUnaryOpKind.allCases)

        let function = b.currentWasmModule.currentWasmFunction
        function.wasmi64UnOp(input, unOpKind: op)
    },

    CodeGenerator(
        "Wasmf32UnOpGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmf32), produces: [.wasmf32]
    ) { b, input in
        let op = chooseUniform(from: WasmFloatUnaryOpKind.allCases)

        let function = b.currentWasmModule.currentWasmFunction
        function.wasmf32UnOp(input, unOpKind: op)
    },

    CodeGenerator(
        "Wasmf64UnOpGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmf64), produces: [.wasmf64]
    ) { b, input in
        let op = chooseUniform(from: WasmFloatUnaryOpKind.allCases)

        let function = b.currentWasmModule.currentWasmFunction
        function.wasmf64UnOp(input, unOpKind: op)
    },

    // Compare Operations Generators

    CodeGenerator(
        "Wasmi32CompareOpGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmi32, .wasmi32), produces: [.wasmi32]
    ) { b, inputA, inputB in
        let op = chooseUniform(from: WasmIntegerCompareOpKind.allCases)

        let function = b.currentWasmModule.currentWasmFunction
        function.wasmi32CompareOp(inputA, inputB, using: op)
    },

    CodeGenerator(
        "Wasmi64CompareOpGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmi64, .wasmi64), produces: [.wasmi32]
    ) { b, inputA, inputB in
        let op = chooseUniform(from: WasmIntegerCompareOpKind.allCases)

        let function = b.currentWasmModule.currentWasmFunction
        function.wasmi64CompareOp(inputA, inputB, using: op)
    },

    CodeGenerator(
        "Wasmf32CompareOpGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmf32, .wasmf32), produces: [.wasmi32]
    ) { b, inputA, inputB in
        let op = chooseUniform(from: WasmFloatCompareOpKind.allCases)

        let function = b.currentWasmModule.currentWasmFunction
        function.wasmf32CompareOp(inputA, inputB, using: op)
    },

    CodeGenerator(
        "Wasmf64CompareOpGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmf64, .wasmf64), produces: [.wasmi32]
    ) { b, inputA, inputB in
        let op = chooseUniform(from: WasmFloatCompareOpKind.allCases)

        let function = b.currentWasmModule.currentWasmFunction
        function.wasmf64CompareOp(inputA, inputB, using: op)
    },

    CodeGenerator(
        "Wasmi32EqzGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmi32), produces: [.wasmi32]
    ) { b, input in
        let function = b.currentWasmModule.currentWasmFunction
        function.wasmi32EqualZero(input)
    },

    CodeGenerator(
        "Wasmi64EqzGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmi64), produces: [.wasmi32]
    ) { b, input in
        let function = b.currentWasmModule.currentWasmFunction
        function.wasmi64EqualZero(input)
    },

    // Numerical Conversion Operations

    CodeGenerator(
        "WasmWrapi64Toi32Generator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmi64), produces: [.wasmi32]
    ) { b, input in
        let function = b.currentWasmModule.currentWasmFunction
        function.wrapi64Toi32(input)
    },

    CodeGenerator(
        "WasmTruncatef32Toi32Generator", inContext: .single(.wasmFunction),
        produces: [.wasmi32]
    ) { b in
        let function = b.currentWasmModule.currentWasmFunction
        if probability(0.5) {
            let value = function.constf32(
                Float32(b.randomSize(upTo: Int64(Int32.max))))
            function.truncatef32Toi32(value, isSigned: false)
        } else {
            let value = function.constf32(
                Float32(b.randomInt() % Int64(Int32.max)))
            function.truncatef32Toi32(value, isSigned: true)
        }
    },

    CodeGenerator(
        "WasmTruncatef64Toi32Generator", inContext: .single(.wasmFunction),
        produces: [.wasmi32]
    ) { b in
        let function = b.currentWasmModule.currentWasmFunction
        if probability(0.5) {
            let value = function.constf64(
                Float64(b.randomSize(upTo: Int64(Int32.max))))
            function.truncatef64Toi32(value, isSigned: false)
        } else {
            let value = function.constf64(
                Float64(b.randomInt() % Int64(Int32.max)))
            function.truncatef64Toi32(value, isSigned: true)
        }
    },

    CodeGenerator(
        "WasmExtendi32Toi64Generator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmi32), produces: [.wasmi64]
    ) { b, input in
        let function = b.currentWasmModule.currentWasmFunction
        function.extendi32Toi64(input, isSigned: probability(0.5))
    },

    CodeGenerator(
        "WasmTruncatef32Toi64Generator", inContext: .single(.wasmFunction),
        produces: [.wasmi64]
    ) { b in
        let function = b.currentWasmModule.currentWasmFunction
        if probability(0.5) {
            let value = function.constf32(
                Float32(b.randomSize(upTo: Int64(Int32.max))))
            function.truncatef32Toi64(value, isSigned: false)
        } else {
            let value = function.constf32(
                Float32(b.randomInt() % Int64(Int32.max)))
            function.truncatef32Toi64(value, isSigned: true)
        }
    },

    CodeGenerator(
        "WasmTruncatef64Toi64Generator", inContext: .single(.wasmFunction),
        produces: [.wasmi64]
    ) { b in
        let function = b.currentWasmModule.currentWasmFunction
        if probability(0.5) {
            let value = function.constf64(Float64(b.randomSize()))
            function.truncatef64Toi64(value, isSigned: false)
        } else {
            let value = function.constf64(Float64(b.randomInt()))
            function.truncatef64Toi64(value, isSigned: true)
        }
    },

    CodeGenerator(
        "WasmConverti32Tof32Generator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmi32), produces: [.wasmf32]
    ) { b, input in
        let function = b.currentWasmModule.currentWasmFunction
        function.converti32Tof32(input, isSigned: probability(0.5))
    },

    CodeGenerator(
        "WasmConverti64Tof32Generator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmi64), produces: [.wasmf32]
    ) { b, input in
        let function = b.currentWasmModule.currentWasmFunction
        function.converti64Tof32(input, isSigned: probability(0.5))
    },

    CodeGenerator(
        "WasmDemotef64Tof32Generator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmf64), produces: [.wasmf32]
    ) { b, input in
        let function = b.currentWasmModule.currentWasmFunction
        function.demotef64Tof32(input)
    },

    CodeGenerator(
        "WasmConverti32Tof64Generator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmi32), produces: [.wasmf64]
    ) { b, input in
        let function = b.currentWasmModule.currentWasmFunction
        function.converti32Tof64(input, isSigned: probability(0.5))
    },

    CodeGenerator(
        "WasmConverti64Tof64Generator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmi64), produces: [.wasmf64]
    ) { b, input in
        let function = b.currentWasmModule.currentWasmFunction
        function.converti64Tof64(input, isSigned: probability(0.5))
    },

    CodeGenerator(
        "WasmPromotef32Tof64Generator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmf32), produces: [.wasmf64]
    ) { b, input in
        let function = b.currentWasmModule.currentWasmFunction
        function.promotef32Tof64(input)
    },

    CodeGenerator(
        "WasmReinterpretGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmi32 | .wasmf32 | .wasmi64 | .wasmf64)
    ) { b, input in
        let function = b.currentWasmModule.currentWasmFunction
        switch b.type(of: input) {
        case .wasmf32:
            function.reinterpretf32Asi32(input)
        case .wasmf64:
            function.reinterpretf64Asi64(input)
        case .wasmi32:
            function.reinterpreti32Asf32(input)
        case .wasmi64:
            function.reinterpreti64Asf64(input)
        default:
            fatalError("Unexpected wasm primitive type")
        }
    },

    CodeGenerator(
        "WasmSignExtendIntoi32Generator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmi32), produces: [.wasmi32]
    ) { b, input in
        let function = b.currentWasmModule.currentWasmFunction
        withEqualProbability(
            {
                function.signExtend8Intoi32(input)
            },
            {
                function.signExtend16Intoi32(input)
            })
    },

    CodeGenerator(
        "WasmSignExtendIntoi64Generator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmi64), produces: [.wasmi64]
    ) { b, input in
        let function = b.currentWasmModule.currentWasmFunction
        withEqualProbability(
            {
                function.signExtend8Intoi64(input)
            },
            {
                function.signExtend16Intoi64(input)
            },
            {
                function.signExtend32Intoi64(input)
            })
    },

    CodeGenerator(
        "WasmTruncateSatf32Toi32Generator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmf32), produces: [.wasmi32]
    ) { b, input in
        let function = b.currentWasmModule.currentWasmFunction
        function.truncateSatf32Toi32(input, isSigned: probability(0.5))
    },

    CodeGenerator(
        "WasmTruncateSatf64Toi32Generator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmf64), produces: [.wasmi32]
    ) { b, input in
        let function = b.currentWasmModule.currentWasmFunction
        function.truncateSatf64Toi32(input, isSigned: probability(0.5))
    },

    CodeGenerator(
        "WasmTruncateSatf32Toi64Generator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmf32), produces: [.wasmi64]
    ) { b, input in
        let function = b.currentWasmModule.currentWasmFunction
        function.truncateSatf32Toi64(input, isSigned: probability(0.5))
    },

    CodeGenerator(
        "WasmTruncateSatf64Toi64Generator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmf64), produces: [.wasmi64]
    ) { b, input in
        let function = b.currentWasmModule.currentWasmFunction
        function.truncateSatf64Toi64(input, isSigned: probability(0.5))
    },

    // Control Flow Generators

    CodeGenerator(
        "WasmFunctionGenerator",
        [
            GeneratorStub(
                "WasmFunctionBeginGenerator",
                inContext: .single(.wasm),
                provides: [.wasmFunction]
            ) { b in
                let signatureDef = chooseWasmFunctionSignatureDef(in: b)
                let signature = b.type(of: signatureDef).wasmFunctionSignatureDefSignature
                b.emit(
                    BeginWasmFunction(parameterCount: signature.parameterTypes.count),
                    withInputs: [signatureDef])
            },
            GeneratorStub(
                "WasmFunctionEndGenerator",
                inContext: .single(.wasmFunction),
                produces: [.wasmFunctionDef()]
            ) { b in
                let function = b.currentWasmFunction
                let results = function.signature.outputTypes.map(function.findOrGenerateWasmVar)

                b.emit(
                    EndWasmFunction(outputCount: results.count),
                    withInputs: [function.signatureDef] + results)
            },
        ]),

    CodeGenerator("WasmReturnGenerator", inContext: .single(.wasmFunction)) { b in
        let function = b.currentWasmModule.currentWasmFunction
        function.wasmReturn(
            function.signature.outputTypes.map(function.findOrGenerateWasmVar))
    },

    CodeGenerator(
        "WasmJsCallGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.function())
    ) { b, callable in
        let function = b.currentWasmModule.currentWasmFunction
        if let (wasmSignature, arguments) = b.randomWasmArguments(
            forCallingJsFunction: callable)
        {
            function.wasmJsCall(
                function: callable, withArgs: arguments,
                withWasmSignature: wasmSignature)
        }
    },

    CodeGenerator(
        "WasmJSStringConstantGenerator", inContext: .single(.wasmFunction),
        produces: [.wasmRefJSString()]
    ) { b in
        let module = b.currentWasmModule
        let function = module.currentWasmFunction

        function.wasmStringConstant(b.randomString())
    },

    CodeGenerator(
        "WasmJSStringBuiltinGenerator", inContext: .single(.wasmFunction)
    ) { b in
        let module = b.currentWasmModule
        let function = module.currentWasmFunction

        withEqualProbability(
            {
                let str = function.findOrGenerateWasmVar(ofType: .wasmRefJSString())
                function.wasmJSStringLength(str)
            },
            {
                let str1 = function.findOrGenerateWasmVar(ofType: .wasmRefJSString())
                let str2 = function.findOrGenerateWasmVar(ofType: .wasmRefJSString())
                function.wasmJSStringConcat(str1, str2)
            },
            {
                let str = function.findOrGenerateWasmVar(ofType: .wasmRefJSString())
                let start = function.findOrGenerateWasmVar(ofType: .wasmi32)
                let end = function.findOrGenerateWasmVar(ofType: .wasmi32)
                function.wasmJSStringSubstring(str, start, end)
            },
            {
                let str1 = function.findOrGenerateWasmVar(ofType: .wasmRefJSString())
                let str2 = function.findOrGenerateWasmVar(ofType: .wasmRefJSString())
                function.wasmJSStringEquals(str1, str2)
            },
            {
                let str1 = function.findOrGenerateWasmVar(ofType: .wasmRefJSString())
                let str2 = function.findOrGenerateWasmVar(ofType: .wasmRefJSString())
                function.wasmJSStringCompare(str1, str2)
            },
            {
                let externRef = function.findOrGenerateWasmVar(ofType: .wasmRefExtern())
                function.wasmJSStringCast(externRef)
            },
            {
                let externRef = function.findOrGenerateWasmVar(ofType: .wasmRefExtern())
                function.wasmJSStringTest(externRef)
            },
            {
                let code = function.consti32(Int32(truncatingIfNeeded: Int.random(in: 0...0xFFFF)))
                function.wasmJSStringFromCharCode(code)
            },
            {
                let codePoint = function.consti32(
                    Int32(truncatingIfNeeded: Int.random(in: 0...0x10FFFF)))
                function.wasmJSStringFromCodePoint(codePoint)
            },
            {
                let str = function.findOrGenerateWasmVar(ofType: .wasmRefJSString())
                let index = function.findOrGenerateWasmVar(ofType: .wasmi32)
                function.wasmJSStringCharCodeAt(str, index)
            },
            {
                let str = function.findOrGenerateWasmVar(ofType: .wasmRefJSString())
                let index = function.findOrGenerateWasmVar(ofType: .wasmi32)
                function.wasmJSStringCodePointAt(str, index)
            })
    },

    CodeGenerator(
        "WasmPackedI16ArrayTypeDefGenerator",
        producesComplex: [.init(.wasmTypeDef(), .IsWasmPackedI16Array)]
    ) { b in
        b.wasmDefineTypeGroup {
            [b.wasmDefineArrayType(elementType: .wasmPackedI16, mutability: true, isFinal: true)]
        }
    },

    CodeGenerator(
        "WasmJSStringFromCharCodeArrayGenerator", inContext: .single(.wasmFunction),
        inputs: .requiredComplex(.init(.wasmTypeDef(), .IsWasmPackedI16Array))
    ) { b, arrayTypeDef in
        let desc =
            b.type(of: arrayTypeDef).wasmTypeDefinition!.description as! WasmArrayTypeDescription

        let module = b.currentWasmModule
        let function = module.currentWasmFunction

        let arrayType = ILType.wasmIndexRef(desc, nullability: true)
        let array = function.findOrGenerateWasmVar(ofType: arrayType)
        let startVar = function.findOrGenerateWasmVar(ofType: .wasmi32)
        let endVar = function.findOrGenerateWasmVar(ofType: .wasmi32)
        function.wasmJSStringFromCharCodeArray(array, startVar, endVar)
    },

    CodeGenerator(
        "WasmJSStringIntoCharCodeArrayGenerator", inContext: .single(.wasmFunction),
        inputs: .requiredComplex(.init(.wasmTypeDef(), .IsWasmPackedI16Array))
    ) { b, arrayTypeDef in
        let desc =
            b.type(of: arrayTypeDef).wasmTypeDefinition!.description as! WasmArrayTypeDescription

        let module = b.currentWasmModule
        let function = module.currentWasmFunction

        let arrayType = ILType.wasmIndexRef(desc, nullability: true)
        let str = function.findOrGenerateWasmVar(ofType: .wasmRefJSString())
        let array = function.findOrGenerateWasmVar(ofType: arrayType)
        let start = function.findOrGenerateWasmVar(ofType: .wasmi32)
        function.wasmJSStringIntoCharCodeArray(str, array, start)
    },

    // We cannot store to funcRefs or externRefs if they are not in a slot.
    CodeGenerator(
        "WasmReassignmentGenerator", inContext: .single(.wasmFunction),
        inputs: .oneWasmNumericalPrimitive
    ) { b, v in
        let module = b.currentWasmModule
        let function = module.currentWasmFunction

        let reassignmentVariable = function.findOrGenerateWasmVar(
            ofType: b.type(of: v))

        assert(b.type(of: reassignmentVariable).Is(.wasmPrimitive))

        function.wasmReassign(variable: v, to: reassignmentVariable)
    },

    CodeGenerator(
        "WasmBlockGenerator",
        [
            GeneratorStub(
                "WasmBeginBlockGenerator",
                inContext: .single(.wasmFunction),
                provides: [.wasmFunction]
            ) { b in
                let signature = b.wasmDefineAdHocSignatureType(signature: [] => [])
                b.runtimeData.push("blockSignature", signature)
                b.emit(WasmBeginBlock(parameterCount: 0), withInputs: [signature])
            },
            GeneratorStub(
                "WasmEndBlockGenerator",
                inContext: .single(.wasmFunction)
            ) { b in
                b.emit(
                    WasmEndBlock(outputCount: 0), withInputs: [b.runtimeData.pop("blockSignature")])
            },
        ]),

    CodeGenerator(
        "WasmBlockWithSignatureGenerator",
        [
            GeneratorStub(
                "WasmBeginBlockGenerator",
                inContext: .single(.wasmFunction),
                provides: [.wasmFunction]
            ) { b in
                let args = b.randomWasmBlockArguments(upTo: 5)
                let parameters = args.map(b.type)

                let outputTypes = b.randomWasmBlockOutputTypes(upTo: 5)
                let signatureDef = b.wasmDefineAdHocSignatureType(
                    signature: parameters => outputTypes)
                b.runtimeData.push("blockSignature", signatureDef)
                b.emit(
                    WasmBeginBlock(parameterCount: parameters.count),
                    withInputs: [signatureDef] + args
                )
            },
            GeneratorStub("WasmEndBlockGenerator", inContext: .single(.wasmFunction)) { b in
                let signature = b.runtimeData.pop("blockSignature")
                let wasmSignature = b.type(of: signature).wasmFunctionSignatureDefSignature
                let function = b.currentWasmFunction
                let outputs = wasmSignature.outputTypes.map(function.findOrGenerateWasmVar)
                b.emit(
                    WasmEndBlock(outputCount: wasmSignature.outputTypes.count),
                    withInputs: [signature] + outputs)
            },
        ]),

    CodeGenerator(
        "WasmLoopGenerator",
        [
            GeneratorStub(
                "WasmBeginLoopGenerator",
                inContext: .single(.wasmFunction),
                provides: [.wasmFunction]
            ) { b in
                let function = b.currentWasmModule.currentWasmFunction
                let loopCtr = function.consti32(10)
                b.runtimeData.push("loopCounter", loopCtr)
                let signature = b.wasmDefineAdHocSignatureType(signature: [] => [])
                b.runtimeData.push("loopSignature", signature)
                let loopBegin = b.emit(WasmBeginLoop(with: [] => []), withInputs: [signature])
                b.runtimeData.push("loopLabel", loopBegin.innerOutput(0))
                // Increase loop counter.
                let result = function.wasmi32BinOp(
                    loopCtr, function.consti32(1), binOpKind: .Sub)
                function.wasmReassign(variable: loopCtr, to: result)
            },
            GeneratorStub(
                "WasmEndLoopGenerator",
                inContext: .single(.wasmFunction)
            ) { b in
                let function = b.currentWasmModule.currentWasmFunction
                let loopCtr = b.runtimeData.pop("loopCounter")
                // Backedge of loop, we continue if it is not equal to zero.
                let isNotZero = function.wasmi32CompareOp(loopCtr, function.consti32(0), using: .Ne)
                function.wasmBranchIf(
                    isNotZero, to: b.runtimeData.pop("loopLabel"),
                    hint: b.randomWasmBranchHint())
                b.emit(
                    WasmEndLoop(outputCount: 0), withInputs: [b.runtimeData.pop("loopSignature")])
            },
        ]),

    CodeGenerator(
        "WasmLoopWithSignatureGenerator",
        [
            GeneratorStub(
                "WasmBeginLoopWithSignatureGenerator", inContext: .single(.wasmFunction),
                provides: [.wasmFunction]
            ) { b in
                let function = b.currentWasmModule.currentWasmFunction
                // Count upwards here to make it slightly more different from the other loop generator.
                // Also, instead of using reassign, this generator uses the signature to pass and update the loop counter.
                let randomArgs = b.randomWasmBlockArguments(upTo: 5)
                let randomArgTypes = randomArgs.map { b.type(of: $0) }
                let args = [function.consti32(0)] + randomArgs
                let parameters = args.map(b.type)
                let outputTypes = b.randomWasmBlockOutputTypes(upTo: 5)
                let signatureDef = b.wasmDefineAdHocSignatureType(
                    signature: parameters => outputTypes)
                let loopBegin = b.emit(
                    WasmBeginLoop(parameterCount: parameters.count),
                    withInputs: [signatureDef] + args)
                let loopCounter = loopBegin.innerOutput(1)
                assert(b.type(of: loopCounter).Is(.wasmi32))
                b.runtimeData.push("loopCounter", loopCounter)
                b.runtimeData.push("loopSignature", signatureDef)
                b.runtimeData.push("loopLabel", loopBegin.innerOutput(0))
            },
            GeneratorStub(
                "WasmEndLoopWithSignatureGenerator", inContext: .single(.wasmFunction),
                provides: [.wasmFunction]
            ) { b in
                let signature = b.runtimeData.pop("loopSignature")
                let function = b.currentWasmModule.currentWasmFunction

                // Note that due to the do-while style implementation, the actual iteration count is at
                // least 1.
                let iterationCount = Int32.random(in: 0...16)
                let loopCtr = function.wasmi32BinOp(
                    b.runtimeData.pop("loopCounter"), function.consti32(1), binOpKind: .Add)
                let condition = function.wasmi32CompareOp(
                    loopCtr, function.consti32(iterationCount), using: .Lt_s)
                let wasmSignature = b.type(of: signature).wasmFunctionSignatureDefSignature
                let backedgeArgs =
                    [loopCtr]
                    + wasmSignature.parameterTypes.dropFirst()
                    .map { b.randomVariable(ofType: $0)! }
                function.wasmBranchIf(
                    condition, to: b.runtimeData.pop("loopLabel"), args: backedgeArgs,
                    hint: b.randomWasmBranchHint())
                let outputs = wasmSignature.outputTypes.map(function.findOrGenerateWasmVar)
                b.emit(WasmEndLoop(outputCount: outputs.count), withInputs: [signature] + outputs)
            },
        ]),

    // TODO split this into a multi-part Generator.
    CodeGenerator("WasmLegacyTryCatchGenerator", inContext: .single(.wasmFunction)) { b in
        let function = b.currentWasmModule.currentWasmFunction
        // Choose a few random wasm values as arguments if available.
        let args = b.randomWasmBlockArguments(upTo: 5)
        let parameters = args.map(b.type)
        let tags = (0..<Int.random(in: 0...5)).map { _ in
            b.findVariable { b.type(of: $0).isWasmTagType }
        }.filter { $0 != nil }.map { $0! }
        let outputTypes = b.randomWasmBlockOutputTypes(upTo: 3)
        let signature = parameters => outputTypes
        let signatureDef = b.wasmDefineAdHocSignatureType(signature: signature)
        let recursiveCallCount = 2 + tags.count
        function.wasmBuildLegacyTryWithResult(
            signature: signature, signatureDef: signatureDef, args: args,
            body: { label, args in
                b.buildRecursive(n: 4)
                return outputTypes.map(function.findOrGenerateWasmVar)
            },
            catchClauses: tags.enumerated().map { i, tag in
                (
                    tag,
                    { _, _, _ in
                        b.buildRecursive(n: 4)
                        return outputTypes.map(function.findOrGenerateWasmVar)
                    }
                )
            },
            catchAllBody: { label in
                b.buildRecursive(n: 4)
                return outputTypes.map(function.findOrGenerateWasmVar)
            })
    },

    CodeGenerator(
        "WasmLegacyTryDelegateGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.anyWasmLabel)
    ) { b, label in
        let function = b.currentWasmModule.currentWasmFunction
        // Choose a few random wasm values as arguments if available.
        let args = b.randomWasmBlockArguments(upTo: 5)
        let outputTypes = b.randomWasmBlockOutputTypes(upTo: 3)
        let parameters = args.map(b.type)
        function.wasmBuildLegacyTryDelegateWithResult(
            with: parameters => outputTypes, args: args,
            body: { _, _ in
                b.buildRecursive(n: 4)
                return outputTypes.map(function.findOrGenerateWasmVar)
            }, delegate: label)
    },

    CodeGenerator(
        "WasmIfElseGenerator",
        [
            GeneratorStub(
                "WasmBeginIfGenerator",
                inContext: .single(.wasmFunction),
                inputs: .required(.wasmi32),
                provides: [.wasmFunction]
            ) { b, condition in
                let signature = b.wasmDefineAdHocSignatureType(signature: [] => [])
                b.runtimeData.push("ifSignature", signature)
                b.emit(
                    WasmBeginIf(hint: b.randomWasmBranchHint()),
                    withInputs: [signature, condition])
            },
            GeneratorStub(
                "WasmBeginElseGenerator",
                inContext: .single(.wasmFunction),
                provides: [.wasmFunction]
            ) { b in
                b.emit(WasmBeginElse(), withInputs: [b.runtimeData.peek("ifSignature")])
            },
            GeneratorStub(
                "WasmEndIfElseGenerator",
                inContext: .single(.wasmFunction)
            ) { b in
                b.emit(WasmEndIf(), withInputs: [b.runtimeData.pop("ifSignature")])
            },
        ]),

    CodeGenerator(
        "WasmIfElseWithSignatureGenerator",
        [
            GeneratorStub(
                "WasmBeginIfGenerator",
                inContext: .single(.wasmFunction),
                inputs: .required(.wasmi32),
                provides: [.wasmFunction]
            ) { b, condition in
                let args = b.randomWasmBlockArguments(upTo: 5)
                let parameters = args.map(b.type)
                let outputTypes = b.randomWasmBlockOutputTypes(upTo: 5)
                let signatureDef = b.wasmDefineAdHocSignatureType(
                    signature: parameters => outputTypes)
                b.runtimeData.push("ifSignature", signatureDef)
                b.emit(
                    WasmBeginIf(
                        parameterCount: parameters.count,
                        hint: b.randomWasmBranchHint()),
                    withInputs: [signatureDef] + args + [condition])
            },
            GeneratorStub(
                "WasmBeginElseGenerator",
                inContext: .single(.wasmFunction),
                provides: [.wasmFunction]
            ) { b in
                let function = b.currentWasmFunction
                let signature = b.runtimeData.peek("ifSignature")
                let wasmSignature = b.type(of: signature).wasmFunctionSignatureDefSignature
                let trueResults = wasmSignature.outputTypes.map(function.findOrGenerateWasmVar)
                b.emit(
                    WasmBeginElse(
                        parameterCount: wasmSignature.parameterTypes.count,
                        outputCount: wasmSignature.outputTypes.count),
                    withInputs: [signature] + trueResults)
            },
            GeneratorStub(
                "WasmEndIfGenerator",
                inContext: .single(.wasmFunction)
            ) { b in
                let function = b.currentWasmFunction
                let signature = b.runtimeData.pop("ifSignature")
                let wasmSignature = b.type(of: signature).wasmFunctionSignatureDefSignature
                let falseResults = wasmSignature.outputTypes.map(function.findOrGenerateWasmVar)
                b.emit(
                    WasmEndIf(outputCount: wasmSignature.outputTypes.count),
                    withInputs: [signature] + falseResults)
            },
        ]),

    CodeGenerator(
        "WasmSelectGenerator",
        inContext: .single(.wasmFunction),
        inputs: .required(.wasmi32)
    ) { b, condition in
        let function = b.currentWasmModule.currentWasmFunction
        // The condition is an i32, so we should always find at least that one as a possible input.
        let trueValue = b.randomVariable(ofType: .wasmPrimitive)!
        let falseType =
            b.type(of: trueValue).wasmReferenceType?.kind.topType() ?? b.type(of: trueValue)
        let falseValue = b.randomVariable(ofType: falseType)!
        function.wasmSelect(
            on: condition, trueValue: trueValue, falseValue: falseValue)
    },

    CodeGenerator(
        "WasmThrowGenerator",
        inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmTag"))
    ) { b, tag in
        let function = b.currentWasmModule.currentWasmFunction
        let wasmTagType = b.type(of: tag).wasmTagType!
        if wasmTagType.isJSTag {
            // A JSTag cannot be thrown from Wasm.
            return
        }
        var args = wasmTagType.parameters.map(function.findOrGenerateWasmVar)
        function.WasmBuildThrow(tag: tag, inputs: args)
    },

    CodeGenerator(
        "WasmLegacyRethrowGenerator",
        inContext: .single(.wasmFunction),
        inputs: .required(.wasmExceptionLabel)
    ) { b, exception in
        let function = b.currentWasmModule.currentWasmFunction
        function.wasmBuildLegacyRethrow(exception)
    },

    CodeGenerator(
        "WasmCreateExnRefGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmTag")),
        produces: [.wasmExnRef()]
    ) { b, tag in
        let function = b.currentWasmModule.currentWasmFunction
        let tagType = b.type(of: tag).wasmTagType!
        guard !tagType.isJSTag else {
            // We can't throw a JSTag, so simply create a null value.
            function.wasmRefNull(type: .wasmExnRef())
            return
        }
        // Create a try-catch throwing and catching a tag producing an exnref as
        // a result.
        function.wasmBuildBlockWithResults(
            with: [] => (tagType.parameters + [.wasmExnRef()]), args: []
        ) { label, _ in
            let args = tagType.parameters.map(function.findOrGenerateWasmVar)
            function.wasmBuildTryTable(with: [] => [], args: [tag, label], catches: [.Ref]) {
                _, _ in
                function.WasmBuildThrow(tag: tag, inputs: args)
                return []
            }
            return args + [function.wasmRefNull(type: .wasmExnRef())]
        }
    },

    CodeGenerator(
        "WasmThrowRefGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmExnRef())
    ) { b, exception in
        let function = b.currentWasmModule.currentWasmFunction
        function.wasmBuildThrowRef(exception: exception)
    },

    CodeGenerator(
        "WasmAdHocModuleSignature",
        inContext: .single(.wasm),
        producesComplex: [.init(.wasmTypeDef(), .IsWasmFunction)]
    ) { b in
        let (signature, indexTypes) = b.randomWasmGcSignature()
        b.wasmDefineAdHocSignatureType(signature: signature, indexTypes: indexTypes)
    },

    CodeGenerator(
        "WasmDefineTagGenerator", inContext: .single(.wasm),
        produces: [.object(ofGroup: "WasmTag")]
    ) { b in
        // TODO(mliedtke): If we allow non-nullable reference types in signatures, we'll also need
        // to be able to provide valid values for them when trying to throw an instance of this tag.
        let (signature, indexTypes) =
            b.randomWasmGcSignature(withResults: false, allowNonNullable: false)
        let signatureDef =
            b.wasmDefineAdHocSignatureType(signature: signature, indexTypes: indexTypes)
        b.currentWasmModule.addTag(signature: signatureDef)
    },

    CodeGenerator(
        "WasmBranchGenerator",
        inContext: .single(.wasmFunction),
        inputs: .required(.anyWasmLabel)
    ) { b, label in
        let function = b.currentWasmModule.currentWasmFunction
        let args = b.type(of: label).wasmLabelType!.parameters.map(
            function.findOrGenerateWasmVar)
        function.wasmBranch(to: label, args: args)
    },

    CodeGenerator(
        "WasmBranchIfGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.anyWasmLabel, .wasmi32)
    ) { b, label, conditionVar in
        let function = b.currentWasmModule.currentWasmFunction
        let args = b.type(of: label).wasmLabelType!.parameters.map(
            function.findOrGenerateWasmVar)
        function.wasmBranchIf(
            conditionVar, to: label, args: args, hint: b.randomWasmBranchHint())
    },

    CodeGenerator(
        "WasmBranchOnNullGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmGenericRef, .anyWasmLabel)
    ) { b, ref, label in
        let function = b.currentWasmModule.currentWasmFunction
        let labelType = b.type(of: label)
        let args = labelType.wasmLabelType!.parameters.map(function.findOrGenerateWasmVar)
        function.wasmBranchOnNull(ref, to: label, args: args)
    },

    CodeGenerator(
        "WasmBranchOnNonNullGenerator", inContext: .single(.wasmFunction)
    ) { b in
        let function = b.currentWasmModule.currentWasmFunction

        let label = b.findVariable { label in
            // Ensure that the variable is a label, has at least one parameter, and the last is a reference.
            b.type(of: label).wasmLabelType?.parameters.last?.Is(.wasmGenericRef) == true
        }

        if let label {
            let labelType = b.type(of: label).wasmLabelType!
            let lastParamType = labelType.parameters.last!
            let nullableRefType = ILType.wasmRef(
                lastParamType.wasmReferenceType!.kind, nullability: true)
            let ref = function.findOrGenerateWasmVar(ofType: nullableRefType)
            let args = labelType.parameters.dropLast().map(function.findOrGenerateWasmVar)
            function.wasmBranchOnNonNull(ref, to: label, args: args)
        } else {
            var (randomSignature, indexTypes) = b.randomWasmGcSignature(allowNonNullable: false)
            var outputTypes = randomSignature.outputTypes
            if randomSignature.outputTypes.last?.Is(.wasmGenericRef) != true {
                // For simplicity we use a non-index type here, randomWasmGcSignature will sometimes
                // create index types as last parameter types.
                outputTypes.append(
                    .wasmRef(WasmAbstractHeapType.allCases.randomElement()!, nullability: true))
            }
            let signatureDef = b.wasmDefineAdHocSignatureType(
                signature: randomSignature.parameterTypes => outputTypes, indexTypes: indexTypes)
            let signature = b.type(of: signatureDef).wasmFunctionSignatureDefSignature

            function.wasmBuildBlockWithResults(
                with: signature,
                args: signature.parameterTypes.map(function.findOrGenerateWasmVar)
            ) {
                label, args in
                let inputs = signature.outputTypes.map(function.findOrGenerateWasmVar)
                function.wasmBranchOnNonNull(inputs.last!, to: label, args: inputs.dropLast())
                return signature.outputTypes.map(function.findOrGenerateWasmVar)
            }
        }
    },
    CodeGenerator(
        "WasmBranchOnCastGenerator", inContext: .single(.wasmFunction)
    ) { b in
        let function = b.currentWasmModule.currentWasmFunction

        let label = b.findVariable { label in
            // Ensure that the variable is a label, has at least one parameter, and the last is a reference.
            b.type(of: label).wasmLabelType?.parameters.last?.Is(.wasmGenericRef) == true
        }

        if let label {
            let labelType = b.type(of: label).wasmLabelType!
            let lastParamType = labelType.parameters.last!
            assert(lastParamType.wasmReferenceType != nil, "This should never be a wasmGenericRef")
            let sourceType = lastParamType.wasmReferenceType!.kind.topType()
            let v = function.findOrGenerateWasmVar(ofType: sourceType)
            let args = labelType.parameters.dropLast().map(function.findOrGenerateWasmVar)
            let typeDef =
                !lastParamType.wasmReferenceType!.isAbstract()
                ? b.getWasmTypeDef(for: lastParamType) : nil

            generateBranchOnCast(
                b: b, sourceVar: v, targetRefType: lastParamType, typeDef: typeDef,
                to: label, args: args, branchOnCastFail: false)
        } else {
            let topType = ILType.wasmRefHierarchyTopTypes.randomElement()!
            let (targetRefType, typeDef) = b.randomWasmReferenceType(
                withAbstractSuperType: topType)

            let linkedTargetRefType = b.wasmLinkIndexTypes(
                [targetRefType], with: typeDef != nil ? [typeDef!] : [])[0]
            let allOutputTypes = b.randomWasmBlockOutputTypes(upTo: 2) + [linkedTargetRefType]

            function.wasmBuildBlockWithResults(with: [] => allOutputTypes, args: []) {
                blockLabel, _ in
                let sourceVar = function.findOrGenerateWasmVar(ofType: topType)
                let args = allOutputTypes.map(function.findOrGenerateWasmVar)
                generateBranchOnCast(
                    b: b, sourceVar: sourceVar, targetRefType: targetRefType, typeDef: typeDef,
                    to: blockLabel, args: args.dropLast(), branchOnCastFail: false)
                return args
            }
        }
    },

    CodeGenerator(
        "WasmBranchOnCastFailGenerator", inContext: .single(.wasmFunction)
    ) { b in
        let function = b.currentWasmModule.currentWasmFunction

        let label = b.findVariable { label in
            if let params = b.type(of: label).wasmLabelType?.parameters, let last = params.last {
                return ILType.wasmRefHierarchyTopTypes.contains(last)
            }
            return false
        }

        if let label {
            let labelType = b.type(of: label).wasmLabelType!
            let lastParamType = labelType.parameters.last!

            let sourceVar = function.findOrGenerateWasmVar(ofType: lastParamType)
            let (targetRefType, typeDef) = b.randomWasmReferenceType(
                withAbstractSuperType: lastParamType)
            let args = labelType.parameters.dropLast().map(function.findOrGenerateWasmVar)

            generateBranchOnCast(
                b: b, sourceVar: sourceVar, targetRefType: targetRefType, typeDef: typeDef,
                to: label, args: args, branchOnCastFail: true)
        } else {
            let topType = ILType.wasmRefHierarchyTopTypes.randomElement()!
            let outputTypes = b.randomWasmBlockOutputTypes(upTo: 2) + [topType]

            function.wasmBuildBlockWithResults(with: [] => outputTypes, args: []) {
                blockLabel, _ in
                let sourceVar = function.findOrGenerateWasmVar(ofType: topType)
                let (targetRefType, typeDef) = b.randomWasmReferenceType(
                    withAbstractSuperType: topType)
                let args = outputTypes.map(function.findOrGenerateWasmVar)

                generateBranchOnCast(
                    b: b, sourceVar: sourceVar, targetRefType: targetRefType, typeDef: typeDef,
                    to: blockLabel, args: args.dropLast(), branchOnCastFail: true)
                return args
            }
        }
    },

    // TODO split this into a multi-part Generator.
    CodeGenerator(
        "WasmBranchTableGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmi32)
    ) { b, value in
        let function = b.currentWasmModule.currentWasmFunction
        let parameterTypes: [ILType]
        // Only reuse labels without non-nullable reference parameters, so branch instructions can
        // always be constructed even after splicing.
        // TODO(mliedtke): We should allow non-nullable labels as targets, however, this
        // requires being able to emit branches to them.
        if let label = b.findVariable(satisfying: { v in
            b.type(of: v).wasmLabelType?.parameters.allSatisfy {
                $0.wasmReferenceType?.nullability ?? true
            } == true
        }) {
            parameterTypes = b.type(of: label).wasmLabelType!.parameters
        } else {
            parameterTypes = b.randomWasmBlockOutputTypes(upTo: 3)
        }
        let extraBlockCount = Int.random(in: 1...5)
        let valueCount = Int.random(in: 0...20)
        let signature = [] => parameterTypes
        let signatureDef = b.wasmDefineAdHocSignatureType(signature: signature)
        (0..<extraBlockCount).forEach { _ in
            b.emit(WasmBeginBlock(parameterCount: 0), withInputs: [signatureDef])
        }
        let labels = (0...valueCount).map { _ in
            b.randomVariable(ofType: .wasmLabel(parameterTypes))!
        }
        let args = parameterTypes.map(function.findOrGenerateWasmVar)
        function.wasmBranchTable(on: value, labels: labels, args: args)
        (0..<extraBlockCount).forEach { n in
            let results = parameterTypes.map(function.findOrGenerateWasmVar)
            b.emit(
                WasmEndBlock(outputCount: parameterTypes.count),
                withInputs: [signatureDef] + results)
            b.buildRecursive(n: 4)
        }
    },

    // TODO: split this into a multi-part Generator, such that we can use the `produces` annotation to make this produce an exception label.
    CodeGenerator(
        "WasmTryTableGenerator",
        [
            GeneratorStub(
                "WasmTryTableGenerator",
                inContext: .single(.wasmFunction)
            ) { b in
                let function = b.currentWasmModule.currentWasmFunction
                let tags = (0..<Int.random(in: 0...3)).map { _ in
                    let tag = b.randomVariable(ofType: .object(ofGroup: "WasmTag"))
                    // nil will map to a catch all. Note that this means that we can generate multiple
                    // catch all targets.
                    b.reportErrorIf(
                        tag != nil && !b.type(of: tag!).isWasmTagType,
                        "Expected tag misses the WasmTagType extension for variable \(String(describing: tag))."
                    )
                    return tag == nil || b.type(of: tag!).wasmTagType!.isJSTag || probability(0.1)
                        ? nil : tag
                }
                let withExnRef = tags.map { _ in Bool.random() }

                let signatureDefs = zip(tags, withExnRef).map {
                    tag, withExnRef in
                    var outputTypes: [ILType] =
                        if let tag = tag {
                            b.type(of: tag).wasmTagType!.parameters
                        } else {
                            []
                        }
                    if withExnRef {
                        outputTypes.append(.wasmExnRef())
                    }
                    let signature = [] => outputTypes
                    let signatureDef = b.wasmDefineAdHocSignatureType(signature: signature)
                    b.emit(WasmBeginBlock(parameterCount: 0), withInputs: [signatureDef])
                    return signatureDef
                }
                // Look up the labels. In most cases these will be exactly the ones produced by the blocks
                // above but also any other matching existing block could be used. (Similar, tags with the
                // same parameter types could also be mapped to the same block.)
                let labels = signatureDefs.map { signatureDef in
                    b.randomVariable(
                        ofType: .wasmLabel(
                            b.type(of: signatureDef).wasmFunctionSignatureDefSignature.outputTypes))!
                }
                let catches = zip(tags, withExnRef).map {
                    tag, withExnRef -> WasmBeginTryTable.CatchKind in
                    tag == nil
                        ? (withExnRef ? .AllRef : .AllNoRef)
                        : (withExnRef ? .Ref : .NoRef)
                }

                var tryArgs = b.randomWasmBlockArguments(upTo: 5)
                let tryParameters = tryArgs.map { b.type(of: $0) }
                let tryOutputTypes = b.randomWasmBlockOutputTypes(upTo: 5)
                tryArgs += zip(tags, labels).map { tag, label in
                    tag == nil ? [label] : [tag!, label]
                }.joined()

                function.wasmBuildTryTable(
                    with: tryParameters => tryOutputTypes, args: tryArgs,
                    catches: catches
                ) { _, _ in
                    b.buildRecursive(n: defaultCodeGenerationAmount)
                    return tryOutputTypes.map(function.findOrGenerateWasmVar)
                }
                signatureDefs.reversed().enumerated().forEach { n, signatureDef in
                    let wasmSignature = b.type(of: signatureDef).wasmFunctionSignatureDefSignature
                    let results = wasmSignature.outputTypes.map(function.findOrGenerateWasmVar)
                    b.emit(
                        WasmEndBlock(outputCount: wasmSignature.outputTypes.count),
                        withInputs: [signatureDef] + results)
                    b.buildRecursive(n: defaultCodeGenerationAmount)
                }
            }
        ]),

    CodeGenerator(
        "ConstSimd128Generator", inContext: .single(.wasmFunction),
        produces: [.wasmSimd128]
    ) { b in
        let function = b.currentWasmModule.currentWasmFunction
        function.constSimd128(
            value: (0..<16).map { _ in UInt8.random(in: UInt8.min...UInt8.max) }
        )
    },

    CodeGenerator(
        "WasmSimdShuffleGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmSimd128, .wasmSimd128), produces: [.wasmSimd128]
    ) { b, lhs, rhs in
        let function = b.currentWasmModule.currentWasmFunction
        function.wasmSimdShuffle(lhs, rhs, WasmSimdShuffle.randomLaneMask())
    },

    CodeGenerator(
        "WasmSimd128IntegerUnOpGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmSimd128), produces: []
    ) { b, input in
        let shape = chooseUniform(
            from: WasmSimd128Shape.allCases.filter { return !$0.isFloat() })
        let unOpKind = chooseUniform(
            from: WasmSimd128IntegerUnOpKind.allCases.filter {
                return $0.isValidForShape(shape: shape)
            })

        let function = b.currentWasmModule.currentWasmFunction
        function.wasmSimd128IntegerUnOp(input, shape, unOpKind)
    },

    CodeGenerator(
        "WasmSimd128IntegerBinOpGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmSimd128), produces: [.wasmSimd128]
    ) { b, lhs in
        let shape = chooseUniform(
            from: WasmSimd128Shape.allCases.filter { return !$0.isFloat() })
        let binOpKind = chooseUniform(
            from: WasmSimd128IntegerBinOpKind.allCases.filter {
                return $0.isValidForShape(shape: shape)
            })
        let function = b.currentWasmModule.currentWasmFunction

        // Shifts take an i32 as an rhs input, the others take a regular .wasmSimd128 input.
        let rhsType = binOpKind.isShift() ? ILType.wasmi32 : .wasmSimd128
        var rhs = function.findOrGenerateWasmVar(ofType: rhsType)
        function.wasmSimd128IntegerBinOp(lhs, rhs, shape, binOpKind)
    },

    CodeGenerator(
        "WasmSimd128IntegerTernaryOpGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmSimd128, .wasmSimd128, .wasmSimd128),
        produces: [.wasmSimd128]
    ) { b, left, mid, right in
        let shape = chooseUniform(from: WasmSimd128Shape.allCases.filter { !$0.isFloat() })
        let ternaryOpKind = chooseUniform(
            from: WasmSimd128IntegerTernaryOpKind.allCases.filter {
                $0.isValidForShape(shape: shape)
            })

        let function = b.currentWasmModule.currentWasmFunction
        function.wasmSimd128IntegerTernaryOp(left, mid, right, shape, ternaryOpKind)
    },

    CodeGenerator(
        "WasmSimd128FloatUnOpGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmSimd128), produces: [.wasmSimd128]
    ) { b, input in
        let shape = chooseUniform(
            from: WasmSimd128Shape.allCases.filter { return $0.isFloat() })
        let unOpKind = chooseUniform(
            from: WasmSimd128FloatUnOpKind.allCases.filter {
                return $0.isValidForShape(shape: shape)
            })

        let function = b.currentWasmModule.currentWasmFunction
        function.wasmSimd128FloatUnOp(input, shape, unOpKind)
    },

    CodeGenerator(
        "WasmSimd128FloatBinOpGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmSimd128, .wasmSimd128), produces: [.wasmSimd128]
    ) { b, lhs, rhs in
        let shape = chooseUniform(
            from: WasmSimd128Shape.allCases.filter { return $0.isFloat() })
        let binOpKind = chooseUniform(
            from: WasmSimd128FloatBinOpKind.allCases.filter {
                return $0.isValidForShape(shape: shape)
            })

        let function = b.currentWasmModule.currentWasmFunction
        function.wasmSimd128FloatBinOp(lhs, rhs, shape, binOpKind)
    },

    CodeGenerator(
        "WasmSimd128FloatTernaryOpGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmSimd128, .wasmSimd128, .wasmSimd128),
        produces: [.wasmSimd128]
    ) { b, left, mid, right in
        let shape = chooseUniform(from: WasmSimd128Shape.allCases.filter { $0.isFloat() })
        let ternaryOpKind = chooseUniform(
            from: WasmSimd128FloatTernaryOpKind.allCases.filter {
                $0.isValidForShape(shape: shape)
            })

        let function = b.currentWasmModule.currentWasmFunction
        function.wasmSimd128FloatTernaryOp(left, mid, right, shape, ternaryOpKind)
    },

    CodeGenerator(
        "WasmSimd128CompareGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmSimd128, .wasmSimd128), produces: [.wasmSimd128]
    ) { b, lhs, rhs in
        let shape = chooseUniform(from: WasmSimd128Shape.allCases)
        let compareOpKind = b.randomSimd128CompareOpKind(shape)

        let function = b.currentWasmModule.currentWasmFunction
        function.wasmSimd128Compare(lhs, rhs, shape, compareOpKind)
    },

    CodeGenerator(
        "WasmSimdSplatGenerator", inContext: .single(.wasmFunction),
        produces: [.wasmSimd128]
    ) { b in
        let function = b.currentWasmModule.currentWasmFunction
        let kind = chooseUniform(from: WasmSimdSplat.Kind.allCases)
        function.wasmSimdSplat(
            kind: kind, function.findOrGenerateWasmVar(ofType: kind.laneType()))
    },

    CodeGenerator(
        "WasmSimdExtractLaneGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmSimd128)
    ) { b, input in
        let function = b.currentWasmModule.currentWasmFunction
        let kind = chooseUniform(from: WasmSimdExtractLane.Kind.allCases)
        function.wasmSimdExtractLane(
            kind: kind, input, Int.random(in: 0..<kind.laneCount()))
    },

    CodeGenerator(
        "WasmSimdReplaceLaneGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.wasmSimd128), produces: [.wasmSimd128]
    ) { b, input in
        let function = b.currentWasmModule.currentWasmFunction
        let kind = chooseUniform(from: WasmSimdReplaceLane.Kind.allCases)
        let replacement = function.findOrGenerateWasmVar(
            ofType: kind.laneType())
        function.wasmSimdReplaceLane(
            kind: kind, input, replacement, Int.random(in: 0..<kind.laneCount())
        )
    },

    CodeGenerator(
        "WasmSimdStoreLaneGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmMemory"), .wasmSimd128)
    ) { b, memory, simdValue in
        if b.hasZeroPages(memory: memory) { return }

        let function = b.currentWasmModule.currentWasmFunction
        let (dynamicOffset, staticOffset) = b.generateMemoryIndexes(
            forMemory: memory)
        let kind = chooseUniform(from: WasmSimdStoreLane.Kind.allCases)
        function.wasmSimdStoreLane(
            kind: kind, memory: memory, dynamicOffset: dynamicOffset,
            staticOffset: staticOffset, from: simdValue,
            lane: Int.random(in: 0..<kind.laneCount()))
    },

    CodeGenerator(
        "WasmSimdLoadLaneGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmMemory"), .wasmSimd128)
    ) { b, memory, simdValue in
        if b.hasZeroPages(memory: memory) { return }

        let function = b.currentWasmModule.currentWasmFunction
        let (dynamicOffset, staticOffset) = b.generateMemoryIndexes(
            forMemory: memory)
        let kind = chooseUniform(from: WasmSimdLoadLane.Kind.allCases)
        function.wasmSimdLoadLane(
            kind: kind, memory: memory, dynamicOffset: dynamicOffset,
            staticOffset: staticOffset, into: simdValue,
            lane: Int.random(in: 0..<kind.laneCount()))
    },

    CodeGenerator(
        "WasmSimdLoadGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmMemory"))
    ) { b, memory in
        if b.hasZeroPages(memory: memory) { return }

        let function = b.currentWasmModule.currentWasmFunction
        let (dynamicOffset, staticOffset) = b.generateMemoryIndexes(
            forMemory: memory)
        let kind = chooseUniform(from: WasmSimdLoad.Kind.allCases)
        function.wasmSimdLoad(
            kind: kind, memory: memory, dynamicOffset: dynamicOffset,
            staticOffset: staticOffset)
    },

    CodeGenerator(
        "WasmSimdRevecGenerator", inContext: .single(.wasmFunction),
        inputs: .required(.object(ofGroup: "WasmMemory")),
        produces: [.wasmSimd128]
    ) { b, memory in
        let function = b.currentWasmModule.currentWasmFunction
        let memType = b.type(of: memory).wasmMemoryType!
        let memSize = Int64(memType.limits.min) * Int64(WasmConstants.specWasmMemPageSize)
        let canUseMemory = memSize >= 64

        // V8's StoreLoadInfo requires a shared dynamic index across paired loads/stores and
        // staticOffset >= 16 so Simd128LoadTransformOp always emits Word64Add.
        let dynamicVal = canUseMemory ? b.randomNonNegativeIndex(upTo: memSize - 64) : 0
        let sharedIndex = canUseMemory ? function.memoryArgument(dynamicVal, memType) : nil
        let maxBaseOffset = canUseMemory ? memSize - dynamicVal - 48 : 0

        func randomBaseOffset() -> UInt64 {
            return UInt64(b.randomNonNegativeIndex(upTo: maxBaseOffset)) + 16
        }

        // Emit lane 0 leaf and prepare its lane 1 counterpart.
        let l0: Variable
        let emitLane1Leaf: () -> Variable
        if canUseMemory, let index = sharedIndex, probability(0.7) {
            let kind = chooseUniform(from: WasmSimdLoad.Kind.allCases)
            let offset = randomBaseOffset()
            let stride: UInt64 =
                switch kind {
                case .LoadS128: 16
                case .Load8x8S, .Load8x8U, .Load16x4S, .Load16x4U, .Load32x2S, .Load32x2U: 8
                case .Load8Splat, .Load16Splat, .Load32Splat, .Load64Splat, .Load32Zero,
                    .Load64Zero:
                    0
                }
            l0 = function.wasmSimdLoad(
                kind: kind, memory: memory, dynamicOffset: index, staticOffset: offset)
            emitLane1Leaf = {
                function.wasmSimdLoad(
                    kind: kind, memory: memory, dynamicOffset: index,
                    staticOffset: offset + stride)
            }
        } else {
            let bytes0 = (0..<16).map { _ in UInt8.random(in: UInt8.min...UInt8.max) }
            var bytes1 = (0..<16).map { _ in UInt8.random(in: UInt8.min...UInt8.max) }
            if bytes0 == bytes1 {
                bytes1[0] = bytes0[0] &+ 1
            }
            l0 = function.constSimd128(value: bytes0)
            emitLane1Leaf = { function.constSimd128(value: bytes1) }
        }

        // Delegate 1-2 SIMD operations to existing SIMD generators and record the emitted ops.
        let simdGeneratorNames = [
            "WasmSimd128IntegerUnOpGenerator",
            "WasmSimd128IntegerBinOpGenerator",
            "WasmSimd128IntegerTernaryOpGenerator",
            "WasmSimd128FloatUnOpGenerator",
            "WasmSimd128FloatBinOpGenerator",
            "WasmSimd128FloatTernaryOpGenerator",
            "WasmSimd128CompareGenerator",
            "WasmSimdReplaceLaneGenerator",
            "WasmSimdShuffleGenerator",
        ]
        var lane0Instructions = [Instruction]()
        for _ in 0..<Int.random(in: 1...2) {
            let name = chooseUniform(from: simdGeneratorNames)
            if let gen = b.fuzzer.codeGenerators.first(where: { $0.name == name }),
                b.complete(generator: gen, withBudget: 0) > 0
            {
                let instr = b.lastInstruction()
                if instr.hasOneOutput && b.type(of: instr.output) == .wasmSimd128 {
                    lane0Instructions.append(instr)
                }
            }
        }
        if lane0Instructions.isEmpty {
            _ = function.wasmSimd128IntegerBinOp(l0, l0, .i32x4, .add)
            lane0Instructions.append(b.lastInstruction())
        }

        // Fold any unconsumed lane 0 SIMD outputs so the whole slice forms a single connected DAG.
        let consumed = Set(lane0Instructions.flatMap { $0.inputs })
        var unconsumed = ([l0] + lane0Instructions.map { $0.output }).filter {
            !consumed.contains($0)
        }
        while unconsumed.count > 1 {
            let rhs = unconsumed.removeLast()
            let lhs = unconsumed.removeLast()
            let folded = function.wasmSimd128IntegerBinOp(lhs, rhs, .i32x4, .add)
            lane0Instructions.append(b.lastInstruction())
            unconsumed.append(folded)
        }
        let root0 = unconsumed[0]

        // Clone the lane 0 instruction slice for lane 1.
        let l1 = emitLane1Leaf()
        var twin = VariableMap<Variable>()
        twin[l0] = l1
        for instr in lane0Instructions {
            var twinOp = instr.op
            var twinInputs = instr.inputs.map { twin[$0] ?? $0 }
            if let op = instr.op as? WasmSimd128IntegerUnOp,
                op.unOpKind == .extend_low_s || op.unOpKind == .extend_low_u
            {
                twinOp = WasmSimd128IntegerUnOp(
                    shape: op.shape,
                    unOpKind: op.unOpKind == .extend_low_s ? .extend_high_s : .extend_high_u)
                twinInputs = Array(instr.inputs)
            } else if let op = instr.op as? WasmSimd128IntegerBinOp,
                op.binOpKind == .extmul_low_s || op.binOpKind == .extmul_low_u
            {
                twinOp = WasmSimd128IntegerBinOp(
                    shape: op.shape,
                    binOpKind: op.binOpKind == .extmul_low_s ? .extmul_high_s : .extmul_high_u)
                twinInputs = Array(instr.inputs)
            }
            let twinInstr = b.emit(twinOp, withInputs: twinInputs)
            twin[instr.output] = twinInstr.output
        }
        let root1 = twin[root0]!

        // Terminate with either a paired S128StoreMem seed (forward or reversed order)
        // or a horizontal REDUCE_SEED_KIND binary operation.
        if canUseMemory, let index = sharedIndex, probability(0.75) {
            let storeOffset = randomBaseOffset()
            let (firstVal, firstOff, secondVal, secondOff) =
                Bool.random()
                ? (root0, storeOffset, root1, storeOffset + 16)
                : (root1, storeOffset + 16, root0, storeOffset)
            function.wasmMemoryStore(
                memory: memory, dynamicOffset: index, value: firstVal,
                storeType: .S128StoreMem, staticOffset: firstOff)
            function.wasmMemoryStore(
                memory: memory, dynamicOffset: index, value: secondVal,
                storeType: .S128StoreMem, staticOffset: secondOff)
        } else {
            let reduceSeeds: [(WasmSimd128Shape, WasmSimd128IntegerBinOpKind)] = [
                (.i64x2, .add), (.i32x4, .add), (.i8x16, .add),
                (.i16x8, .add_sat_s), (.i16x8, .add_sat_u),
                (.i8x16, .add_sat_s), (.i8x16, .add_sat_u),
                (.i16x8, .narrow_s), (.i16x8, .narrow_u),
                (.i8x16, .narrow_s), (.i8x16, .narrow_u),
            ]
            let (shape, binOpKind) = chooseUniform(from: reduceSeeds)
            let reduced = function.wasmSimd128IntegerBinOp(root0, root1, shape, binOpKind)
            if canUseMemory, let index = sharedIndex {
                function.wasmMemoryStore(
                    memory: memory, dynamicOffset: index, value: reduced,
                    storeType: .S128StoreMem, staticOffset: randomBaseOffset())
            }
        }
    },

    // TODO: Add three generators for JSPI
    // We need a WrapSuspendingGenerator that takes a callable and wraps it, this should get typed as .object(ofGroup: "WasmSuspenderObject" and we should attach a WasmTypeExtension that stores the signature of the wrapped function
    // Then we need a WasmJsCallSuspendingFunctionGenerator that takes such a WasmSuspenderObject function, unpacks the signature and emits a WasmJsCall
    // Then we also need a WrapPromisingGenerator that requires a WebAssembly module object, gets the exports field and its methods and then wraps one of those.
    // For all of this to work we need to add a WasmTypeExtension and ideally the dynamic object group inference.

    CodeGenerator(
        "WasmMemoryToResizableBufferGenerator",
        inContext: .single(.javascript),
        inputs: .required(.object(ofGroup: "WasmMemory")),
        produces: [.jsArrayBuffer | .jsSharedArrayBuffer]
    ) { b, memory in
        b.callMethod("toResizableBuffer", on: memory)
    },

    CodeGenerator(
        "WasmMemoryToFixedLengthBufferGenerator",
        inContext: .single(.javascript),
        inputs: .required(.object(ofGroup: "WasmMemory")),
        produces: [.jsArrayBuffer | .jsSharedArrayBuffer]
    ) { b, memory in
        b.callMethod("toFixedLengthBuffer", on: memory)
    },

    CodeGenerator(
        "WasmMemoryJSGrowGenerator",
        inContext: .single(.javascript),
        inputs: .required(.object(ofGroup: "WasmMemory"))
    ) { b, memory in
        b.jsGrowWasmMemory(memory)
    },

    CodeGenerator(
        "Wasmi64WideBinOpGenerator",
        inContext: .single(.wasmFunction),
        inputs: .required(.wasmi64, .wasmi64, .wasmi64, .wasmi64),
        produces: [.wasmi64, .wasmi64]
    ) { b, lo1, hi1, lo2, hi2 in
        let function = b.currentWasmModule.currentWasmFunction
        if probability(0.1) {
            // Generate chained 3-way 64-bit addition with zero high inputs (Word64Add3Op).
            let zero = function.consti64(0)
            let inner = function.wasmi64WideBinOp(lo1, zero, lo2, zero, op: .add128)
            if Bool.random() {
                function.wasmi64WideBinOp(inner[0], inner[1], hi1, zero, op: .add128)
            } else {
                function.wasmi64WideBinOp(hi1, zero, inner[0], inner[1], op: .add128)
            }
        } else {
            function.wasmi64WideBinOp(
                lo1, hi1, lo2, hi2, op: chooseUniform(from: WasmWideBinaryOpKind.allCases))
        }
    },
    CodeGenerator(
        "Wasmi64WideMulOpGenerator",
        inContext: .single(.wasmFunction),
        inputs: .required(.wasmi64, .wasmi64),
        produces: [.wasmi64, .wasmi64]
    ) { b, lhs, rhs in
        b.currentWasmModule.currentWasmFunction.wasmi64WideMulOp(
            lhs, rhs, op: chooseUniform(from: WasmWideMulOpKind.allCases))
    },
]

private let wasmArrayTypeGenerator = {
    GeneratorStub(
        "WasmArrayTypeGenerator",
        inContext: .single(.wasmTypeGroup),
        producesComplex: [.init(.wasmTypeDef(), .IsWasmArray)]
    ) { b in
        let isFinal = probability(0.25)
        // Define array type with super type (currently: super type and sub type have the same element type)
        if probability(0.25),
            // We avoid using super types with self-references to ensure programs are valid.
            // To support this in the future, we need to replace the self-reference in the
            // sub type with a reference to the super type.
            let superType = b.findVariable(satisfying: {
                if let desc = b.type(of: $0).wasmTypeDefinition?.description
                    as? WasmArrayTypeDescription
                {
                    return !desc.hasUnresolvedSelfReferences() && !desc.isFinal
                }
                return false
            })
        {
            b.generateSubtype(for: superType, isFinal: isFinal)
            return
        }

        // Define array type without super type
        let mutability = probability(0.75)
        if let elementType = b.randomWasmTypeDef(),
            probability(0.25)
        {
            // Excluding non-nullable references from referring to a self-reference ensures we do not end up with cycles of non-nullable references.
            let nullability =
                b.type(of: elementType).wasmTypeDefinition!.description
                == .selfReference || probability(0.5)
            let isExact = b.fuzzer.config.enableCustomDescriptors && probability(0.5)
            b.wasmDefineArrayType(
                elementType: .wasmRef(.Index(isExact: isExact), nullability: nullability),
                mutability: mutability, indexType: elementType, isFinal: isFinal)
        } else {
            b.wasmDefineArrayType(
                elementType: chooseUniform(
                    from: [
                        .wasmPackedI8, .wasmPackedI16, .wasmi32, .wasmi64, .wasmf32, .wasmf64,
                        .wasmSimd128,
                    ]
                        + WasmAbstractHeapType.allCases.map {
                            ILType.wasmRef($0, nullability: Bool.random())
                        }),
                mutability: mutability, isFinal: isFinal)
        }
    }
}

// Custom descriptors structs are handled by WasmCustomDescriptorsStructTypesGenerator.
private let wasmStructTypeGenerator = {
    GeneratorStub(
        "WasmStructTypeGenerator",
        inContext: .single(.wasmTypeGroup),
        producesComplex: [.init(.wasmTypeDef(), .IsWasmStruct)]
    ) { b in
        let isFinal = probability(0.25)
        // Define struct type with super type (currently: super type and sub type have the same fields)
        if probability(0.25),
            // We avoid using super types with self-references to ensure programs are valid.
            // To support this in the future, we need to replace the self-reference in the
            // sub type with a reference to the super type.
            // In the case of forward references, this requires more thought.
            let superType = b.findVariable(satisfying: {
                if let desc = b.type(of: $0).wasmTypeDefinition?.description
                    as? WasmStructTypeDescription
                {
                    return !desc.hasUnresolvedSelfReferences() && !desc.isFinal
                        && desc.describes == nil && desc.descriptor == nil
                }
                return false
            })
        {
            b.generateSubtype(for: superType, isFinal: isFinal)
            return
        }

        // Define struct type without super type
        let (fields, indexTypes) = b.generateRandomWasmStructFields()

        b.wasmDefineStructType(fields: fields, indexTypes: indexTypes, isFinal: isFinal)
    }
}

private let wasmSignatureTypeGenerator = {
    GeneratorStub(
        "WasmSignatureTypeGenerator",
        inContext: .single(.wasmTypeGroup),
        producesComplex: [.init(.wasmTypeDef(), .IsWasmFunction)]
    ) { b in
        let isFinal = probability(0.25)
        // Define signature type with super type (currently: super type and sub type have the same signature)
        if probability(0.25),
            // We avoid using super types with self-references to ensure programs are valid.
            let superType = b.findVariable(satisfying: {
                if let desc = b.type(of: $0).wasmTypeDefinition?.description
                    as? WasmSignatureTypeDescription
                {
                    return !desc.hasUnresolvedSelfReferences() && !desc.isFinal
                }
                return false
            })
        {
            b.generateSubtype(for: superType, isFinal: isFinal)
            return
        }

        // Define signature type without super type
        let (signature, indexTypes) = b.randomWasmGcSignature(isJsCompatible: probability(0.9))
        b.wasmDefineSignatureType(signature: signature, indexTypes: indexTypes, isFinal: isFinal)
    }
}

private let wasmCustomDescriptorsStructTypesGenerator = {
    GeneratorStub(
        "WasmCustomDescriptorsStructTypesGenerator",
        inContext: .single(.wasmTypeGroup),
        producesComplex: [
            .init(.wasmTypeDef(), .IsWasmStructWithDescriptor),  // The described struct
            .init(.wasmTypeDef(), .IsWasmStruct),  // The descriptor struct
        ]
    ) { b in
        let isFinal = probability(0.25)
        if probability(0.25),
            let superType = b.findVariable(satisfying: {
                if let desc = b.type(of: $0).wasmTypeDefinition?.description
                    as? WasmStructTypeDescription,
                    let descriptor = desc.descriptor
                {
                    assert(desc.isFinal == descriptor.isFinal)
                    return !desc.hasUnresolvedSelfReferences() && !desc.isFinal
                }
                return false
            })
        {
            b.generateSubtype(for: superType, isFinal: isFinal)
            return
        }

        let (fieldsA, indexTypesA) = b.generateRandomWasmStructFields()
        let typeA = b.wasmDefineStructType(
            fields: fieldsA, indexTypes: indexTypesA, isFinal: isFinal
        )

        var (fieldsB, indexTypesB) = b.generateRandomWasmStructFields()
        if probability(0.5) {
            // For JS prototype interop ([[GetPrototypeOf]]), a descriptor struct's first field
            // must be an immutable externref.
            fieldsB.insert(
                WasmStructTypeDescription.Field(type: .wasmExternRef(), mutability: false), at: 0)
        }
        _ = b.wasmDefineStructType(
            fields: fieldsB, indexTypes: indexTypesB, isFinal: isFinal, describes: typeA)
    }
}

/// Code generators that may only be used if the custom descriptors feature is enabled.
///
/// These are registered separately (see `wasmCodeGenerators()`) because they guarantee to
/// produce/consume struct types with custom descriptors, which cannot be created when the feature
/// is disabled.
private let wasmCustomDescriptorsCodeGenerators: [CodeGenerator] = [
    CodeGenerator(
        "WasmCustomDescriptorsStructTypesGenerator", [wasmCustomDescriptorsStructTypesGenerator()]),

    CodeGenerator(
        "WasmJSInteropConfigureAllArrayTypesGenerator",
        producesComplex: [
            .init(.wasmTypeDef(), .IsWasmCanonicalExternRefArray),
            .init(.wasmTypeDef(), .IsWasmCanonicalFuncRefArray),
            .init(.wasmTypeDef(), .IsWasmCanonicalPackedI8Array),
        ],
        useInPrefix: true
    ) { b in
        b.wasmDefineTypeGroup {
            [b.wasmDefineArrayType(elementType: .wasmExternRef(), mutability: true, isFinal: true)]
        }
        b.wasmDefineTypeGroup {
            [b.wasmDefineArrayType(elementType: .wasmFuncRef(), mutability: true, isFinal: true)]
        }
        b.wasmDefineTypeGroup {
            [b.wasmDefineArrayType(elementType: .wasmPackedI8, mutability: true, isFinal: true)]
        }
    },

    // TODO(bettscheider): Use externref element segments + lifter stack elision to hit V8
    // Liftoff's PrototypeSetupSequenceDetector fast path.
    CodeGenerator(
        "WasmJSPrototypesConfigureAllGenerator",
        inContext: .single(.wasm),
        inputs: .requiredComplex(
            .init(.wasmTypeDef(), .IsWasmCanonicalExternRefArray),
            .init(.wasmTypeDef(), .IsWasmCanonicalFuncRefArray),
            .init(.wasmTypeDef(), .IsWasmCanonicalPackedI8Array),
            // Guarantees at least one function to install as a constructor or method.
            .init(.wasmFunctionDef()))
    ) { b, prototypesArrayType, functionsArrayType, dataArrayType, _ in
        let module = b.currentWasmModule

        // Prefer the custom names, which JS code expects on described structs (see
        // ProgramBuilder.mapWasmToJsType): method names for methods, property names for accessors
        // and constructors. Occasionally use special names.
        func randomConfigName(isMethod: Bool) -> String {
            if probability(0.1) {
                return chooseUniform(from: [
                    "0", "1", "valueOf", "toString", "constructor", "prototype", "",
                ])
            }
            return isMethod ? b.randomCustomMethodName() : b.randomCustomPropertyName()
        }

        func randomMethods(maxCount: Int) -> [WasmPrototypeConfiguration.MethodConfig] {
            var methods: [WasmPrototypeConfiguration.MethodConfig] = []
            let count = Int.random(in: 0...maxCount)
            while methods.count < count {
                // Occasionally pair a getter and setter under the same name to exercise
                // AccessorPair merging in the engine.
                if methods.count + 2 <= count && probability(0.3) {
                    let name = randomConfigName(isMethod: false)
                    methods.append(.init(kind: .getter, name: name))
                    methods.append(.init(kind: .setter, name: name))
                } else {
                    let kind = chooseUniform(from: WasmPrototypeConfiguration.MethodKind.allCases)
                    methods.append(
                        .init(kind: kind, name: randomConfigName(isMethod: kind == .method)))
                }
            }
            return methods
        }

        // Instance methods and accessors get their JS receiver (typically a described Wasm struct)
        // as the first argument, so prefer functions whose first parameter accepts a struct.
        func randomFunction(receivesStruct: Bool) -> Variable {
            if receivesStruct,
                let funcDef = b.findVariable(satisfying: {
                    let t = b.type(of: $0)
                    guard t.Is(.wasmFunctionDef()),
                        let receiver = t.wasmFunctionDefSignature?.parameterTypes.first
                    else { return false }
                    return ILType.wasmRefExtern().Is(receiver)
                        || ILType.wasmRefStruct().Is(receiver)
                        || (receiver.Is(.wasmStructRef()) && !receiver.Is(.wasmNullRef()))
                })
            {
                return funcDef
            }
            return b.findVariable { b.type(of: $0).Is(.wasmFunctionDef()) }!
        }

        let numProtos = Int.random(in: 0...3)
        // Prefer distinct externref WasmGlobals so prototypes don't alias each other.
        var chosenGlobals = Set<Variable>()
        var protoGlobals: [Variable?] = []
        for _ in 0..<numProtos {
            if probability(0.75),
                let global = b.findExternRefWasmGlobal(excluding: chosenGlobals)
                    ?? b.findExternRefWasmGlobal()
            {
                chosenGlobals.insert(global)
                protoGlobals.append(global)
            } else {
                protoGlobals.append(nil)
            }
        }

        var protoConfigs: [WasmPrototypeConfiguration.ProtoConfig] = []

        for protoIdx in 0..<numProtos {
            let ctor: WasmPrototypeConfiguration.ConstructorConfig? =
                probability(0.5)
                ? .init(
                    name: randomConfigName(isMethod: false),
                    staticMethods: randomMethods(maxCount: 2))
                : nil
            let methods = randomMethods(maxCount: 3)
            // Avoid self-parenting cycles (Object.setPrototypeOf(P, P) throws TypeError and aborts
            // module instantiation); mutators can still trigger cycles by aliasing inputs.
            let distinctParents = (0..<protoIdx).filter {
                protoGlobals[protoIdx] != nil && protoGlobals[$0] != nil
                    && protoGlobals[$0] != protoGlobals[protoIdx]
            }
            let parentIdx: Int32 =
                (!distinctParents.isEmpty && probability(0.5))
                ? Int32(distinctParents.randomElement()!) : -1
            protoConfigs.append(
                .init(constructor: ctor, methods: methods, parentIndex: parentIdx))
        }

        let config = WasmPrototypeConfiguration(prototypes: protoConfigs)
        // configureAll consumes the functions in this order: per prototype, the constructor and its
        // static methods (which don't get a receiver), then the instance methods and accessors.
        var funcDefs: [Variable] = []
        for proto in protoConfigs {
            if let ctor = proto.constructor {
                for _ in 0...ctor.staticMethods.count {
                    funcDefs.append(randomFunction(receivesStruct: false))
                }
            }
            for _ in proto.methods {
                funcDefs.append(randomFunction(receivesStruct: true))
            }
        }
        assert(funcDefs.count == config.totalFunctionCount)

        let functionsSegment = module.addElementSegment(elements: funcDefs)
        let configBytes = config.encode()
        let dataSegment = module.addDataSegment(segment: configBytes)

        let startFunction = module.addWasmFunction(with: [] => []) { function, _, _ in
            let protoVars = protoGlobals.map { global in
                if let global {
                    return function.wasmLoadGlobal(globalVariable: global)
                }
                return function.findOrGenerateWasmVar(ofType: .wasmExternRef())
            }
            let prototypesArray = function.wasmArrayNewFixed(
                arrayType: prototypesArrayType, elements: protoVars)
            let functionsArray = function.wasmArrayNewElem(
                arrayType: functionsArrayType, elementSegment: functionsSegment,
                offset: function.consti32(0), size: function.consti32(Int32(funcDefs.count)))
            let dataArray = function.wasmArrayNewData(
                arrayType: dataArrayType, dataSegment: dataSegment,
                offset: function.consti32(0), size: function.consti32(Int32(configBytes.count)))
            let constructors =
                (probability(0.75) ? function.loadRandomExternRefGlobal() : nil)
                ?? function.findOrGenerateWasmVar(ofType: .wasmExternRef())
            function.wasmJSPrototypesConfigureAll(
                prototypes: prototypesArray, functions: functionsArray,
                data: dataArray, constructors: constructors)
            return []
        }
        module.setPreferredStartFunction(startFunction)
    },

    CodeGenerator(
        "WasmRefGetDescGenerator", inContext: .single(.wasmFunction),
        inputs: .requiredComplex(.init(.wasmTypeDef(), .IsWasmStructWithDescriptor)),
        producesComplex: [.init(.anyNonNullableIndexRef, .IsWasmStruct)]
    ) { b, structTypeDef in
        let function = b.currentWasmModule.currentWasmFunction
        let structDesc =
            b.type(of: structTypeDef).wasmTypeDefinition!.description as! WasmStructTypeDescription
        let structType = ILType.wasmIndexRef(
            structDesc, nullability: false, isExact: false)
        let theStruct = function.findOrGenerateWasmVar(ofType: structType)
        function.wasmRefGetDesc(theStruct: theStruct)
    },

    CodeGenerator(
        "WasmRefCastDescEqGenerator", inContext: .single(.wasmFunction),
        inputs: .requiredComplex(.init(.wasmTypeDef(), .IsWasmStructWithDescriptor)),
        produces: [.wasmStructRef()]
    ) { b, structTypeDef in
        let function = b.currentWasmModule.currentWasmFunction
        let structDesc =
            b.type(of: structTypeDef).wasmTypeDefinition!.description as! WasmStructTypeDescription

        let descriptorType = ILType.wasmIndexRef(
            structDesc.descriptor!, nullability: probability(0.1), isExact: false)
        // According to the subtyping rules, `descriptor` can be exact or in-exact.
        let descriptor = function.findOrGenerateWasmVar(ofType: descriptorType)
        let descriptorIsExact = b.type(of: descriptor).wasmReferenceType!.kind.isExact
        let targetIsExact = descriptorIsExact && probability(0.5)

        // Either pick an arbitrary `anyref` (50%), or the described struct type itself (50%), and pass
        // that to `findOrGenerateWasmVar()`. In the latter case, the cast can still fail because it checks
        // whether the runtime descriptor instance matches.
        let sourceType =
            probability(0.5)
            ? ILType.wasmIndexRef(structDesc, nullability: true, isExact: false)
            : .wasmAnyRef()
        let sourceVar = function.findOrGenerateWasmVar(ofType: sourceType)

        let targetRefType = ILType.wasmRef(
            .Index(isExact: targetIsExact), nullability: probability(0.5))
        function.wasmRefCastDescEq(
            sourceVar, descriptorRef: descriptor, targetRefType: targetRefType)
    },

    CodeGenerator(
        "WasmBranchOnCastDescEqGenerator", inContext: .single(.wasmFunction),
        inputs: .requiredComplex(.init(.wasmTypeDef(), .IsWasmStructWithDescriptor))
    ) { b, structTypeDef in
        generateBranchOnCastDesc(b: b, structTypeDef: structTypeDef, branchOnCastFail: false)
    },

    CodeGenerator(
        "WasmBranchOnCastDescEqFailGenerator", inContext: .single(.wasmFunction),
        inputs: .requiredComplex(.init(.wasmTypeDef(), .IsWasmStructWithDescriptor))
    ) { b, structTypeDef in
        generateBranchOnCastDesc(b: b, structTypeDef: structTypeDef, branchOnCastFail: true)
    },
]

private func generateBranchOnCastDesc(
    b: ProgramBuilder, structTypeDef: Variable, branchOnCastFail: Bool
) {
    let function = b.currentWasmModule.currentWasmFunction
    // Guaranteed by the .IsWasmStructWithDescriptor input requirement of the calling generators.
    let structDesc =
        b.type(of: structTypeDef).wasmTypeDefinition!.description as! WasmStructTypeDescription

    // If the cast target type is exact, the descriptor needs to be exact as well, so request an
    // exact descriptor value whenever we want to cast to an exact type.
    let descriptorIsExact = probability(0.5)
    let castIsExact = descriptorIsExact && probability(0.5)
    // TODO(bettscheider): Support non-nullable target types. This requires being able to
    // generate non-nullable values for the block results, see randomWasmBlockOutputTypes().
    let castType = ILType.wasmRef(.Index(isExact: castIsExact), nullability: true)
    let descriptorType = ILType.wasmIndexRef(
        structDesc.descriptor!, nullability: probability(0.1), isExact: descriptorIsExact)

    let sourceType =
        probability(0.5)
        ? ILType.wasmIndexRef(structDesc, nullability: true, isExact: false)
        : .wasmAnyRef()

    // The value carried to the label: br_on_cast_desc branches with the successfully cast value,
    // br_on_cast_desc_fail with the original, uncast one.
    let branchedRefType =
        branchOnCastFail
        ? sourceType
        : ILType.wasmIndexRef(structDesc, nullability: true, isExact: castIsExact)

    @discardableResult
    func emitBranch(to label: Variable, args: [Variable]) -> [Variable] {
        assert(branchedRefType.Is(b.type(of: label).wasmLabelType!.parameters.last!))
        let descriptor = function.findOrGenerateWasmVar(ofType: descriptorType)
        assert(!castIsExact || b.type(of: descriptor).wasmReferenceType!.kind.isExact)
        let sourceVar = function.findOrGenerateWasmVar(ofType: sourceType)
        if branchOnCastFail {
            return function.wasmBranchOnCastDescEqFail(
                sourceVar, descriptorRef: descriptor, targetRefType: castType, to: label,
                args: args)
        } else {
            return function.wasmBranchOnCastDescEq(
                sourceVar, descriptorRef: descriptor, targetRefType: castType, to: label,
                args: args)
        }
    }

    // Branch out of an enclosing block whenever one can accept the branched value. Its last
    // parameter only has to be a supertype, so this also covers labels that expect an abstract
    // heap type or a supertype of the described struct.
    if let label = b.findVariable(satisfying: {
        guard let last = b.type(of: $0).wasmLabelType?.parameters.last else { return false }
        return branchedRefType.Is(last)
    }) {
        let labelParams = b.type(of: label).wasmLabelType!.parameters
        emitBranch(to: label, args: labelParams.dropLast().map(function.findOrGenerateWasmVar))
        return
    }

    // Otherwise create a fitting block ourselves, widening its label every now and then for the
    // same reason. (There is nothing to widen when branchedRefType is already the top type.)
    let blockRefType =
        branchedRefType == .wasmAnyRef() || probability(0.5)
        ? branchedRefType
        : chooseUniform(from: [
            // Drops the exactness of the cast type (a no-op if the branched type isn't exact).
            ILType.wasmIndexRef(structDesc, nullability: true, isExact: false),
            .wasmStructRef(),
            .wasmEqRef(),
            .wasmAnyRef(),
        ])
    let outputTypes = b.randomWasmBlockOutputTypes(upTo: 2) + [blockRefType]

    function.wasmBuildBlockWithResults(with: [] => outputTypes, args: []) { blockLabel, _ in
        let args = outputTypes.dropLast().map(function.findOrGenerateWasmVar)
        let fallthroughOutputs = emitBranch(to: blockLabel, args: args)
        // On fallthrough, br_on_cast_desc_fail puts the successfully cast value on the stack, so
        // its outputs are exactly the block results. br_on_cast_desc instead leaves the value that
        // did *not* match the cast, whose type doesn't fit the block result, so generate that one.
        return b.type(of: fallthroughOutputs.last!).Is(blockRefType)
            ? fallthroughOutputs : args + [function.findOrGenerateWasmVar(ofType: blockRefType)]
    }
}
