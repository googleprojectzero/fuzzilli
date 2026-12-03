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

/// A mutator that mutates the Operations in the given program.
public class OperationMutator: BaseInstructionMutator {
    public init() {
        super.init(maxSimultaneousMutations: defaultMaxSimultaneousMutations)
    }

    public override func canMutate(_ instr: Instruction) -> Bool {
        // The OperationMutator handles both mutable and variadic operations since both require
        // modifying the operation and both types of mutations are approximately equally "useful",
        // so there's no need for a dedicated "VariadicOperationMutator".
        return instr.isOperationMutable || instr.isVariadic
    }

    public override func mutate(_ instr: Instruction, _ b: ProgramBuilder) {
        b.trace("Mutating next operation")

        // Adopt inputs first to avoid mixing in variables from the current ProgramBuilder
        // context via randomJsVariable() (e.g., from extendVariadicOperation()) for which
        // adopt() would be incorrect.
        // We must not adopt the outputs yet, because extending/mutating the operation might
        // generate new instructions (and thus allocate new variables). If we adopt the outputs
        // beforehand, their variable indices would be lower than the generated variables, which
        // violates the variable numbering convention.
        let adoptedInputs = b.adopt(instr.inputs)
        let instr = Instruction(
            instr.op, inouts: adoptedInputs + instr.outputs + instr.innerOutputs)

        let newInstr: Instruction
        if instr.isOperationMutable && instr.isVariadic {
            newInstr =
                probability(0.5) ? mutateOperation(instr, b) : extendVariadicOperation(instr, b)
        } else if instr.isOperationMutable {
            newInstr = mutateOperation(instr, b)
        } else {
            assert(instr.isVariadic)
            newInstr = extendVariadicOperation(instr, b)
        }

        let adoptedOutputs = b.adopt(newInstr.outputs)
        let adoptedInnerOutputs = b.adopt(newInstr.innerOutputs)
        let finalInstr = Instruction(
            newInstr.op, inouts: newInstr.inputs + adoptedOutputs + adoptedInnerOutputs)

        b.append(finalInstr)
    }

    private func mutateOperation(_ instr: Instruction, _ b: ProgramBuilder) -> Instruction {
        let newOp: Operation
        var inouts = instr.inouts
        switch instr.op.opcode {
        case .loadInteger(let op):
            if let customName = op.customName {
                // Half the time we want to just hit the regular path
                if Bool.random() {
                    if let type = b.fuzzer.environment.getEnum(ofName: customName) {
                        let value = Int64(chooseUniform(from: type.enumValues))!
                        newOp = LoadInteger(value: value, customName: customName)
                        break
                    } else if let gen = b.fuzzer.environment.getNamedIntegerGenerator(
                        ofName: customName)
                    {
                        newOp = LoadInteger(value: gen(), customName: customName)
                        break
                    }
                }
            }
            newOp = LoadInteger(value: b.randomInt())
        case .loadBigInt(_):
            newOp = LoadBigInt(value: b.randomInt())
        case .loadFloat(_):
            newOp = LoadFloat(value: b.randomFloat())
        case .loadString(let op):
            if let customName = op.customName {
                // Half the time we want to just hit the regular path
                if Bool.random() {
                    if let type = b.fuzzer.environment.getEnum(ofName: customName) {
                        newOp = LoadString(
                            value: chooseUniform(from: type.enumValues), customName: customName)
                        break
                    } else if let gen = b.fuzzer.environment.getNamedStringGenerator(
                        ofName: customName)
                    {
                        newOp = LoadString(value: gen(), customName: customName)
                        break
                    }
                }
            }

            let newString = mutateString(op.value, b)
            // Note: This explicitly discards customName since we may have created a string that no longer
            // matches the original schema.
            newOp = LoadString(value: newString)
        case .wasmStringConstant(let op):
            let newString = mutateString(op.value, b)
            newOp = WasmStringConstant(value: newString)
        case .loadRegExp(let op):
            newOp = withEqualProbability(
                {
                    let (pattern, flags) = b.randomRegExpPatternAndFlags()
                    return LoadRegExp(pattern: pattern, flags: flags)
                },
                {
                    return LoadRegExp(
                        pattern: b.randomRegExpPattern(compatibleWithFlags: op.flags),
                        flags: op.flags)
                },
                {
                    return LoadRegExp(pattern: op.pattern, flags: RegExpFlags.random())
                })
        case .loadBoolean(let op):
            newOp = LoadBoolean(value: !op.value)
        case .createTemplateString(let op):
            var newParts = op.parts
            replaceRandomElement(
                in: &newParts, generatingRandomValuesWith: { return b.randomString() })
            newOp = CreateTemplateString(parts: newParts)
        case .objectLiteralAddProperty:
            newOp = ObjectLiteralAddProperty(propertyName: b.randomPropertyName())
        case .objectLiteralAddElement:
            newOp = ObjectLiteralAddElement(index: b.randomIndex())
        case .beginObjectLiteralMethod(let op):
            newOp = BeginObjectLiteralMethod(
                methodName: b.randomMethodName(), parameters: op.parameters,
                isGenerator: op.isGenerator, isAsync: op.isAsync)
        case .beginObjectLiteralGetter:
            newOp = BeginObjectLiteralGetter(propertyName: b.randomPropertyName())
        case .beginObjectLiteralSetter:
            newOp = BeginObjectLiteralSetter(propertyName: b.randomPropertyName())
        case .classAddProperty(let op):
            newOp = ClassAddProperty(
                propertyName: b.randomPropertyName(), hasValue: op.hasValue, isStatic: op.isStatic)
        case .classAddElement(let op):
            newOp = ClassAddElement(
                index: b.randomIndex(), hasValue: op.hasValue, isStatic: op.isStatic)
        case .beginClassMethod(let op):
            newOp = BeginClassMethod(
                methodName: b.randomMethodName(), parameters: op.parameters, isStatic: op.isStatic,
                isGenerator: op.isGenerator, isAsync: op.isAsync)
        case .beginClassGetter(let op):
            newOp = BeginClassGetter(propertyName: b.randomPropertyName(), isStatic: op.isStatic)
        case .beginClassSetter(let op):
            newOp = BeginClassSetter(propertyName: b.randomPropertyName(), isStatic: op.isStatic)
        case .createIntArray:
            var values = [Int64]()
            for _ in 0..<Int.random(in: 1...10) {
                values.append(b.randomInt())
            }
            newOp = CreateIntArray(values: values)
        case .createFloatArray:
            var values = [Double]()
            for _ in 0..<Int.random(in: 1...10) {
                values.append(b.randomFloat())
            }
            newOp = CreateFloatArray(values: values)
        case .createArrayWithSpread(let op):
            var spreads = op.spreads
            assert(!spreads.isEmpty)
            let idx = Int.random(in: 0..<spreads.count)
            spreads[idx] = !spreads[idx]
            newOp = CreateArrayWithSpread(spreads: spreads)
        case .getProperty(let op):
            newOp = GetProperty(
                propertyName: b.randomPropertyName(), isReceiverOptional: op.isReceiverOptional)
        case .setProperty(let op):
            newOp = SetProperty(propertyName: b.randomPropertyName(), isGuarded: op.isGuarded)
        case .updateProperty(let op):
            newOp = UpdateProperty(
                propertyName: b.randomPropertyName(),
                operator: chooseUniform(from: BinaryOperator.allCases),
                isGuarded: op.isGuarded)
        case .getPrivateProperty(let op):
            if probability(0.25) || !b.hasVisibleClassDefinition {
                newOp = GetProperty(
                    propertyName: b.randomPropertyName(), isReceiverOptional: op.isReceiverOptional)
            } else {
                let prop = selectAvailablePrivateProperty(
                    in: b, fallback: op.propertyName)
                newOp = GetPrivateProperty(
                    propertyName: prop, isGuarded: op.isGuarded,
                    isReceiverOptional: op.isReceiverOptional)
            }
        case .setPrivateProperty(let op):
            if probability(0.25) || !b.hasVisibleClassDefinition {
                newOp = SetProperty(propertyName: b.randomPropertyName(), isGuarded: op.isGuarded)
            } else {
                let prop = selectAvailablePrivateProperty(
                    in: b, fallback: op.propertyName)
                newOp = SetPrivateProperty(propertyName: prop, isGuarded: op.isGuarded)
            }
        case .updatePrivateProperty(let op):
            if probability(0.25) || !b.hasVisibleClassDefinition {
                newOp = UpdateProperty(
                    propertyName: b.randomPropertyName(),
                    operator: chooseUniform(from: BinaryOperator.allCases),
                    isGuarded: op.isGuarded)
            } else {
                let prop = selectAvailablePrivateProperty(
                    in: b, fallback: op.propertyName)
                newOp = UpdatePrivateProperty(
                    propertyName: prop,
                    operator: chooseUniform(from: BinaryOperator.allCases),
                    isGuarded: op.isGuarded)
            }
        case .deleteProperty(let op):
            newOp = DeleteProperty(
                propertyName: b.randomPropertyName(), isReceiverOptional: op.isReceiverOptional)
        case .configureProperty(let op):
            // Change the flags or the property name, but don't change the type as that would require changing the inputs as well.
            if probability(0.5) {
                newOp = ConfigureProperty(
                    propertyName: b.randomPropertyName(), flags: op.flags, type: op.type)
            } else {
                newOp = ConfigureProperty(
                    propertyName: op.propertyName, flags: PropertyFlags.random(), type: op.type)
            }
        case .getElement(let op):
            newOp = GetElement(index: b.randomIndex(), isReceiverOptional: op.isReceiverOptional)
        case .setElement(let op):
            newOp = SetElement(index: b.randomIndex(), isGuarded: op.isGuarded)
        case .updateElement(let op):
            newOp = UpdateElement(
                index: b.randomIndex(), operator: chooseUniform(from: BinaryOperator.allCases),
                isGuarded: op.isGuarded)
        case .updateComputedProperty(let op):
            newOp = UpdateComputedProperty(
                operator: chooseUniform(from: BinaryOperator.allCases),
                isGuarded: op.isGuarded)
        case .deleteElement(let op):
            newOp = DeleteElement(index: b.randomIndex(), isReceiverOptional: op.isReceiverOptional)
        case .configureElement(let op):
            // Change the flags or the element index, but don't change the type as that would require changing the inputs as well.
            if probability(0.5) {
                newOp = ConfigureElement(index: b.randomIndex(), flags: op.flags, type: op.type)
            } else {
                newOp = ConfigureElement(
                    index: op.index, flags: PropertyFlags.random(), type: op.type)
            }
        case .configureComputedProperty(let op):
            newOp = ConfigureComputedProperty(flags: PropertyFlags.random(), type: op.type)
        case .callFunctionWithSpread(let op):
            var spreads = op.spreads
            assert(!spreads.isEmpty)
            let idx = Int.random(in: 0..<spreads.count)
            spreads[idx] = !spreads[idx]
            newOp = CallFunctionWithSpread(
                numArguments: op.numArguments, spreads: spreads, isGuarded: op.isGuarded,
                isCallOptional: op.isCallOptional)
        case .constructWithSpread(let op):
            var spreads = op.spreads
            assert(!spreads.isEmpty)
            let idx = Int.random(in: 0..<spreads.count)
            spreads[idx] = !spreads[idx]
            newOp = ConstructWithSpread(
                numArguments: op.numArguments, spreads: spreads, isGuarded: op.isGuarded)
        case .callMethod(let op):
            // Selecting a random method has a high chance of causing a runtime exception, so try to select an existing one.
            let methodName = b.type(of: instr.input(0)).randomMethod() ?? b.randomMethodName()
            newOp = CallMethod(
                methodName: methodName, numArguments: op.numArguments, isGuarded: op.isGuarded,
                isReceiverOptional: op.isReceiverOptional, isCallOptional: op.isCallOptional)
        case .callPrivateMethod(let op):
            if probability(0.25) || !b.hasVisibleClassDefinition {
                let methodName = b.type(of: instr.input(0)).randomMethod() ?? b.randomMethodName()
                newOp = CallMethod(
                    methodName: methodName, numArguments: op.numArguments, isGuarded: op.isGuarded,
                    isReceiverOptional: op.isReceiverOptional, isCallOptional: op.isCallOptional)
            } else {
                let method = selectAvailablePrivateMethod(
                    in: b, fallback: op.methodName)
                newOp = CallPrivateMethod(
                    methodName: method, numArguments: op.numArguments, isGuarded: op.isGuarded,
                    isReceiverOptional: op.isReceiverOptional, isCallOptional: op.isCallOptional)
            }
        case .callMethodWithSpread(let op):
            // Selecting a random method has a high chance of causing a runtime exception, so try to select an existing one.
            let methodName = b.type(of: instr.input(0)).randomMethod() ?? b.randomMethodName()
            var spreads = op.spreads
            assert(!spreads.isEmpty)
            let idx = Int.random(in: 0..<spreads.count)
            spreads[idx] = !spreads[idx]
            newOp = CallMethodWithSpread(
                methodName: methodName, numArguments: op.numArguments, spreads: spreads,
                isGuarded: op.isGuarded, isReceiverOptional: op.isReceiverOptional,
                isCallOptional: op.isCallOptional)
        // TODO(rherouart): Unify normal and spread calls (e.g. CallMethod vs CallMethodWithSpread) into a single opcode with an optional/empty spread array.
        // This would allow more mutations, such as easily turning a non-spread call into a spread call.
        // Do the same for callMethod/construct/callFunction
        case .callPrivateMethodWithSpread(let op):
            var spreads = op.spreads
            assert(!spreads.isEmpty)
            let idx = Int.random(in: 0..<spreads.count)
            spreads[idx] = !spreads[idx]
            newOp = CallPrivateMethodWithSpread(
                methodName: op.methodName, numArguments: op.numArguments, spreads: spreads,
                isGuarded: op.isGuarded, isReceiverOptional: op.isReceiverOptional,
                isCallOptional: op.isCallOptional)
        case .callComputedMethodWithSpread(let op):
            var spreads = op.spreads
            assert(!spreads.isEmpty)
            let idx = Int.random(in: 0..<spreads.count)
            spreads[idx] = !spreads[idx]
            newOp = CallComputedMethodWithSpread(
                numArguments: op.numArguments, spreads: spreads, isGuarded: op.isGuarded,
                isReceiverOptional: op.isReceiverOptional, isCallOptional: op.isCallOptional)
        case .unaryOperation(_):
            newOp = UnaryOperation(chooseUniform(from: UnaryOperator.allCases))
        case .binaryOperation(_):
            newOp = BinaryOperation(chooseUniform(from: BinaryOperator.allCases))
        case .update(_):
            newOp = Update(chooseUniform(from: BinaryOperator.allCases))

        case .compare(_):
            newOp = Compare(chooseUniform(from: Comparator.allCases))
        case .createNamedVariable(let op):
            // We must use a valid identifier name here.
            newOp = CreateNamedVariable(
                b.randomIdentifierName(), declarationMode: op.declarationMode)
        case .callSuperMethod(let op):
            let methodName = b.currentSuperType().randomMethod() ?? b.randomMethodName()
            newOp = CallSuperMethod(
                methodName: methodName, numArguments: op.numArguments, isGuarded: op.isGuarded,
                isCallOptional: op.isCallOptional)
        case .getSuperProperty(_):
            newOp = GetSuperProperty(propertyName: b.randomPropertyName())
        case .setSuperProperty(_):
            newOp = SetSuperProperty(propertyName: b.randomPropertyName())
        case .updateSuperProperty(_):
            newOp = UpdateSuperProperty(
                propertyName: b.randomPropertyName(),
                operator: chooseUniform(from: BinaryOperator.allCases))
        case .beginIf(let op):
            newOp = BeginIf(inverted: !op.inverted)
        case .createWasmGlobal(let op):
            // The type has to match for wasm, we cannot just switch types here as the rest of the wasm code will become invalid.
            // TODO: add nullref and funcref as types here.
            let wasmGlobal: WasmGlobal
            switch op.value {
            case .wasmf32:
                wasmGlobal = .wasmf32(Float32(b.randomFloat()))
            case .wasmf64:
                wasmGlobal = .wasmf64(b.randomFloat())
            case .wasmi32:
                wasmGlobal = .wasmi32(Int32(truncatingIfNeeded: b.randomInt()))
            case .wasmi64:
                wasmGlobal = .wasmi64(b.randomInt())
            case .externref,
                .exnref,
                .i31ref,
                .anyref:
                return instr
            case .refFunc,
                .imported:
                // TODO(cffsmith): Support these enum values or drop them from the WasmGlobal.
                fatalError("unimplemented")
            case .indexRef,
                .indexExactRef:
                fatalError("JS globals cannot have Wasm index types")
            }
            newOp = CreateWasmGlobal(
                value: wasmGlobal, isMutable: probability(0.5),
                hasInitialValue: op.hasInitialValue)
        case .createWasmMemory(let op):
            let isShared = op.memType.isShared
            let isMemory64 = op.memType.isMemory64
            let newMinPages = Int.random(in: 0..<10)
            let maxPagesLimit = WasmConstants.specMaxWasmMemPages(isMemory64: isMemory64)
            let newMaxPages =
                !isShared && probability(0.5)
                ? nil : Int.random(in: newMinPages...maxPagesLimit)
            newOp = CreateWasmMemory(
                limits: Limits(min: newMinPages, max: newMaxPages),
                isShared: isShared,
                isMemory64: isMemory64)
        case .createWasmTable(let op):
            let newMinSize = Int.random(in: 0..<10)
            var newMaxSize: Int? = nil
            if probability(0.5) {
                // TODO: Think about what actually makes sense here.
                newMaxSize = Int.random(in: newMinSize..<(newMinSize + 30))
            }
            newOp = CreateWasmTable(
                elementType: op.tableType.elementType,
                limits: Limits(min: newMinSize, max: newMaxSize), isTable64: op.tableType.isTable64)
        case .endWasmModule(let op):
            if op.hasStartFunction {
                newOp = EndWasmModule(hasStartFunction: false)
                inouts.removeFirst()
            } else {
                if let startFunc = b.randomWasmStartFunction() {
                    newOp = EndWasmModule(hasStartFunction: true)
                    inouts = ArraySlice([startFunc] + instr.outputs)
                } else {
                    newOp = op
                }
            }
        // Wasm Operations
        case .consti32(_):
            newOp = Consti32(value: Int32(truncatingIfNeeded: b.randomInt()))
        case .consti64(_):
            newOp = Consti64(value: b.randomInt())
        case .constf32(_):
            newOp = Constf32(value: Float32(b.randomFloat()))
        case .constf64(_):
            newOp = Constf64(value: b.randomFloat())

        // Wasm Numerical Operations
        case .wasmi32CompareOp(_):
            newOp = Wasmi32CompareOp(
                compareOpKind: chooseUniform(from: WasmIntegerCompareOpKind.allCases))
        case .wasmi64CompareOp(_):
            newOp = Wasmi64CompareOp(
                compareOpKind: chooseUniform(from: WasmIntegerCompareOpKind.allCases))
        case .wasmf32CompareOp(_):
            newOp = Wasmf32CompareOp(
                compareOpKind: chooseUniform(from: WasmFloatCompareOpKind.allCases))
        case .wasmf64CompareOp(_):
            newOp = Wasmf64CompareOp(
                compareOpKind: chooseUniform(from: WasmFloatCompareOpKind.allCases))
        case .wasmi32BinOp(_):
            newOp = Wasmi32BinOp(binOpKind: chooseUniform(from: WasmIntegerBinaryOpKind.allCases))
        case .wasmi64BinOp(_):
            newOp = Wasmi64BinOp(binOpKind: chooseUniform(from: WasmIntegerBinaryOpKind.allCases))
        case .wasmi32UnOp(_):
            newOp = Wasmi32UnOp(unOpKind: chooseUniform(from: WasmIntegerUnaryOpKind.allCases))
        case .wasmi64UnOp(_):
            newOp = Wasmi64UnOp(unOpKind: chooseUniform(from: WasmIntegerUnaryOpKind.allCases))
        case .wasmf32BinOp(_):
            newOp = Wasmf32BinOp(binOpKind: chooseUniform(from: WasmFloatBinaryOpKind.allCases))
        case .wasmf64BinOp(_):
            newOp = Wasmf64BinOp(binOpKind: chooseUniform(from: WasmFloatBinaryOpKind.allCases))
        case .wasmf32UnOp(_):
            newOp = Wasmf32UnOp(unOpKind: chooseUniform(from: WasmFloatUnaryOpKind.allCases))
        case .wasmf64UnOp(_):
            newOp = Wasmf64UnOp(unOpKind: chooseUniform(from: WasmFloatUnaryOpKind.allCases))

        case .wasmi64WideBinOp(let op):
            let otherCases = WasmWideBinaryOpKind.allCases.filter { $0 != op.binOpKind }
            newOp = Wasmi64WideBinOp(binOpKind: chooseUniform(from: otherCases))
        case .wasmi64WideMulOp(let op):
            let otherCases = WasmWideMulOpKind.allCases.filter { $0 != op.mulOpKind }
            newOp = Wasmi64WideMulOp(mulOpKind: chooseUniform(from: otherCases))

        case .wasmTruncatef32Toi32(let op):
            newOp = WasmTruncatef32Toi32(isSigned: !op.isSigned)
        case .wasmTruncatef64Toi32(let op):
            newOp = WasmTruncatef64Toi32(isSigned: !op.isSigned)
        case .wasmExtendi32Toi64(let op):
            newOp = WasmExtendi32Toi64(isSigned: !op.isSigned)
        case .wasmTruncatef32Toi64(let op):
            newOp = WasmTruncatef32Toi64(isSigned: !op.isSigned)
        case .wasmTruncatef64Toi64(let op):
            newOp = WasmTruncatef64Toi64(isSigned: !op.isSigned)
        case .wasmConverti32Tof32(let op):
            newOp = WasmConverti32Tof32(isSigned: !op.isSigned)
        case .wasmConverti64Tof32(let op):
            newOp = WasmConverti64Tof32(isSigned: !op.isSigned)
        case .wasmConverti32Tof64(let op):
            newOp = WasmConverti32Tof64(isSigned: !op.isSigned)
        case .wasmConverti64Tof64(let op):
            newOp = WasmConverti64Tof64(isSigned: !op.isSigned)
        case .wasmTruncateSatf32Toi32(let op):
            newOp = WasmTruncateSatf32Toi32(isSigned: !op.isSigned)
        case .wasmTruncateSatf64Toi32(let op):
            newOp = WasmTruncateSatf64Toi32(isSigned: !op.isSigned)
        case .wasmTruncateSatf32Toi64(let op):
            newOp = WasmTruncateSatf32Toi64(isSigned: !op.isSigned)
        case .wasmTruncateSatf64Toi64(let op):
            newOp = WasmTruncateSatf64Toi64(isSigned: !op.isSigned)

        case .wasmDefineGlobal(let op):
            // We never change the type of the global, only the value as changing the type will break the following code pretty much instantly.
            switch op.wasmGlobal {
            case .indexRef, .indexExactRef:
                newOp = WasmDefineGlobal(wasmGlobal: op.wasmGlobal, isMutable: probability(0.5))
            default:
                let oldWasmGlobal = op.wasmGlobal
                let wasmGlobal: WasmGlobal =
                    switch oldWasmGlobal.toType() {
                    case .wasmf32:
                        .wasmf32(Float32(b.randomFloat()))
                    case .wasmf64:
                        .wasmf64(b.randomFloat())
                    case .wasmi32:
                        .wasmi32(Int32(truncatingIfNeeded: b.randomInt()))
                    case .wasmi64:
                        .wasmi64(b.randomInt())
                    case ILType.wasmExternRef(), ILType.wasmExnRef(), ILType.wasmI31Ref(),
                        ILType.wasmAnyRef():
                        oldWasmGlobal
                    default:
                        fatalError("unexpected/unimplemented Value Type!")
                    }
                newOp = WasmDefineGlobal(wasmGlobal: wasmGlobal, isMutable: probability(0.5))
            }
        case .wasmDefineTable(let op):
            // TODO: change table size?
            newOp = op
        case .wasmDefineMemory(let op):
            let memType = op.wasmMemory.wasmMemoryType!
            let isShared = memType.isShared
            let isMemory64 = memType.isMemory64
            let newMinPages = Int.random(in: 0..<10)
            let maxPagesLimit = WasmConstants.specMaxWasmMemPages(isMemory64: isMemory64)
            let newMaxPages =
                !isShared && probability(0.5)
                ? nil : Int.random(in: newMinPages...maxPagesLimit)
            newOp = WasmDefineMemory(
                limits: Limits(min: newMinPages, max: newMaxPages),
                isShared: isShared,
                isMemory64: isMemory64)
        case .wasmDefineDataSegment(_):
            newOp = WasmDefineDataSegment(segment: b.randomBytes())
        case .wasmMemoryLoad(let op):
            let newLoadType = chooseUniform(
                from: WasmMemoryLoadType.allCases.filter({
                    $0.numberType() == op.loadType.numberType()
                }))
            let newStaticOffset = randomWasmMemoryOffset(for: instr, b)
            newOp = WasmMemoryLoad(loadType: newLoadType, staticOffset: newStaticOffset)
        case .wasmMemoryStore(let op):
            let newStoreType = chooseUniform(
                from: WasmMemoryStoreType.allCases.filter({
                    $0.numberType() == op.storeType.numberType()
                }))
            let newStaticOffset = randomWasmMemoryOffset(for: instr, b)
            newOp = WasmMemoryStore(storeType: newStoreType, staticOffset: newStaticOffset)
        case .wasmAtomicLoad(let op):
            let newLoadType = chooseUniform(
                from: WasmAtomicLoadType.allCases.filter({
                    $0.numberType() == op.loadType.numberType()
                }))
            let newStaticOffset = randomWasmMemoryOffset(for: instr, b)
            let newOrdering = chooseUniform(from: WasmMemoryOrdering.allCases)
            newOp = WasmAtomicLoad(
                loadType: newLoadType,
                offset: newStaticOffset,
                ordering: newOrdering
            )
        case .wasmAtomicStore(let op):
            let newStoreType = chooseUniform(
                from: WasmAtomicStoreType.allCases.filter({
                    $0.numberType() == op.storeType.numberType()
                }))
            let newStaticOffset = randomWasmMemoryOffset(for: instr, b)
            let newOrdering = chooseUniform(from: WasmMemoryOrdering.allCases)
            newOp = WasmAtomicStore(
                storeType: newStoreType,
                offset: newStaticOffset,
                ordering: newOrdering
            )
        case .wasmAtomicRMW(let op):
            let newOpType = chooseUniform(
                from: WasmAtomicRMWType.allCases.filter({ $0.type() == op.op.type() }))
            let newOffset = randomWasmMemoryOffset(for: instr, b)
            let newOrdering = chooseUniform(from: WasmMemoryOrdering.allCases)
            newOp = WasmAtomicRMW(op: newOpType, offset: newOffset, ordering: newOrdering)
        case .wasmAtomicCmpxchg(let op):
            let newOpType = chooseUniform(
                from: WasmAtomicCmpxchgType.allCases.filter({ $0.type() == op.op.type() }))
            let newOffset = randomWasmMemoryOffset(for: instr, b)
            let newOrdering = chooseUniform(from: WasmMemoryOrdering.allCases)
            newOp = WasmAtomicCmpxchg(op: newOpType, offset: newOffset, ordering: newOrdering)
        case .constSimd128(_):
            newOp = ConstSimd128(
                value: (0..<16).map { _ in UInt8.random(in: UInt8.min...UInt8.max) })
        case .wasmSimdShuffle(let op):
            if probability(0.5) {
                // Mutate a single lane to preserve most of an existing structured shuffle mask.
                var newValue = op.value
                newValue[Int.random(in: 0..<16)] = UInt8.random(in: 0..<32)
                newOp = WasmSimdShuffle(value: newValue)
            } else {
                // Replace the entire shuffle mask with a newly generated one.
                newOp = WasmSimdShuffle(value: WasmSimdShuffle.randomLaneMask())
            }
        case .wasmSimd128IntegerUnOp(let op):
            let shape = chooseUniform(from: WasmSimd128Shape.allCases.filter { !$0.isFloat() })
            // We can't convert between i32-producing operations (all_true, any_true, bitmask) and
            // v128-producing operations.
            let unOpKind = chooseUniform(
                from: WasmSimd128IntegerUnOpKind.allCases.filter {
                    $0.isValidForShape(shape: shape) && $0.outputType() == op.unOpKind.outputType()
                })
            newOp = WasmSimd128IntegerUnOp(shape: shape, unOpKind: unOpKind)
        case .wasmSimd128IntegerBinOp(let op):
            let shape = chooseUniform(from: WasmSimd128Shape.allCases.filter { !$0.isFloat() })
            // We can't convert between shift operations and other operations as they require
            // different input types.
            let isShift = op.binOpKind.isShift()
            let binOpKind = chooseUniform(
                from: WasmSimd128IntegerBinOpKind.allCases.filter {
                    $0.isValidForShape(shape: shape) && $0.isShift() == isShift
                })
            newOp = WasmSimd128IntegerBinOp(shape: shape, binOpKind: binOpKind)
        case .wasmSimd128IntegerTernaryOp(_):
            let shape = chooseUniform(from: WasmSimd128Shape.allCases.filter { !$0.isFloat() })
            let ternaryOpKind = chooseUniform(
                from: WasmSimd128IntegerTernaryOpKind.allCases.filter {
                    $0.isValidForShape(shape: shape)
                })
            newOp = WasmSimd128IntegerTernaryOp(shape: shape, ternaryOpKind: ternaryOpKind)
        case .wasmSimd128FloatUnOp(_):
            let shape = chooseUniform(from: WasmSimd128Shape.allCases.filter { $0.isFloat() })
            let unOpKind = chooseUniform(
                from: WasmSimd128FloatUnOpKind.allCases.filter {
                    $0.isValidForShape(shape: shape)
                })
            newOp = WasmSimd128FloatUnOp(shape: shape, unOpKind: unOpKind)
        case .wasmSimd128FloatBinOp(_):
            let shape = chooseUniform(from: WasmSimd128Shape.allCases.filter { $0.isFloat() })
            let binOpKind = chooseUniform(
                from: WasmSimd128FloatBinOpKind.allCases.filter {
                    $0.isValidForShape(shape: shape)
                })
            newOp = WasmSimd128FloatBinOp(shape: shape, binOpKind: binOpKind)
        case .wasmSimd128FloatTernaryOp(_):
            let shape = chooseUniform(from: WasmSimd128Shape.allCases.filter { $0.isFloat() })
            let ternaryOpKind = chooseUniform(
                from: WasmSimd128FloatTernaryOpKind.allCases.filter {
                    $0.isValidForShape(shape: shape)
                })
            newOp = WasmSimd128FloatTernaryOp(shape: shape, ternaryOpKind: ternaryOpKind)
        case .wasmSimd128Compare(_):
            let shape = chooseUniform(from: WasmSimd128Shape.allCases)
            newOp = WasmSimd128Compare(
                shape: shape, compareOpKind: b.randomSimd128CompareOpKind(shape))
        case .wasmSimdSplat(let op):
            let validKinds = WasmSimdSplat.Kind.allCases.filter {
                $0.laneType() == op.kind.laneType()
                    || b.randomVariable(ofType: $0.laneType()) != nil
            }
            let otherKinds = validKinds.filter { $0 != op.kind }
            let newKind = chooseUniform(from: otherKinds.isEmpty ? validKinds : otherKinds)
            if newKind.laneType() != op.kind.laneType() {
                inouts[0] = b.randomVariable(ofType: newKind.laneType())!
            }
            newOp = WasmSimdSplat(newKind)
        case .wasmSimdExtractLane(let op):
            newOp = WasmSimdExtractLane(
                kind: op.kind, lane: Int.random(in: 0..<op.kind.laneCount()))
        case .wasmSimdReplaceLane(let op):
            newOp = WasmSimdReplaceLane(
                kind: op.kind, lane: Int.random(in: 0..<op.kind.laneCount()))
        case .wasmSimdStoreLane(_):
            let kind = chooseUniform(from: WasmSimdStoreLane.Kind.allCases)
            let staticOffset = randomWasmMemoryOffset(for: instr, b)
            newOp = WasmSimdStoreLane(
                kind: kind, staticOffset: staticOffset,
                lane: Int.random(in: 0..<kind.laneCount()))
        case .wasmSimdLoadLane(_):
            let kind = chooseUniform(from: WasmSimdLoadLane.Kind.allCases)
            let staticOffset = randomWasmMemoryOffset(for: instr, b)
            newOp = WasmSimdLoadLane(
                kind: kind, staticOffset: staticOffset,
                lane: Int.random(in: 0..<kind.laneCount()))
        case .wasmSimdLoad(let op):
            let kind =
                probability(0.5)
                ? op.kind
                : chooseUniform(from: WasmSimdLoad.Kind.allCases)
            let staticOffset =
                kind != op.kind && probability(0.5)
                ? op.staticOffset
                : randomWasmMemoryOffset(for: instr, b)
            newOp = WasmSimdLoad(kind: kind, staticOffset: staticOffset)
        case .wasmBranchIf(let op):
            newOp = WasmBranchIf(
                parameterCount: op.parameterCount,
                hint: chooseUniform(from: WasmBranchHint.allCases))
        case .wasmBeginIf(let op):
            newOp = WasmBeginIf(
                parameterCount: op.parameterCount,
                hint: chooseUniform(from: WasmBranchHint.allCases), inverted: Bool.random())
        case .wasmArrayGet(let op):
            // Switch signedness. (This only matters for packed types i8 and i16.)
            newOp = WasmArrayGet(isSigned: !op.isSigned)
        case .wasmStructGet(let op):
            // Switch signedness. (This only matters for packed types i8 and i16.)
            newOp = WasmStructGet(fieldIndex: op.fieldIndex, isSigned: !op.isSigned)
        case .wasmI31Get(let op):
            newOp = WasmI31Get(isSigned: !op.isSigned)
        case .wasmRefTest(let op):
            let newType: ILType
            switch op.type.wasmReferenceType!.kind {
            case .Abstract(let heapTypeInfo):
                let chosenType = chooseUniform(
                    from: WasmAbstractHeapType.allCases.filter {
                        $0 != heapTypeInfo.heapType && $0.inSameHierarchy(heapTypeInfo.heapType)
                    }
                )
                newType = ILType.wasmRef(
                    .Abstract(HeapTypeInfo(chosenType, shared: false)), nullability: Bool.random())
            case .Index(_, let isExact):
                let nullable = op.type.wasmReferenceType!.nullability
                newType = ILType.wasmRef(.Index(isExact: isExact), nullability: !nullable)
            }
            newOp = WasmRefTest(refType: newType)
        case .importVariables(let op):
            // Replace a random import name with another valid import name.
            var names = op.importNames
            let module = instr.inputs[0]
            assert(b.type(of: module).Is(.jsModule()))
            let exports = b.type(of: module).exports.keys
            if !names.isEmpty && !exports.isEmpty {
                let ix = Int.random(in: names.indices)
                names[ix] = exports.randomElement()!
            }
            newOp = ImportVariables(importNames: names)
        case .importNamespace(let op):
            newOp = ImportNamespace(isDeferred: !op.isDeferred)
        case .dynamicImport(let op):
            newOp = DynamicImport(isDeferred: !op.isDeferred)
        case .destruct(let op):
            if let newPattern = mutateDestructuringPattern(
                op.pattern, b, &inouts, isReassign: false)
            {
                newOp = Destruct(
                    pattern: newPattern,
                    numInputs: 1 + newPattern.numExtraInputs,
                    numOutputs: newPattern.numBindings
                )
            } else {
                return instr
            }
        case .destructAndReassign(let op):
            if let newPattern = mutateDestructuringPattern(op.pattern, b, &inouts, isReassign: true)
            {
                newOp = DestructAndReassign(pattern: newPattern, numInputs: inouts.count)
            } else {
                return instr
            }
        // Unexpected operations to make the switch fully exhaustive.
        case .nop(_),
            .loadUndefined(_),
            .loadNull(_),
            .loadThis(_),
            .loadArguments(_),
            .beginObjectLiteral(_),
            .objectLiteralAddComputedProperty(_),
            .objectLiteralCopyProperties(_),
            .objectLiteralSetPrototype(_),
            .endObjectLiteralMethod(_),
            .beginObjectLiteralComputedMethod(_),
            .endObjectLiteralComputedMethod(_),
            .endObjectLiteralGetter(_),
            .beginObjectLiteralComputedGetter(_),
            .endObjectLiteralComputedGetter(_),
            .endObjectLiteralSetter(_),
            .beginObjectLiteralComputedSetter(_),
            .endObjectLiteralComputedSetter(_),
            .endObjectLiteral(_),
            .beginClassDefinition(_),
            .beginClassConstructor(_),
            .endClassConstructor(_),
            .beginClassComputedMethod(_),
            .endClassComputedMethod(_),
            .beginClassComputedGetter(_),
            .endClassComputedGetter(_),
            .beginClassComputedSetter(_),
            .endClassComputedSetter(_),
            .endClassMethod(_),
            .endClassGetter(_),
            .endClassSetter(_),
            .classAddComputedProperty(_),
            .beginClassStaticInitializer(_),
            .endClassStaticInitializer(_),
            .classAddPrivateProperty(_),
            .beginClassPrivateMethod(_),
            .endClassPrivateMethod(_),
            .endClassPrivateGetter(_),
            .endClassPrivateSetter(_),
            .endClassDefinition(_),
            .createArray(_),
            .getComputedProperty(_),
            .setComputedProperty(_),
            .getComputedSuperProperty(_),
            .setComputedSuperProperty(_),
            .deleteComputedProperty(_),
            .typeOf(_),
            .testInstanceOf(_),
            .testIn(_),
            .beginPlainFunction(_),
            .beginWorkerFunction(_),
            .endPlainFunction(_),
            .endWorkerFunction(_),
            .beginArrowFunction(_),
            .endArrowFunction(_),
            .beginGeneratorFunction(_),
            .endGeneratorFunction(_),
            .beginAsyncFunction(_),
            .endAsyncFunction(_),
            .beginAsyncArrowFunction(_),
            .endAsyncArrowFunction(_),
            .beginAsyncGeneratorFunction(_),
            .endAsyncGeneratorFunction(_),
            .beginConstructor(_),
            .endConstructor(_),
            .return(_),
            .yield(_),
            .yieldEach(_),
            .await(_),
            .callFunction(_),
            .construct(_),
            .callComputedMethod(_),
            .ternaryOperation(_),
            .dup(_),
            .reassign(_),
            .eval(_),
            .beginWith(_),
            .endWith(_),
            .callSuperConstructor(_),
            .beginElse(_),
            .endIf(_),
            .beginWhileLoopHeader(_),
            .beginWhileLoopBody(_),
            .endWhileLoop(_),
            .beginDoWhileLoopBody(_),
            .beginDoWhileLoopHeader(_),
            .endDoWhileLoop(_),
            .beginForLoopInitializer(_),
            .beginForLoopCondition(_),
            .beginForLoopAfterthought(_),
            .beginForLoopBody(_),
            .endForLoop(_),
            .beginForLoop(_),
            .beginRepeatLoop(_),
            .endRepeatLoop(_),
            .loopBreak(_),
            .loopContinue(_),
            .beginTry(_),
            .beginCatch(_),
            .beginFinally(_),
            .endTryCatchFinally(_),
            .throwException(_),
            .beginCodeString(_),
            .endCodeString(_),
            .beginRealmCodeString(_),
            .endRealmCodeString(_),
            .beginBlockStatement(_),
            .endBlockStatement(_),
            .blockBreak(_),
            .beginSwitch(_),
            .beginSwitchCase(_),
            .beginSwitchDefaultCase(_),
            .endSwitchCase(_),
            .endSwitch(_),
            .switchBreak(_),
            .loadNewTarget(_),
            .print(_),
            .explore(_),
            .probe(_),
            .fixup(_),
            .createNamedDisposableVariable(_),
            .createNamedAsyncDisposableVariable(_),
            .loadDisposableVariable(_),
            .loadAsyncDisposableVariable(_),
            .void(_),
            .directive(_),
            .wrapPromising(_),
            .wrapSuspending(_),
            .bindMethod(_),
            .bindFunction(_),
            .beginClassPrivateGetter(_),
            .beginClassPrivateSetter(_),
            .beginBundleScript(_),
            .endBundleScript(_),
            .beginBundleModule(_),
            .endBundleModule(_),
            .declarePendingBundleModule(_),
            .beginPendingBundleModule(_),
            .endPendingBundleModule(_),
            .beginBundleModuleEntryPoint(_),
            .endBundleModuleEntryPoint(_),
            .exportVariables(_),
            .createMap(_),
            // Wasm instructions
            .beginWasmModule(_),
            .wasmReturn(_),
            .wasmJsCall(_),
            .wasmReassign(_),
            .wasmLoadGlobal(_),
            .wasmStoreGlobal(_),
            .wasmTableGet(_),
            .wasmTableSet(_),
            .wasmCallIndirect(_),
            .wasmCallDirect(_),
            .wasmCallRef(_),
            .wasmReturnCallRef(_),
            .wasmReturnCallDirect(_),
            .wasmReturnCallIndirect(_),
            .wasmi32EqualZero(_),
            .wasmi64EqualZero(_),
            .wasmWrapi64Toi32(_),
            .wasmJSStringLength(_),
            .wasmJSStringFromCharCodeArray(_),
            .wasmJSStringFromCharCode(_),
            .wasmJSStringFromCodePoint(_),
            .wasmJSStringCharCodeAt(_),
            .wasmJSStringCodePointAt(_),
            .wasmJSStringIntoCharCodeArray(_),
            .wasmJSStringCast(_),
            .wasmJSStringTest(_),
            .wasmJSStringConcat(_),
            .wasmJSStringSubstring(_),
            .wasmJSStringEquals(_),
            .wasmJSStringCompare(_),
            .wasmJSPrototypesConfigureAll(_),
            .wasmDemotef64Tof32(_),
            .wasmPromotef32Tof64(_),
            .wasmReinterpretf32Asi32(_),
            .wasmReinterpretf64Asi64(_),
            .wasmReinterpreti32Asf32(_),
            .wasmReinterpreti64Asf64(_),
            .wasmSignExtend8Intoi32(_),
            .wasmSignExtend16Intoi32(_),
            .wasmSignExtend8Intoi64(_),
            .wasmSignExtend16Intoi64(_),
            .wasmSignExtend32Intoi64(_),
            .wasmMemorySize(_),
            .wasmMemoryGrow(_),
            .wasmMemoryCopy(_),
            .wasmMemoryFill(_),
            .wasmTableSize(_),
            .wasmTableGrow(_),
            .wasmMemoryInit(_),
            .wasmDropDataSegment(_),
            .beginWasmFunction(_),
            .endWasmFunction(_),
            .wasmBeginBlock(_),
            .wasmEndBlock(_),
            .wasmBeginLoop(_),
            .wasmEndLoop(_),
            .wasmBeginTryTable(_),
            .wasmEndTryTable(_),
            .wasmBeginTry(_),
            .wasmBeginCatchAll(_),
            .wasmBeginCatch(_),
            .wasmEndTry(_),
            .wasmBeginTryDelegate(_),
            .wasmEndTryDelegate(_),
            .wasmBranch(_),
            .wasmBranchOnNull(_),
            .wasmBranchOnNonNull(_),
            .wasmBranchOnCast(_),
            .wasmBranchOnCastDescEq(_),
            .wasmBranchOnCastDescEqFail(_),
            .wasmBranchOnCastFail(_),
            .wasmBranchTable(_),
            .wasmBeginElse(_),
            .wasmEndIf(_),
            .wasmNop(_),
            .wasmUnreachable(_),
            .wasmSelect(_),
            .wasmDefineTag(_),
            .createWasmTag(_),
            .createWasmJSTag(_),
            .wasmThrow(_),
            .wasmThrowRef(_),
            .wasmRethrow(_),
            .wasmBeginTypeGroup(_),
            .wasmEndTypeGroup(_),
            .wasmDefineArrayType(_),
            .wasmDefineStructType(_),
            .wasmDefineSignatureType(_),
            .wasmDefineAdHocSignatureType(_),
            .wasmDefineAdHocModuleSignatureType(_),
            .wasmDefineForwardOrSelfReference(_),
            .wasmResolveForwardReference(_),
            .wasmArrayNew(_),
            .wasmArrayNewFixed(_),
            .wasmArrayNewDefault(_),
            .wasmArrayNewData(_),
            .wasmArrayNewElem(_),
            .wasmArrayLen(_),
            .wasmArraySet(_),
            .wasmArrayInitData(_),
            .wasmArrayInitElem(_),
            .wasmStructNewDefault(_),
            .wasmStructNewDefaultDesc(_),
            .wasmStructNewDesc(_),
            .wasmRefGetDesc(_),
            .wasmStructSet(_),
            .wasmRefNull(_),
            .wasmRefIsNull(_),
            .wasmRefAsNonNull(_),
            .wasmRefFunc(_),
            .wasmRefI31(_),
            .wasmAnyConvertExtern(_),
            .wasmExternConvertAny(_),
            .wasmDefineElementSegment(_),
            .wasmDropElementSegment(_),
            .wasmTableInit(_),
            .wasmTableCopy(_),
            .wasmTableFill(_),
            .wasmStructNew(_),
            .wasmRefEq(_),
            .wasmRefCast(_),
            .wasmRefCastDescEq(_),
            .rawWasmModule(_):
            let mutability = instr.isOperationMutable ? "mutable" : "immutable"
            fatalError("Unexpected operation \(instr.op.opcode), marked as \(mutability)")
        }

        var modifiedOp = newOp
        if let optionalOp = modifiedOp as? ReceiverOptionalOperation, probability(0.1) {
            modifiedOp = optionalOp.withReceiverOptionalState(!optionalOp.isReceiverOptional)
        }
        if let optionalOp = modifiedOp as? CallOptionalOperation, probability(0.1) {
            modifiedOp = optionalOp.withCallOptionalState(!optionalOp.isCallOptional)
        }

        return Instruction(modifiedOp, inouts: inouts)
    }

    private func extendVariadicOperation(_ instr: Instruction, _ b: ProgramBuilder) -> Instruction {
        var instr = instr
        let numInputsToAdd = Int.random(in: 1...3)
        for _ in 0..<numInputsToAdd {
            instr = extendVariadicOperationByOneInput(instr, b)
        }
        return instr
    }

    private func extendVariadicOperationByOneInput(_ instr: Instruction, _ b: ProgramBuilder)
        -> Instruction
    {
        // Without visible JS variables, we can't add a new input to JavaScript variadic operations.
        // Wasm variadic operations don't depend on visible JS variables.
        guard instr.op is WasmOperation || b.hasVisibleJsVariables else { return instr }

        let newOp: Operation
        var inputs = instr.inputs

        switch instr.op.opcode {
        case .createArray(let op):
            newOp = CreateArray(numInitialValues: op.numInitialValues + 1)
            let elementType =
                instr.inputs.isEmpty
                ? .jsAnything
                : instr.inputs.reduce(ILType.nothing) {
                    $0 | b.type(of: $1)
                }
            inputs.append(b.randomVariable(forUseAs: elementType))
        case .createArrayWithSpread(let op):
            let elementType =
                instr.inputs.isEmpty
                ? .jsAnything
                : zip(instr.inputs, op.spreads).reduce(ILType.nothing) {
                    result, entry in
                    let (input, isSpread) = entry
                    let inputType = b.type(of: input)
                    let resolvedElementType =
                        isSpread ? (inputType.iterableElementType ?? .jsAnything) : inputType
                    return result | resolvedElementType
                }
            let isSpread = Bool.random()
            inputs.append(
                b.randomVariable(
                    forUseAs: isSpread ? .iterable(ofElementType: elementType) : elementType))
            let spreads = op.spreads + [isSpread]
            newOp = CreateArrayWithSpread(spreads: spreads)
        case .callFunction(let op):
            inputs.append(b.randomJsVariable())
            newOp = CallFunction(
                numArguments: op.numArguments + 1, isGuarded: op.isGuarded,
                isCallOptional: op.isCallOptional)
        case .callFunctionWithSpread(let op):
            let spreads = op.spreads + [Bool.random()]
            inputs.append(b.randomJsVariable())
            newOp = CallFunctionWithSpread(
                numArguments: op.numArguments + 1, spreads: spreads, isGuarded: op.isGuarded,
                isCallOptional: op.isCallOptional)
        case .construct(let op):
            inputs.append(b.randomJsVariable())
            newOp = Construct(numArguments: op.numArguments + 1, isGuarded: op.isGuarded)
        case .constructWithSpread(let op):
            let spreads = op.spreads + [Bool.random()]
            inputs.append(b.randomJsVariable())
            newOp = ConstructWithSpread(
                numArguments: op.numArguments + 1, spreads: spreads, isGuarded: op.isGuarded)
        case .callMethod(let op):
            inputs.append(b.randomJsVariable())
            newOp = CallMethod(
                methodName: op.methodName, numArguments: op.numArguments + 1,
                isGuarded: op.isGuarded, isReceiverOptional: op.isReceiverOptional,
                isCallOptional: op.isCallOptional)
        case .callMethodWithSpread(let op):
            let spreads = op.spreads + [Bool.random()]
            inputs.append(b.randomJsVariable())
            newOp = CallMethodWithSpread(
                methodName: op.methodName, numArguments: op.numArguments + 1, spreads: spreads,
                isGuarded: op.isGuarded, isReceiverOptional: op.isReceiverOptional,
                isCallOptional: op.isCallOptional)
        case .callComputedMethod(let op):
            inputs.append(b.randomJsVariable())
            newOp = CallComputedMethod(
                numArguments: op.numArguments + 1, isGuarded: op.isGuarded,
                isReceiverOptional: op.isReceiverOptional, isCallOptional: op.isCallOptional)
        case .callComputedMethodWithSpread(let op):
            let spreads = op.spreads + [Bool.random()]
            inputs.append(b.randomJsVariable())
            newOp = CallComputedMethodWithSpread(
                numArguments: op.numArguments + 1, spreads: spreads, isGuarded: op.isGuarded,
                isReceiverOptional: op.isReceiverOptional, isCallOptional: op.isCallOptional)
        case .callPrivateMethodWithSpread(let op):
            let spreads = op.spreads + [Bool.random()]
            inputs.append(b.randomJsVariable())
            newOp = CallPrivateMethodWithSpread(
                methodName: op.methodName, numArguments: op.numArguments + 1, spreads: spreads,
                isGuarded: op.isGuarded, isReceiverOptional: op.isReceiverOptional,
                isCallOptional: op.isCallOptional)
        case .callSuperConstructor(let op):
            inputs.append(b.randomJsVariable())
            newOp = CallSuperConstructor(numArguments: op.numArguments + 1)
        case .callPrivateMethod(let op):
            inputs.append(b.randomJsVariable())
            newOp = CallPrivateMethod(
                methodName: op.methodName, numArguments: op.numArguments + 1,
                isGuarded: op.isGuarded, isReceiverOptional: op.isReceiverOptional,
                isCallOptional: op.isCallOptional)

        case .callSuperMethod(let op):
            inputs.append(b.randomJsVariable())
            newOp = CallSuperMethod(
                methodName: op.methodName, numArguments: op.numArguments + 1,
                isGuarded: op.isGuarded, isCallOptional: op.isCallOptional)
        case .bindFunction(_):
            inputs.append(b.randomJsVariable())
            newOp = BindFunction(numInputs: inputs.count)
        case .createTemplateString(let op):
            var parts = op.parts
            parts.append(b.randomString())
            inputs.append(b.randomJsVariable())
            newOp = CreateTemplateString(parts: parts)
        case .wasmEndTypeGroup(_):
            // Typegroups are mutated by the CodeGenMutator by calling
            // `ProgramBuilder.buildIntoTypeGroup` which handles "exporting" of defined types via
            // the WasmEndTypeGroup instruction.
            return instr
        case .exportVariables(let op):
            var names = op.exportNames
            names.append(b.randomPropertyName())
            inputs.append(b.randomJsVariable())
            newOp = ExportVariables(exportNames: names)
        case .createMap(let op):
            newOp = CreateMap(numInitialValues: op.numInitialValues + 1)
            let entryType =
                instr.inputs.isEmpty
                ? .jsArray
                : instr.inputs.reduce(ILType.nothing) {
                    $0 | b.type(of: $1)
                }
            inputs.append(b.randomVariable(forUseAs: entryType))

        case .wasmArrayNewFixed(let op):
            let arrayType = b.type(of: instr.input(0))
            let desc = arrayType.wasmTypeDefinition!.description as! WasmArrayTypeDescription
            let inputType = desc.elementType.unpacked()
            guard
                let additionalValue = b.currentWasmFunction.tryFindOrGenerateWasmVar(
                    ofType: inputType)
            else {
                // If we can't find any valid input for it, there can't be any current inputs.
                assert(op.size == 0)
                // Skip the mutation.
                return instr
            }
            newOp = WasmArrayNewFixed(size: op.size + 1)
            inputs.append(additionalValue)

        default:
            fatalError("Unhandled Operation: \(type(of: instr.op))")
        }

        assert(inputs.count != instr.inputs.count)
        let inouts = inputs + instr.outputs + instr.innerOutputs

        return Instruction(newOp, inouts: inouts)
    }

    private func replaceRandomElement<T: Comparable>(
        in elements: inout [T], generatingRandomValuesWith generator: () -> T
    ) {
        // Pick a random index to replace.
        guard let index = elements.indices.randomElement() else { return }

        // Try to find a replacement value that does not already exist.
        for _ in 0...5 {
            let newElem = generator()
            // Ensure that we neither add an element that already exists nor add one that we just removed
            if !elements.contains(newElem) {
                elements[index] = newElem
                return
            }
        }

        // Failed to find a replacement value, so just leave the array unmodified.
    }
}

extension OperationMutator {
    fileprivate func mutateDestructuringPattern(
        _ pattern: DestructuringPattern, _ b: ProgramBuilder, _ inouts: inout ArraySlice<Variable>,
        isReassign: Bool
    ) -> DestructuringPattern? {
        switch pattern {
        case .array(let arr):
            // Non-flat patterns (nested patterns or complex targets) require recursive traversal to correctly adjust variable mapping in `inouts`.
            // Bail out here to avoid corrupting variable indices.
            for elem in arr.elements {
                switch elem.target {
                case .flatBinding?, nil: break
                default: return nil
                }
            }
            switch arr.restTarget {
            case nil, .flatBinding?: break
            default: return nil
            }

            var newElements = arr.elements

            if !newElements.isEmpty {
                let mutateIdx = Int.random(in: 0..<newElements.count)
                let elem = newElements[mutateIdx]

                if isReassign {
                    // Compute the index in `inouts` corresponding to `mutateIdx`.
                    // inouts[0] is the source object (input(0)). Each preceding element consumes 1 input if it has a target
                    // plus 1 input if it has a default value.
                    var inoutIdx = 1
                    for i in 0..<mutateIdx {
                        let e = newElements[i]
                        if e.target != nil { inoutIdx += 1 }
                        if e.hasDefaultValue { inoutIdx += 1 }
                    }

                    if elem.target == nil {
                        // There is an elision: we replace it with a value
                        newElements[mutateIdx] = .init(target: .flatBinding)
                        inouts.insert(b.randomJsVariable(), at: inoutIdx)
                    } else {
                        // There is a value: toggle default with 50% chance, OR replace with elision with 50% chance
                        if probability(0.5) {
                            // Toggle default value
                            let currentDefault = elem.hasDefaultValue
                            newElements[mutateIdx] = .init(
                                target: elem.target, hasDefaultValue: !currentDefault)
                            // A default value consumes an extra input variable in the AST, right after targetVariable.
                            if currentDefault {
                                inouts.remove(at: inoutIdx + 1)
                            } else {
                                inouts.insert(b.randomJsVariable(), at: inoutIdx + 1)
                            }
                        } else {
                            // Replace with elision
                            newElements[mutateIdx] = .init(target: nil)
                            inouts.remove(at: inoutIdx)
                            // If it had a default value, that was mapped to a second variable at the same shifted index.
                            if elem.hasDefaultValue {
                                inouts.remove(at: inoutIdx)
                            }
                        }
                    }
                } else {
                    // We can ONLY safely shuffle elements around or swap the rest element,
                    // we cannot change target counts or input counts.
                    if probability(0.5) && newElements.count > 1 {
                        var swapIdx = Int.random(in: 0..<newElements.count)
                        if swapIdx == mutateIdx {
                            swapIdx = (swapIdx + 1) % newElements.count
                        }
                        newElements.swapAt(mutateIdx, swapIdx)
                    }
                }
            }

            // Toggle the rest element with 50% probability
            var newRestTarget: DestructuringPattern.Target? = arr.restTarget
            if probability(0.5) {
                if newRestTarget != nil {
                    // Toggling OFF: Promote the rest element back into a normal trailing flat binding.
                    newElements.append(.init(target: newRestTarget))
                    newRestTarget = nil
                } else {
                    // Toggling ON: Promote the very last flat binding in the array to become a rest parameter.
                    // Trim trailing elisions on a temporary copy and promote the last binding if it has no default value.
                    var tempElements = newElements
                    while let last = tempElements.last, last.target == nil {
                        tempElements.removeLast()
                    }
                    if let lastElem = tempElements.last, !lastElem.hasDefaultValue {
                        newRestTarget = lastElem.target
                        tempElements.removeLast()
                        newElements = tempElements
                    }
                }
            }

            return .array(.init(elements: newElements, restTarget: newRestTarget))

        case .object(let obj):
            for prop in obj.properties {
                if prop.hasDefaultValue { return nil }
                if case .computed = prop.key { return nil }
                if case .flatBinding = prop.target {} else { return nil }
            }

            var properties: [String] = []
            for prop in obj.properties {
                if case .string(let key) = prop.key { properties.append(key) }
            }

            guard let indexToReplace = properties.indices.randomElement() else { return nil }
            let newValue = b.randomPropertyName()
            guard !properties.contains(newValue) else { return nil }
            properties[indexToReplace] = newValue

            // Toggle the rest element with 50% probability.
            // We can only add/remove bindings if we are reassigning, because changing
            // the number of outputs of an existing instruction breaks contiguous variables.
            var hasRest = obj.hasRestElement
            if isReassign && probability(0.5) {
                hasRest.toggle()
                if hasRest {
                    inouts.append(b.randomJsVariable())
                } else {
                    inouts.removeLast()
                }
            }

            let newProps = properties.sorted().map {
                DestructuringPattern.ObjectProperty(key: .string($0), target: .flatBinding)
            }
            return .object(.init(properties: newProps, hasRestElement: hasRest))
        }
    }

    private func mutateString(_ value: String, _ b: ProgramBuilder) -> String {
        let charSetAlNum = Array(
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        // TODO(mliedtke): Should we also use some more esoteric characters in initial string
        // creation, e.g. ProgramBuilder.randomString?
        let charSetExtended =
            charSetAlNum + Array("-_.,!?<>()[]{}`´^\\/|+#*=;:'~^²\t°ß¿ 🤯🙌🏿\u{202D}")
        let randomIndex = { (s: String) in
            s.index(s.startIndex, offsetBy: Int.random(in: 0..<s.count))
        }
        let randomCharacter = {
            // Add an overweight to the alpha-numeric characters.
            (Bool.random() ? charSetAlNum : charSetExtended).randomElement()!
        }
        // With a 50% chance create a new string, otherwise perform a modification on the
        // existing string. Modifying the string can be especially interesting for
        // decoders for RegEx, base64, hex, ...
        let newString =
            value.isEmpty || Bool.random()
            ? b.randomString()
            : withEqualProbability(
                {
                    // Replace a single character.
                    var result = value
                    let index = randomIndex(result)
                    result.replaceSubrange(
                        index..<result.index(index, offsetBy: 1),
                        with: String(randomCharacter()))
                    return result
                },
                {
                    // Insert a single character.
                    var result = value
                    result.insert(randomCharacter(), at: randomIndex(result))
                    return result
                },
                {
                    // Remove a single character.
                    var result = value
                    result.remove(at: randomIndex(result))
                    return result
                }
            )
        return newString
    }

    private func selectAvailablePrivateProperty(
        in b: ProgramBuilder, fallback: String
    ) -> String {
        guard b.hasVisibleClassDefinition else { return fallback }
        let cls = b.currentClassDefinition
        return (cls.privateProperties + cls.pendingPrivateProperties).randomElement() ?? fallback
    }

    private func selectAvailablePrivateMethod(
        in b: ProgramBuilder, fallback: String
    ) -> String {
        guard b.hasVisibleClassDefinition else { return fallback }
        let cls = b.currentClassDefinition
        return (cls.privateMethods + cls.pendingPrivateMethods).randomElement() ?? fallback
    }

    private func randomWasmMemoryOffset(for instr: Instruction, _ b: ProgramBuilder) -> UInt64 {
        let memType = b.type(of: instr.input(0)).wasmMemoryType
        let maxPages = memType.map { $0.limits.max ?? $0.limits.min } ?? 0
        let maxMemSize = Int64(maxPages) * Int64(WasmConstants.specWasmMemPageSize)
        if maxMemSize > 0 && probability(0.9) {
            return UInt64(b.randomNonNegativeIndex(upTo: maxMemSize - 1))
        }
        let maxOffset = (memType?.isMemory64 ?? false) ? Int64.max : Int64(UInt32.max)
        return UInt64(b.randomNonNegativeIndex(upTo: maxOffset))
    }
}
