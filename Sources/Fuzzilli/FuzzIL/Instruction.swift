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

import Foundation

/// The building blocks of FuzzIL code.
///
/// An instruction is an operation together with in- and output variables.
public struct Instruction {
    /// The operation performed by this instruction.
    public let op: Operation

    /// The input and output variables of this instruction.
    ///
    /// Format:
    ///      First numInputs Variables: inputs
    ///      Next numOutputs Variables: outputs visible in the outer scope
    ///      Next numInnerOutputs Variables: outputs only visible in the inner scope created by this instruction
    private let inouts_: [Variable]

    /// The index of this instruction if it belongs to a `Code`, otherwise `UInt32.max`.
    /// Programs are capped at `Code.maxNumberOfInstructions` (0x10000); UInt32 is only used so
    /// mutators can temporarily exceed that limit while building a program and have the oversized
    /// result caught and discarded afterwards instead of trapping mid-construction.
    private var indexValue: UInt32 = UInt32.max

    /// The number of input variables of this instruction.
    public var numInputs: Int {
        return op.numInputs
    }

    /// The number of output variables of this instruction.
    public var numOutputs: Int {
        return op.numOutputs
    }

    /// The number of output variables of this instruction that are visible in the inner scope (if this is a block begin).
    public var numInnerOutputs: Int {
        return op.numInnerOutputs
    }

    /// The total number of inputs and outputs of this instruction.
    public var numInouts: Int {
        return numInputs + numOutputs + numInnerOutputs
    }

    /// Whether this instruction has any inputs.
    public var hasInputs: Bool {
        return numInputs > 0
    }

    /// Returns the ith input variable.
    public func input(_ i: Int) -> Variable {
        assert(i < numInputs)
        return inouts_[i]
    }

    /// The input variables of this instruction.
    public var inputs: ArraySlice<Variable> {
        return inouts_[..<numInputs]
    }

    /// All variadic inputs of this instruction.
    public var variadicInputs: ArraySlice<Variable> {
        return inouts_[firstVariadicInput..<numInputs]
    }

    /// The index of the first variadic input of this instruction.
    public var firstVariadicInput: Int {
        return op.firstVariadicInput
    }

    /// Whether this instruction has any variadic inputs.
    public var hasAnyVariadicInputs: Bool {
        return firstVariadicInput < numInputs
    }

    /// Whether this instruction has any outputs.
    public var hasOutputs: Bool {
        return numOutputs + numInnerOutputs > 0
    }

    /// Whether this instruction has exaclty one output.
    public var hasOneOutput: Bool {
        return numOutputs == 1
    }

    /// Convenience getter for simple operations that produce a single output variable.
    public var output: Variable {
        assert(hasOneOutput)
        return inouts_[numInputs]
    }

    /// Convenience getter for simple operations that produce a single inner output variable.
    public var innerOutput: Variable {
        assert(numInnerOutputs == 1)
        return inouts_[numInputs + numOutputs]
    }

    /// The output variables of this instruction in the surrounding scope.
    public var outputs: ArraySlice<Variable> {
        return inouts_[numInputs..<numInputs + numOutputs]
    }

    /// The output variables of this instruction that are only visible in the inner scope.
    public var innerOutputs: ArraySlice<Variable> {
        return inouts_[numInputs + numOutputs..<numInouts]
    }

    public func innerOutput(_ i: Int) -> Variable {
        return inouts_[numInputs + numOutputs + i]
    }

    public func innerOutputs(_ r: PartialRangeFrom<Int>) -> ArraySlice<Variable> {
        return inouts_[numInputs + numOutputs + r.lowerBound..<numInouts]
    }

    /// The inner and outer output variables of this instruction combined.
    public var allOutputs: ArraySlice<Variable> {
        return inouts_[numInputs..<numInouts]
    }

    /// All inputs and outputs of this instruction combined.
    public var inouts: ArraySlice<Variable> {
        return inouts_[..<numInouts]
    }

    /// The index of this instruction in the `Code` it belongs to.
    public var index: Int {
        // Check that this instruction belongs to a `Code` object, i.e. it has a proper value
        assert(self.indexValue != UInt32.max)
        return Int(self.indexValue)
    }

    ///
    /// Flag accessors.
    ///

    /// True if the operation of this instruction be mutated in a meaningful way.
    /// An instruction with inputs is always mutable. This only indicates whether the operation can be mutated.
    /// See Operation.Attributes.isMutable
    public var isOperationMutable: Bool {
        return op.attributes.contains(.isMutable)
    }

    /// A simple instruction is not a block instruction.
    public var isSimple: Bool {
        return !isBlock
    }

    /// An instruction that performs a procedure call.
    /// See Operation.Attributes.isCall
    public var isCall: Bool {
        return op.attributes.contains(.isCall)
    }

    /// An operation is variadic if it can have a variable number of inputs.
    /// See Operation.Attributes.isVariadic
    public var isVariadic: Bool {
        return op.attributes.contains(.isVariadic)
    }

    /// An operation is singular if there must only be one of its kind in its surrounding block.
    /// See Operation.Attributes.isSingular.
    public var isSingular: Bool {
        return op.attributes.contains(.isSingular)
    }

    /// A block instruction is part of a block in the program.
    public var isBlock: Bool {
        return isBlockStart || isBlockEnd
    }

    /// Whether this instruction is the start of a block.
    /// See Operation.Attributes.isBlockStart.
    public var isBlockStart: Bool {
        return op.attributes.contains(.isBlockStart)
    }

    /// Whether this instruction is the end of a block.
    /// See Operation.Attributes.isBlockEnd.
    public var isBlockEnd: Bool {
        return op.attributes.contains(.isBlockEnd)
    }

    /// Whether this instruction is the start of a block group (so a block start but not a block end).
    public var isBlockGroupStart: Bool {
        return isBlockStart && !isBlockEnd
    }

    /// Whether this instruction is the end of a block group (so a block end but not also a block start).
    public var isBlockGroupEnd: Bool {
        return isBlockEnd && !isBlockStart
    }

    /// Whether this instruction is a jump.
    /// See See Operation.Attributes.isJump.
    public var isJump: Bool {
        return op.attributes.contains(.isJump)
    }

    /// Whether this block start instruction propagates the outer context into the newly started block.
    /// See Operation.Attributes.propagatesSurroundingContext.
    public var propagatesSurroundingContext: Bool {
        assert(isBlockStart)
        return op.attributes.contains(.propagatesSurroundingContext)
    }

    /// Whether this instruction skips the last context and resumes the
    /// ContextAnalysis from the second last context stack, this is useful for
    /// BeginSwitch/EndSwitch Blocks. See BeginSwitchCase.
    public var skipsSurroundingContext: Bool {
        assert(isBlockStart)
        return op.attributes.contains(.resumesSurroundingContext)
    }

    /// Whether this instruction's operation is a GuardableOperations _and_ the guarding is active.
    /// Guarded operations "swallow" runtime exceptions, for example by wrapping them into a try-catch during lifting.
    var isGuarded: Bool {
        return (op as? GuardableOperation)?.isGuarded ?? false
    }

    /// Whether this instruction is an internal instruction that should not "leak" into
    /// the corpus or generally out of the component that generated it.
    public var isInternal: Bool {
        return op.attributes.contains(.isInternal)
    }

    /// Whether this instruction is a Nop instruction.
    public var isNop: Bool {
        return op.attributes.contains(.isNop)
    }

    /// Whether this instruction can be mutated with the input mutator
    public var isNotInputMutable: Bool {
        return op.attributes.contains(.isNotInputMutable)
    }

    public init<Variables: Collection>(
        _ op: Operation, inouts: Variables, index: Int? = nil
    ) where Variables.Element == Variable {
        assert(op.numInputs + op.numOutputs + op.numInnerOutputs == inouts.count)
        self.op = op
        self.inouts_ = Array(inouts)
        if let idx = index {
            assert(idx >= 0 && idx < Int(UInt32.max))
            self.indexValue = UInt32(idx)
        }
    }

    public init(_ op: Operation, output: Variable) {
        assert(op.numInputs == 0 && op.numOutputs == 1 && op.numInnerOutputs == 0)
        self.init(op, inouts: [output])
    }

    public init(_ op: Operation, output: Variable, inputs: [Variable]) {
        assert(op.numOutputs == 1)
        assert(op.numInnerOutputs == 0)
        assert(op.numInputs == inputs.count)
        self.init(op, inouts: inputs + [output])
    }

    public init(_ op: Operation, inputs: [Variable]) {
        assert(op.numOutputs + op.numInnerOutputs == 0)
        assert(op.numInputs == inputs.count)
        self.init(op, inouts: inputs)
    }

    public init(_ op: Operation, innerOutput: Variable) {
        assert(op.numInnerOutputs == 1)
        assert(op.numOutputs == 0)
        assert(op.numInputs == 0)
        self.init(op, inouts: [innerOutput])
    }

    public init(_ op: Operation) {
        assert(op.numOutputs + op.numInnerOutputs == 0)
        assert(op.numInputs == 0)
        self.init(op, inouts: [])
    }
}

// Protobuf support.
//
// The protobuf conversion for operations is implemented here. The main reason for
// that is that operations cannot generally be decoded without knowledge of the
// instruction they occur in, as the number of in/outputs is only encoded once,
// in the instruction. For example, the CreateArray protobuf does not contain the
// number of initial array elements - that infomation is only captured once, in the
// inouts of the owning instruction.
extension Instruction: ProtobufConvertible {
    typealias ProtobufType = Fuzzilli_Protobuf_Instruction

    func asProtobuf(with opCache: OperationCache?) -> ProtobufType {
        func convertEnum<S: Equatable, P: RawRepresentable>(_ s: S, _ allValues: [S]) -> P
        where P.RawValue == Int {
            return P(rawValue: allValues.firstIndex(of: s)!)!
        }

        func convertParameters(_ parameters: Parameters) -> Fuzzilli_Protobuf_Parameters {
            var destructuringParameters = [UInt32: Fuzzilli_Protobuf_FuzzILDestructuringPattern]()
            for (idx, pattern) in parameters.destructuringParameters {
                destructuringParameters[UInt32(idx)] = encodeDestructuringPattern(
                    pattern, mode: .parameter)
            }
            return Fuzzilli_Protobuf_Parameters.with {
                $0.count = UInt32(parameters.count)
                $0.hasRest_p = parameters.hasRestParameter
                $0.defaultParameterIndices = parameters.defaultParameterIndices.map(UInt32.init)
                $0.destructuringParameters = destructuringParameters
            }
        }

        func ILTypeToWasmTypeEnum(_ wasmType: ILType) -> Fuzzilli_Protobuf_WasmILType {
            var underlyingWasmType = wasmType
            if underlyingWasmType == .nothing {
                // This is used as sentinel for function signatures that don't have a return value
                return Fuzzilli_Protobuf_WasmILType.with {
                    $0.valueType = Fuzzilli_Protobuf_WasmValueType.nothing
                }
            }
            if underlyingWasmType.Is(.wasmFunctionDef()) {
                return Fuzzilli_Protobuf_WasmILType.with {
                    $0.valueType = Fuzzilli_Protobuf_WasmValueType.functiondef
                }
            }
            // In case of Wasm globals, the underlying valuetype is stored in the Wasm extension.
            if underlyingWasmType.isWasmGlobalType {
                let wasmGlobalType = underlyingWasmType.wasmGlobalType!
                underlyingWasmType = wasmGlobalType.valueType
            }

            switch underlyingWasmType {
            case .wasmi32:
                return Fuzzilli_Protobuf_WasmILType.with {
                    $0.valueType = Fuzzilli_Protobuf_WasmValueType.i32
                }
            case .wasmi64:
                return Fuzzilli_Protobuf_WasmILType.with {
                    $0.valueType = Fuzzilli_Protobuf_WasmValueType.i64
                }
            case .wasmf32:
                return Fuzzilli_Protobuf_WasmILType.with {
                    $0.valueType = Fuzzilli_Protobuf_WasmValueType.f32
                }
            case .wasmf64:
                return Fuzzilli_Protobuf_WasmILType.with {
                    $0.valueType = Fuzzilli_Protobuf_WasmValueType.f64
                }
            case .wasmPackedI8:
                return Fuzzilli_Protobuf_WasmILType.with {
                    $0.valueType = Fuzzilli_Protobuf_WasmValueType.packedI8
                }
            case .wasmPackedI16:
                return Fuzzilli_Protobuf_WasmILType.with {
                    $0.valueType = Fuzzilli_Protobuf_WasmValueType.packedI16
                }
            case .wasmSimd128:
                return Fuzzilli_Protobuf_WasmILType.with {
                    $0.valueType = Fuzzilli_Protobuf_WasmValueType.simd128
                }
            default:
                if underlyingWasmType <= .wasmGenericRef {
                    switch underlyingWasmType.wasmReferenceType!.kind {
                    case .Index(_, let isExact):
                        return Fuzzilli_Protobuf_WasmILType.with {
                            $0.refType = Fuzzilli_Protobuf_WasmReferenceType.with {
                                $0.kind =
                                    isExact
                                    ? Fuzzilli_Protobuf_WasmReferenceTypeKind.indexExact
                                    : Fuzzilli_Protobuf_WasmReferenceTypeKind.index
                                $0.nullability = underlyingWasmType.wasmReferenceType!.nullability
                            }
                        }
                    case .Abstract(let heapTypeInfo):
                        let kind =
                            switch heapTypeInfo.heapType {
                            case .WasmExn:
                                Fuzzilli_Protobuf_WasmReferenceTypeKind.exnref
                            case .WasmI31:
                                Fuzzilli_Protobuf_WasmReferenceTypeKind.i31Ref
                            case .WasmFunc:
                                Fuzzilli_Protobuf_WasmReferenceTypeKind.funcref
                            case .WasmExtern:
                                Fuzzilli_Protobuf_WasmReferenceTypeKind.externref
                            case .WasmJSString:
                                Fuzzilli_Protobuf_WasmReferenceTypeKind.jsstringref
                            case .WasmAny:
                                Fuzzilli_Protobuf_WasmReferenceTypeKind.anyref
                            case .WasmEq:
                                Fuzzilli_Protobuf_WasmReferenceTypeKind.eqref
                            case .WasmStruct:
                                Fuzzilli_Protobuf_WasmReferenceTypeKind.structref
                            case .WasmArray:
                                Fuzzilli_Protobuf_WasmReferenceTypeKind.arrayref
                            case .WasmNone:
                                Fuzzilli_Protobuf_WasmReferenceTypeKind.noneref
                            case .WasmNoExtern:
                                Fuzzilli_Protobuf_WasmReferenceTypeKind.noexternref
                            case .WasmNoFunc:
                                Fuzzilli_Protobuf_WasmReferenceTypeKind.nofuncref
                            case .WasmNoExn:
                                Fuzzilli_Protobuf_WasmReferenceTypeKind.noexnref

                            }
                        return Fuzzilli_Protobuf_WasmILType.with {
                            $0.refType = Fuzzilli_Protobuf_WasmReferenceType.with {
                                $0.kind = kind
                                $0.nullability = underlyingWasmType.wasmReferenceType!.nullability
                            }
                        }
                    }
                }
                fatalError(
                    "Can not serialize a non-wasm type \(underlyingWasmType) into a Protobuf_WasmILType! for instruction \(self)"
                )
            }
        }

        func convertWasmMemoryLoadType(_ loadType: WasmMemoryLoadType)
            -> Fuzzilli_Protobuf_WasmMemoryLoadType
        {
            switch loadType {
            case .I32LoadMem:
                return .i32Loadmem
            case .I64LoadMem:
                return .i64Loadmem
            case .F32LoadMem:
                return .f32Loadmem
            case .F64LoadMem:
                return .f64Loadmem
            case .I32LoadMem8S:
                return .i32Loadmem8S
            case .I32LoadMem8U:
                return .i32Loadmem8U
            case .I32LoadMem16S:
                return .i32Loadmem16S
            case .I32LoadMem16U:
                return .i32Loadmem16U
            case .I64LoadMem8S:
                return .i64Loadmem8S
            case .I64LoadMem8U:
                return .i64Loadmem8U
            case .I64LoadMem16S:
                return .i64Loadmem16S
            case .I64LoadMem16U:
                return .i64Loadmem16U
            case .I64LoadMem32S:
                return .i64Loadmem32S
            case .I64LoadMem32U:
                return .i64Loadmem32U
            }
        }

        func convertWasmMemoryStoreType(_ loadType: WasmMemoryStoreType)
            -> Fuzzilli_Protobuf_WasmMemoryStoreType
        {
            switch loadType {
            case .I32StoreMem:
                return .i32Storemem
            case .I64StoreMem:
                return .i64Storemem
            case .F32StoreMem:
                return .f32Storemem
            case .F64StoreMem:
                return .f64Storemem
            case .I32StoreMem8:
                return .i32Storemem8
            case .I32StoreMem16:
                return .i32Storemem16
            case .I64StoreMem8:
                return .i64Storemem8
            case .I64StoreMem16:
                return .i64Storemem16
            case .I64StoreMem32:
                return .i64Storemem32
            case .S128StoreMem:
                return .s128Storemem
            }
        }

        func convertWasmGlobal(wasmGlobal: WasmGlobal)
            -> Fuzzilli_Protobuf_WasmGlobal.OneOf_WasmGlobal
        {
            switch wasmGlobal {
            case .wasmi32(let val):
                return Fuzzilli_Protobuf_WasmGlobal.OneOf_WasmGlobal.valuei32(val)
            case .wasmi64(let val):
                return Fuzzilli_Protobuf_WasmGlobal.OneOf_WasmGlobal.valuei64(val)
            case .wasmf32(let val):
                return Fuzzilli_Protobuf_WasmGlobal.OneOf_WasmGlobal.valuef32(val)
            case .wasmf64(let val):
                return Fuzzilli_Protobuf_WasmGlobal.OneOf_WasmGlobal.valuef64(val)
            case .refFunc(let val):
                return Fuzzilli_Protobuf_WasmGlobal.OneOf_WasmGlobal.funcref(Int64(val))
            case .externref:
                return Fuzzilli_Protobuf_WasmGlobal.OneOf_WasmGlobal.nullref(
                    Fuzzilli_Protobuf_WasmReferenceTypeKind.externref)
            case .exnref:
                return Fuzzilli_Protobuf_WasmGlobal.OneOf_WasmGlobal.nullref(
                    Fuzzilli_Protobuf_WasmReferenceTypeKind.exnref)
            case .i31ref:
                return Fuzzilli_Protobuf_WasmGlobal.OneOf_WasmGlobal.nullref(
                    Fuzzilli_Protobuf_WasmReferenceTypeKind.i31Ref)
            case .anyref:
                return Fuzzilli_Protobuf_WasmGlobal.OneOf_WasmGlobal.nullref(
                    Fuzzilli_Protobuf_WasmReferenceTypeKind.anyref)
            case .imported(let ilType):
                return Fuzzilli_Protobuf_WasmGlobal.OneOf_WasmGlobal.imported(
                    ILTypeToWasmTypeEnum(ilType))
            case .indexRef:
                return Fuzzilli_Protobuf_WasmGlobal.OneOf_WasmGlobal.nullref(
                    Fuzzilli_Protobuf_WasmReferenceTypeKind.index)
            case .indexExactRef:
                return Fuzzilli_Protobuf_WasmGlobal.OneOf_WasmGlobal.nullref(
                    Fuzzilli_Protobuf_WasmReferenceTypeKind.indexExact)
            }
        }

        func convertWasmCatch(catchKind: WasmBeginTryTable.CatchKind)
            -> Fuzzilli_Protobuf_WasmCatchKind
        {
            switch catchKind {
            case .NoRef:
                return .noRef
            case .Ref:
                return .ref
            case .AllNoRef:
                return .allNoRef
            case .AllRef:
                return .allRef
            }
        }

        func WasmSignatureToProto(_ signature: WasmSignature) -> Fuzzilli_Protobuf_WasmSignature {
            return Fuzzilli_Protobuf_WasmSignature.with {
                $0.parameterTypes = signature.parameterTypes.map(ILTypeToWasmTypeEnum)
                $0.outputTypes = signature.outputTypes.map(ILTypeToWasmTypeEnum)
            }
        }

        let result = ProtobufType.with {
            $0.inouts = inouts.map({ UInt32($0.number) })

            // First see if we can use the cache.
            if let idx = opCache?.get(op) {
                $0.opIdx = UInt32(idx)
                return
            }

            // Otherwise, encode the operation.
            switch op.opcode {
            case .nop:
                $0.nop = Fuzzilli_Protobuf_Nop()
            case .loadInteger(let op):
                $0.loadInteger = Fuzzilli_Protobuf_LoadInteger.with {
                    $0.value = op.value
                    if let customName = op.customName {
                        $0.customName = customName
                    }
                }
            case .loadBigInt(let op):
                $0.loadBigInt = Fuzzilli_Protobuf_LoadBigInt.with { $0.value = op.value }
            case .loadFloat(let op):
                $0.loadFloat = Fuzzilli_Protobuf_LoadFloat.with { $0.value = op.value }
            case .loadString(let op):
                $0.loadString = Fuzzilli_Protobuf_LoadString.with {
                    $0.value = op.value
                    if let customName = op.customName {
                        $0.customName = customName
                    }
                }
            case .loadBoolean(let op):
                $0.loadBoolean = Fuzzilli_Protobuf_LoadBoolean.with { $0.value = op.value }
            case .loadUndefined:
                $0.loadUndefined = Fuzzilli_Protobuf_LoadUndefined()
            case .loadNull:
                $0.loadNull = Fuzzilli_Protobuf_LoadNull()
            case .loadThis:
                $0.loadThis = Fuzzilli_Protobuf_LoadThis()
            case .loadArguments:
                $0.loadArguments = Fuzzilli_Protobuf_LoadArguments()
            case .loadDisposableVariable:
                $0.loadDisposableVariable = Fuzzilli_Protobuf_LoadDisposableVariable()
            case .loadAsyncDisposableVariable:
                $0.loadAsyncDisposableVariable = Fuzzilli_Protobuf_LoadAsyncDisposableVariable()
            case .loadRegExp(let op):
                $0.loadRegExp = Fuzzilli_Protobuf_LoadRegExp.with {
                    $0.pattern = op.pattern
                    $0.flags = op.flags.rawValue
                }
            case .beginObjectLiteral:
                $0.beginObjectLiteral = Fuzzilli_Protobuf_BeginObjectLiteral()
            case .objectLiteralAddProperty(let op):
                $0.objectLiteralAddProperty = Fuzzilli_Protobuf_ObjectLiteralAddProperty.with {
                    $0.propertyName = op.propertyName
                }
            case .objectLiteralAddElement(let op):
                $0.objectLiteralAddElement = Fuzzilli_Protobuf_ObjectLiteralAddElement.with {
                    $0.index = op.index
                }
            case .objectLiteralAddComputedProperty:
                $0.objectLiteralAddComputedProperty =
                    Fuzzilli_Protobuf_ObjectLiteralAddComputedProperty()
            case .objectLiteralCopyProperties:
                $0.objectLiteralCopyProperties = Fuzzilli_Protobuf_ObjectLiteralCopyProperties()
            case .objectLiteralSetPrototype:
                $0.objectLiteralSetPrototype = Fuzzilli_Protobuf_ObjectLiteralSetPrototype()
            case .beginObjectLiteralMethod(let op):
                $0.beginObjectLiteralMethod = Fuzzilli_Protobuf_BeginObjectLiteralMethod.with {
                    $0.methodName = op.methodName
                    $0.parameters = convertParameters(op.parameters)
                    $0.isGenerator = op.isGenerator
                    $0.isAsync = op.isAsync
                }
            case .endObjectLiteralMethod:
                $0.endObjectLiteralMethod = Fuzzilli_Protobuf_EndObjectLiteralMethod()
            case .beginObjectLiteralComputedMethod(let op):
                $0.beginObjectLiteralComputedMethod =
                    Fuzzilli_Protobuf_BeginObjectLiteralComputedMethod.with {
                        $0.parameters = convertParameters(op.parameters)
                        $0.isGenerator = op.isGenerator
                        $0.isAsync = op.isAsync
                    }
            case .endObjectLiteralComputedMethod:
                $0.endObjectLiteralComputedMethod =
                    Fuzzilli_Protobuf_EndObjectLiteralComputedMethod()
            case .beginObjectLiteralGetter(let op):
                $0.beginObjectLiteralGetter = Fuzzilli_Protobuf_BeginObjectLiteralGetter.with {
                    $0.propertyName = op.propertyName
                }
            case .endObjectLiteralGetter:
                $0.endObjectLiteralGetter = Fuzzilli_Protobuf_EndObjectLiteralGetter()
            case .beginObjectLiteralComputedGetter:
                $0.beginObjectLiteralComputedGetter =
                    Fuzzilli_Protobuf_BeginObjectLiteralComputedGetter()
            case .endObjectLiteralComputedGetter:
                $0.endObjectLiteralComputedGetter =
                    Fuzzilli_Protobuf_EndObjectLiteralComputedGetter()
            case .beginObjectLiteralSetter(let op):
                $0.beginObjectLiteralSetter = Fuzzilli_Protobuf_BeginObjectLiteralSetter.with {
                    $0.propertyName = op.propertyName
                }
            case .endObjectLiteralSetter:
                $0.endObjectLiteralSetter = Fuzzilli_Protobuf_EndObjectLiteralSetter()
            case .beginObjectLiteralComputedSetter:
                $0.beginObjectLiteralComputedSetter =
                    Fuzzilli_Protobuf_BeginObjectLiteralComputedSetter()
            case .endObjectLiteralComputedSetter:
                $0.endObjectLiteralComputedSetter =
                    Fuzzilli_Protobuf_EndObjectLiteralComputedSetter()
            case .endObjectLiteral:
                $0.endObjectLiteral = Fuzzilli_Protobuf_EndObjectLiteral()
            case .beginClassDefinition(let op):
                $0.beginClassDefinition = Fuzzilli_Protobuf_BeginClassDefinition.with {
                    $0.hasSuperclass_p = op.hasSuperclass
                    $0.isExpression = op.isExpression
                }
            case .beginClassConstructor(let op):
                $0.beginClassConstructor = Fuzzilli_Protobuf_BeginClassConstructor.with {
                    $0.parameters = convertParameters(op.parameters)
                }
            case .endClassConstructor:
                $0.endClassConstructor = Fuzzilli_Protobuf_EndClassConstructor()
            case .classAddProperty(let op):
                $0.classAddProperty = Fuzzilli_Protobuf_ClassAddProperty.with {
                    $0.propertyName = op.propertyName
                    $0.hasValue_p = op.hasValue
                    $0.isStatic = op.isStatic
                }
            case .classAddElement(let op):
                $0.classAddElement = Fuzzilli_Protobuf_ClassAddElement.with {
                    $0.index = op.index
                    $0.hasValue_p = op.hasValue
                    $0.isStatic = op.isStatic
                }
            case .classAddComputedProperty(let op):
                $0.classAddComputedProperty = Fuzzilli_Protobuf_ClassAddComputedProperty.with {
                    $0.hasValue_p = op.hasValue
                    $0.isStatic = op.isStatic
                }
            case .endClassMethod:
                $0.endClassMethod = Fuzzilli_Protobuf_EndClassMethod()
            case .beginClassComputedMethod(let op):
                $0.beginClassComputedMethod = Fuzzilli_Protobuf_BeginClassComputedMethod.with {
                    $0.parameters = convertParameters(op.parameters)
                    $0.isStatic = op.isStatic
                    $0.isGenerator = op.isGenerator
                    $0.isAsync = op.isAsync
                }
            case .endClassComputedMethod:
                $0.endClassComputedMethod = Fuzzilli_Protobuf_EndClassComputedMethod()
            case .beginClassGetter(let op):
                $0.beginClassGetter = Fuzzilli_Protobuf_BeginClassGetter.with {
                    $0.propertyName = op.propertyName
                    $0.isStatic = op.isStatic
                }
            case .beginClassPrivateMethod(let op):
                $0.beginClassPrivateMethod = Fuzzilli_Protobuf_BeginClassPrivateMethod.with {
                    $0.methodName = op.methodName
                    $0.parameters = convertParameters(op.parameters)
                    $0.isStatic = op.isStatic
                    $0.isGenerator = op.isGenerator
                    $0.isAsync = op.isAsync
                }
            case .endClassPrivateMethod:
                $0.endClassPrivateMethod = Fuzzilli_Protobuf_EndClassPrivateMethod()
            case .beginClassPrivateGetter(let op):
                $0.beginClassPrivateGetter = Fuzzilli_Protobuf_BeginClassPrivateGetter.with {
                    $0.propertyName = op.propertyName
                    $0.isStatic = op.isStatic
                }
            case .endClassPrivateGetter:
                $0.endClassPrivateGetter = Fuzzilli_Protobuf_EndClassPrivateGetter()
            case .beginClassPrivateSetter(let op):
                $0.beginClassPrivateSetter = Fuzzilli_Protobuf_BeginClassPrivateSetter.with {
                    $0.propertyName = op.propertyName
                    $0.isStatic = op.isStatic
                }
            case .endClassPrivateSetter:
                $0.endClassPrivateSetter = Fuzzilli_Protobuf_EndClassPrivateSetter()
            case .beginClassMethod(let op):
                $0.beginClassMethod = Fuzzilli_Protobuf_BeginClassMethod.with {
                    $0.methodName = op.methodName
                    $0.parameters = convertParameters(op.parameters)
                    $0.isStatic = op.isStatic
                    $0.isGenerator = op.isGenerator
                    $0.isAsync = op.isAsync
                }
            case .endClassGetter:
                $0.endClassGetter = Fuzzilli_Protobuf_EndClassGetter()
            case .beginClassComputedGetter(let op):
                $0.beginClassComputedGetter = Fuzzilli_Protobuf_BeginClassComputedGetter.with {
                    $0.isStatic = op.isStatic
                }
            case .endClassComputedGetter:
                $0.endClassComputedGetter = Fuzzilli_Protobuf_EndClassComputedGetter()
            case .beginClassSetter(let op):
                $0.beginClassSetter = Fuzzilli_Protobuf_BeginClassSetter.with {
                    $0.propertyName = op.propertyName
                    $0.isStatic = op.isStatic
                }
            case .endClassSetter:
                $0.endClassSetter = Fuzzilli_Protobuf_EndClassSetter()
            case .beginClassComputedSetter(let op):
                $0.beginClassComputedSetter = Fuzzilli_Protobuf_BeginClassComputedSetter.with {
                    $0.isStatic = op.isStatic
                }
            case .endClassComputedSetter:
                $0.endClassComputedSetter = Fuzzilli_Protobuf_EndClassComputedSetter()
            case .beginClassStaticInitializer:
                $0.beginClassStaticInitializer = Fuzzilli_Protobuf_BeginClassStaticInitializer()
            case .endClassStaticInitializer:
                $0.endClassStaticInitializer = Fuzzilli_Protobuf_EndClassStaticInitializer()
            case .beginClassComputedPropertyKey(let op):
                $0.beginClassComputedPropertyKey = Fuzzilli_Protobuf_BeginClassComputedPropertyKey
                    .with {
                        $0.hasValue_p = op.hasValue
                        $0.isStatic = op.isStatic
                    }
            case .endClassComputedPropertyKey:
                $0.endClassComputedPropertyKey = Fuzzilli_Protobuf_EndClassComputedPropertyKey()
            case .classAddPrivateProperty(let op):
                $0.classAddPrivateProperty = Fuzzilli_Protobuf_ClassAddPrivateProperty.with {
                    $0.propertyName = op.propertyName
                    $0.hasValue_p = op.hasValue
                    $0.isStatic = op.isStatic
                }
            case .endClassDefinition:
                $0.endClassDefinition = Fuzzilli_Protobuf_EndClassDefinition()
            case .createArray:
                $0.createArray = Fuzzilli_Protobuf_CreateArray()
            case .createIntArray(let op):
                $0.createIntArray = Fuzzilli_Protobuf_CreateIntArray.with { $0.values = op.values }
            case .createFloatArray(let op):
                $0.createFloatArray = Fuzzilli_Protobuf_CreateFloatArray.with {
                    $0.values = op.values
                }
            case .createArrayWithSpread(let op):
                $0.createArrayWithSpread = Fuzzilli_Protobuf_CreateArrayWithSpread.with {
                    $0.spreads = op.spreads
                }
            case .createTemplateString(let op):
                $0.createTemplateString = Fuzzilli_Protobuf_CreateTemplateString.with {
                    $0.parts = op.parts
                }
            case .getProperty(let op):
                $0.getProperty = Fuzzilli_Protobuf_GetProperty.with {
                    $0.propertyName = op.propertyName
                    $0.isReceiverOptional = op.isReceiverOptional
                }
            case .setProperty(let op):
                $0.setProperty = Fuzzilli_Protobuf_SetProperty.with {
                    $0.propertyName = op.propertyName
                    $0.isGuarded = op.isGuarded
                }
            case .updateProperty(let op):
                $0.updateProperty = Fuzzilli_Protobuf_UpdateProperty.with {
                    $0.propertyName = op.propertyName
                    $0.op = convertEnum(op.op, BinaryOperator.allCases)
                    $0.isGuarded = op.isGuarded
                }
            case .deleteProperty(let op):
                $0.deleteProperty = Fuzzilli_Protobuf_DeleteProperty.with {
                    $0.propertyName = op.propertyName
                    $0.isReceiverOptional = op.isReceiverOptional
                }
            case .configureProperty(let op):
                $0.configureProperty = Fuzzilli_Protobuf_ConfigureProperty.with {
                    $0.propertyName = op.propertyName
                    $0.isWritable = op.flags.contains(.writable)
                    $0.isConfigurable = op.flags.contains(.configurable)
                    $0.isEnumerable = op.flags.contains(.enumerable)
                    $0.type = convertEnum(op.type, PropertyType.allCases)
                }
            case .getElement(let op):
                $0.getElement = Fuzzilli_Protobuf_GetElement.with {
                    $0.index = op.index
                    $0.isReceiverOptional = op.isReceiverOptional
                }
            case .setElement(let op):
                $0.setElement = Fuzzilli_Protobuf_SetElement.with {
                    $0.index = op.index
                    $0.isGuarded = op.isGuarded
                }
            case .updateElement(let op):
                $0.updateElement = Fuzzilli_Protobuf_UpdateElement.with {
                    $0.index = op.index
                    $0.op = convertEnum(op.op, BinaryOperator.allCases)
                    $0.isGuarded = op.isGuarded
                }
            case .deleteElement(let op):
                $0.deleteElement = Fuzzilli_Protobuf_DeleteElement.with {
                    $0.index = op.index
                    $0.isReceiverOptional = op.isReceiverOptional
                }
            case .configureElement(let op):
                $0.configureElement = Fuzzilli_Protobuf_ConfigureElement.with {
                    $0.index = op.index
                    $0.isWritable = op.flags.contains(.writable)
                    $0.isConfigurable = op.flags.contains(.configurable)
                    $0.isEnumerable = op.flags.contains(.enumerable)
                    $0.type = convertEnum(op.type, PropertyType.allCases)
                }
            case .getComputedProperty(let op):
                $0.getComputedProperty = Fuzzilli_Protobuf_GetComputedProperty.with {
                    $0.isReceiverOptional = op.isReceiverOptional
                }
            case .setComputedProperty(let op):
                $0.setComputedProperty = Fuzzilli_Protobuf_SetComputedProperty.with {
                    $0.isGuarded = op.isGuarded
                }
            case .updateComputedProperty(let op):
                $0.updateComputedProperty = Fuzzilli_Protobuf_UpdateComputedProperty.with {
                    $0.op = convertEnum(op.op, BinaryOperator.allCases)
                    $0.isGuarded = op.isGuarded
                }
            case .deleteComputedProperty(let op):
                $0.deleteComputedProperty = Fuzzilli_Protobuf_DeleteComputedProperty.with {
                    $0.isReceiverOptional = op.isReceiverOptional
                }
            case .configureComputedProperty(let op):
                $0.configureComputedProperty = Fuzzilli_Protobuf_ConfigureComputedProperty.with {
                    $0.isWritable = op.flags.contains(.writable)
                    $0.isConfigurable = op.flags.contains(.configurable)
                    $0.isEnumerable = op.flags.contains(.enumerable)
                    $0.type = convertEnum(op.type, PropertyType.allCases)
                }
            case .typeOf:
                $0.typeOf = Fuzzilli_Protobuf_TypeOf()
            case .void:
                $0.void = Fuzzilli_Protobuf_Void()
            case .testInstanceOf:
                $0.testInstanceOf = Fuzzilli_Protobuf_TestInstanceOf()
            case .testIn:
                $0.testIn = Fuzzilli_Protobuf_TestIn()
            case .beginPlainFunction(let op):
                $0.beginPlainFunction = Fuzzilli_Protobuf_BeginPlainFunction.with {
                    $0.parameters = convertParameters(op.parameters)
                    if let name = op.functionName {
                        $0.name = name
                    }
                }
            case .endPlainFunction:
                $0.endPlainFunction = Fuzzilli_Protobuf_EndPlainFunction()
            case .beginWorkerFunction(let op):
                $0.beginWorkerFunction = Fuzzilli_Protobuf_BeginWorkerFunction.with {
                    $0.parameters = convertParameters(op.parameters)
                    if let name = op.functionName {
                        $0.name = name
                    }
                }
            case .endWorkerFunction:
                $0.endWorkerFunction = Fuzzilli_Protobuf_EndWorkerFunction()
            case .beginArrowFunction(let op):
                $0.beginArrowFunction = Fuzzilli_Protobuf_BeginArrowFunction.with {
                    $0.parameters = convertParameters(op.parameters)
                }
            case .endArrowFunction:
                $0.endArrowFunction = Fuzzilli_Protobuf_EndArrowFunction()
            case .beginGeneratorFunction(let op):
                $0.beginGeneratorFunction = Fuzzilli_Protobuf_BeginGeneratorFunction.with {
                    $0.parameters = convertParameters(op.parameters)
                    if let name = op.functionName {
                        $0.name = name
                    }
                }
            case .endGeneratorFunction:
                $0.endGeneratorFunction = Fuzzilli_Protobuf_EndGeneratorFunction()
            case .beginAsyncFunction(let op):
                $0.beginAsyncFunction = Fuzzilli_Protobuf_BeginAsyncFunction.with {
                    $0.parameters = convertParameters(op.parameters)
                    if let name = op.functionName {
                        $0.name = name
                    }
                }
            case .endAsyncFunction:
                $0.endAsyncFunction = Fuzzilli_Protobuf_EndAsyncFunction()
            case .beginAsyncArrowFunction(let op):
                $0.beginAsyncArrowFunction = Fuzzilli_Protobuf_BeginAsyncArrowFunction.with {
                    $0.parameters = convertParameters(op.parameters)
                }
            case .endAsyncArrowFunction:
                $0.endAsyncArrowFunction = Fuzzilli_Protobuf_EndAsyncArrowFunction()
            case .beginAsyncGeneratorFunction(let op):
                $0.beginAsyncGeneratorFunction = Fuzzilli_Protobuf_BeginAsyncGeneratorFunction.with
                {
                    $0.parameters = convertParameters(op.parameters)
                    if let name = op.functionName {
                        $0.name = name
                    }
                }
            case .endAsyncGeneratorFunction:
                $0.endAsyncGeneratorFunction = Fuzzilli_Protobuf_EndAsyncGeneratorFunction()
            case .beginConstructor(let op):
                $0.beginConstructor = Fuzzilli_Protobuf_BeginConstructor.with {
                    $0.parameters = convertParameters(op.parameters)
                }
            case .endConstructor:
                $0.endConstructor = Fuzzilli_Protobuf_EndConstructor()
            case .directive(let op):
                $0.directive = Fuzzilli_Protobuf_Directive.with { $0.content = op.content }
            case .return:
                $0.return = Fuzzilli_Protobuf_Return()
            case .yield:
                $0.yield = Fuzzilli_Protobuf_Yield()
            case .yieldEach:
                $0.yieldEach = Fuzzilli_Protobuf_YieldEach()
            case .await:
                $0.await = Fuzzilli_Protobuf_Await()
            case .callFunction(let op):
                $0.callFunction = Fuzzilli_Protobuf_CallFunction.with {
                    $0.isGuarded = op.isGuarded
                    $0.isCallOptional = op.isCallOptional
                }
            case .callFunctionWithSpread(let op):
                $0.callFunctionWithSpread = Fuzzilli_Protobuf_CallFunctionWithSpread.with {
                    $0.spreads = op.spreads
                    $0.isGuarded = op.isGuarded
                    $0.isCallOptional = op.isCallOptional
                }
            case .construct(let op):
                $0.construct = Fuzzilli_Protobuf_Construct.with { $0.isGuarded = op.isGuarded }
            case .constructWithSpread(let op):
                $0.constructWithSpread = Fuzzilli_Protobuf_ConstructWithSpread.with {
                    $0.spreads = op.spreads
                    $0.isGuarded = op.isGuarded
                }
            case .callMethod(let op):
                $0.callMethod = Fuzzilli_Protobuf_CallMethod.with {
                    $0.methodName = op.methodName
                    $0.isGuarded = op.isGuarded
                    $0.isReceiverOptional = op.isReceiverOptional
                    $0.isCallOptional = op.isCallOptional
                }
            case .callMethodWithSpread(let op):
                $0.callMethodWithSpread = Fuzzilli_Protobuf_CallMethodWithSpread.with {
                    $0.methodName = op.methodName
                    $0.spreads = op.spreads
                    $0.isGuarded = op.isGuarded
                    $0.isReceiverOptional = op.isReceiverOptional
                    $0.isCallOptional = op.isCallOptional
                }
            case .callComputedMethod(let op):
                $0.callComputedMethod = Fuzzilli_Protobuf_CallComputedMethod.with {
                    $0.isGuarded = op.isGuarded
                    $0.isReceiverOptional = op.isReceiverOptional
                    $0.isCallOptional = op.isCallOptional
                }
            case .callComputedMethodWithSpread(let op):
                $0.callComputedMethodWithSpread =
                    Fuzzilli_Protobuf_CallComputedMethodWithSpread.with {
                        $0.spreads = op.spreads
                        $0.isGuarded = op.isGuarded
                        $0.isReceiverOptional = op.isReceiverOptional
                        $0.isCallOptional = op.isCallOptional
                    }
            case .unaryOperation(let op):
                $0.unaryOperation = Fuzzilli_Protobuf_UnaryOperation.with {
                    $0.op = convertEnum(op.op, UnaryOperator.allCases)
                }
            case .binaryOperation(let op):
                $0.binaryOperation = Fuzzilli_Protobuf_BinaryOperation.with {
                    $0.op = convertEnum(op.op, BinaryOperator.allCases)
                }
            case .ternaryOperation:
                $0.ternaryOperation = Fuzzilli_Protobuf_TernaryOperation()
            case .reassign:
                $0.reassign = Fuzzilli_Protobuf_Reassign()
            case .update(let op):
                $0.update = Fuzzilli_Protobuf_Update.with {
                    $0.op = convertEnum(op.op, BinaryOperator.allCases)
                }
            case .dup:
                $0.dup = Fuzzilli_Protobuf_Dup()

            case .compare(let op):
                $0.compare = Fuzzilli_Protobuf_Compare.with {
                    $0.op = convertEnum(op.op, Comparator.allCases)
                }
            case .createNamedVariable(let op):
                $0.createNamedVariable = Fuzzilli_Protobuf_CreateNamedVariable.with {
                    $0.variableName = op.variableName
                    $0.declarationMode = convertEnum(
                        op.declarationMode, NamedVariableDeclarationMode.allCases)
                }
            case .createNamedDisposableVariable(let op):
                $0.createNamedDisposableVariable =
                    Fuzzilli_Protobuf_CreateNamedDisposableVariable.with {
                        $0.variableName = op.variableName
                    }
            case .createNamedAsyncDisposableVariable(let op):
                $0.createNamedAsyncDisposableVariable =
                    Fuzzilli_Protobuf_CreateNamedAsyncDisposableVariable.with {
                        $0.variableName = op.variableName
                    }
            case .eval(let op):
                $0.eval = Fuzzilli_Protobuf_Eval.with {
                    $0.code = op.code
                    $0.hasOutput_p = op.hasOutput
                }
            case .callSuperConstructor:
                $0.callSuperConstructor = Fuzzilli_Protobuf_CallSuperConstructor()
            case .callSuperMethod(let op):
                $0.callSuperMethod = Fuzzilli_Protobuf_CallSuperMethod.with {
                    $0.methodName = op.methodName
                    $0.isGuarded = op.isGuarded
                    $0.isCallOptional = op.isCallOptional
                }
            case .getPrivateProperty(let op):
                $0.getPrivateProperty = Fuzzilli_Protobuf_GetPrivateProperty.with {
                    $0.propertyName = op.propertyName
                    $0.isGuarded = op.isGuarded
                    $0.isReceiverOptional = op.isReceiverOptional
                }
            case .setPrivateProperty(let op):
                $0.setPrivateProperty = Fuzzilli_Protobuf_SetPrivateProperty.with {
                    $0.propertyName = op.propertyName
                    $0.isGuarded = op.isGuarded
                }
            case .updatePrivateProperty(let op):
                $0.updatePrivateProperty = Fuzzilli_Protobuf_UpdatePrivateProperty.with {
                    $0.propertyName = op.propertyName
                    $0.op = convertEnum(op.op, BinaryOperator.allCases)
                    $0.isGuarded = op.isGuarded
                }
            case .callPrivateMethod(let op):
                $0.callPrivateMethod = Fuzzilli_Protobuf_CallPrivateMethod.with {
                    $0.methodName = op.methodName
                    $0.isGuarded = op.isGuarded
                    $0.isReceiverOptional = op.isReceiverOptional
                    $0.isCallOptional = op.isCallOptional
                }
            case .callPrivateMethodWithSpread(let op):
                $0.callPrivateMethodWithSpread = Fuzzilli_Protobuf_CallPrivateMethodWithSpread.with
                {
                    $0.methodName = op.methodName
                    $0.spreads = op.spreads
                    $0.isGuarded = op.isGuarded
                    $0.isReceiverOptional = op.isReceiverOptional
                    $0.isCallOptional = op.isCallOptional
                }
            case .getSuperProperty(let op):
                $0.getSuperProperty = Fuzzilli_Protobuf_GetSuperProperty.with {
                    $0.propertyName = op.propertyName
                }
            case .setSuperProperty(let op):
                $0.setSuperProperty = Fuzzilli_Protobuf_SetSuperProperty.with {
                    $0.propertyName = op.propertyName
                }
            case .getComputedSuperProperty(_):
                $0.getComputedSuperProperty = Fuzzilli_Protobuf_GetComputedSuperProperty()
            case .setComputedSuperProperty(_):
                $0.setComputedSuperProperty = Fuzzilli_Protobuf_SetComputedSuperProperty()
            case .updateSuperProperty(let op):
                $0.updateSuperProperty = Fuzzilli_Protobuf_UpdateSuperProperty.with {
                    $0.propertyName = op.propertyName
                    $0.op = convertEnum(op.op, BinaryOperator.allCases)
                }
            case .explore(let op):
                $0.explore = Fuzzilli_Protobuf_Explore.with {
                    $0.id = op.id
                    $0.rngSeed = Int64(op.rngSeed)
                }
            case .probe(let op):
                $0.probe = Fuzzilli_Protobuf_Probe.with { $0.id = op.id }
            case .fixup(let op):
                $0.fixup = Fuzzilli_Protobuf_Fixup.with {
                    $0.id = op.id
                    $0.action = op.action
                    $0.originalOperation = op.originalOperation
                    $0.hasOutput_p = op.hasOutput
                }
            case .beginWith:
                $0.beginWith = Fuzzilli_Protobuf_BeginWith()
            case .endWith:
                $0.endWith = Fuzzilli_Protobuf_EndWith()
            case .beginIf(let op):
                $0.beginIf = Fuzzilli_Protobuf_BeginIf.with {
                    $0.inverted = op.inverted
                }
            case .beginElse:
                $0.beginElse = Fuzzilli_Protobuf_BeginElse()
            case .endIf:
                $0.endIf = Fuzzilli_Protobuf_EndIf()
            case .beginSwitch:
                $0.beginSwitch = Fuzzilli_Protobuf_BeginSwitch()
            case .beginSwitchCase:
                $0.beginSwitchCase = Fuzzilli_Protobuf_BeginSwitchCase()
            case .beginSwitchDefaultCase:
                $0.beginSwitchDefaultCase = Fuzzilli_Protobuf_BeginSwitchDefaultCase()
            case .switchBreak:
                $0.switchBreak = Fuzzilli_Protobuf_SwitchBreak()
            case .endSwitchCase(let op):
                $0.endSwitchCase = Fuzzilli_Protobuf_EndSwitchCase.with {
                    $0.fallsThrough = op.fallsThrough
                }
            case .endSwitch:
                $0.endSwitch = Fuzzilli_Protobuf_EndSwitch()
            case .beginWhileLoopHeader:
                $0.beginWhileLoopHeader = Fuzzilli_Protobuf_BeginWhileLoopHeader()
            case .beginWhileLoopBody:
                $0.beginWhileLoopBody = Fuzzilli_Protobuf_BeginWhileLoopBody()
            case .endWhileLoop:
                $0.endWhileLoop = Fuzzilli_Protobuf_EndWhileLoop()
            case .beginDoWhileLoopBody:
                $0.beginDoWhileLoopBody = Fuzzilli_Protobuf_BeginDoWhileLoopBody()
            case .beginDoWhileLoopHeader:
                $0.beginDoWhileLoopHeader = Fuzzilli_Protobuf_BeginDoWhileLoopHeader()
            case .endDoWhileLoop:
                $0.endDoWhileLoop = Fuzzilli_Protobuf_EndDoWhileLoop()
            case .beginForLoopInitializer:
                $0.beginForLoopInitializer = Fuzzilli_Protobuf_BeginForLoopInitializer()
            case .beginForLoopCondition:
                $0.beginForLoopCondition = Fuzzilli_Protobuf_BeginForLoopCondition()
            case .beginForLoopAfterthought:
                $0.beginForLoopAfterthought = Fuzzilli_Protobuf_BeginForLoopAfterthought()
            case .beginForLoopBody:
                $0.beginForLoopBody = Fuzzilli_Protobuf_BeginForLoopBody()
            case .beginForLoop(let op):
                $0.beginForLoop = Fuzzilli_Protobuf_BeginForLoop.with {
                    $0.loopType = convertEnum(op.type, ForInOfLoopType.allCases)
                    $0.isAsync = op.isAsync
                    $0.headerType =
                        switch op.header {
                        case .simple:
                            .simple
                        case .destruct:
                            .destruct
                        }
                    $0.usingType = convertEnum(op.usingType, UsingType.allCases)
                    if case .destruct(let pattern) = op.header {
                        $0.pattern = encodeDestructuringPattern(pattern, mode: .declaration)
                    }
                }

            case .endForLoop:
                $0.endForLoop = Fuzzilli_Protobuf_EndForLoop()
            case .beginRepeatLoop(let op):
                $0.beginRepeatLoop = Fuzzilli_Protobuf_BeginRepeatLoop.with {
                    $0.iterations = Int64(op.iterations)
                    $0.exposesLoopCounter = op.exposesLoopCounter
                }
            case .endRepeatLoop:
                $0.endRepeatLoop = Fuzzilli_Protobuf_EndRepeatLoop()
            case .loopBreak:
                $0.loopBreak = Fuzzilli_Protobuf_LoopBreak()
            case .loopContinue:
                $0.loopContinue = Fuzzilli_Protobuf_LoopContinue()
            case .beginTry:
                $0.beginTry = Fuzzilli_Protobuf_BeginTry()
            case .beginCatch:
                $0.beginCatch = Fuzzilli_Protobuf_BeginCatch()
            case .beginFinally:
                $0.beginFinally = Fuzzilli_Protobuf_BeginFinally()
            case .endTryCatchFinally:
                $0.endTryCatchFinally = Fuzzilli_Protobuf_EndTryCatchFinally()
            case .throwException:
                $0.throwException = Fuzzilli_Protobuf_ThrowException()
            case .beginCodeString:
                $0.beginCodeString = Fuzzilli_Protobuf_BeginCodeString()
            case .endCodeString:
                $0.endCodeString = Fuzzilli_Protobuf_EndCodeString()
            case .beginRealmCodeString:
                $0.beginRealmCodeString = Fuzzilli_Protobuf_BeginRealmCodeString()
            case .endRealmCodeString:
                $0.endRealmCodeString = Fuzzilli_Protobuf_EndRealmCodeString()
            case .beginBlockStatement:
                $0.beginBlockStatement = Fuzzilli_Protobuf_BeginBlockStatement()
            case .endBlockStatement:
                $0.endBlockStatement = Fuzzilli_Protobuf_EndBlockStatement()
            case .blockBreak:
                $0.blockBreak = Fuzzilli_Protobuf_BlockBreak()
            case .loadNewTarget:
                $0.loadNewTarget = Fuzzilli_Protobuf_LoadNewTarget()
            case .beginWasmModule:
                $0.beginWasmModule = Fuzzilli_Protobuf_BeginWasmModule()
            case .endWasmModule(let op):
                $0.endWasmModule = Fuzzilli_Protobuf_EndWasmModule.with {
                    $0.hasStartFunction_p = op.hasStartFunction
                }
            case .createWasmGlobal(let op):
                $0.createWasmGlobal = Fuzzilli_Protobuf_CreateWasmGlobal.with {
                    $0.wasmGlobal.isMutable = op.isMutable
                    $0.wasmGlobal.wasmGlobal = convertWasmGlobal(wasmGlobal: op.value)
                }
            case .createWasmMemory(let op):
                $0.createWasmMemory = Fuzzilli_Protobuf_CreateWasmMemory.with {
                    $0.wasmMemory.minPages = Int64(op.memType.limits.min)
                    if let maxPages = op.memType.limits.max {
                        $0.wasmMemory.maxPages = Int64(maxPages)
                    }
                    $0.wasmMemory.isShared = op.memType.isShared
                    $0.wasmMemory.isMemory64 = op.memType.isMemory64
                }
            case .createWasmTable(let op):
                $0.createWasmTable = Fuzzilli_Protobuf_CreateWasmTable.with {
                    $0.elementType = ILTypeToWasmTypeEnum(op.tableType.elementType)
                    $0.minSize = Int64(op.tableType.limits.min)
                    if let maxSize = op.tableType.limits.max {
                        $0.maxSize = Int64(maxSize)
                    }
                    $0.isTable64 = op.tableType.isTable64
                }
            case .createWasmJSTag(_):
                $0.createWasmJstag = Fuzzilli_Protobuf_CreateWasmJSTag()
            case .createWasmTag(let op):
                $0.createWasmTag = Fuzzilli_Protobuf_CreateWasmTag.with {
                    $0.parameterTypes = op.parameterTypes.map(ILTypeToWasmTypeEnum)
                }
            case .wrapPromising(_):
                $0.wrapPromising = Fuzzilli_Protobuf_WrapPromising()
            case .wrapSuspending(_):
                $0.wrapSuspending = Fuzzilli_Protobuf_WrapSuspending()
            case .bindMethod(let op):
                $0.bindMethod = Fuzzilli_Protobuf_BindMethod.with { $0.methodName = op.methodName }
            case .bindFunction(_):
                $0.bindFunction = Fuzzilli_Protobuf_BindFunction()
            case .beginBundleScript:
                $0.beginBundleScript = Fuzzilli_Protobuf_BeginBundleScript()
            case .endBundleScript:
                $0.endBundleScript = Fuzzilli_Protobuf_EndBundleScript()
            case .beginBundleModule(let op):
                $0.beginBundleModule = Fuzzilli_Protobuf_BeginBundleModule.with {
                    $0.moduleName = op.moduleName
                }
            case .endBundleModule(let op):
                $0.endBundleModule = Fuzzilli_Protobuf_EndBundleModule.with {
                    $0.moduleName = op.moduleName
                }
            case .declarePendingBundleModule(let op):
                $0.declarePendingBundleModule = Fuzzilli_Protobuf_DeclarePendingBundleModule.with {
                    $0.moduleName = op.moduleName
                    $0.exportNames = op.exportNames
                }
            case .beginPendingBundleModule:
                $0.beginPendingBundleModule = Fuzzilli_Protobuf_BeginPendingBundleModule()
            case .endPendingBundleModule:
                $0.endPendingBundleModule = Fuzzilli_Protobuf_EndPendingBundleModule()
            case .beginBundleModuleEntryPoint:
                $0.beginBundleModuleEntryPoint = Fuzzilli_Protobuf_BeginBundleModuleEntryPoint()
            case .endBundleModuleEntryPoint:
                $0.endBundleModuleEntryPoint = Fuzzilli_Protobuf_EndBundleModuleEntryPoint()
            case .exportVariables(let op):
                $0.exportVariables = Fuzzilli_Protobuf_ExportVariables.with {
                    $0.exportNames = op.exportNames
                }
            case .importVariables(let op):
                $0.importVariables = Fuzzilli_Protobuf_ImportVariables.with {
                    $0.importNames = op.importNames
                }
            case .importNamespace(let op):
                $0.importNamespace = Fuzzilli_Protobuf_ImportNamespace.with {
                    $0.isDeferred = op.isDeferred
                }
            case .dynamicImport(let op):
                $0.dynamicImport = Fuzzilli_Protobuf_DynamicImport.with {
                    $0.isDeferred = op.isDeferred
                }
            case .destruct(let op):
                $0.destruct = Fuzzilli_Protobuf_Destruct.with {
                    $0.pattern = encodeDestructuringPattern(op.pattern, mode: .declaration)
                }
            case .destructAndReassign(let op):
                $0.destructAndReassign = Fuzzilli_Protobuf_DestructAndReassign.with {
                    $0.pattern = encodeDestructuringPattern(op.pattern, mode: .assignment)
                }
            case .print(_):
                fatalError("Print operations should not be serialized")
            case .createMap:
                $0.createMap = Fuzzilli_Protobuf_CreateMap()
            // Wasm Operations
            case .consti64(let op):
                $0.consti64 = Fuzzilli_Protobuf_Consti64.with { $0.value = op.value }
            case .consti32(let op):
                $0.consti32 = Fuzzilli_Protobuf_Consti32.with { $0.value = op.value }
            case .constf64(let op):
                $0.constf64 = Fuzzilli_Protobuf_Constf64.with { $0.value = op.value }
            case .constf32(let op):
                $0.constf32 = Fuzzilli_Protobuf_Constf32.with { $0.value = op.value }
            case .wasmReturn(_):
                $0.wasmReturn = Fuzzilli_Protobuf_WasmReturn()
            case .wasmJsCall(let op):
                $0.wasmJsCall = Fuzzilli_Protobuf_WasmJsCall.with {
                    $0.parameterCount = Int32(op.parameterCount)
                    $0.outputCount = Int32(op.outputCount)
                }
            case .wasmi32CompareOp(let op):
                $0.wasmi32CompareOp = Fuzzilli_Protobuf_Wasmi32CompareOp.with {
                    $0.compareOperator = Int32(op.compareOpKind.rawValue)
                }
            case .wasmi64CompareOp(let op):
                $0.wasmi64CompareOp = Fuzzilli_Protobuf_Wasmi64CompareOp.with {
                    $0.compareOperator = Int32(op.compareOpKind.rawValue)
                }
            case .wasmf32CompareOp(let op):
                $0.wasmf32CompareOp = Fuzzilli_Protobuf_Wasmf32CompareOp.with {
                    $0.compareOperator = Int32(op.compareOpKind.rawValue)
                }
            case .wasmf64CompareOp(let op):
                $0.wasmf64CompareOp = Fuzzilli_Protobuf_Wasmf64CompareOp.with {
                    $0.compareOperator = Int32(op.compareOpKind.rawValue)
                }
            case .wasmi64BinOp(let op):
                $0.wasmi64BinOp = Fuzzilli_Protobuf_Wasmi64BinOp.with {
                    $0.op = convertEnum(op.binOpKind, WasmIntegerBinaryOpKind.allCases)
                }
            case .wasmi32BinOp(let op):
                $0.wasmi32BinOp = Fuzzilli_Protobuf_Wasmi32BinOp.with {
                    $0.op = convertEnum(op.binOpKind, WasmIntegerBinaryOpKind.allCases)
                }
            case .wasmf64BinOp(let op):
                $0.wasmf64BinOp = Fuzzilli_Protobuf_Wasmf64BinOp.with {
                    $0.op = convertEnum(op.binOpKind, WasmFloatBinaryOpKind.allCases)
                }
            case .wasmf32BinOp(let op):
                $0.wasmf32BinOp = Fuzzilli_Protobuf_Wasmf32BinOp.with {
                    $0.op = convertEnum(op.binOpKind, WasmFloatBinaryOpKind.allCases)
                }
            case .wasmi32UnOp(let op):
                $0.wasmi32UnOp = Fuzzilli_Protobuf_Wasmi32UnOp.with {
                    $0.op = convertEnum(op.unOpKind, WasmIntegerUnaryOpKind.allCases)
                }
            case .wasmi64UnOp(let op):
                $0.wasmi64UnOp = Fuzzilli_Protobuf_Wasmi64UnOp.with {
                    $0.op = convertEnum(op.unOpKind, WasmIntegerUnaryOpKind.allCases)
                }
            case .wasmf32UnOp(let op):
                $0.wasmf32UnOp = Fuzzilli_Protobuf_Wasmf32UnOp.with {
                    $0.op = convertEnum(op.unOpKind, WasmFloatUnaryOpKind.allCases)
                }
            case .wasmf64UnOp(let op):
                $0.wasmf64UnOp = Fuzzilli_Protobuf_Wasmf64UnOp.with {
                    $0.op = convertEnum(op.unOpKind, WasmFloatUnaryOpKind.allCases)
                }
            case .wasmi32EqualZero(_):
                $0.wasmi32EqualZero = Fuzzilli_Protobuf_Wasmi32EqualZero()
            case .wasmi64EqualZero(_):
                $0.wasmi64EqualZero = Fuzzilli_Protobuf_Wasmi64EqualZero()
            case .wasmi64WideBinOp(let op):
                $0.wasmi64WideBinOp = Fuzzilli_Protobuf_Wasmi64WideBinOp.with {
                    $0.op = convertEnum(op.binOpKind, WasmWideBinaryOpKind.allCases)
                }
            case .wasmi64WideMulOp(let op):
                $0.wasmi64WideMulOp = Fuzzilli_Protobuf_Wasmi64WideMulOp.with {
                    $0.op = convertEnum(op.mulOpKind, WasmWideMulOpKind.allCases)
                }

            // Numerical Conversion Operations

            case .wasmWrapi64Toi32(_):
                $0.wasmWrapi64Toi32 = Fuzzilli_Protobuf_WasmWrapi64Toi32()
            case .wasmJSStringLength(_):
                $0.wasmJsstringLength = Fuzzilli_Protobuf_WasmJSStringLength()
            case .wasmJSStringFromCharCodeArray(_):
                $0.wasmJsstringFromCharCodeArray = Fuzzilli_Protobuf_WasmJSStringFromCharCodeArray()
            case .wasmJSStringFromCharCode(_):
                $0.wasmJsstringFromCharCode = Fuzzilli_Protobuf_WasmJSStringFromCharCode()
            case .wasmJSStringFromCodePoint(_):
                $0.wasmJsstringFromCodePoint = Fuzzilli_Protobuf_WasmJSStringFromCodePoint()
            case .wasmJSStringCharCodeAt(_):
                $0.wasmJsstringCharCodeAt = Fuzzilli_Protobuf_WasmJSStringCharCodeAt()
            case .wasmJSStringCodePointAt(_):
                $0.wasmJsstringCodePointAt = Fuzzilli_Protobuf_WasmJSStringCodePointAt()
            case .wasmJSStringIntoCharCodeArray(_):
                $0.wasmJsstringIntoCharCodeArray = Fuzzilli_Protobuf_WasmJSStringIntoCharCodeArray()
            case .wasmJSStringCast(_):
                $0.wasmJsstringCast = Fuzzilli_Protobuf_WasmJSStringCast()
            case .wasmJSStringTest(_):
                $0.wasmJsstringTest = Fuzzilli_Protobuf_WasmJSStringTest()
            case .wasmJSStringConcat(_):
                $0.wasmJsstringConcat = Fuzzilli_Protobuf_WasmJSStringConcat()
            case .wasmJSStringSubstring(_):
                $0.wasmJsstringSubstring = Fuzzilli_Protobuf_WasmJSStringSubstring()
            case .wasmJSStringEquals(_):
                $0.wasmJsstringEquals = Fuzzilli_Protobuf_WasmJSStringEquals()
            case .wasmJSStringCompare(_):
                $0.wasmJsstringCompare = Fuzzilli_Protobuf_WasmJSStringCompare()
            case .wasmStringConstant(let op):
                $0.wasmStringConstant = Fuzzilli_Protobuf_WasmStringConstant.with {
                    $0.value = op.value
                }
            case .wasmJSPrototypesConfigureAll(_):
                $0.wasmJsprototypesConfigureAll = Fuzzilli_Protobuf_WasmJSPrototypesConfigureAll()
            case .wasmTruncatef32Toi32(let op):
                $0.wasmTruncatef32Toi32 = Fuzzilli_Protobuf_WasmTruncatef32Toi32.with {
                    $0.isSigned = op.isSigned
                }
            case .wasmTruncatef64Toi32(let op):
                $0.wasmTruncatef64Toi32 = Fuzzilli_Protobuf_WasmTruncatef64Toi32.with {
                    $0.isSigned = op.isSigned
                }
            case .wasmExtendi32Toi64(let op):
                $0.wasmExtendi32Toi64 = Fuzzilli_Protobuf_WasmExtendi32Toi64.with {
                    $0.isSigned = op.isSigned
                }
            case .wasmTruncatef32Toi64(let op):
                $0.wasmTruncatef32Toi64 = Fuzzilli_Protobuf_WasmTruncatef32Toi64.with {
                    $0.isSigned = op.isSigned
                }
            case .wasmTruncatef64Toi64(let op):
                $0.wasmTruncatef64Toi64 = Fuzzilli_Protobuf_WasmTruncatef64Toi64.with {
                    $0.isSigned = op.isSigned
                }
            case .wasmConverti32Tof32(let op):
                $0.wasmConverti32Tof32 = Fuzzilli_Protobuf_WasmConverti32Tof32.with {
                    $0.isSigned = op.isSigned
                }
            case .wasmConverti64Tof32(let op):
                $0.wasmConverti64Tof32 = Fuzzilli_Protobuf_WasmConverti64Tof32.with {
                    $0.isSigned = op.isSigned
                }
            case .wasmDemotef64Tof32(_):
                $0.wasmDemotef64Tof32 = Fuzzilli_Protobuf_WasmDemotef64Tof32()
            case .wasmConverti32Tof64(let op):
                $0.wasmConverti32Tof64 = Fuzzilli_Protobuf_WasmConverti32Tof64.with {
                    $0.isSigned = op.isSigned
                }
            case .wasmConverti64Tof64(let op):
                $0.wasmConverti64Tof64 = Fuzzilli_Protobuf_WasmConverti64Tof64.with {
                    $0.isSigned = op.isSigned
                }
            case .wasmPromotef32Tof64(_):
                $0.wasmPromotef32Tof64 = Fuzzilli_Protobuf_WasmPromotef32Tof64()
            case .wasmReinterpretf32Asi32(_):
                $0.wasmReinterpretf32Asi32 = Fuzzilli_Protobuf_WasmReinterpretf32Asi32()
            case .wasmReinterpretf64Asi64(_):
                $0.wasmReinterpretf64Asi64 = Fuzzilli_Protobuf_WasmReinterpretf64Asi64()
            case .wasmReinterpreti32Asf32(_):
                $0.wasmReinterpreti32Asf32 = Fuzzilli_Protobuf_WasmReinterpreti32Asf32()
            case .wasmReinterpreti64Asf64(_):
                $0.wasmReinterpreti64Asf64 = Fuzzilli_Protobuf_WasmReinterpreti64Asf64()
            case .wasmSignExtend8Intoi32(_):
                $0.wasmSignExtend8Intoi32 = Fuzzilli_Protobuf_WasmSignExtend8Intoi32()
            case .wasmSignExtend16Intoi32(_):
                $0.wasmSignExtend16Intoi32 = Fuzzilli_Protobuf_WasmSignExtend16Intoi32()
            case .wasmSignExtend8Intoi64(_):
                $0.wasmSignExtend8Intoi64 = Fuzzilli_Protobuf_WasmSignExtend8Intoi64()
            case .wasmSignExtend16Intoi64(_):
                $0.wasmSignExtend16Intoi64 = Fuzzilli_Protobuf_WasmSignExtend16Intoi64()
            case .wasmSignExtend32Intoi64(_):
                $0.wasmSignExtend32Intoi64 = Fuzzilli_Protobuf_WasmSignExtend32Intoi64()
            case .wasmTruncateSatf32Toi32(let op):
                $0.wasmTruncateSatf32Toi32 = Fuzzilli_Protobuf_WasmTruncateSatf32Toi32.with {
                    $0.isSigned = op.isSigned
                }
            case .wasmTruncateSatf64Toi32(let op):
                $0.wasmTruncateSatf64Toi32 = Fuzzilli_Protobuf_WasmTruncateSatf64Toi32.with {
                    $0.isSigned = op.isSigned
                }
            case .wasmTruncateSatf32Toi64(let op):
                $0.wasmTruncateSatf32Toi64 = Fuzzilli_Protobuf_WasmTruncateSatf32Toi64.with {
                    $0.isSigned = op.isSigned
                }
            case .wasmTruncateSatf64Toi64(let op):
                $0.wasmTruncateSatf64Toi64 = Fuzzilli_Protobuf_WasmTruncateSatf64Toi64.with {
                    $0.isSigned = op.isSigned
                }

            case .wasmReassign(_):
                $0.wasmReassign = Fuzzilli_Protobuf_WasmReassign()
            case .wasmDefineGlobal(let op):
                $0.wasmDefineGlobal = Fuzzilli_Protobuf_WasmDefineGlobal.with {
                    $0.wasmGlobal.isMutable = op.isMutable
                    $0.wasmGlobal.wasmGlobal = convertWasmGlobal(wasmGlobal: op.wasmGlobal)
                }
            case .wasmDefineTable(let op):
                $0.wasmDefineTable = Fuzzilli_Protobuf_WasmDefineTable.with {
                    $0.elementType = ILTypeToWasmTypeEnum(op.elementType)
                    $0.minSize = Int64(op.limits.min)
                    if let maxSize = op.limits.max {
                        $0.maxSize = Int64(maxSize)
                    }
                    $0.isTable64 = op.isTable64
                }
            case .wasmDefineElementSegment(let op):
                $0.wasmDefineElementSegment = Fuzzilli_Protobuf_WasmDefineElementSegment.with {
                    $0.size = op.size
                    $0.elementType = ILTypeToWasmTypeEnum(op.elementType)
                }
            case .wasmDropElementSegment(_):
                $0.wasmDropElementSegment = Fuzzilli_Protobuf_WasmDropElementSegment()
            case .wasmTableCopy(_):
                $0.wasmTableCopy = Fuzzilli_Protobuf_WasmTableCopy()
            case .wasmTableFill(_):
                $0.wasmTableFill = Fuzzilli_Protobuf_WasmTableFill()
            case .wasmTableInit(_):
                $0.wasmTableInit = Fuzzilli_Protobuf_WasmTableInit()
            case .wasmDefineMemory(let op):
                assert(op.wasmMemory.isWasmMemoryType)
                let mem = op.wasmMemory.wasmMemoryType!
                $0.wasmDefineMemory = Fuzzilli_Protobuf_WasmDefineMemory.with {
                    $0.wasmMemory.minPages = Int64(mem.limits.min)
                    if let maxPages = mem.limits.max {
                        $0.wasmMemory.maxPages = Int64(maxPages)
                    }
                    $0.wasmMemory.isShared = mem.isShared
                    $0.wasmMemory.isMemory64 = mem.isMemory64
                }

            case .wasmDefineDataSegment(let op):
                $0.wasmDefineDataSegment = Fuzzilli_Protobuf_WasmDefineDataSegment.with {
                    $0.segment = Data(op.segment)
                }
            case .wasmLoadGlobal(_):
                $0.wasmLoadGlobal = Fuzzilli_Protobuf_WasmLoadGlobal()
            case .wasmStoreGlobal(_):
                $0.wasmStoreGlobal = Fuzzilli_Protobuf_WasmStoreGlobal()
            case .wasmTableGet(let op):
                $0.wasmTableGet = Fuzzilli_Protobuf_WasmTableGet.with {
                    $0.elementType = ILTypeToWasmTypeEnum(op.elementType)
                }
            case .wasmTableSet(_):
                $0.wasmTableSet = Fuzzilli_Protobuf_WasmTableSet()
            case .wasmCallIndirect(let op):
                $0.wasmCallIndirect = Fuzzilli_Protobuf_WasmCallIndirect.with {
                    $0.parameterCount = Int32(op.parameterCount)
                    $0.outputCount = Int32(op.numOutputs)
                }
            case .wasmCallDirect(let op):
                $0.wasmCallDirect = Fuzzilli_Protobuf_WasmCallDirect.with {
                    $0.parameterCount = Int32(op.parameterCount)
                    $0.outputCount = Int32(op.numOutputs)
                }
            case .wasmCallRef(let op):
                $0.wasmCallRef = Fuzzilli_Protobuf_WasmCallRef.with {
                    $0.parameterCount = Int32(op.parameterCount)
                    $0.outputCount = Int32(op.numOutputs)
                }
            case .wasmReturnCallRef(let op):
                $0.wasmReturnCallRef = Fuzzilli_Protobuf_WasmReturnCallRef.with {
                    $0.parameterCount = Int32(op.parameterCount)
                }
            case .wasmReturnCallDirect(let op):
                $0.wasmReturnCallDirect = Fuzzilli_Protobuf_WasmReturnCallDirect.with {
                    $0.parameterCount = Int32(op.parameterCount)
                }
            case .wasmReturnCallIndirect(let op):
                $0.wasmReturnCallIndirect = Fuzzilli_Protobuf_WasmReturnCallIndirect.with {
                    $0.parameterCount = Int32(op.parameterCount)
                }
            case .wasmMemoryLoad(let op):
                $0.wasmMemoryLoad = Fuzzilli_Protobuf_WasmMemoryLoad.with {
                    $0.loadType = convertWasmMemoryLoadType(op.loadType)
                    $0.staticOffset = op.staticOffset
                }
            case .wasmMemoryStore(let op):
                $0.wasmMemoryStore = Fuzzilli_Protobuf_WasmMemoryStore.with {
                    $0.storeType = convertWasmMemoryStoreType(op.storeType)
                    $0.staticOffset = op.staticOffset
                }
            case .wasmAtomicLoad(let op):
                $0.wasmAtomicLoad = Fuzzilli_Protobuf_WasmAtomicLoad.with {
                    $0.loadType = convertEnum(op.loadType, WasmAtomicLoadType.allCases)
                    $0.offset = op.offset
                    $0.ordering = convertEnum(op.ordering, WasmMemoryOrdering.allCases)
                }
            case .wasmAtomicStore(let op):
                $0.wasmAtomicStore = Fuzzilli_Protobuf_WasmAtomicStore.with {
                    $0.storeType = convertEnum(op.storeType, WasmAtomicStoreType.allCases)
                    $0.offset = op.offset
                    $0.ordering = convertEnum(op.ordering, WasmMemoryOrdering.allCases)
                }
            case .wasmAtomicRMW(let op):
                $0.wasmAtomicRmw = Fuzzilli_Protobuf_WasmAtomicRMW.with {
                    $0.op = convertEnum(op.op, WasmAtomicRMWType.allCases)
                    $0.offset = op.offset
                    $0.ordering = convertEnum(op.ordering, WasmMemoryOrdering.allCases)
                }
            case .wasmAtomicCmpxchg(let op):
                $0.wasmAtomicCmpxchg = Fuzzilli_Protobuf_WasmAtomicCmpxchg.with {
                    $0.op = convertEnum(op.op, WasmAtomicCmpxchgType.allCases)
                    $0.offset = op.offset
                    $0.ordering = convertEnum(op.ordering, WasmMemoryOrdering.allCases)
                }
            case .wasmMemorySize(_):
                $0.wasmMemorySize = Fuzzilli_Protobuf_WasmMemorySize()
            case .wasmMemoryGrow(_):
                $0.wasmMemoryGrow = Fuzzilli_Protobuf_WasmMemoryGrow()
            case .wasmTableSize(_):
                $0.wasmTableSize = Fuzzilli_Protobuf_WasmTableSize()
            case .wasmTableGrow(_):
                $0.wasmTableGrow = Fuzzilli_Protobuf_WasmTableGrow()
            case .wasmMemoryCopy(_):
                $0.wasmMemoryCopy = Fuzzilli_Protobuf_WasmMemoryCopy()
            case .wasmMemoryFill(_):
                $0.wasmMemoryFill = Fuzzilli_Protobuf_WasmMemoryFill()
            case .wasmMemoryInit(_):
                $0.wasmMemoryInit = Fuzzilli_Protobuf_WasmMemoryInit()
            case .wasmDropDataSegment(_):
                $0.wasmDropDataSegment = Fuzzilli_Protobuf_WasmDropDataSegment()
            case .beginWasmFunction(let op):
                $0.beginWasmFunction = Fuzzilli_Protobuf_BeginWasmFunction.with {
                    $0.parameterCount = Int32(op.parameterCount)
                }
            case .endWasmFunction(let op):
                $0.endWasmFunction = Fuzzilli_Protobuf_EndWasmFunction.with {
                    $0.outputCount = Int32(op.outputCount)
                }
            case .wasmBeginBlock(let op):
                $0.wasmBeginBlock = Fuzzilli_Protobuf_WasmBeginBlock.with {
                    $0.parameterCount = Int32(op.parameterCount)
                }
            case .wasmEndBlock(let op):
                $0.wasmEndBlock = Fuzzilli_Protobuf_WasmEndBlock.with {
                    $0.outputCount = Int32(op.numOutputs)
                }
            case .wasmBeginLoop(let op):
                $0.wasmBeginLoop = Fuzzilli_Protobuf_WasmBeginLoop.with {
                    $0.parameterCount = Int32(op.parameterCount)
                }
            case .wasmEndLoop(let op):
                $0.wasmEndLoop = Fuzzilli_Protobuf_WasmEndLoop.with {
                    $0.outputCount = Int32(op.numOutputs)
                }
            case .wasmBeginTryTable(let op):
                $0.wasmBeginTryTable = Fuzzilli_Protobuf_WasmBeginTryTable.with {
                    $0.parameterCount = Int32(op.parameterCount)
                    $0.catches = op.catches.map(convertWasmCatch)
                }
            case .wasmEndTryTable(let op):
                $0.wasmEndTryTable = Fuzzilli_Protobuf_WasmEndTryTable.with {
                    $0.outputCount = Int32(op.numOutputs)
                }
            case .wasmBeginTry(let op):
                $0.wasmBeginTry = Fuzzilli_Protobuf_WasmBeginTry.with {
                    $0.parameterCount = Int32(op.numInputs - 1)
                }
            case .wasmBeginCatchAll(let op):
                $0.wasmBeginCatchAll = Fuzzilli_Protobuf_WasmBeginCatchAll.with {
                    $0.blockOutputCount = Int32(op.numInputs - 1)
                }
            case .wasmBeginCatch(let op):
                $0.wasmBeginCatch = Fuzzilli_Protobuf_WasmBeginCatch.with {
                    $0.blockOutputCount = Int32(op.blockOutputCount)
                    $0.labelParameterCount = Int32(op.labelParameterCount)
                }
            case .wasmEndTry(let op):
                $0.wasmEndTry = Fuzzilli_Protobuf_WasmEndTry.with {
                    $0.blockOutputCount = Int32(op.numOutputs)
                }
            case .wasmBeginTryDelegate(let op):
                $0.wasmBeginTryDelegate = Fuzzilli_Protobuf_WasmBeginTryDelegate.with {
                    $0.parameterCount = Int32(op.numInputs - 1)
                }
            case .wasmEndTryDelegate(let op):
                $0.wasmEndTryDelegate = Fuzzilli_Protobuf_WasmEndTryDelegate.with {
                    $0.outputCount = Int32(op.numOutputs)
                }
            case .wasmThrow(_):
                $0.wasmThrow = Fuzzilli_Protobuf_WasmThrow()
            case .wasmThrowRef(_):
                $0.wasmThrowRef = Fuzzilli_Protobuf_WasmThrowRef()
            case .wasmRethrow(_):
                $0.wasmRethrow = Fuzzilli_Protobuf_WasmRethrow()
            case .wasmDefineTag(_):
                $0.wasmDefineTag = Fuzzilli_Protobuf_WasmDefineTag()
            case .wasmBranch(_):
                $0.wasmBranch = Fuzzilli_Protobuf_WasmBranch()
            case .wasmBranchIf(let op):
                $0.wasmBranchIf = Fuzzilli_Protobuf_WasmBranchIf.with {
                    $0.hint = convertEnum(op.hint, WasmBranchHint.allCases)
                }
            case .wasmBranchTable(let op):
                $0.wasmBranchTable = Fuzzilli_Protobuf_WasmBranchTable.with {
                    $0.valueCount = UInt32(op.valueCount)
                }
            case .wasmBranchOnNull(_):
                $0.wasmBranchOnNull = Fuzzilli_Protobuf_WasmBranchOnNull()
            case .wasmBranchOnCast(let op):
                $0.wasmBranchOnCast = Fuzzilli_Protobuf_WasmBranchOnCast.with {
                    $0.type = ILTypeToWasmTypeEnum(op.targetType)
                }
            case .wasmBranchOnCastDescEq(let op):
                $0.wasmBranchOnCastDescEq = Fuzzilli_Protobuf_WasmBranchOnCastDescEq.with {
                    $0.type = ILTypeToWasmTypeEnum(op.targetType)
                }
            case .wasmBranchOnCastDescEqFail(let op):
                $0.wasmBranchOnCastDescEqFail = Fuzzilli_Protobuf_WasmBranchOnCastDescEqFail.with {
                    $0.type = ILTypeToWasmTypeEnum(op.targetType)
                }
            case .wasmBranchOnCastFail(let op):
                $0.wasmBranchOnCastFail = Fuzzilli_Protobuf_WasmBranchOnCastFail.with {
                    $0.type = ILTypeToWasmTypeEnum(op.targetType)
                }
            case .wasmBranchOnNonNull(_):
                $0.wasmBranchOnNonNull = Fuzzilli_Protobuf_WasmBranchOnNonNull()
            case .wasmBeginIf(let op):
                $0.wasmBeginIf = Fuzzilli_Protobuf_WasmBeginIf.with {
                    $0.parameterCount = Int32(op.parameterCount)
                    $0.inverted = op.inverted
                    $0.hint = convertEnum(op.hint, WasmBranchHint.allCases)
                }
            case .wasmBeginElse(let op):
                $0.wasmBeginElse = Fuzzilli_Protobuf_WasmBeginElse.with {
                    $0.parameterCount = Int32(op.parameterCount)
                    $0.outputCount = Int32(op.outputCount)
                }
            case .wasmEndIf(let op):
                $0.wasmEndIf = Fuzzilli_Protobuf_WasmEndIf.with {
                    $0.outputCount = Int32(op.outputCount)
                }
            case .wasmNop(_):
                fatalError("Should never be serialized")
            case .wasmUnreachable(_):
                $0.wasmUnreachable = Fuzzilli_Protobuf_WasmUnreachable()
            case .wasmSelect(_):
                $0.wasmSelect = Fuzzilli_Protobuf_WasmSelect()
            case .constSimd128(let op):
                $0.constSimd128 = Fuzzilli_Protobuf_ConstSimd128.with {
                    $0.value = op.value.map { UInt32($0) }
                }
            case .wasmSimdShuffle(let op):
                $0.wasmSimdShuffle = Fuzzilli_Protobuf_WasmSimdShuffle.with {
                    $0.value = op.value.map { UInt32($0) }
                }
            case .wasmSimd128IntegerUnOp(let op):
                $0.wasmSimd128IntegerUnOp = Fuzzilli_Protobuf_WasmSimd128IntegerUnOp.with {
                    $0.shape = UInt32(op.shape.rawValue)
                    $0.unaryOperator = Int32(op.unOpKind.rawValue)
                }
            case .wasmSimd128IntegerBinOp(let op):
                $0.wasmSimd128IntegerBinOp = Fuzzilli_Protobuf_WasmSimd128IntegerBinOp.with {
                    $0.shape = UInt32(op.shape.rawValue)
                    $0.binaryOperator = Int32(op.binOpKind.rawValue)
                }
            case .wasmSimd128IntegerTernaryOp(let op):
                $0.wasmSimd128IntegerTernaryOp = Fuzzilli_Protobuf_WasmSimd128IntegerTernaryOp.with
                {
                    $0.shape = UInt32(op.shape.rawValue)
                    $0.opcode = Int32(op.ternaryOpKind.rawValue)
                }
            case .wasmSimd128FloatUnOp(let op):
                $0.wasmSimd128FloatUnOp = Fuzzilli_Protobuf_WasmSimd128FloatUnOp.with {
                    $0.shape = UInt32(op.shape.rawValue)
                    $0.unaryOperator = Int32(op.unOpKind.rawValue)
                }
            case .wasmSimd128FloatBinOp(let op):
                $0.wasmSimd128FloatBinOp = Fuzzilli_Protobuf_WasmSimd128FloatBinOp.with {
                    $0.shape = UInt32(op.shape.rawValue)
                    $0.binaryOperator = Int32(op.binOpKind.rawValue)
                }
            case .wasmSimd128FloatTernaryOp(let op):
                $0.wasmSimd128FloatTernaryOp = Fuzzilli_Protobuf_WasmSimd128FloatTernaryOp.with {
                    $0.shape = UInt32(op.shape.rawValue)
                    $0.opcode = Int32(op.ternaryOpKind.rawValue)
                }
            case .wasmSimd128Compare(let op):
                $0.wasmSimd128Compare = Fuzzilli_Protobuf_WasmSimd128Compare.with {
                    $0.shape = UInt32(op.shape.rawValue)
                    $0.compareOperator = UInt32(op.compareOpKind.toInt())
                }
            case .wasmSimdSplat(let op):
                $0.wasmSimdSplat = Fuzzilli_Protobuf_WasmSimdSplat.with {
                    $0.kind = convertEnum(op.kind, WasmSimdSplat.Kind.allCases)
                }
            case .wasmSimdExtractLane(let op):
                $0.wasmSimdExtractLane = Fuzzilli_Protobuf_WasmSimdExtractLane.with {
                    $0.kind = convertEnum(op.kind, WasmSimdExtractLane.Kind.allCases)
                    $0.lane = UInt32(op.lane)
                }
            case .wasmSimdReplaceLane(let op):
                $0.wasmSimdReplaceLane = Fuzzilli_Protobuf_WasmSimdReplaceLane.with {
                    $0.kind = convertEnum(op.kind, WasmSimdReplaceLane.Kind.allCases)
                    $0.lane = UInt32(op.lane)
                }
            case .wasmSimdLoad(let op):
                $0.wasmSimdLoad = Fuzzilli_Protobuf_WasmSimdLoad.with {
                    $0.kind = convertEnum(op.kind, WasmSimdLoad.Kind.allCases)
                    $0.staticOffset = op.staticOffset
                }
            case .wasmSimdLoadLane(let op):
                $0.wasmSimdLoadLane = Fuzzilli_Protobuf_WasmSimdLoadLane.with {
                    $0.kind = convertEnum(op.kind, WasmSimdLoadLane.Kind.allCases)
                    $0.staticOffset = op.staticOffset
                    $0.lane = UInt32(op.lane)
                }
            case .wasmSimdStoreLane(let op):
                $0.wasmSimdStoreLane = Fuzzilli_Protobuf_WasmSimdStoreLane.with {
                    $0.kind = convertEnum(op.kind, WasmSimdStoreLane.Kind.allCases)
                    $0.staticOffset = op.staticOffset
                    $0.lane = UInt32(op.lane)
                }
            case .wasmBeginTypeGroup(_):
                $0.wasmBeginTypeGroup = Fuzzilli_Protobuf_WasmBeginTypeGroup()
            case .wasmEndTypeGroup(_):
                $0.wasmEndTypeGroup = Fuzzilli_Protobuf_WasmEndTypeGroup()
            case .wasmDefineAdHocSignatureType(let op):
                $0.wasmDefineAdHocSignatureType =
                    Fuzzilli_Protobuf_WasmDefineAdHocSignatureType.with {
                        $0.parameterTypes = op.signature.parameterTypes.map(ILTypeToWasmTypeEnum)
                        $0.outputTypes = op.signature.outputTypes.map(ILTypeToWasmTypeEnum)
                    }
            case .wasmDefineAdHocModuleSignatureType(let op):
                $0.wasmDefineAdHocModuleSignatureType =
                    Fuzzilli_Protobuf_WasmDefineAdHocModuleSignatureType.with {
                        $0.parameterTypes = op.signature.parameterTypes.map(ILTypeToWasmTypeEnum)
                        $0.outputTypes = op.signature.outputTypes.map(ILTypeToWasmTypeEnum)
                    }
            case .wasmDefineSignatureType(let op):
                $0.wasmDefineSignatureType = Fuzzilli_Protobuf_WasmDefineSignatureType.with {
                    $0.parameterTypes = op.signature.parameterTypes.map(ILTypeToWasmTypeEnum)
                    $0.outputTypes = op.signature.outputTypes.map(ILTypeToWasmTypeEnum)
                    $0.hasSuperType_p = op.hasSuperType
                    $0.isFinal = op.isFinal
                }
            case .wasmDefineArrayType(let op):
                $0.wasmDefineArrayType = Fuzzilli_Protobuf_WasmDefineArrayType.with {
                    $0.elementType = ILTypeToWasmTypeEnum(op.elementType)
                    $0.mutability = op.mutability
                    $0.hasSuperType_p = op.hasSuperType
                    $0.isFinal = op.isFinal
                }
            case .wasmDefineStructType(let op):
                $0.wasmDefineStructType =
                    Fuzzilli_Protobuf_WasmDefineStructType.with {
                        $0.fields = op.fields.map { field in
                            return Fuzzilli_Protobuf_WasmStructField.with {
                                $0.type = ILTypeToWasmTypeEnum(field.type)
                                $0.mutability = field.mutability
                            }
                        }
                        $0.hasSuperType_p = op.hasSuperType
                        $0.isFinal = op.isFinal
                        $0.hasDescribes_p = op.hasDescribes
                    }
            case .wasmDefineForwardOrSelfReference(_):
                $0.wasmDefineForwardOrSelfReference =
                    Fuzzilli_Protobuf_WasmDefineForwardOrSelfReference()
            case .wasmResolveForwardReference(_):
                $0.wasmResolveForwardReference = Fuzzilli_Protobuf_WasmResolveForwardReference()
            case .wasmArrayNew(_):
                $0.wasmArrayNew = Fuzzilli_Protobuf_WasmArrayNew()
            case .wasmArrayNewFixed(_):
                $0.wasmArrayNewFixed = Fuzzilli_Protobuf_WasmArrayNewFixed()
            case .wasmArrayNewDefault(_):
                $0.wasmArrayNewDefault = Fuzzilli_Protobuf_WasmArrayNewDefault()
            case .wasmArrayNewData(_):
                $0.wasmArrayNewData = Fuzzilli_Protobuf_WasmArrayNewData()
            case .wasmArrayNewElem(_):
                $0.wasmArrayNewElem = Fuzzilli_Protobuf_WasmArrayNewElem()
            case .wasmArrayLen(_):
                $0.wasmArrayLen = Fuzzilli_Protobuf_WasmArrayLen()
            case .wasmArrayGet(let op):
                $0.wasmArrayGet = Fuzzilli_Protobuf_WasmArrayGet.with {
                    $0.isSigned = op.isSigned
                }
            case .wasmArraySet(_):
                $0.wasmArraySet = Fuzzilli_Protobuf_WasmArraySet()
            case .wasmArrayInitData(_):
                $0.wasmArrayInitData = Fuzzilli_Protobuf_WasmArrayInitData()
            case .wasmArrayInitElem(_):
                $0.wasmArrayInitElem = Fuzzilli_Protobuf_WasmArrayInitElem()
            case .wasmStructNewDefault(_):
                $0.wasmStructNewDefault = Fuzzilli_Protobuf_WasmStructNewDefault()
            case .wasmStructNew(_):
                $0.wasmStructNew = Fuzzilli_Protobuf_WasmStructNew()
            case .wasmStructNewDefaultDesc(_):
                $0.wasmStructNewDefaultDesc = Fuzzilli_Protobuf_WasmStructNewDefaultDesc()
            case .wasmStructNewDesc(_):
                $0.wasmStructNewDesc = Fuzzilli_Protobuf_WasmStructNewDesc()
            case .wasmRefGetDesc(_):
                $0.wasmRefGetDesc = Fuzzilli_Protobuf_WasmRefGetDesc()
            case .wasmStructGet(let op):
                $0.wasmStructGet = Fuzzilli_Protobuf_WasmStructGet.with {
                    $0.fieldIndex = Int32(op.fieldIndex)
                    $0.isSigned = op.isSigned
                }
            case .wasmStructSet(let op):
                $0.wasmStructSet = Fuzzilli_Protobuf_WasmStructSet.with {
                    $0.fieldIndex = Int32(op.fieldIndex)
                }
            case .wasmRefNull(let op):
                $0.wasmRefNull = Fuzzilli_Protobuf_WasmRefNull.with {
                    if op.type != nil {
                        $0.type = ILTypeToWasmTypeEnum(op.type!)
                    }
                }
            case .wasmRefIsNull(_):
                $0.wasmRefIsNull = Fuzzilli_Protobuf_WasmRefIsNull()
            case .wasmRefAsNonNull(_):
                $0.wasmRefAsNonNull = Fuzzilli_Protobuf_WasmRefAsNonNull()
            case .wasmRefFunc(_):
                $0.wasmRefFunc = Fuzzilli_Protobuf_WasmRefFunc()
            case .wasmRefEq(_):
                $0.wasmRefEq = Fuzzilli_Protobuf_WasmRefEq()
            case .wasmRefTest(let op):
                $0.wasmRefTest = Fuzzilli_Protobuf_WasmRefTest.with {
                    $0.type = ILTypeToWasmTypeEnum(op.type)
                }
            case .wasmRefCast(let op):
                $0.wasmRefCast = Fuzzilli_Protobuf_WasmRefCast.with {
                    $0.type = ILTypeToWasmTypeEnum(op.type)
                }
            case .wasmRefCastDescEq(let op):
                $0.wasmRefCastDescEq = Fuzzilli_Protobuf_WasmRefCastDescEq.with {
                    $0.type = ILTypeToWasmTypeEnum(op.type)
                }
            case .wasmRefI31(let op):
                $0.wasmRefI31 = Fuzzilli_Protobuf_WasmRefI31.with {
                    $0.isShared = op.isShared
                }
            case .wasmI31Get(let op):
                $0.wasmI31Get = Fuzzilli_Protobuf_WasmI31Get.with {
                    $0.isSigned = op.isSigned
                }
            case .wasmAnyConvertExtern(_):
                $0.wasmAnyConvertExtern = Fuzzilli_Protobuf_WasmAnyConvertExtern()
            case .wasmExternConvertAny(_):
                $0.wasmExternConvertAny = Fuzzilli_Protobuf_WasmExternConvertAny()
            case .rawWasmModule(let op):
                $0.rawWasmModule = Fuzzilli_Protobuf_RawWasmModule.with {
                    $0.bytes = Data(op.bytes)
                    $0.metadata = Fuzzilli_Protobuf_WasmModuleMetadata.with { meta in
                        meta.functions = op.metadata.functions.map { f in
                            Fuzzilli_Protobuf_WasmFunctionExport.with {
                                $0.name = f.name
                                $0.signature = Fuzzilli_Protobuf_JSSignature.with { sig in
                                    sig.parameterTypes = f.signature.parameters.map { param in
                                        switch param {
                                        case .plain(let t), .opt(let t):
                                            return ILTypeToJSTypeEnum(t)
                                        case .rest(_):
                                            fatalError(
                                                "Rest parameters are not expected in Wasm exports")
                                        case .either(_, _):
                                            fatalError(
                                                "Either parameters are not expected in Wasm exports"
                                            )
                                        }
                                    }
                                    sig.returnType = ILTypeToJSTypeEnum(f.signature.outputType)
                                }
                            }
                        }
                        meta.globals = op.metadata.globals
                        meta.tables = op.metadata.tables
                        meta.tags = op.metadata.tags
                        meta.memories = op.metadata.memories
                    }
                }
            }
        }

        opCache?.add(op)
        return result
    }

    func asProtobuf() -> ProtobufType {
        return asProtobuf(with: nil)
    }

    init(from proto: ProtobufType, with opCache: OperationCache?) throws {
        guard
            proto.inouts.allSatisfy({
                let num = Int(clamping: $0)
                return Variable.isValidVariableNumber(num) && num < Code.maxNumberOfVariables
            })
        else {
            throw FuzzilliError.instructionDecodingError("invalid variables in instruction")
        }
        let inouts = proto.inouts.map({ Variable(number: Int($0)) })

        // Helper function to convert between the Swift and Protobuf enums.
        func convertEnum<S: Equatable, P: RawRepresentable>(_ p: P, _ allValues: [S]) throws -> S
        where P.RawValue == Int {
            guard allValues.indices.contains(p.rawValue) else {
                throw FuzzilliError.instructionDecodingError(
                    "invalid enum value \(p.rawValue) for type \(S.self)")
            }
            return allValues[p.rawValue]
        }

        func convertParameters(_ parameters: Fuzzilli_Protobuf_Parameters) throws -> Parameters {
            var destructuringParameters = [Int: DestructuringPattern]()
            for (idx, pattern) in parameters.destructuringParameters {
                destructuringParameters[Int(idx)] = try decodeDestructuringPattern(
                    from: pattern, mode: .parameter)
            }
            return Parameters(
                count: Int(parameters.count), hasRestParameter: parameters.hasRest_p,
                defaultParameterIndices: parameters.defaultParameterIndices.map(Int.init),
                destructuringParameters: destructuringParameters)
        }

        // Converts to the Wasm world global type
        func WasmTypeEnumToILType(_ wasmType: Fuzzilli_Protobuf_WasmILType) -> ILType {
            switch wasmType.type {
            case .valueType(_):
                switch wasmType.valueType {
                case .f32:
                    return .wasmf32
                case .f64:
                    return .wasmf64
                case .i32:
                    return .wasmi32
                case .i64:
                    return .wasmi64
                case .packedI8:
                    return .wasmPackedI8
                case .packedI16:
                    return .wasmPackedI16
                case .simd128:
                    return .wasmSimd128
                case .functiondef:
                    return .wasmFunctionDef()
                case .nothing:
                    return .nothing
                case .UNRECOGNIZED(let value):
                    fatalError("Unrecognized wasm value type \(value)")
                }
            case .refType(_):
                if wasmType.refType.kind == .index || wasmType.refType.kind == .indexExact {
                    return .wasmRef(
                        .Index(isExact: wasmType.refType.kind == .indexExact),
                        nullability: wasmType.refType.nullability
                    )
                }
                let heapType: WasmAbstractHeapType =
                    switch wasmType.refType.kind {
                    case .externref:
                        .WasmExtern
                    case .jsstringref:
                        .WasmJSString
                    case .funcref:
                        .WasmFunc
                    case .exnref:
                        .WasmExn
                    case .i31Ref:
                        .WasmI31
                    case .anyref:
                        .WasmAny
                    case .eqref:
                        .WasmEq
                    case .structref:
                        .WasmStruct
                    case .arrayref:
                        .WasmArray
                    case .noneref:
                        .WasmNone
                    case .noexternref:
                        .WasmNoExtern
                    case .nofuncref:
                        .WasmNoFunc
                    case .noexnref:
                        .WasmNoExn
                    case .index, .indexExact:
                        fatalError("Unexpected index type.")
                    case .UNRECOGNIZED(let value):
                        fatalError("Unrecognized wasm reference type \(value)")
                    }
                return .wasmRef(heapType, nullability: wasmType.refType.nullability)
            case .none:
                fatalError("Absent wasm type")
            }
        }

        func convertProtoWasmMemoryLoadType(_ loadType: Fuzzilli_Protobuf_WasmMemoryLoadType)
            -> WasmMemoryLoadType
        {
            switch loadType {
            case .i32Loadmem:
                return .I32LoadMem
            case .i64Loadmem:
                return .I64LoadMem
            case .f32Loadmem:
                return .F32LoadMem
            case .f64Loadmem:
                return .F64LoadMem
            case .i32Loadmem8S:
                return .I32LoadMem8S
            case .i32Loadmem8U:
                return .I32LoadMem8U
            case .i32Loadmem16S:
                return .I32LoadMem16S
            case .i32Loadmem16U:
                return .I32LoadMem16U
            case .i64Loadmem8S:
                return .I64LoadMem8S
            case .i64Loadmem8U:
                return .I64LoadMem8U
            case .i64Loadmem16S:
                return .I64LoadMem16S
            case .i64Loadmem16U:
                return .I64LoadMem16U
            case .i64Loadmem32S:
                return .I64LoadMem32S
            case .i64Loadmem32U:
                return .I64LoadMem32U
            default:
                fatalError("Wrong WasmMemoryLoadType")
            }
        }

        func convertProtoWasmMemoryStoreType(_ loadType: Fuzzilli_Protobuf_WasmMemoryStoreType)
            -> WasmMemoryStoreType
        {
            switch loadType {
            case .i32Storemem:
                return .I32StoreMem
            case .i64Storemem:
                return .I64StoreMem
            case .f32Storemem:
                return .F32StoreMem
            case .f64Storemem:
                return .F64StoreMem
            case .i32Storemem8:
                return .I32StoreMem8
            case .i32Storemem16:
                return .I32StoreMem16
            case .i64Storemem8:
                return .I64StoreMem8
            case .i64Storemem16:
                return .I64StoreMem16
            case .i64Storemem32:
                return .I64StoreMem32
            case .s128Storemem:
                return .S128StoreMem
            default:
                fatalError("Wrong WasmMemoryStoreType")
            }
        }

        func convertWasmGlobal(_ proto: Fuzzilli_Protobuf_WasmGlobal) -> WasmGlobal {
            switch proto.wasmGlobal {
            case .nullref(let val):
                switch val {
                case .externref:
                    return .externref
                case .exnref:
                    return .exnref
                case .i31Ref:
                    return .i31ref
                case .anyref:
                    return .anyref
                case .index:
                    return .indexRef
                case .indexExact:
                    return .indexExactRef
                default:
                    fatalError("Unrecognized global wasm reference type \(val)")
                }
            case .funcref(let val):
                return .refFunc(Int(val))
            case .valuei64(let val):
                return .wasmi64(val)
            case .valuei32(let val):
                return .wasmi32(val)
            case .valuef64(let val):
                return .wasmf64(val)
            case .valuef32(let val):
                return .wasmf32(val)
            case .imported(let ilType):
                return .imported(WasmTypeEnumToILType(ilType))
            case .none:
                fatalError("unreachable")
            }
        }

        func convertProtoWasmCatchKind(_ catchKind: Fuzzilli_Protobuf_WasmCatchKind)
            -> WasmBeginTryTable.CatchKind
        {
            switch catchKind {
            case .noRef:
                return .NoRef
            case .ref:
                return .Ref
            case .allNoRef:
                return .AllNoRef
            case .allRef:
                return .AllRef
            case .UNRECOGNIZED(let i):
                fatalError("Invalid WasmCatchKind \(i)")
            }
        }

        guard let operation = proto.operation else {
            throw FuzzilliError.instructionDecodingError("missing operation for instruction")
        }

        func WasmSignatureFromProto(_ signature: Fuzzilli_Protobuf_WasmSignature) -> WasmSignature {
            return WasmSignature(
                expects: signature.parameterTypes.map(WasmTypeEnumToILType),
                returns: signature.outputTypes.map(WasmTypeEnumToILType))
        }

        let op: Operation
        switch operation {
        case .opIdx(let idx):
            guard let cachedOp = opCache?.get(Int(idx)) else {
                throw FuzzilliError.instructionDecodingError(
                    "invalid operation index or no decoding context available")
            }
            op = cachedOp
        case .loadInteger(let p):
            let customName = p.customName.isEmpty ? nil : p.customName
            op = LoadInteger(value: p.value, customName: customName)
        case .loadBigInt(let p):
            op = LoadBigInt(value: p.value)
        case .loadFloat(let p):
            op = LoadFloat(value: p.value)
        case .loadString(let p):
            let customName = p.customName.isEmpty ? nil : p.customName
            op = LoadString(value: p.value, customName: customName)
        case .loadBoolean(let p):
            op = LoadBoolean(value: p.value)
        case .loadUndefined:
            op = LoadUndefined()
        case .loadNull:
            op = LoadNull()
        case .loadThis:
            op = LoadThis()
        case .loadArguments:
            op = LoadArguments()
        case .loadDisposableVariable:
            op = LoadDisposableVariable()
        case .loadAsyncDisposableVariable:
            op = LoadAsyncDisposableVariable()
        case .loadRegExp(let p):
            op = LoadRegExp(pattern: p.pattern, flags: RegExpFlags(rawValue: p.flags))
        case .beginObjectLiteral:
            op = BeginObjectLiteral()
        case .objectLiteralAddProperty(let p):
            op = ObjectLiteralAddProperty(propertyName: p.propertyName)
        case .objectLiteralAddElement(let p):
            op = ObjectLiteralAddElement(index: p.index)
        case .objectLiteralAddComputedProperty:
            op = ObjectLiteralAddComputedProperty()
        case .objectLiteralCopyProperties:
            op = ObjectLiteralCopyProperties()
        case .objectLiteralSetPrototype:
            op = ObjectLiteralSetPrototype()
        case .beginObjectLiteralMethod(let p):
            op = BeginObjectLiteralMethod(
                methodName: p.methodName, parameters: try convertParameters(p.parameters),
                isGenerator: p.isGenerator, isAsync: p.isAsync)
        case .endObjectLiteralMethod:
            op = EndObjectLiteralMethod()
        case .beginObjectLiteralComputedMethod(let p):
            op = BeginObjectLiteralComputedMethod(
                parameters: try convertParameters(p.parameters), isGenerator: p.isGenerator,
                isAsync: p.isAsync)
        case .endObjectLiteralComputedMethod:
            op = EndObjectLiteralComputedMethod()
        case .beginObjectLiteralGetter(let p):
            op = BeginObjectLiteralGetter(propertyName: p.propertyName)
        case .endObjectLiteralGetter:
            op = EndObjectLiteralGetter()
        case .beginObjectLiteralComputedGetter:
            op = BeginObjectLiteralComputedGetter()
        case .endObjectLiteralComputedGetter:
            op = EndObjectLiteralComputedGetter()
        case .beginObjectLiteralSetter(let p):
            op = BeginObjectLiteralSetter(propertyName: p.propertyName)
        case .endObjectLiteralSetter:
            op = EndObjectLiteralSetter()
        case .beginObjectLiteralComputedSetter:
            op = BeginObjectLiteralComputedSetter()
        case .endObjectLiteralComputedSetter:
            op = EndObjectLiteralComputedSetter()
        case .endObjectLiteral:
            op = EndObjectLiteral()
        case .beginClassDefinition(let p):
            op = BeginClassDefinition(
                hasSuperclass: p.hasSuperclass_p, isExpression: p.isExpression)
        case .beginClassConstructor(let p):
            op = BeginClassConstructor(parameters: try convertParameters(p.parameters))
        case .endClassConstructor:
            op = EndClassConstructor()
        case .classAddProperty(let p):
            op = ClassAddProperty(
                propertyName: p.propertyName, hasValue: p.hasValue_p, isStatic: p.isStatic)
        case .classAddElement(let p):
            op = ClassAddElement(index: p.index, hasValue: p.hasValue_p, isStatic: p.isStatic)
        case .classAddComputedProperty(let p):
            op = ClassAddComputedProperty(hasValue: p.hasValue_p, isStatic: p.isStatic)
        case .beginClassMethod(let p):
            op = BeginClassMethod(
                methodName: p.methodName, parameters: try convertParameters(p.parameters),
                isStatic: p.isStatic, isGenerator: p.isGenerator, isAsync: p.isAsync)
        case .endClassMethod:
            op = EndClassMethod()
        case .beginClassComputedMethod(let p):
            op = BeginClassComputedMethod(
                parameters: try convertParameters(p.parameters), isStatic: p.isStatic,
                isGenerator: p.isGenerator, isAsync: p.isAsync)
        case .endClassComputedMethod:
            op = EndClassComputedMethod()
        case .beginClassGetter(let p):
            op = BeginClassGetter(propertyName: p.propertyName, isStatic: p.isStatic)
        case .endClassGetter:
            op = EndClassGetter()
        case .beginClassComputedGetter(let p):
            op = BeginClassComputedGetter(isStatic: p.isStatic)
        case .endClassComputedGetter:
            op = EndClassComputedGetter()
        case .beginClassSetter(let p):
            op = BeginClassSetter(propertyName: p.propertyName, isStatic: p.isStatic)
        case .endClassSetter:
            op = EndClassSetter()
        case .beginClassComputedSetter(let p):
            op = BeginClassComputedSetter(isStatic: p.isStatic)
        case .endClassComputedSetter:
            op = EndClassComputedSetter()
        case .beginClassStaticInitializer:
            op = BeginClassStaticInitializer()
        case .endClassStaticInitializer:
            op = EndClassStaticInitializer()
        case .beginClassComputedPropertyKey(let p):
            op = BeginClassComputedPropertyKey(hasValue: p.hasValue_p, isStatic: p.isStatic)
        case .endClassComputedPropertyKey:
            op = EndClassComputedPropertyKey()
        case .classAddPrivateProperty(let p):
            op = ClassAddPrivateProperty(
                propertyName: p.propertyName, hasValue: p.hasValue_p, isStatic: p.isStatic)
        case .beginClassPrivateMethod(let p):
            op = BeginClassPrivateMethod(
                methodName: p.methodName, parameters: try convertParameters(p.parameters),
                isStatic: p.isStatic, isGenerator: p.isGenerator, isAsync: p.isAsync)
        case .endClassPrivateMethod:
            op = EndClassPrivateMethod()
        case .beginClassPrivateGetter(let p):
            op = BeginClassPrivateGetter(propertyName: p.propertyName, isStatic: p.isStatic)
        case .endClassPrivateGetter:
            op = EndClassPrivateGetter()
        case .beginClassPrivateSetter(let p):
            op = BeginClassPrivateSetter(propertyName: p.propertyName, isStatic: p.isStatic)
        case .endClassPrivateSetter:
            op = EndClassPrivateSetter()
        case .endClassDefinition:
            op = EndClassDefinition()
        case .createArray:
            op = CreateArray(numInitialValues: inouts.count - 1)
        case .createIntArray(let p):
            op = CreateIntArray(values: p.values)
        case .createFloatArray(let p):
            op = CreateFloatArray(values: p.values)
        case .createArrayWithSpread(let p):
            op = CreateArrayWithSpread(spreads: p.spreads)
        case .createTemplateString(let p):
            op = CreateTemplateString(parts: p.parts)
        case .getProperty(let p):
            op = GetProperty(
                propertyName: p.propertyName, isReceiverOptional: p.isReceiverOptional)
        case .setProperty(let p):
            op = SetProperty(propertyName: p.propertyName, isGuarded: p.isGuarded)
        case .updateProperty(let p):
            op = UpdateProperty(
                propertyName: p.propertyName,
                operator: try convertEnum(p.op, BinaryOperator.allCases),
                isGuarded: p.isGuarded)
        case .deleteProperty(let p):
            op = DeleteProperty(
                propertyName: p.propertyName, isReceiverOptional: p.isReceiverOptional)
        case .configureProperty(let p):
            var flags = PropertyFlags()
            if p.isWritable { flags.insert(.writable) }
            if p.isConfigurable { flags.insert(.configurable) }
            if p.isEnumerable { flags.insert(.enumerable) }
            op = ConfigureProperty(
                propertyName: p.propertyName, flags: flags,
                type: try convertEnum(p.type, PropertyType.allCases))
        case .getElement(let p):
            op = GetElement(index: p.index, isReceiverOptional: p.isReceiverOptional)
        case .setElement(let p):
            op = SetElement(index: p.index, isGuarded: p.isGuarded)
        case .updateElement(let p):
            op = UpdateElement(
                index: p.index,
                operator: try convertEnum(p.op, BinaryOperator.allCases),
                isGuarded: p.isGuarded)
        case .deleteElement(let p):
            op = DeleteElement(index: p.index, isReceiverOptional: p.isReceiverOptional)
        case .configureElement(let p):
            var flags = PropertyFlags()
            if p.isWritable { flags.insert(.writable) }
            if p.isConfigurable { flags.insert(.configurable) }
            if p.isEnumerable { flags.insert(.enumerable) }
            op = ConfigureElement(
                index: p.index, flags: flags, type: try convertEnum(p.type, PropertyType.allCases))
        case .getComputedProperty(let p):
            op = GetComputedProperty(isReceiverOptional: p.isReceiverOptional)
        case .setComputedProperty(let p):
            op = SetComputedProperty(isGuarded: p.isGuarded)
        case .updateComputedProperty(let p):
            op = UpdateComputedProperty(
                operator: try convertEnum(p.op, BinaryOperator.allCases),
                isGuarded: p.isGuarded)
        case .deleteComputedProperty(let p):
            op = DeleteComputedProperty(isReceiverOptional: p.isReceiverOptional)
        case .configureComputedProperty(let p):
            var flags = PropertyFlags()
            if p.isWritable { flags.insert(.writable) }
            if p.isConfigurable { flags.insert(.configurable) }
            if p.isEnumerable { flags.insert(.enumerable) }
            op = ConfigureComputedProperty(
                flags: flags, type: try convertEnum(p.type, PropertyType.allCases))
        case .typeOf:
            op = TypeOf()
        case .void:
            op = Void_()
        case .testInstanceOf:
            op = TestInstanceOf()
        case .testIn:
            op = TestIn()
        case .beginPlainFunction(let p):
            let parameters = try convertParameters(p.parameters)
            let functionName = p.name.isEmpty ? nil : p.name
            op = BeginPlainFunction(parameters: parameters, functionName: functionName)
        case .endPlainFunction:
            op = EndPlainFunction()
        case .beginWorkerFunction(let p):
            let parameters = try convertParameters(p.parameters)
            let functionName = p.name.isEmpty ? nil : p.name
            op = BeginWorkerFunction(parameters: parameters, functionName: functionName)
        case .endWorkerFunction:
            op = EndWorkerFunction()
        case .beginArrowFunction(let p):
            let parameters = try convertParameters(p.parameters)
            op = BeginArrowFunction(parameters: parameters)
        case .endArrowFunction:
            op = EndArrowFunction()
        case .beginGeneratorFunction(let p):
            let parameters = try convertParameters(p.parameters)
            let functionName = p.name.isEmpty ? nil : p.name
            op = BeginGeneratorFunction(parameters: parameters, functionName: functionName)
        case .endGeneratorFunction:
            op = EndGeneratorFunction()
        case .beginAsyncFunction(let p):
            let parameters = try convertParameters(p.parameters)
            let functionName = p.name.isEmpty ? nil : p.name
            op = BeginAsyncFunction(parameters: parameters, functionName: functionName)
        case .endAsyncFunction:
            op = EndAsyncFunction()
        case .beginAsyncArrowFunction(let p):
            let parameters = try convertParameters(p.parameters)
            op = BeginAsyncArrowFunction(parameters: parameters)
        case .endAsyncArrowFunction:
            op = EndAsyncArrowFunction()
        case .beginAsyncGeneratorFunction(let p):
            let parameters = try convertParameters(p.parameters)
            let functionName = p.name.isEmpty ? nil : p.name
            op = BeginAsyncGeneratorFunction(parameters: parameters, functionName: functionName)
        case .endAsyncGeneratorFunction:
            op = EndAsyncGeneratorFunction()
        case .beginConstructor(let p):
            let parameters = try convertParameters(p.parameters)
            op = BeginConstructor(parameters: parameters)
        case .endConstructor:
            op = EndConstructor()
        case .directive(let p):
            op = Directive(p.content)
        case .return:
            let hasReturnValue = inouts.count == 1
            op = Return(hasReturnValue: hasReturnValue)
        case .yield:
            let hasArgument = inouts.count == 2
            op = Yield(hasArgument: hasArgument)
        case .yieldEach:
            op = YieldEach()
        case .await:
            op = Await()
        case .callFunction(let p):
            op = CallFunction(
                numArguments: inouts.count - 2, isGuarded: p.isGuarded,
                isCallOptional: p.isCallOptional)
        case .callFunctionWithSpread(let p):
            op = CallFunctionWithSpread(
                numArguments: inouts.count - 2, spreads: p.spreads, isGuarded: p.isGuarded,
                isCallOptional: p.isCallOptional)
        case .construct(let p):
            op = Construct(numArguments: inouts.count - 2, isGuarded: p.isGuarded)
        case .constructWithSpread(let p):
            op = ConstructWithSpread(
                numArguments: inouts.count - 2, spreads: p.spreads, isGuarded: p.isGuarded)
        case .callMethod(let p):
            op = CallMethod(
                methodName: p.methodName, numArguments: inouts.count - 2, isGuarded: p.isGuarded,
                isReceiverOptional: p.isReceiverOptional, isCallOptional: p.isCallOptional)
        case .callMethodWithSpread(let p):
            op = CallMethodWithSpread(
                methodName: p.methodName, numArguments: inouts.count - 2, spreads: p.spreads,
                isGuarded: p.isGuarded, isReceiverOptional: p.isReceiverOptional,
                isCallOptional: p.isCallOptional)
        case .callComputedMethod(let p):
            op = CallComputedMethod(
                numArguments: inouts.count - 3, isGuarded: p.isGuarded,
                isReceiverOptional: p.isReceiverOptional, isCallOptional: p.isCallOptional)
        case .callComputedMethodWithSpread(let p):
            op = CallComputedMethodWithSpread(
                numArguments: inouts.count - 3, spreads: p.spreads, isGuarded: p.isGuarded,
                isReceiverOptional: p.isReceiverOptional, isCallOptional: p.isCallOptional)
        case .unaryOperation(let p):
            op = UnaryOperation(try convertEnum(p.op, UnaryOperator.allCases))
        case .binaryOperation(let p):
            op = BinaryOperation(try convertEnum(p.op, BinaryOperator.allCases))
        case .ternaryOperation:
            op = TernaryOperation()
        case .update(let p):
            op = Update(try convertEnum(p.op, BinaryOperator.allCases))
        case .dup:
            op = Dup()
        case .reassign:
            op = Reassign()

        case .compare(let p):
            op = Compare(try convertEnum(p.op, Comparator.allCases))
        case .createNamedVariable(let p):
            op = CreateNamedVariable(
                p.variableName,
                declarationMode: try convertEnum(
                    p.declarationMode, NamedVariableDeclarationMode.allCases))
        case .createNamedDisposableVariable(let p):
            op = CreateNamedDisposableVariable(p.variableName)
        case .createNamedAsyncDisposableVariable(let p):
            op = CreateNamedAsyncDisposableVariable(p.variableName)
        case .eval(let p):
            let numArguments = inouts.count - (p.hasOutput_p ? 1 : 0)
            op = Eval(p.code, numArguments: numArguments, hasOutput: p.hasOutput_p)
        case .callSuperConstructor:
            op = CallSuperConstructor(numArguments: inouts.count)
        case .callSuperMethod(let p):
            op = CallSuperMethod(
                methodName: p.methodName, numArguments: inouts.count - 1, isGuarded: p.isGuarded,
                isCallOptional: p.isCallOptional)
        case .getPrivateProperty(let p):
            op = GetPrivateProperty(
                propertyName: p.propertyName, isGuarded: p.isGuarded,
                isReceiverOptional: p.isReceiverOptional)
        case .setPrivateProperty(let p):
            op = SetPrivateProperty(propertyName: p.propertyName, isGuarded: p.isGuarded)
        case .updatePrivateProperty(let p):
            op = UpdatePrivateProperty(
                propertyName: p.propertyName,
                operator: try convertEnum(p.op, BinaryOperator.allCases),
                isGuarded: p.isGuarded)
        case .callPrivateMethod(let p):
            op = CallPrivateMethod(
                methodName: p.methodName, numArguments: inouts.count - 2, isGuarded: p.isGuarded,
                isReceiverOptional: p.isReceiverOptional, isCallOptional: p.isCallOptional)
        case .callPrivateMethodWithSpread(let p):
            op = CallPrivateMethodWithSpread(
                methodName: p.methodName, numArguments: inouts.count - 2, spreads: p.spreads,
                isGuarded: p.isGuarded, isReceiverOptional: p.isReceiverOptional,
                isCallOptional: p.isCallOptional)
        case .getSuperProperty(let p):
            op = GetSuperProperty(propertyName: p.propertyName)
        case .setSuperProperty(let p):
            op = SetSuperProperty(propertyName: p.propertyName)
        case .getComputedSuperProperty(_):
            op = GetComputedSuperProperty()
        case .setComputedSuperProperty(_):
            op = SetComputedSuperProperty()
        case .updateSuperProperty(let p):
            op = UpdateSuperProperty(
                propertyName: p.propertyName,
                operator: try convertEnum(p.op, BinaryOperator.allCases))
        case .explore(let p):
            op = Explore(id: p.id, numArguments: inouts.count - 1, rngSeed: UInt32(p.rngSeed))
        case .probe(let p):
            op = Probe(id: p.id)
        case .fixup(let p):
            op = Fixup(
                id: p.id, action: p.action, originalOperation: p.originalOperation,
                numArguments: inouts.count - (p.hasOutput_p ? 1 : 0), hasOutput: p.hasOutput_p)
        case .beginWith:
            op = BeginWith()
        case .endWith:
            op = EndWith()
        case .beginIf(let p):
            op = BeginIf(inverted: p.inverted)
        case .beginElse:
            op = BeginElse()
        case .endIf:
            op = EndIf()
        case .beginSwitch:
            op = BeginSwitch()
        case .beginSwitchCase:
            op = BeginSwitchCase()
        case .beginSwitchDefaultCase:
            op = BeginSwitchDefaultCase()
        case .switchBreak:
            op = SwitchBreak()
        case .endSwitchCase(let p):
            op = EndSwitchCase(fallsThrough: p.fallsThrough)
        case .endSwitch:
            op = EndSwitch()
        case .beginWhileLoopHeader:
            op = BeginWhileLoopHeader()
        case .beginWhileLoopBody:
            op = BeginWhileLoopBody()
        case .endWhileLoop:
            op = EndWhileLoop()
        case .beginDoWhileLoopBody:
            op = BeginDoWhileLoopBody()
        case .beginDoWhileLoopHeader:
            op = BeginDoWhileLoopHeader()
        case .endDoWhileLoop:
            op = EndDoWhileLoop()
        case .beginForLoopInitializer:
            op = BeginForLoopInitializer()
        case .beginForLoopCondition:
            assert(inouts.count % 2 == 0)
            op = BeginForLoopCondition(numLoopVariables: inouts.count / 2)
        case .beginForLoopAfterthought:
            // First input is the condition
            op = BeginForLoopAfterthought(numLoopVariables: inouts.count - 1)
        case .beginForLoopBody:
            op = BeginForLoopBody(numLoopVariables: inouts.count - 1)
        case .beginForLoop(let p):
            let header: LoopHeader =
                switch p.headerType {
                case .simple:
                    .simple
                case .destruct:
                    .destruct(
                        pattern: try decodeDestructuringPattern(
                            from: p.pattern, mode: .declaration))
                default:
                    .simple
                }

            let numInnerOutputs: Int
            switch header {
            case .simple:
                numInnerOutputs = 2
            case .destruct(let pattern):
                numInnerOutputs = pattern.numBindings + 1
            }

            let type = try convertEnum(p.loopType, ForInOfLoopType.allCases)
            let usingType = try convertEnum(p.usingType, UsingType.allCases)
            op = ForLoop(
                type: type, isAsync: p.isAsync, usingType: usingType, header: header,
                patternInputs: inouts.count - 1 - numInnerOutputs)

        case .endForLoop:
            op = EndForLoop()
        case .beginRepeatLoop(let p):
            op = BeginRepeatLoop(
                iterations: Int(p.iterations), exposesLoopCounter: p.exposesLoopCounter)
        case .endRepeatLoop:
            op = EndRepeatLoop()
        case .loopBreak:
            op = LoopBreak(hasLabel: inouts.count > 0)
        case .loopContinue:
            op = LoopContinue(hasLabel: inouts.count > 0)
        case .beginTry:
            op = BeginTry()
        case .beginCatch:
            op = BeginCatch()
        case .beginFinally:
            op = BeginFinally()
        case .endTryCatchFinally:
            op = EndTryCatchFinally()
        case .throwException:
            op = ThrowException()
        case .beginCodeString:
            op = BeginCodeString()
        case .endCodeString:
            op = EndCodeString()
        case .beginRealmCodeString:
            op = BeginRealmCodeString()
        case .endRealmCodeString:
            op = EndRealmCodeString()
        case .beginBlockStatement:
            op = BeginBlockStatement()
        case .endBlockStatement:
            op = EndBlockStatement()
        case .blockBreak:
            op = BlockBreak()
        case .beginBundleScript:
            op = BeginBundleScript()
        case .endBundleScript:
            op = EndBundleScript()
        case .beginBundleModule(let p):
            op = BeginBundleModule(moduleName: p.moduleName)
        case .endBundleModule(let p):
            op = EndBundleModule(moduleName: p.moduleName)
        case .declarePendingBundleModule(let p):
            op = DeclarePendingBundleModule(moduleName: p.moduleName, exportNames: p.exportNames)
        case .beginPendingBundleModule:
            op = BeginPendingBundleModule()
        case .endPendingBundleModule:
            op = EndPendingBundleModule()
        case .beginBundleModuleEntryPoint:
            op = BeginBundleModuleEntryPoint()
        case .endBundleModuleEntryPoint:
            op = EndBundleModuleEntryPoint()
        case .exportVariables(let p):
            op = ExportVariables(exportNames: p.exportNames)
        case .importVariables(let p):
            op = ImportVariables(importNames: p.importNames)
        case .importNamespace(let p):
            op = ImportNamespace(isDeferred: p.isDeferred)
        case .dynamicImport(let p):
            op = DynamicImport(isDeferred: p.isDeferred)
        case .destruct(let p):
            let pattern = try decodeDestructuringPattern(from: p.pattern, mode: .declaration)
            let numInputs = inouts.count - pattern.numBindings
            guard numInputs == 1 + pattern.numExtraInputs else {
                throw FuzzilliError.instructionDecodingError(
                    "Invalid number of inputs for Destruct")
            }
            op = Destruct(
                pattern: pattern, numInputs: numInputs,
                numOutputs: pattern.numBindings)
        case .destructAndReassign(let p):
            let pattern = try decodeDestructuringPattern(from: p.pattern, mode: .assignment)
            guard inouts.count == 1 + pattern.numExtraInputs + pattern.numBindings else {
                throw FuzzilliError.instructionDecodingError(
                    "Invalid number of inputs for DestructAndReassign")
            }
            op = DestructAndReassign(pattern: pattern, numInputs: inouts.count)
        case .loadNewTarget:
            op = LoadNewTarget()
        case .nop:
            op = Nop()
        case .createWasmGlobal(let p):
            op = CreateWasmGlobal(
                value: convertWasmGlobal(p.wasmGlobal), isMutable: p.wasmGlobal.isMutable,
                hasInitialValue: inouts.count == 2)
        case .createWasmMemory(let p):
            let maxPages = p.wasmMemory.hasMaxPages ? Int(p.wasmMemory.maxPages) : nil
            op = CreateWasmMemory(
                limits: Limits(min: Int(p.wasmMemory.minPages), max: maxPages),
                isShared: p.wasmMemory.isShared, isMemory64: p.wasmMemory.isMemory64)
        case .createWasmTable(let p):
            let maxSize: Int?
            if p.hasMaxSize {
                maxSize = Int(p.maxSize)
            } else {
                maxSize = nil
            }
            op = CreateWasmTable(
                elementType: WasmTypeEnumToILType(p.elementType),
                limits: Limits(min: Int(p.minSize), max: maxSize), isTable64: p.isTable64)
        case .createWasmJstag(_):
            op = CreateWasmJSTag()
        case .createWasmTag(let p):
            op = CreateWasmTag(parameterTypes: p.parameterTypes.map(WasmTypeEnumToILType))
        case .wrapPromising(_):
            op = WrapPromising()
        case .wrapSuspending(_):
            op = WrapSuspending()
        case .bindMethod(let p):
            op = BindMethod(methodName: p.methodName)
        case .bindFunction(_):
            op = BindFunction(numInputs: inouts.count - 1)
        case .print(_):
            fatalError("Should not deserialize a Print instruction!")
        case .createMap:
            op = CreateMap(numInitialValues: inouts.count - 1)

        // Wasm cases
        case .beginWasmModule(_):
            op = BeginWasmModule()
        case .endWasmModule(let p):
            op = EndWasmModule(hasStartFunction: p.hasStartFunction_p)
        case .consti64(let p):
            op = Consti64(value: p.value)
        case .consti32(let p):
            op = Consti32(value: p.value)
        case .constf32(let p):
            op = Constf32(value: p.value)
        case .constf64(let p):
            op = Constf64(value: Float64(p.value))
        case .wasmReturn(_):
            op = WasmReturn(returnCount: inouts.count)
        case .wasmJsCall(let p):
            op = WasmJsCall(parameterCount: Int(p.parameterCount), outputCount: Int(p.outputCount))

        // Wasm Numerical Operations
        case .wasmi32CompareOp(let p):
            op = Wasmi32CompareOp(
                compareOpKind: WasmIntegerCompareOpKind(rawValue: UInt8(p.compareOperator))!)
        case .wasmi64CompareOp(let p):
            op = Wasmi64CompareOp(
                compareOpKind: WasmIntegerCompareOpKind(rawValue: UInt8(p.compareOperator))!)
        case .wasmf32CompareOp(let p):
            op = Wasmf32CompareOp(
                compareOpKind: WasmFloatCompareOpKind(rawValue: UInt8(p.compareOperator))!)
        case .wasmf64CompareOp(let p):
            op = Wasmf64CompareOp(
                compareOpKind: WasmFloatCompareOpKind(rawValue: UInt8(p.compareOperator))!)
        case .wasmi32EqualZero(_):
            op = Wasmi32EqualZero()
        case .wasmi64EqualZero(_):
            op = Wasmi64EqualZero()
        case .wasmi64WideBinOp(let p):
            op = Wasmi64WideBinOp(binOpKind: try convertEnum(p.op, WasmWideBinaryOpKind.allCases))
        case .wasmi64WideMulOp(let p):
            op = Wasmi64WideMulOp(mulOpKind: try convertEnum(p.op, WasmWideMulOpKind.allCases))
        case .wasmi32BinOp(let p):
            op = Wasmi32BinOp(binOpKind: try convertEnum(p.op, WasmIntegerBinaryOpKind.allCases))
        case .wasmi64BinOp(let p):
            op = Wasmi64BinOp(binOpKind: try convertEnum(p.op, WasmIntegerBinaryOpKind.allCases))
        case .wasmf32BinOp(let p):
            op = Wasmf32BinOp(binOpKind: try convertEnum(p.op, WasmFloatBinaryOpKind.allCases))
        case .wasmf64BinOp(let p):
            op = Wasmf64BinOp(binOpKind: try convertEnum(p.op, WasmFloatBinaryOpKind.allCases))
        case .wasmf32UnOp(let p):
            op = Wasmf32UnOp(unOpKind: try convertEnum(p.op, WasmFloatUnaryOpKind.allCases))
        case .wasmf64UnOp(let p):
            op = Wasmf64UnOp(unOpKind: try convertEnum(p.op, WasmFloatUnaryOpKind.allCases))
        case .wasmi32UnOp(let p):
            op = Wasmi32UnOp(unOpKind: try convertEnum(p.op, WasmIntegerUnaryOpKind.allCases))
        case .wasmi64UnOp(let p):
            op = Wasmi64UnOp(unOpKind: try convertEnum(p.op, WasmIntegerUnaryOpKind.allCases))

        // Numerical Conversion Operations

        case .wasmWrapi64Toi32(_):
            op = WasmWrapi64Toi32()
        case .wasmJsstringLength(_):
            op = WasmJSStringLength()
        case .wasmJsstringFromCharCodeArray(_):
            op = WasmJSStringFromCharCodeArray()
        case .wasmJsstringFromCharCode(_):
            op = WasmJSStringFromCharCode()
        case .wasmJsstringFromCodePoint(_):
            op = WasmJSStringFromCodePoint()
        case .wasmJsstringCharCodeAt(_):
            op = WasmJSStringCharCodeAt()
        case .wasmJsstringCodePointAt(_):
            op = WasmJSStringCodePointAt()
        case .wasmJsstringIntoCharCodeArray(_):
            op = WasmJSStringIntoCharCodeArray()
        case .wasmJsstringCast(_):
            op = WasmJSStringCast()
        case .wasmJsstringTest(_):
            op = WasmJSStringTest()
        case .wasmJsstringConcat(_):
            op = WasmJSStringConcat()
        case .wasmJsstringSubstring(_):
            op = WasmJSStringSubstring()
        case .wasmJsstringEquals(_):
            op = WasmJSStringEquals()
        case .wasmJsstringCompare(_):
            op = WasmJSStringCompare()
        case .wasmStringConstant(let p):
            op = WasmStringConstant(value: p.value)
        case .wasmJsprototypesConfigureAll(_):
            op = WasmJSPrototypesConfigureAll()
        case .wasmTruncatef32Toi32(let p):
            op = WasmTruncatef32Toi32(isSigned: p.isSigned)
        case .wasmTruncatef64Toi32(let p):
            op = WasmTruncatef64Toi32(isSigned: p.isSigned)
        case .wasmExtendi32Toi64(let p):
            op = WasmExtendi32Toi64(isSigned: p.isSigned)
        case .wasmTruncatef32Toi64(let p):
            op = WasmTruncatef32Toi64(isSigned: p.isSigned)
        case .wasmTruncatef64Toi64(let p):
            op = WasmTruncatef64Toi64(isSigned: p.isSigned)
        case .wasmConverti32Tof32(let p):
            op = WasmConverti32Tof32(isSigned: p.isSigned)
        case .wasmConverti64Tof32(let p):
            op = WasmConverti64Tof32(isSigned: p.isSigned)
        case .wasmDemotef64Tof32(_):
            op = WasmDemotef64Tof32()
        case .wasmConverti32Tof64(let p):
            op = WasmConverti32Tof64(isSigned: p.isSigned)
        case .wasmConverti64Tof64(let p):
            op = WasmConverti64Tof64(isSigned: p.isSigned)
        case .wasmPromotef32Tof64(_):
            op = WasmPromotef32Tof64()
        case .wasmReinterpretf32Asi32(_):
            op = WasmReinterpretf32Asi32()
        case .wasmReinterpretf64Asi64(_):
            op = WasmReinterpretf64Asi64()
        case .wasmReinterpreti32Asf32(_):
            op = WasmReinterpreti32Asf32()
        case .wasmReinterpreti64Asf64(_):
            op = WasmReinterpreti64Asf64()
        case .wasmSignExtend8Intoi32(_):
            op = WasmSignExtend8Intoi32()
        case .wasmSignExtend16Intoi32(_):
            op = WasmSignExtend16Intoi32()
        case .wasmSignExtend8Intoi64(_):
            op = WasmSignExtend8Intoi64()
        case .wasmSignExtend16Intoi64(_):
            op = WasmSignExtend16Intoi64()
        case .wasmSignExtend32Intoi64(_):
            op = WasmSignExtend32Intoi64()
        case .wasmTruncateSatf32Toi32(let p):
            op = WasmTruncateSatf32Toi32(isSigned: p.isSigned)
        case .wasmTruncateSatf64Toi32(let p):
            op = WasmTruncateSatf64Toi32(isSigned: p.isSigned)
        case .wasmTruncateSatf32Toi64(let p):
            op = WasmTruncateSatf32Toi64(isSigned: p.isSigned)
        case .wasmTruncateSatf64Toi64(let p):
            op = WasmTruncateSatf64Toi64(isSigned: p.isSigned)

        case .wasmReassign(_):
            op = WasmReassign()
        case .wasmDefineGlobal(let p):
            op = WasmDefineGlobal(
                wasmGlobal: convertWasmGlobal(p.wasmGlobal), isMutable: p.wasmGlobal.isMutable)
        case .wasmDefineTable(let p):
            op = WasmDefineTable(
                elementType: WasmTypeEnumToILType(p.elementType),
                limits: Limits(min: Int(p.minSize), max: p.hasMaxSize ? Int(p.maxSize) : nil),
                initializedSlotCount: (inouts.count - 1) / 2,
                isTable64: p.isTable64)
        case .wasmDefineElementSegment(let p):
            op = WasmDefineElementSegment(
                size: p.size,
                elementType: p.hasElementType ? WasmTypeEnumToILType(p.elementType) : .wasmFuncRef()
            )
        case .wasmDropElementSegment(_):
            op = WasmDropElementSegment()
        case .wasmTableInit(_):
            op = WasmTableInit()
        case .wasmTableCopy(_):
            op = WasmTableCopy()
        case .wasmTableFill(_):
            op = WasmTableFill()
        case .wasmDefineMemory(let p):
            let maxPages = p.wasmMemory.hasMaxPages ? Int(p.wasmMemory.maxPages) : nil
            op = WasmDefineMemory(
                limits: Limits(min: Int(p.wasmMemory.minPages), max: maxPages),
                isShared: p.wasmMemory.isShared, isMemory64: p.wasmMemory.isMemory64)
        case .wasmDefineDataSegment(let p):
            op = WasmDefineDataSegment(segment: [UInt8](p.segment))
        case .wasmLoadGlobal(_):
            op = WasmLoadGlobal()
        case .wasmStoreGlobal(_):
            op = WasmStoreGlobal()
        case .wasmTableGet(let p):
            op = WasmTableGet(elementType: WasmTypeEnumToILType(p.elementType))
        case .wasmTableSet(_):
            op = WasmTableSet()
        case .wasmCallIndirect(let p):
            op = WasmCallIndirect(
                parameterCount: Int(p.parameterCount), outputCount: Int(p.outputCount))
        case .wasmCallDirect(let p):
            op = WasmCallDirect(
                parameterCount: Int(p.parameterCount), outputCount: Int(p.outputCount))
        case .wasmCallRef(let p):
            op = WasmCallRef(
                parameterCount: Int(p.parameterCount), outputCount: Int(p.outputCount))
        case .wasmReturnCallRef(let p):
            op = WasmReturnCallRef(parameterCount: Int(p.parameterCount))
        case .wasmReturnCallDirect(let p):
            op = WasmReturnCallDirect(parameterCount: Int(p.parameterCount))
        case .wasmReturnCallIndirect(let p):
            op = WasmReturnCallIndirect(parameterCount: Int(p.parameterCount))
        case .wasmMemoryLoad(let p):
            op = WasmMemoryLoad(
                loadType: convertProtoWasmMemoryLoadType(p.loadType), staticOffset: p.staticOffset)
        case .wasmMemoryStore(let p):
            op = WasmMemoryStore(
                storeType: convertProtoWasmMemoryStoreType(p.storeType),
                staticOffset: p.staticOffset)
        case .wasmMemorySize(_):
            op = WasmMemorySize()
        case .wasmMemoryGrow(_):
            op = WasmMemoryGrow()
        case .wasmTableSize(_):
            op = WasmTableSize()
        case .wasmTableGrow(_):
            op = WasmTableGrow()
        case .wasmMemoryCopy(_):
            op = WasmMemoryCopy()
        case .wasmMemoryFill(_):
            op = WasmMemoryFill()
        case .wasmMemoryInit(_):
            op = WasmMemoryInit()
        case .wasmDropDataSegment(_):
            op = WasmDropDataSegment()
        case .beginWasmFunction(let p):
            op = BeginWasmFunction(parameterCount: Int(p.parameterCount))
        case .endWasmFunction(let p):
            op = EndWasmFunction(outputCount: Int(p.outputCount))
        case .wasmBeginBlock(let p):
            op = WasmBeginBlock(parameterCount: Int(p.parameterCount))
        case .wasmEndBlock(let p):
            op = WasmEndBlock(outputCount: Int(p.outputCount))
        case .wasmBeginLoop(let p):
            op = WasmBeginLoop(parameterCount: Int(p.parameterCount))
        case .wasmEndLoop(let p):
            op = WasmEndLoop(outputCount: Int(p.outputCount))
        case .wasmBeginTryTable(let p):
            let catches = p.catches.map(convertProtoWasmCatchKind)
            op = WasmBeginTryTable(parameterCount: Int(p.parameterCount), catches: catches)
        case .wasmEndTryTable(let p):
            op = WasmEndTryTable(outputCount: Int(p.outputCount))
        case .wasmBeginTry(let p):
            op = WasmBeginTry(parameterCount: Int(p.parameterCount))
        case .wasmBeginCatchAll(let p):
            op = WasmBeginCatchAll(blockOutputCount: Int(p.blockOutputCount))
        case .wasmBeginCatch(let p):
            op = WasmBeginCatch(
                blockOutputCount: Int(p.blockOutputCount),
                labelParameterCount: Int(p.labelParameterCount))
        case .wasmEndTry(let p):
            op = WasmEndTry(blockOutputCount: Int(p.blockOutputCount))
        case .wasmBeginTryDelegate(let p):
            op = WasmBeginTryDelegate(parameterCount: Int(p.parameterCount))
        case .wasmEndTryDelegate(let p):
            op = WasmEndTryDelegate(outputCount: Int(p.outputCount))
        case .wasmThrow(_):
            op = WasmThrow(parameterCount: inouts.count - 1)
        case .wasmThrowRef(_):
            op = WasmThrowRef()
        case .wasmRethrow(_):
            op = WasmRethrow()
        case .wasmDefineTag(_):
            op = WasmDefineTag()
        case .wasmBranch(_):
            op = WasmBranch(parameterCount: inouts.count - 1)
        case .wasmBranchIf(let p):
            op = WasmBranchIf(
                parameterCount: (inouts.count - 2) / 2,
                hint: try convertEnum(p.hint, WasmBranchHint.allCases))
        case .wasmBranchTable(let p):
            op = WasmBranchTable(
                parameterCount: inouts.count - Int(p.valueCount) - 2, valueCount: Int(p.valueCount))
        case .wasmBranchOnNull(_):
            op = WasmBranchOnNull(parameterCount: (inouts.count - 3) / 2)
        case .wasmBranchOnCast(let p):
            let type = WasmTypeEnumToILType(p.type)
            op = WasmBranchOnCast(
                parameterCount: (inouts.count - 3 - type.requiredInputCount()) / 2,
                targetRefType: type)
        case .wasmBranchOnCastDescEq(let p):
            let type = WasmTypeEnumToILType(p.type)
            op = WasmBranchOnCastDescEq(
                parameterCount: (inouts.count - 4) / 2,
                targetRefType: type)
        case .wasmBranchOnCastDescEqFail(let p):
            let type = WasmTypeEnumToILType(p.type)
            op = WasmBranchOnCastDescEqFail(
                parameterCount: (inouts.count - 4) / 2,
                targetRefType: type)
        case .wasmBranchOnCastFail(let p):
            let type = WasmTypeEnumToILType(p.type)
            op = WasmBranchOnCastFail(
                parameterCount: (inouts.count - 3 - type.requiredInputCount()) / 2,
                targetRefType: type)
        case .wasmBranchOnNonNull(_):
            op = WasmBranchOnNonNull(parameterCount: (inouts.count - 2) / 2)
        case .wasmBeginIf(let p):
            op = WasmBeginIf(
                parameterCount: Int(p.parameterCount),
                hint: try convertEnum(p.hint, WasmBranchHint.allCases), inverted: p.inverted)
        case .wasmBeginElse(let p):
            op = WasmBeginElse(
                parameterCount: Int(p.parameterCount), outputCount: Int(p.outputCount))
        case .wasmEndIf(let p):
            op = WasmEndIf(outputCount: Int(p.outputCount))
        case .wasmNop(_):
            fatalError("Should never be deserialized!")
        case .wasmUnreachable(_):
            op = WasmUnreachable()
        case .wasmSelect(_):
            op = WasmSelect()
        case .constSimd128(let p):
            op = ConstSimd128(value: p.value.map { UInt8($0) })
        case .wasmSimdShuffle(let p):
            op = WasmSimdShuffle(value: p.value.map { UInt8($0) })
        case .wasmSimd128IntegerUnOp(let p):
            let shape = WasmSimd128Shape(rawValue: UInt8(p.shape))!
            let unOpKind = WasmSimd128IntegerUnOpKind(rawValue: Int(p.unaryOperator))!
            op = WasmSimd128IntegerUnOp(shape: shape, unOpKind: unOpKind)
        case .wasmSimd128IntegerBinOp(let p):
            let shape = WasmSimd128Shape(rawValue: UInt8(p.shape))!
            let binOpKind = WasmSimd128IntegerBinOpKind(rawValue: Int(p.binaryOperator))!
            op = WasmSimd128IntegerBinOp(shape: shape, binOpKind: binOpKind)
        case .wasmSimd128IntegerTernaryOp(let p):
            let shape = WasmSimd128Shape(rawValue: UInt8(p.shape))!
            let ternaryOpKind = WasmSimd128IntegerTernaryOpKind(rawValue: Int(p.opcode))!
            op = WasmSimd128IntegerTernaryOp(shape: shape, ternaryOpKind: ternaryOpKind)
        case .wasmSimd128FloatUnOp(let p):
            let shape = WasmSimd128Shape(rawValue: UInt8(p.shape))!
            let unOpKind = WasmSimd128FloatUnOpKind(rawValue: Int(p.unaryOperator))!
            op = WasmSimd128FloatUnOp(shape: shape, unOpKind: unOpKind)
        case .wasmSimd128FloatBinOp(let p):
            let shape = WasmSimd128Shape(rawValue: UInt8(p.shape))!
            let binOpKind = WasmSimd128FloatBinOpKind(rawValue: Int(p.binaryOperator))!
            op = WasmSimd128FloatBinOp(shape: shape, binOpKind: binOpKind)
        case .wasmSimd128FloatTernaryOp(let p):
            let shape = WasmSimd128Shape(rawValue: UInt8(p.shape))!
            let ternaryOpKind = WasmSimd128FloatTernaryOpKind(rawValue: Int(p.opcode))!
            op = WasmSimd128FloatTernaryOp(shape: shape, ternaryOpKind: ternaryOpKind)
        case .wasmSimd128Compare(let p):
            let shape = WasmSimd128Shape(rawValue: UInt8(p.shape))!
            let compareOpKind =
                if shape.isFloat() {
                    WasmSimd128CompareOpKind.fKind(
                        value: WasmFloatCompareOpKind(rawValue: UInt8(p.compareOperator))!)
                } else {
                    WasmSimd128CompareOpKind.iKind(
                        value: WasmIntegerCompareOpKind(rawValue: UInt8(p.compareOperator))!)
                }
            op = WasmSimd128Compare(shape: shape, compareOpKind: compareOpKind)
        case .wasmSimdSplat(let p):
            op = WasmSimdSplat(try convertEnum(p.kind, WasmSimdSplat.Kind.allCases))
        case .wasmSimdExtractLane(let p):
            op = WasmSimdExtractLane(
                kind: try convertEnum(p.kind, WasmSimdExtractLane.Kind.allCases), lane: Int(p.lane))
        case .wasmSimdReplaceLane(let p):
            op = WasmSimdReplaceLane(
                kind: try convertEnum(p.kind, WasmSimdReplaceLane.Kind.allCases), lane: Int(p.lane))
        case .wasmSimdLoad(let p):
            op = WasmSimdLoad(
                kind: try convertEnum(p.kind, WasmSimdLoad.Kind.allCases),
                staticOffset: p.staticOffset)
        case .wasmSimdLoadLane(let p):
            op = WasmSimdLoadLane(
                kind: try convertEnum(p.kind, WasmSimdLoadLane.Kind.allCases),
                staticOffset: p.staticOffset, lane: Int(p.lane))
        case .wasmSimdStoreLane(let p):
            op = WasmSimdStoreLane(
                kind: try convertEnum(p.kind, WasmSimdStoreLane.Kind.allCases),
                staticOffset: p.staticOffset, lane: Int(p.lane))
        case .wasmBeginTypeGroup(_):
            op = WasmBeginTypeGroup()
        case .wasmEndTypeGroup(_):
            assert(inouts.count % 2 == 0)
            op = WasmEndTypeGroup(typesCount: inouts.count / 2)
        case .wasmDefineArrayType(let p):
            op = WasmDefineArrayType(
                elementType: WasmTypeEnumToILType(p.elementType), mutability: p.mutability,
                hasSuperType: p.hasSuperType_p, isFinal: p.isFinal)
        case .wasmDefineSignatureType(let p):
            op = WasmDefineSignatureType(
                signature: p.parameterTypes.map(WasmTypeEnumToILType)
                    => p.outputTypes.map(WasmTypeEnumToILType),
                hasSuperType: p.hasSuperType_p, isFinal: p.isFinal)
        case .wasmDefineAdHocSignatureType(let p):
            op = WasmDefineAdHocSignatureType(
                signature: p.parameterTypes.map(WasmTypeEnumToILType)
                    => p.outputTypes.map(WasmTypeEnumToILType))
        case .wasmDefineAdHocModuleSignatureType(let p):
            op = WasmDefineAdHocModuleSignatureType(
                signature: p.parameterTypes.map(WasmTypeEnumToILType)
                    => p.outputTypes.map(WasmTypeEnumToILType))
        case .wasmDefineStructType(let p):
            op = WasmDefineStructType(
                fields: p.fields.map { field in
                    return WasmDefineStructType.Field(
                        type: WasmTypeEnumToILType(field.type), mutability: field.mutability)
                },
                hasSuperType: p.hasSuperType_p, isFinal: p.isFinal,
                hasDescribes: p.hasDescribes_p)
        case .wasmDefineForwardOrSelfReference(_):
            op = WasmDefineForwardOrSelfReference()
        case .wasmResolveForwardReference(_):
            op = WasmResolveForwardReference()
        case .wasmArrayNew(_):
            op = WasmArrayNew()
        case .wasmArrayNewFixed(_):
            op = WasmArrayNewFixed(size: inouts.count - 2)
        case .wasmArrayNewDefault(_):
            op = WasmArrayNewDefault()
        case .wasmArrayNewData(_):
            op = WasmArrayNewData()
        case .wasmArrayNewElem(_):
            op = WasmArrayNewElem()
        case .wasmArrayLen(_):
            op = WasmArrayLen()
        case .wasmArrayGet(let p):
            op = WasmArrayGet(isSigned: p.isSigned)
        case .wasmArraySet(_):
            op = WasmArraySet()
        case .wasmArrayInitData(_):
            op = WasmArrayInitData()
        case .wasmArrayInitElem(_):
            op = WasmArrayInitElem()
        case .wasmStructNew(_):
            op = WasmStructNew(fieldCount: inouts.count - 2)
        case .wasmStructNewDefault(_):
            op = WasmStructNewDefault()
        case .wasmStructNewDesc(_):
            op = WasmStructNewDesc(fieldCount: inouts.count - 3)
        case .wasmRefGetDesc(_):
            op = WasmRefGetDesc()
        case .wasmStructNewDefaultDesc(_):
            op = WasmStructNewDefaultDesc()
        case .wasmStructGet(let p):
            op = WasmStructGet(fieldIndex: Int(p.fieldIndex), isSigned: p.isSigned)
        case .wasmStructSet(let p):
            op = WasmStructSet(fieldIndex: Int(p.fieldIndex))
        case .wasmRefNull(let p):
            op =
                p.hasType ? WasmRefNull(type: WasmTypeEnumToILType(p.type)) : WasmRefNull(type: nil)
        case .wasmRefIsNull(_):
            op = WasmRefIsNull()
        case .wasmRefAsNonNull(_):
            op = WasmRefAsNonNull()
        case .wasmRefFunc(_):
            op = WasmRefFunc()
        case .wasmRefEq(_):
            op = WasmRefEq()
        case .wasmRefTest(let p):
            op = WasmRefTest(refType: WasmTypeEnumToILType(p.type))
        case .wasmRefCast(let p):
            op = WasmRefCast(refType: WasmTypeEnumToILType(p.type))
        case .wasmRefCastDescEq(let p):
            op = WasmRefCastDescEq(refType: WasmTypeEnumToILType(p.type))
        case .wasmRefI31(let p):
            op = WasmRefI31(isShared: p.isShared)
        case .wasmI31Get(let p):
            op = WasmI31Get(isSigned: p.isSigned)
        case .wasmAtomicLoad(let p):
            op = WasmAtomicLoad(
                loadType: try convertEnum(p.loadType, WasmAtomicLoadType.allCases),
                offset: p.offset,
                ordering: try convertEnum(p.ordering, WasmMemoryOrdering.allCases)
            )
        case .wasmAtomicStore(let p):
            op = WasmAtomicStore(
                storeType: try convertEnum(p.storeType, WasmAtomicStoreType.allCases),
                offset: p.offset,
                ordering: try convertEnum(p.ordering, WasmMemoryOrdering.allCases)
            )
        case .wasmAtomicRmw(let p):
            op = WasmAtomicRMW(
                op: try convertEnum(p.op, WasmAtomicRMWType.allCases),
                offset: p.offset,
                ordering: try convertEnum(p.ordering, WasmMemoryOrdering.allCases)
            )
        case .wasmAtomicCmpxchg(let p):
            op = WasmAtomicCmpxchg(
                op: try convertEnum(p.op, WasmAtomicCmpxchgType.allCases),
                offset: p.offset,
                ordering: try convertEnum(p.ordering, WasmMemoryOrdering.allCases)
            )
        case .wasmAnyConvertExtern(_):
            op = WasmAnyConvertExtern()
        case .wasmExternConvertAny(_):
            op = WasmExternConvertAny()
        case .rawWasmModule(let p):
            let metadata = WasmModuleMetadata(
                functions: p.metadata.functions.map { f in
                    let params = f.signature.parameterTypes.map(JSTypeEnumToILType)
                    let returns = JSTypeEnumToILType(f.signature.returnType)
                    let parameterList = params.map { Parameter.plain($0) }
                    return WasmModuleMetadata.FunctionExport(
                        name: f.name, signature: Signature(expects: parameterList, returns: returns)
                    )
                },
                globals: p.metadata.globals,
                tables: p.metadata.tables,
                tags: p.metadata.tags,
                memories: p.metadata.memories
            )
            op = RawWasmModule(bytes: [UInt8](p.bytes), metadata: metadata)
        }

        guard op.numInputs + op.numOutputs + op.numInnerOutputs == inouts.count else {
            throw FuzzilliError.instructionDecodingError(
                "incorrect number of in- and outputs for operation \(op)")
        }

        opCache?.add(op)

        self.init(op, inouts: inouts)
    }

    init(from proto: ProtobufType) throws {
        try self.init(from: proto, with: nil)
    }
}

private func ILTypeToJSTypeEnum(_ type: ILType) -> Fuzzilli_Protobuf_JSType {
    if type.Is(.bigint) {
        return .bigint
    } else if type.Is(.number) {
        return .number
    } else if type.Is(.object()) {
        return .object
    } else if type.Is(.undefined) {
        return .undefined
    } else {
        return .anything
    }
}

private func JSTypeEnumToILType(_ type: Fuzzilli_Protobuf_JSType) -> ILType {
    switch type {
    case .number:
        return .number
    case .bigint:
        return .bigint
    case .object:
        return .object()
    case .undefined:
        return .undefined
    default:
        return .jsAnything
    }
}

extension Operation {
    func isDestructTarget(inputIdx: Int) -> Bool {
        guard let op = self as? DestructAndReassign else { return false }
        return op.isTarget[inputIdx]
    }
}

enum DestructuringMode {
    case declaration
    case assignment
    // TODO: merge with .declaration once we support computed keys and defaults in parameters.
    case parameter
}

private func encodeDestructuringTarget(
    _ target: DestructuringPattern.Target, mode: DestructuringMode
)
    -> Fuzzilli_Protobuf_FuzzILDestructuringPattern.Target
{
    func checkValidTarget() {
        if mode != .assignment {
            fatalError("Member expression targets are only valid in destructuring for assignment")
        }
    }

    return Fuzzilli_Protobuf_FuzzILDestructuringPattern.Target.with { encodedTarget in
        switch target {
        case .flatBinding: encodedTarget.flatBinding = Fuzzilli_Protobuf_Empty()
        case .pattern(let pattern):
            encodedTarget.pattern = encodeDestructuringPattern(pattern, mode: mode)
        case .property(let propertyName):
            checkValidTarget()
            encodedTarget.property = propertyName
        case .element(let index):
            checkValidTarget()
            encodedTarget.element = index
        case .computedProperty:
            checkValidTarget()
            encodedTarget.computedProperty = Fuzzilli_Protobuf_Empty()
        case .superProperty(let propertyName):
            checkValidTarget()
            encodedTarget.superProperty = propertyName
        case .superElement(let index):
            checkValidTarget()
            encodedTarget.superElement = index
        case .superComputedProperty:
            checkValidTarget()
            encodedTarget.superComputedProperty = Fuzzilli_Protobuf_Empty()
        case .privateProperty(let propertyName):
            checkValidTarget()
            encodedTarget.privateProperty = propertyName
        }
    }
}

private func decodeDestructuringTarget(
    from targetProto: Fuzzilli_Protobuf_FuzzILDestructuringPattern.Target,
    mode: DestructuringMode
) throws -> DestructuringPattern.Target {
    func checkValidTarget() throws {
        if mode != .assignment {
            throw FuzzilliError.instructionDecodingError(
                "Member expression targets are only valid in destructuring for assignment"
            )
        }
    }

    switch targetProto.value {
    case .flatBinding(_): return .flatBinding
    case .pattern(let patternProto):
        return .pattern(
            try decodeDestructuringPattern(from: patternProto, mode: mode))
    case .property(let propertyName):
        try checkValidTarget()
        return .property(propertyName)
    case .element(let index):
        try checkValidTarget()
        return .element(index)
    case .computedProperty(_):
        try checkValidTarget()
        return .computedProperty
    case .superProperty(let propertyName):
        try checkValidTarget()
        return .superProperty(propertyName)
    case .superElement(let index):
        try checkValidTarget()
        return .superElement(index)
    case .superComputedProperty(_):
        try checkValidTarget()
        return .superComputedProperty
    case .privateProperty(let propertyName):
        try checkValidTarget()
        return .privateProperty(propertyName)
    case nil:
        throw FuzzilliError.instructionDecodingError("Missing or invalid target")
    }
}

private func encodeDestructuringPattern(_ pattern: DestructuringPattern, mode: DestructuringMode)
    -> Fuzzilli_Protobuf_FuzzILDestructuringPattern
{
    switch pattern {
    case .object(let obj):
        return Fuzzilli_Protobuf_FuzzILDestructuringPattern.with {
            $0.objectPattern = Fuzzilli_Protobuf_FuzzILDestructuringPattern.ObjectPattern.with {
                $0.properties = obj.properties.map { prop in
                    Fuzzilli_Protobuf_FuzzILDestructuringPattern.ObjectProperty.with {
                        propProto in
                        switch prop.key {
                        case .string(let s):
                            propProto.stringKey = s
                        case .computed:
                            if mode == .parameter {
                                fatalError(
                                    "Computed keys are not supported in parameter destructuring")
                            }
                            propProto.computedKey = Fuzzilli_Protobuf_Empty()
                        }
                        propProto.target = encodeDestructuringTarget(prop.target, mode: mode)

                        if mode == .parameter && prop.hasDefaultValue {
                            fatalError(
                                "Default values in parameter destructuring are not yet supported")
                        }
                        propProto.hasDefaultValue_p = prop.hasDefaultValue
                    }
                }
                $0.hasRestElement_p = obj.hasRestElement
            }
        }
    case .array(let arr):
        return Fuzzilli_Protobuf_FuzzILDestructuringPattern.with {
            $0.arrayPattern = Fuzzilli_Protobuf_FuzzILDestructuringPattern.ArrayPattern.with {
                $0.elements = arr.elements.map { elem in
                    Fuzzilli_Protobuf_FuzzILDestructuringPattern.ArrayElement.with {
                        elemProto in
                        if let target = elem.target {
                            elemProto.target = encodeDestructuringTarget(target, mode: mode)
                        }
                        if mode == .parameter && elem.hasDefaultValue {
                            fatalError(
                                "Default values in parameter destructuring are not yet supported")
                        }
                        elemProto.hasDefaultValue_p = elem.hasDefaultValue
                    }
                }
                if let restTarget = arr.restTarget {
                    $0.restTarget = encodeDestructuringTarget(restTarget, mode: mode)
                }
            }
        }
    }
}

private func decodeDestructuringPattern(
    from proto: Fuzzilli_Protobuf_FuzzILDestructuringPattern, mode: DestructuringMode
)
    throws -> DestructuringPattern
{
    switch proto.pattern {
    case .objectPattern(let objProto):
        let properties = try objProto.properties.map {
            propProto -> DestructuringPattern.ObjectProperty in
            let key: DestructuringPattern.ObjectProperty.Key
            switch propProto.key {
            case .stringKey(let s):
                key = .string(s)
            case .computedKey(_):
                if mode == .parameter {
                    throw FuzzilliError.instructionDecodingError(
                        "Computed keys are not supported in parameter destructuring")
                }
                key = .computed
            case nil:
                throw FuzzilliError.instructionDecodingError(
                    "Missing or invalid key in ObjectProperty")
            }

            if mode == .parameter && propProto.hasDefaultValue_p {
                throw FuzzilliError.instructionDecodingError(
                    "Default values in parameter destructuring are not yet supported")
            }

            return DestructuringPattern.ObjectProperty(
                key: key,
                target: try decodeDestructuringTarget(
                    from: propProto.target, mode: mode),
                hasDefaultValue: propProto.hasDefaultValue_p)
        }
        return .object(
            DestructuringPattern.ObjectPattern(
                properties: properties, hasRestElement: objProto.hasRestElement_p))

    case .arrayPattern(let arrProto):
        let elements = try arrProto.elements.map { elemProto -> DestructuringPattern.ArrayElement in
            let target: DestructuringPattern.Target? =
                elemProto.hasTarget
                ? try decodeDestructuringTarget(
                    from: elemProto.target, mode: mode) : nil
            if mode == .parameter && elemProto.hasDefaultValue_p {
                throw FuzzilliError.instructionDecodingError(
                    "Default values in parameter destructuring are not yet supported")
            }
            return DestructuringPattern.ArrayElement(
                target: target, hasDefaultValue: elemProto.hasDefaultValue_p)
        }

        let restTarget: DestructuringPattern.Target? =
            arrProto.hasRestTarget
            ? try decodeDestructuringTarget(from: arrProto.restTarget, mode: mode)
            : nil
        return .array(DestructuringPattern.ArrayPattern(elements: elements, restTarget: restTarget))

    default:
        throw FuzzilliError.instructionDecodingError("Missing or invalid DestructuringPattern")
    }
}
