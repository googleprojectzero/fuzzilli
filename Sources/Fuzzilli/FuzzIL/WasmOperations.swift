// Copyright 2022 Google LLC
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

struct WasmConstants {
    static let specWasmMemPageSize: Int = 65536  // 64 KB
    // These are the limits defined in v8/src/wasm/wasm-limits.h which is based on https://www.w3.org/TR/wasm-js-api-2/#limits.
    // Note that the memory64 limits will be merged later on.
    // This constant limits the amount of *declared* memory. At runtime, memory can grow up to only a limit based on the architecture type.
    static let specMaxWasmMem32Pages: Int = 65536  // 4GB
    static let specMaxWasmMem64Pages: Int = 262144  // 16GB

    static let minI31: Int64 = -(1 << 30)  // -1_073_741_824
    static let maxI31: Int64 = (1 << 30) - 1  // 1_073_741_823

    static func specMaxWasmMemPages(isMemory64: Bool) -> Int {
        return isMemory64 ? specMaxWasmMem64Pages : specMaxWasmMem32Pages
    }
}

// Base class for all wasm operations.
public class WasmOperation: Operation {
}

final class Consti64: WasmOperation {
    override var opcode: Opcode { .consti64(self) }
    let value: Int64

    init(value: Int64) {
        self.value = value
        super.init(numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class Consti32: WasmOperation {
    override var opcode: Opcode { .consti32(self) }
    let value: Int32

    init(value: Int32) {
        self.value = value
        super.init(numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class Constf32: WasmOperation {
    override var opcode: Opcode { .constf32(self) }
    var value: Float32

    init(value: Float32) {
        self.value = value
        super.init(numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class Constf64: WasmOperation {
    override var opcode: Opcode { .constf64(self) }
    var value: Float64

    init(value: Float64) {
        self.value = value
        super.init(numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

//
// Control Instructions
//

final class WasmReturn: WasmOperation {
    override var opcode: Opcode { .wasmReturn(self) }

    init(returnCount: Int) {
        super.init(numInputs: returnCount, attributes: [.isJump], requiredContext: [.wasmFunction])
    }
}

//
// Numerical Instructions
//

//
// Integer Comparison Operations
//

public enum WasmIntegerCompareOpKind: UInt8, CaseIterable {
    case Eq = 0
    case Ne = 1
    case Lt_s = 2
    case Lt_u = 3
    case Gt_s = 4
    case Gt_u = 5
    case Le_s = 6
    case Le_u = 7
    case Ge_s = 8
    case Ge_u = 9
}

extension WasmIntegerCompareOpKind: CustomStringConvertible {
    public var description: String {
        switch self {
        case .Eq: return "eq"
        case .Ne: return "ne"
        case .Lt_s: return "lt_s"
        case .Lt_u: return "lt_u"
        case .Gt_s: return "gt_s"
        case .Gt_u: return "gt_u"
        case .Le_s: return "le_s"
        case .Le_u: return "le_u"
        case .Ge_s: return "ge_s"
        case .Ge_u: return "ge_u"
        }
    }
}

final class Wasmi32CompareOp: WasmOperation {
    override var opcode: Opcode { .wasmi32CompareOp(self) }
    let compareOpKind: WasmIntegerCompareOpKind

    init(compareOpKind: WasmIntegerCompareOpKind) {
        self.compareOpKind = compareOpKind
        super.init(
            numInputs: 2, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class Wasmi64CompareOp: WasmOperation {
    override var opcode: Opcode { .wasmi64CompareOp(self) }
    let compareOpKind: WasmIntegerCompareOpKind

    init(compareOpKind: WasmIntegerCompareOpKind) {
        self.compareOpKind = compareOpKind
        super.init(
            numInputs: 2, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

//
// Float Comparison Operations
//

public enum WasmFloatCompareOpKind: UInt8, CaseIterable {
    case Eq = 0
    case Ne = 1
    case Lt = 2
    case Gt = 3
    case Le = 4
    case Ge = 5
}

extension WasmFloatCompareOpKind: CustomStringConvertible {
    public var description: String {
        switch self {
        case .Eq: return "eq"
        case .Ne: return "ne"
        case .Lt: return "lt"
        case .Gt: return "gt"
        case .Le: return "le"
        case .Ge: return "ge"
        }
    }
}

final class Wasmf32CompareOp: WasmOperation {
    override var opcode: Opcode { .wasmf32CompareOp(self) }
    let compareOpKind: WasmFloatCompareOpKind

    init(compareOpKind: WasmFloatCompareOpKind) {
        self.compareOpKind = compareOpKind
        super.init(
            numInputs: 2, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class Wasmf64CompareOp: WasmOperation {
    override var opcode: Opcode { .wasmf64CompareOp(self) }
    let compareOpKind: WasmFloatCompareOpKind

    init(compareOpKind: WasmFloatCompareOpKind) {
        self.compareOpKind = compareOpKind
        super.init(
            numInputs: 2, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class Wasmi32EqualZero: WasmOperation {
    override var opcode: Opcode { .wasmi32EqualZero(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class Wasmi64EqualZero: WasmOperation {
    override var opcode: Opcode { .wasmi64EqualZero(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

//
// Integer Unary and Binary Operations
//

public enum WasmIntegerUnaryOpKind: UInt8, CaseIterable {
    // Just like with the i32 binary operators, ordering here is imporant.
    case Clz = 0
    case Ctz = 1
    case Popcnt = 2
}

public enum WasmIntegerBinaryOpKind: UInt8, CaseIterable {
    // This ordering here is important, we just take the offset and add it to a base constant to encode the binary representation.
    // See the `lift` function in WasmLifter.swift and the case .wasmi32BinOp
    // The values for this can be found here: https://webassembly.github.io/spec/core/binary/instructions.html#numeric-instructions
    case Add = 0
    case Sub = 1
    case Mul = 2
    case Div_s = 3
    case Div_u = 4
    case Rem_s = 5
    case Rem_u = 6
    case And = 7
    case Or = 8
    case Xor = 9
    case Shl = 10
    case Shr_s = 11
    case Shr_u = 12
    case Rotl = 13
    case Rotr = 14
}

final class Wasmi32BinOp: WasmOperation {
    override var opcode: Opcode { .wasmi32BinOp(self) }
    let binOpKind: WasmIntegerBinaryOpKind

    init(binOpKind: WasmIntegerBinaryOpKind) {
        self.binOpKind = binOpKind
        super.init(
            numInputs: 2, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class Wasmi64BinOp: WasmOperation {
    override var opcode: Opcode { .wasmi64BinOp(self) }
    let binOpKind: WasmIntegerBinaryOpKind

    init(binOpKind: WasmIntegerBinaryOpKind) {
        self.binOpKind = binOpKind
        super.init(
            numInputs: 2, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

public enum WasmWideBinaryOpKind: UInt8, CaseIterable {
    case add128 = 19
    case sub128 = 20
}

final class Wasmi64WideBinOp: WasmOperation {
    override var opcode: Opcode { .wasmi64WideBinOp(self) }
    let binOpKind: WasmWideBinaryOpKind

    init(binOpKind: WasmWideBinaryOpKind) {
        self.binOpKind = binOpKind
        super.init(
            numInputs: 4, numOutputs: 2, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

public enum WasmWideMulOpKind: UInt8, CaseIterable {
    case mul_wide_s = 21
    case mul_wide_u = 22
}

final class Wasmi64WideMulOp: WasmOperation {
    override var opcode: Opcode { .wasmi64WideMulOp(self) }
    let mulOpKind: WasmWideMulOpKind

    init(mulOpKind: WasmWideMulOpKind) {
        self.mulOpKind = mulOpKind
        super.init(
            numInputs: 2, numOutputs: 2, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

public enum WasmAtomicRMWType: UInt8, CaseIterable {
    case i32Add = 0x1e
    case i64Add = 0x1f
    case i32Add8U = 0x20
    case i32Add16U = 0x21
    case i64Add8U = 0x22
    case i64Add16U = 0x23
    case i64Add32U = 0x24

    case i32Sub = 0x25
    case i64Sub = 0x26
    case i32Sub8U = 0x27
    case i32Sub16U = 0x28
    case i64Sub8U = 0x29
    case i64Sub16U = 0x2a
    case i64Sub32U = 0x2b

    case i32And = 0x2c
    case i64And = 0x2d
    case i32And8U = 0x2e
    case i32And16U = 0x2f
    case i64And8U = 0x30
    case i64And16U = 0x31
    case i64And32U = 0x32

    case i32Or = 0x33
    case i64Or = 0x34
    case i32Or8U = 0x35
    case i32Or16U = 0x36
    case i64Or8U = 0x37
    case i64Or16U = 0x38
    case i64Or32U = 0x39

    case i32Xor = 0x3a
    case i64Xor = 0x3b
    case i32Xor8U = 0x3c
    case i32Xor16U = 0x3d
    case i64Xor8U = 0x3e
    case i64Xor16U = 0x3f
    case i64Xor32U = 0x40

    case i32Xchg = 0x41
    case i64Xchg = 0x42
    case i32Xchg8U = 0x43
    case i32Xchg16U = 0x44
    case i64Xchg8U = 0x45
    case i64Xchg16U = 0x46
    case i64Xchg32U = 0x47

    func type() -> ILType {
        switch self {
        case .i32Add, .i32Add8U, .i32Add16U,
            .i32Sub, .i32Sub8U, .i32Sub16U,
            .i32And, .i32And8U, .i32And16U,
            .i32Or, .i32Or8U, .i32Or16U,
            .i32Xor, .i32Xor8U, .i32Xor16U,
            .i32Xchg, .i32Xchg8U, .i32Xchg16U:
            return .wasmi32
        case .i64Add, .i64Add8U, .i64Add16U, .i64Add32U,
            .i64Sub, .i64Sub8U, .i64Sub16U, .i64Sub32U,
            .i64And, .i64And8U, .i64And16U, .i64And32U,
            .i64Or, .i64Or8U, .i64Or16U, .i64Or32U,
            .i64Xor, .i64Xor8U, .i64Xor16U, .i64Xor32U,
            .i64Xchg, .i64Xchg8U, .i64Xchg16U, .i64Xchg32U:
            return .wasmi64
        }
    }

    func naturalAlignment() -> Int64 {
        switch self {
        case .i32Add8U, .i64Add8U,
            .i32Sub8U, .i64Sub8U,
            .i32And8U, .i64And8U,
            .i32Or8U, .i64Or8U,
            .i32Xor8U, .i64Xor8U,
            .i32Xchg8U, .i64Xchg8U:
            return 1
        case .i32Add16U, .i64Add16U,
            .i32Sub16U, .i64Sub16U,
            .i32And16U, .i64And16U,
            .i32Or16U, .i64Or16U,
            .i32Xor16U, .i64Xor16U,
            .i32Xchg16U, .i64Xchg16U:
            return 2
        case .i32Add, .i64Add32U,
            .i32Sub, .i64Sub32U,
            .i32And, .i64And32U,
            .i32Or, .i64Or32U,
            .i32Xor, .i64Xor32U,
            .i32Xchg, .i64Xchg32U:
            return 4
        case .i64Add, .i64Sub,
            .i64And, .i64Or,
            .i64Xor, .i64Xchg:
            return 8
        }
    }
}

final class Wasmi32UnOp: WasmOperation {
    override var opcode: Opcode { .wasmi32UnOp(self) }
    let unOpKind: WasmIntegerUnaryOpKind

    init(unOpKind: WasmIntegerUnaryOpKind) {
        self.unOpKind = unOpKind
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class Wasmi64UnOp: WasmOperation {
    override var opcode: Opcode { .wasmi64UnOp(self) }
    let unOpKind: WasmIntegerUnaryOpKind

    init(unOpKind: WasmIntegerUnaryOpKind) {
        self.unOpKind = unOpKind
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

//
// Float Unary and Binary Operations
//

public enum WasmFloatUnaryOpKind: UInt8, CaseIterable {
    // Just like with the i32 binary operators, ordering here is imporant.
    case Abs = 0
    case Neg = 1
    case Ceil = 2
    case Floor = 3
    case Trunc = 4
    case Nearest = 5
    case Sqrt = 6
}

public enum WasmFloatBinaryOpKind: UInt8, CaseIterable {
    // This ordering here is important, we just take the offset and add it to a base constant to encode the binary representation.
    // See the `lift` function in WasmLifter.swift and the case .wasmf32BinOp
    // The values for this can be found here: https://webassembly.github.io/spec/core/binary/instructions.html#numeric-instructions
    case Add = 0
    case Sub = 1
    case Mul = 2
    case Div = 3
    case Min = 4
    case Max = 5
    case Copysign = 6
}

final class Wasmf32BinOp: WasmOperation {
    override var opcode: Opcode { .wasmf32BinOp(self) }
    let binOpKind: WasmFloatBinaryOpKind

    init(binOpKind: WasmFloatBinaryOpKind) {
        self.binOpKind = binOpKind
        super.init(
            numInputs: 2, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class Wasmf64BinOp: WasmOperation {
    override var opcode: Opcode { .wasmf64BinOp(self) }
    let binOpKind: WasmFloatBinaryOpKind

    init(binOpKind: WasmFloatBinaryOpKind) {
        self.binOpKind = binOpKind
        super.init(
            numInputs: 2, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class Wasmf32UnOp: WasmOperation {
    override var opcode: Opcode { .wasmf32UnOp(self) }
    let unOpKind: WasmFloatUnaryOpKind

    init(unOpKind: WasmFloatUnaryOpKind) {
        self.unOpKind = unOpKind
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class Wasmf64UnOp: WasmOperation {
    override var opcode: Opcode { .wasmf64UnOp(self) }
    let unOpKind: WasmFloatUnaryOpKind

    init(unOpKind: WasmFloatUnaryOpKind) {
        self.unOpKind = unOpKind
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

//
// Numerical Conversion Operations
//

final class WasmWrapi64Toi32: WasmOperation {
    override var opcode: Opcode { .wasmWrapi64Toi32(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmJSStringLength: WasmOperation {
    override var opcode: Opcode { .wasmJSStringLength(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmJSStringFromCharCodeArray: WasmOperation {
    override var opcode: Opcode { .wasmJSStringFromCharCodeArray(self) }

    init() {
        super.init(numInputs: 3, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmJSStringFromCharCode: WasmOperation {
    override var opcode: Opcode { .wasmJSStringFromCharCode(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmJSStringFromCodePoint: WasmOperation {
    override var opcode: Opcode { .wasmJSStringFromCodePoint(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmJSStringCharCodeAt: WasmOperation {
    override var opcode: Opcode { .wasmJSStringCharCodeAt(self) }

    init() {
        super.init(numInputs: 2, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmJSStringCodePointAt: WasmOperation {
    override var opcode: Opcode { .wasmJSStringCodePointAt(self) }

    init() {
        super.init(numInputs: 2, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmJSStringIntoCharCodeArray: WasmOperation {
    override var opcode: Opcode { .wasmJSStringIntoCharCodeArray(self) }

    init() {
        super.init(numInputs: 3, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmJSStringCast: WasmOperation {
    override var opcode: Opcode { .wasmJSStringCast(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmJSStringTest: WasmOperation {
    override var opcode: Opcode { .wasmJSStringTest(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmJSStringConcat: WasmOperation {
    override var opcode: Opcode { .wasmJSStringConcat(self) }

    init() {
        super.init(numInputs: 2, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmJSStringSubstring: WasmOperation {
    override var opcode: Opcode { .wasmJSStringSubstring(self) }

    init() {
        super.init(numInputs: 3, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmJSStringEquals: WasmOperation {
    override var opcode: Opcode { .wasmJSStringEquals(self) }

    init() {
        super.init(numInputs: 2, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmJSStringCompare: WasmOperation {
    override var opcode: Opcode { .wasmJSStringCompare(self) }

    init() {
        super.init(numInputs: 2, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmStringConstant: WasmOperation {
    override var opcode: Opcode { .wasmStringConstant(self) }

    let value: String

    init(value: String) {
        self.value = value
        super.init(numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class WasmJSPrototypesConfigureAll: WasmOperation {
    override var opcode: Opcode { .wasmJSPrototypesConfigureAll(self) }

    init() {
        // The inputs are: prototypes array, functions array, configuration data array, and
        // the constructors object.
        super.init(numInputs: 4, numOutputs: 0, requiredContext: [.wasmFunction])
    }
}

final class WasmTruncatef32Toi32: WasmOperation {
    override var opcode: Opcode { .wasmTruncatef32Toi32(self) }

    let isSigned: Bool

    init(isSigned: Bool) {
        self.isSigned = isSigned
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: .wasmFunction)
    }
}

final class WasmTruncatef64Toi32: WasmOperation {
    override var opcode: Opcode { .wasmTruncatef64Toi32(self) }

    let isSigned: Bool

    init(isSigned: Bool) {
        self.isSigned = isSigned
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: .wasmFunction)
    }
}

final class WasmExtendi32Toi64: WasmOperation {
    override var opcode: Opcode { .wasmExtendi32Toi64(self) }

    let isSigned: Bool

    init(isSigned: Bool) {
        self.isSigned = isSigned
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: .wasmFunction)
    }
}

final class WasmTruncatef32Toi64: WasmOperation {
    override var opcode: Opcode { .wasmTruncatef32Toi64(self) }

    let isSigned: Bool

    init(isSigned: Bool) {
        self.isSigned = isSigned
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: .wasmFunction)
    }
}

final class WasmTruncatef64Toi64: WasmOperation {
    override var opcode: Opcode { .wasmTruncatef64Toi64(self) }

    let isSigned: Bool

    init(isSigned: Bool) {
        self.isSigned = isSigned
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: .wasmFunction)
    }
}

final class WasmConverti32Tof32: WasmOperation {
    override var opcode: Opcode { .wasmConverti32Tof32(self) }

    let isSigned: Bool

    init(isSigned: Bool) {
        self.isSigned = isSigned
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: .wasmFunction)
    }
}

final class WasmConverti64Tof32: WasmOperation {
    override var opcode: Opcode { .wasmConverti64Tof32(self) }

    let isSigned: Bool

    init(isSigned: Bool) {
        self.isSigned = isSigned
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: .wasmFunction)
    }
}

final class WasmDemotef64Tof32: WasmOperation {
    override var opcode: Opcode { .wasmDemotef64Tof32(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: .wasmFunction)
    }
}

final class WasmConverti32Tof64: WasmOperation {
    override var opcode: Opcode { .wasmConverti32Tof64(self) }

    let isSigned: Bool

    init(isSigned: Bool) {
        self.isSigned = isSigned
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: .wasmFunction)
    }
}

final class WasmConverti64Tof64: WasmOperation {
    override var opcode: Opcode { .wasmConverti64Tof64(self) }

    let isSigned: Bool

    init(isSigned: Bool) {
        self.isSigned = isSigned
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: .wasmFunction)
    }
}

final class WasmPromotef32Tof64: WasmOperation {
    override var opcode: Opcode { .wasmPromotef32Tof64(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: .wasmFunction)
    }
}

final class WasmReinterpretf32Asi32: WasmOperation {
    override var opcode: Opcode { .wasmReinterpretf32Asi32(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: .wasmFunction)
    }
}

final class WasmReinterpretf64Asi64: WasmOperation {
    override var opcode: Opcode { .wasmReinterpretf64Asi64(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: .wasmFunction)
    }
}

final class WasmReinterpreti32Asf32: WasmOperation {
    override var opcode: Opcode { .wasmReinterpreti32Asf32(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: .wasmFunction)
    }
}

final class WasmReinterpreti64Asf64: WasmOperation {
    override var opcode: Opcode { .wasmReinterpreti64Asf64(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: .wasmFunction)
    }
}

final class WasmSignExtend8Intoi32: WasmOperation {
    override var opcode: Opcode { .wasmSignExtend8Intoi32(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: .wasmFunction)
    }
}

final class WasmSignExtend16Intoi32: WasmOperation {
    override var opcode: Opcode { .wasmSignExtend16Intoi32(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: .wasmFunction)
    }
}

final class WasmSignExtend8Intoi64: WasmOperation {
    override var opcode: Opcode { .wasmSignExtend8Intoi64(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: .wasmFunction)
    }
}

final class WasmSignExtend16Intoi64: WasmOperation {
    override var opcode: Opcode { .wasmSignExtend16Intoi64(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: .wasmFunction)
    }
}

final class WasmSignExtend32Intoi64: WasmOperation {
    override var opcode: Opcode { .wasmSignExtend32Intoi64(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: .wasmFunction)
    }
}

final class WasmTruncateSatf32Toi32: WasmOperation {
    override var opcode: Opcode { .wasmTruncateSatf32Toi32(self) }

    let isSigned: Bool

    init(isSigned: Bool) {
        self.isSigned = isSigned
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: .wasmFunction)
    }
}

final class WasmTruncateSatf64Toi32: WasmOperation {
    override var opcode: Opcode { .wasmTruncateSatf64Toi32(self) }

    let isSigned: Bool

    init(isSigned: Bool) {
        self.isSigned = isSigned
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: .wasmFunction)
    }
}

final class WasmTruncateSatf32Toi64: WasmOperation {
    override var opcode: Opcode { .wasmTruncateSatf32Toi64(self) }

    let isSigned: Bool

    init(isSigned: Bool) {
        self.isSigned = isSigned
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: .wasmFunction)
    }
}

final class WasmTruncateSatf64Toi64: WasmOperation {
    override var opcode: Opcode { .wasmTruncateSatf64Toi64(self) }

    let isSigned: Bool

    init(isSigned: Bool) {
        self.isSigned = isSigned
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: .wasmFunction)
    }
}

//
// Global Instructions
//

public enum WasmGlobal {
    case wasmi64(Int64)
    case wasmi32(Int32)
    case wasmf32(Float32)
    case wasmf64(Float64)
    // Empty reference
    // TODO(gc): Add support for globals with non-nullable references.
    // TODO(pawkra): add support for shared references.
    case externref
    case exnref
    case i31ref
    case anyref
    // function reference
    case refFunc(Int)

    // Globals with index types. The specific index is passed separately to the instruction.
    case indexRef
    case indexExactRef

    // This is the case for imported Globals, we just need the type here.
    case imported(ILType)

    func toType() -> ILType {
        switch self {
        case .wasmi64:
            return .wasmi64
        case .wasmi32:
            return .wasmi32
        case .wasmf32:
            return .wasmf32
        case .wasmf64:
            return .wasmf64
        case .externref:
            return .wasmExternRef()
        case .exnref:
            return .wasmExnRef()
        case .i31ref:
            return .wasmI31Ref()
        case .anyref:
            return .wasmAnyRef()
        case .indexRef:
            // The specific type definition is available as an input to the defining instruction.
            // Here we just return the generic representation so that we know it's a reference type.
            return .anyIndexRef
        case .indexExactRef:
            return .anyExactIndexRef
        case .imported(let type):
            assert(type.wasmGlobalType != nil)
            return type.wasmGlobalType!.valueType
        default:
            fatalError("Unimplemented / unhandled")
        }
    }

    func typeString() -> String {
        switch self {
        case .wasmi64(_):
            return "i64"
        case .wasmi32(_):
            return "i32"
        case .wasmf32(_):
            return "f32"
        case .wasmf64(_):
            return "f64"
        case .externref:
            return "externref"
        case .exnref:
            return "exnref"
        case .i31ref:
            return "i31ref"
        case .anyref:
            return "anyref"
        default:
            fatalError("Unimplemented / unhandled")
        }
    }

    // Returns a JS string representing the initial value.
    func valueToString() -> String {
        func floatToString<T: BinaryFloatingPoint & LosslessStringConvertible>(_ val: T) -> String {
            if val.isNaN {
                return "NaN"
            } else if val.isEqual(to: -T.infinity) {
                return "-Infinity"
            } else if val.isEqual(to: T.infinity) {
                return "Infinity"
            } else {
                return String(val)
            }
        }

        switch self {
        case .wasmi64(let val):
            return "\(val)n"
        case .wasmi32(let val):
            return "\(val)"
        case .wasmf32(let val):
            return floatToString(val)
        case .wasmf64(let val):
            return floatToString(val)
        case .externref:
            return ""
        case .exnref,
            .i31ref,
            .anyref,
            .indexRef,
            .indexExactRef:
            return "null"
        default:
            fatalError("Unimplemented / unhandled")
        }
    }
    // Maybe add static random func?
}

final class WasmDefineGlobal: WasmOperation {
    override var opcode: Opcode { .wasmDefineGlobal(self) }

    let isMutable: Bool
    let wasmGlobal: WasmGlobal

    init(wasmGlobal: WasmGlobal, isMutable: Bool) {
        self.wasmGlobal = wasmGlobal
        self.isMutable = isMutable
        let numInputs =
            switch wasmGlobal {
            case .indexRef, .indexExactRef: 1
            default: 0
            }
        super.init(
            numInputs: numInputs, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasm])
    }
}

final class WasmDefineTable: WasmOperation {
    override var opcode: Opcode { .wasmDefineTable(self) }

    let elementType: ILType
    let limits: Limits
    let initializedSlotCount: Int
    let isTable64: Bool

    init(elementType: ILType, limits: Limits, initializedSlotCount: Int, isTable64: Bool) {
        self.elementType = elementType
        self.limits = limits
        self.initializedSlotCount = initializedSlotCount
        self.isTable64 = isTable64

        // TODO(manoskouk): Find a way to define non-function tables with initializers.
        let isWasmFuncRef = elementType == .wasmFuncRef()
        assert(isWasmFuncRef || initializedSlotCount == 0)

        super.init(
            numInputs: initializedSlotCount * 2,
            numOutputs: 1,
            attributes: [.isMutable],
            requiredContext: [.wasm])
    }
}

final class WasmDefineElementSegment: WasmOperation {
    override var opcode: Opcode { .wasmDefineElementSegment(self) }

    let size: UInt32
    let elementType: ILType

    init(size: UInt32, elementType: ILType) {
        // TODO(bettscheider): Support additional reference types (e.g. anyref, i31ref) and general
        // constant expressions.
        assert(elementType == .wasmFuncRef() || elementType == .wasmExternRef())
        self.size = size
        self.elementType = elementType
        super.init(numInputs: Int(size), numOutputs: 1, requiredContext: [.wasm])
    }
}

final class WasmDropElementSegment: WasmOperation {
    override var opcode: Opcode { .wasmDropElementSegment(self) }

    init() {
        super.init(
            numInputs: 1, numOutputs: 0, requiredContext: [.wasmFunction])
    }
}

final class WasmTableInit: WasmOperation {
    override var opcode: Opcode { .wasmTableInit(self) }

    init() {
        // The inputs are the element segment, the table, the table offset, the element segment offset, and the number of elements to update.
        super.init(
            numInputs: 5, numOutputs: 0, requiredContext: [.wasmFunction])
    }
}

final class WasmTableCopy: WasmOperation {
    override var opcode: Opcode { .wasmTableCopy(self) }

    init() {
        // The inputs are the destination table, the source table, the destination offset, the source offset, and the number of elements to copy.
        super.init(
            numInputs: 5, numOutputs: 0, requiredContext: [.wasmFunction])
    }
}

final class WasmTableFill: WasmOperation {
    override var opcode: Opcode { .wasmTableFill(self) }

    init() {
        // The inputs are the table, the table offset, the element value to set, and the number of elements to update.
        super.init(
            numInputs: 4, numOutputs: 0, requiredContext: [.wasmFunction])
    }
}

// TODO: Wasm memory can be initialized in the data segment, theoretically one could initialize them with this instruction as well.
// Currently they are by default zero initialized and fuzzilli should then just store or load from there.
// Also note: https://webassembly.github.io/spec/core/syntax/modules.html#memories
// There may only be one memory defined or imported at any given time and any instructions uses this memory implicitly
final class WasmDefineMemory: WasmOperation {
    override var opcode: Opcode { .wasmDefineMemory(self) }

    let wasmMemory: ILType

    init(limits: Limits, isShared: Bool = false, isMemory64: Bool = false) {
        self.wasmMemory = .wasmMemory(limits: limits, isShared: isShared, isMemory64: isMemory64)
        super.init(numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasm])
    }
}

final class WasmDefineDataSegment: WasmOperation {
    override var opcode: Opcode { .wasmDefineDataSegment(self) }

    public let segment: [UInt8]

    init(segment: [UInt8]) {
        self.segment = segment
        super.init(numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasm])
    }
}

final class WasmDefineTag: WasmOperation {
    override var opcode: Opcode { .wasmDefineTag(self) }

    init() {
        // Inputs: The signature.
        super.init(numInputs: 1, numOutputs: 1, attributes: [], requiredContext: [.wasm])
    }
}

final class WasmLoadGlobal: WasmOperation {
    override var opcode: Opcode { .wasmLoadGlobal(self) }

    init() {
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isNotInputMutable],
            requiredContext: [.wasmFunction])
    }
}

final class WasmStoreGlobal: WasmOperation {
    override var opcode: Opcode { .wasmStoreGlobal(self) }

    init() {
        // Takes two inputs, one is the global reference the other is the value that is being stored in the global
        super.init(numInputs: 2, attributes: [.isNotInputMutable], requiredContext: [.wasmFunction])
    }
}

final class WasmTableGet: WasmOperation {
    override var opcode: Opcode { .wasmTableGet(self) }

    let elementType: ILType

    init(elementType: ILType) {
        self.elementType = elementType
        super.init(numInputs: 2, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmTableSet: WasmOperation {
    override var opcode: Opcode { .wasmTableSet(self) }

    init() {
        super.init(numInputs: 3, requiredContext: [.wasmFunction])
    }
}

final class WasmTableSize: WasmOperation {
    override var opcode: Opcode { .wasmTableSize(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmTableGrow: WasmOperation {
    override var opcode: Opcode { .wasmTableGrow(self) }

    init() {
        super.init(numInputs: 3, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmCallIndirect: WasmOperation {
    override var opcode: Opcode { .wasmCallIndirect(self) }

    init(parameterCount: Int, outputCount: Int) {
        super.init(
            numInputs: 3 + parameterCount, numOutputs: outputCount, requiredContext: [.wasmFunction]
        )
    }

    var parameterCount: Int { numInputs - 3 }
}

final class WasmCallDirect: WasmOperation {
    override var opcode: Opcode { .wasmCallDirect(self) }

    init(parameterCount: Int, outputCount: Int) {
        super.init(
            numInputs: 1 + parameterCount, numOutputs: outputCount, requiredContext: [.wasmFunction]
        )
    }

    var parameterCount: Int { numInputs - 1 }
}

final class WasmCallRef: WasmOperation {
    override var opcode: Opcode { .wasmCallRef(self) }

    init(parameterCount: Int, outputCount: Int) {
        // The inputs are the function arguments and the function reference.
        super.init(
            numInputs: parameterCount + 1, numOutputs: outputCount, requiredContext: [.wasmFunction]
        )
    }

    var parameterCount: Int { numInputs - 1 }
}

final class WasmReturnCallRef: WasmOperation {
    override var opcode: Opcode { .wasmReturnCallRef(self) }

    init(parameterCount: Int) {
        // The inputs are the function arguments and the function reference.
        super.init(
            numInputs: parameterCount + 1, numOutputs: 0, attributes: [.isJump],
            requiredContext: [.wasmFunction])
    }

    var parameterCount: Int { numInputs - 1 }
}

final class WasmReturnCallDirect: WasmOperation {
    override var opcode: Opcode { .wasmReturnCallDirect(self) }

    init(parameterCount: Int) {
        super.init(
            numInputs: 1 + parameterCount, numOutputs: 0, attributes: [.isJump],
            requiredContext: [.wasmFunction])
    }

    var parameterCount: Int { numInputs - 1 }
}

final class WasmReturnCallIndirect: WasmOperation {
    override var opcode: Opcode { .wasmReturnCallIndirect(self) }

    init(parameterCount: Int) {
        super.init(
            numInputs: 3 + parameterCount, numOutputs: 0, attributes: [.isJump],
            requiredContext: [.wasmFunction])
    }

    var parameterCount: Int { numInputs - 3 }
}

// WasmMemory operations
//
// The format of memory instructions is
// (numberType).(LOAD|STORE)(storageSize)?(signedness)? (memarg) where:
//   - The numberType is i32, i64, f32 or f64;
//   - The storageSize can be optionally specified for integers to specify a bit width smaller than the respective integer numberType;
//   - The signedness is required in case of LOADs and if the storageSize is specified;
//   - The memarg is the memory immediate, consisting of {offset, align}. We refer to this offset as the staticOffset. For the align, we use 0 as default.
// The instructions expect a memory offset (index into the memory) on the stack, we refer to this as the dynamicOffset. STORE expects also a numberType value on the stack.
// As the result of the instruction, LOAD pushes a numberType value on the stack.
// TODO(evih): Support variable alignments in the memarg.

// Types of Wasm memory load instructions with the corresponding encoding as the raw value.
public enum WasmMemoryLoadType: UInt8, CaseIterable {
    case I32LoadMem = 0x28
    case I64LoadMem = 0x29
    case F32LoadMem = 0x2a
    case F64LoadMem = 0x2b
    case I32LoadMem8S = 0x2c
    case I32LoadMem8U = 0x2d
    case I32LoadMem16S = 0x2e
    case I32LoadMem16U = 0x2f
    case I64LoadMem8S = 0x30
    case I64LoadMem8U = 0x31
    case I64LoadMem16S = 0x32
    case I64LoadMem16U = 0x33
    case I64LoadMem32S = 0x34
    case I64LoadMem32U = 0x35

    func numberType() -> ILType {
        switch self {
        case .I32LoadMem,
            .I32LoadMem8S,
            .I32LoadMem8U,
            .I32LoadMem16S,
            .I32LoadMem16U:
            return .wasmi32
        case .I64LoadMem,
            .I64LoadMem8S,
            .I64LoadMem8U,
            .I64LoadMem16S,
            .I64LoadMem16U,
            .I64LoadMem32S,
            .I64LoadMem32U:
            return .wasmi64
        case .F32LoadMem:
            return .wasmf32
        case .F64LoadMem:
            return .wasmf64
        }
    }
}

final class WasmMemoryLoad: WasmOperation {
    override var opcode: Opcode { .wasmMemoryLoad(self) }

    let loadType: WasmMemoryLoadType
    let staticOffset: UInt64

    init(loadType: WasmMemoryLoadType, staticOffset: UInt64) {
        self.loadType = loadType
        self.staticOffset = staticOffset
        super.init(
            numInputs: 2, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

// Types of Wasm memory store instructions with the corresponding encoding as the raw value.
public enum WasmMemoryStoreType: UInt8, CaseIterable {
    case I32StoreMem = 0x36
    case I64StoreMem = 0x37
    case F32StoreMem = 0x38
    case F64StoreMem = 0x39
    case I32StoreMem8 = 0x3a
    case I32StoreMem16 = 0x3b
    case I64StoreMem8 = 0x3c
    case I64StoreMem16 = 0x3d
    case I64StoreMem32 = 0x3e
    case S128StoreMem = 0x0B  // Requires SIMD prefix!

    func numberType() -> ILType {
        switch self {
        case .I32StoreMem,
            .I32StoreMem8,
            .I32StoreMem16:
            return .wasmi32
        case .I64StoreMem,
            .I64StoreMem8,
            .I64StoreMem16,
            .I64StoreMem32:
            return .wasmi64
        case .F32StoreMem:
            return .wasmf32
        case .F64StoreMem:
            return .wasmf64
        case .S128StoreMem:
            return .wasmSimd128
        }
    }
}

final class WasmMemoryStore: WasmOperation {
    override var opcode: Opcode { .wasmMemoryStore(self) }

    let storeType: WasmMemoryStoreType
    let staticOffset: UInt64

    init(storeType: WasmMemoryStoreType, staticOffset: UInt64) {
        self.storeType = storeType
        self.staticOffset = staticOffset
        super.init(numInputs: 3, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class WasmMemorySize: WasmOperation {
    override var opcode: Opcode { .wasmMemorySize(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

public enum WasmMemoryOrdering: UInt8, CaseIterable {
    case sequentiallyConsistent = 0
    case acquireRelease = 1
}

public enum WasmAtomicLoadType: UInt8, CaseIterable {
    case i32Load = 0x10
    case i64Load = 0x11
    case i32Load8U = 0x12
    case i32Load16U = 0x13
    case i64Load8U = 0x14
    case i64Load16U = 0x15
    case i64Load32U = 0x16

    func numberType() -> ILType {
        switch self {
        case .i32Load, .i32Load8U, .i32Load16U:
            return .wasmi32
        case .i64Load, .i64Load8U, .i64Load16U, .i64Load32U:
            return .wasmi64
        }
    }

    func naturalAlignment() -> Int64 {
        switch self {
        case .i32Load8U, .i64Load8U:
            return 1
        case .i32Load16U, .i64Load16U:
            return 2
        case .i32Load, .i64Load32U:
            return 4
        case .i64Load:
            return 8
        }
    }
}

public enum WasmAtomicStoreType: UInt8, CaseIterable {
    case i32Store = 0x17
    case i64Store = 0x18
    case i32Store8 = 0x19
    case i32Store16 = 0x1a
    case i64Store8 = 0x1b
    case i64Store16 = 0x1c
    case i64Store32 = 0x1d

    func numberType() -> ILType {
        switch self {
        case .i32Store, .i32Store8, .i32Store16:
            return .wasmi32
        case .i64Store, .i64Store8, .i64Store16, .i64Store32:
            return .wasmi64
        }
    }

    func naturalAlignment() -> Int64 {
        switch self {
        case .i32Store8, .i64Store8:
            return 1
        case .i32Store16, .i64Store16:
            return 2
        case .i32Store, .i64Store32:
            return 4
        case .i64Store:
            return 8
        }
    }
}

// Grows a memory by the provided amount of pages (each page being 64KB). Returns the old size of
// the memory before growing. Returns -1 if growing would exceed the maximum size of that memory or
// if resource allocation fails.
final class WasmMemoryGrow: WasmOperation {
    override var opcode: Opcode { .wasmMemoryGrow(self) }

    init() {
        super.init(numInputs: 2, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmMemoryFill: WasmOperation {
    override var opcode: Opcode { .wasmMemoryFill(self) }

    init() {
        super.init(
            numInputs: 4, numOutputs: 0, requiredContext: [.wasmFunction])
    }
}

final class WasmMemoryCopy: WasmOperation {
    override var opcode: Opcode { .wasmMemoryCopy(self) }

    init() {
        super.init(
            numInputs: 5, numOutputs: 0, requiredContext: [.wasmFunction])
    }
}

final class WasmMemoryInit: WasmOperation {
    override var opcode: Opcode { .wasmMemoryInit(self) }

    init() {
        super.init(
            numInputs: 5, numOutputs: 0, requiredContext: [.wasmFunction])
    }

}

final class WasmDropDataSegment: WasmOperation {
    override var opcode: Opcode { .wasmDropDataSegment(self) }

    init() {
        super.init(numInputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmJsCall: WasmOperation {
    override var opcode: Opcode { .wasmJsCall(self) }

    init(parameterCount: Int, outputCount: Int) {
        super.init(
            numInputs: 2 + parameterCount, numOutputs: outputCount, requiredContext: [.wasmFunction]
        )
    }

    var parameterCount: Int { numInputs - 2 }
    var outputCount: Int { numOutputs }
}

final class WasmSelect: WasmOperation {
    override var opcode: Opcode { .wasmSelect(self) }

    init() {
        // Note that the condition is the third input. This is due to the lifting that pushes all
        // inputs to the value stack in reverse order (and the select expects the condition as the
        // first value on the stack.)
        super.init(numInputs: 3, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmBeginBlock: WasmOperation {
    override var opcode: Opcode { .wasmBeginBlock(self) }

    init(parameterCount: Int) {
        // Inputs: The signature plus the arguments.
        // Inner outputs: The label plus the arguments.
        super.init(
            numInputs: 1 + parameterCount, numInnerOutputs: 1 + parameterCount,
            attributes: [.isBlockStart, .propagatesSurroundingContext],
            requiredContext: [.wasmFunction])
    }

    var parameterCount: Int { numInputs - 1 }
}

final class WasmEndBlock: WasmOperation {
    override var opcode: Opcode { .wasmEndBlock(self) }

    init(outputCount: Int) {
        super.init(
            numInputs: 1 + outputCount, numOutputs: outputCount,
            attributes: [.isBlockEnd], requiredContext: [.wasmFunction])
    }
}

public enum WasmBranchHint: CaseIterable {
    case None
    case Likely
    case Unlikely
}

final class WasmBeginIf: WasmOperation {
    override var opcode: Opcode { .wasmBeginIf(self) }
    let inverted: Bool
    let hint: WasmBranchHint

    init(parameterCount: Int = 0, hint: WasmBranchHint = .None, inverted: Bool = false) {
        self.inverted = inverted
        self.hint = hint
        // Note that the condition is the last input! This is due to how lifting works for the wasm
        // value stack and that the condition is the first value to be removed from the stack, so
        // it needs to be the last one pushed to it.
        // Inputs: The signature, the arguments and the condition.
        // Inner outputs: 1 label (used for branch instructions) plus all the parameters.
        super.init(
            numInputs: 2 + parameterCount, numInnerOutputs: 1 + parameterCount,
            attributes: [.isBlockStart, .propagatesSurroundingContext, .isMutable],
            requiredContext: [.wasmFunction])
    }

    var parameterCount: Int { numInputs - 2 }
}

final class WasmBeginElse: WasmOperation {
    override var opcode: Opcode { .wasmBeginElse(self) }

    // The parameterCount and outputCount of the wasm signature.
    init(parameterCount: Int = 0, outputCount: Int = 0) {
        // The WasmBeginElse acts both as a block end for the true case and as a block start for the
        // false case. As such, its input types are the results from the true block and its inner
        // output types are the same as for the corresponding WasmBeginIf.
        super.init(
            numInputs: 1 + outputCount, numInnerOutputs: 1 + parameterCount,
            attributes: [.isBlockStart, .isBlockEnd, .propagatesSurroundingContext],
            requiredContext: [.wasmFunction])
    }

    var parameterCount: Int { numInnerOutputs - 1 }
    var outputCount: Int { numInputs - 1 }
}

final class WasmEndIf: WasmOperation {
    override var opcode: Opcode { .wasmEndIf(self) }

    init(outputCount: Int = 0) {
        super.init(
            numInputs: 1 + outputCount, numOutputs: outputCount, attributes: [.isBlockEnd],
            requiredContext: [.wasmFunction])
    }

    var outputCount: Int { numInputs - 1 }
}

final class WasmBeginLoop: WasmOperation {
    override var opcode: Opcode { .wasmBeginLoop(self) }

    init(parameterCount: Int) {
        // Inputs: the signature + the inputs to the loop.
        // inner outputs: The loop label + the arguments of the loop.
        super.init(
            numInputs: 1 + parameterCount, numInnerOutputs: 1 + parameterCount,
            attributes: [.isBlockStart, .propagatesSurroundingContext],
            requiredContext: [.wasmFunction])
    }

    convenience init(with signature: WasmSignature) {
        self.init(parameterCount: signature.parameterTypes.count)
    }

    var parameterCount: Int { numInputs - 1 }
}

final class WasmEndLoop: WasmOperation {
    override var opcode: Opcode { .wasmEndLoop(self) }

    init(outputCount: Int) {
        // Inputs: the signature + the outputs of the loop.
        super.init(
            numInputs: 1 + outputCount, numOutputs: outputCount,
            attributes: [.isBlockEnd], requiredContext: [.wasmFunction])
    }
}

// A try_table is a mix between a `br_table` (just with target blocks associated with different tags)
// and the legacy `try` block.
final class WasmBeginTryTable: WasmOperation {
    enum CatchKind: UInt8 {
        case NoRef = 0x0
        case Ref = 0x1
        case AllNoRef = 0x2
        case AllRef = 0x3
    }

    override var opcode: Opcode { .wasmBeginTryTable(self) }
    let catches: [CatchKind]

    init(parameterCount: Int, catches: [CatchKind]) {
        self.catches = catches
        let inputTagCount = catches.count { $0 == .Ref || $0 == .NoRef }
        let inputLabelCount = catches.count
        super.init(
            numInputs: 1 + parameterCount + inputLabelCount + inputTagCount,
            numInnerOutputs: parameterCount + 1,
            attributes: [.isBlockStart, .propagatesSurroundingContext],
            requiredContext: [.wasmFunction])
    }

    var parameterCount: Int { numInnerOutputs - 1 }
}

final class WasmEndTryTable: WasmOperation {
    override var opcode: Opcode { .wasmEndTryTable(self) }

    init(outputCount: Int) {
        super.init(
            numInputs: 1 + outputCount, numOutputs: outputCount,
            attributes: [.isBlockEnd], requiredContext: [.wasmFunction])
    }
}

final class WasmBeginTry: WasmOperation {
    override var opcode: Opcode { .wasmBeginTry(self) }

    init(parameterCount: Int) {
        // Inputs: The block signature and the block arguments.
        // Inner outputs: The label and the block parameters.
        super.init(
            numInputs: 1 + parameterCount,
            numInnerOutputs: 1 + parameterCount,
            attributes: [.isBlockStart, .propagatesSurroundingContext],
            requiredContext: [.wasmFunction])
    }
}

final class WasmBeginCatchAll: WasmOperation {
    override var opcode: Opcode { .wasmBeginCatchAll(self) }

    init(blockOutputCount: Int) {
        // Inputs: The block signature and the outputs of the preceding try or catch block.
        super.init(
            numInputs: 1 + blockOutputCount,
            numInnerOutputs: 1,  // the label
            attributes: [
                .isBlockEnd,
                .isBlockStart,
                .propagatesSurroundingContext,
                // Wasm only allows a single catch_all per try block.
                .isSingular,
            ],
            requiredContext: [.wasmFunction])
    }
}

final class WasmBeginCatch: WasmOperation {
    override var opcode: Opcode { .wasmBeginCatch(self) }

    init(blockOutputCount: Int, labelParameterCount: Int) {
        // TODO: In an ideal world, the catch would only have one label that is used both for
        // branching as well as for rethrowing the exception. However, rethrows may only use labels
        // from catch blocks and branches may use any label but need to be very precise on the type
        // of the label parameters, so typing the label would require different subtyping based on
        // the usage. For now, we just emit a label for branching and the ".wasmExceptionLabel" for
        // rethrows.
        super.init(
            // Inputs: The block signature, the tag, the tag signature, and the outputs of the preceding try or catch
            // (all) block.
            numInputs: 3 + blockOutputCount,
            // Inner outputs are the branch label, the exception label and the tag parameters.
            numInnerOutputs: 2 + labelParameterCount,
            attributes: [
                .isBlockEnd,
                .isBlockStart,
                .propagatesSurroundingContext,
            ],
            requiredContext: [.wasmFunction])
    }

    var blockOutputCount: Int { numInputs - 3 }
    var labelParameterCount: Int { numInnerOutputs - 2 }
}

final class WasmEndTry: WasmOperation {
    override var opcode: Opcode { .wasmEndTry(self) }

    init(blockOutputCount: Int) {
        super.init(
            numInputs: 1 + blockOutputCount, numOutputs: blockOutputCount,
            attributes: [.isBlockEnd], requiredContext: [.wasmFunction])
    }
}

/// A special try block that does not have any catch / catch_all handlers but ends with a delegate to handle the exception.
final class WasmBeginTryDelegate: WasmOperation {
    override var opcode: Opcode { .wasmBeginTryDelegate(self) }

    init(parameterCount: Int) {
        // inputs: The signature and the arguments.
        // innerOutputs: The label and the arguments.
        super.init(
            numInputs: 1 + parameterCount, numInnerOutputs: 1 + parameterCount,
            attributes: [.isBlockStart, .propagatesSurroundingContext],
            requiredContext: [.wasmFunction])
    }
}

/// Delegates any exception thrown inside WasmBeginTryDelegate and this end to another block defined by the label.
/// This can be a "proper" try block (in which case its catch blocks apply) or any other block like a loop or an if.
final class WasmEndTryDelegate: WasmOperation {
    override var opcode: Opcode { .wasmEndTryDelegate(self) }

    init(outputCount: Int) {
        // Inputs: The signature, the label to delegate an exception to plus all the outputs of the
        // try block.
        super.init(
            numInputs: 2 + outputCount, numOutputs: outputCount,
            attributes: [.isBlockEnd], requiredContext: [.wasmFunction])
    }
}

final class WasmThrow: WasmOperation {
    override var opcode: Opcode { .wasmThrow(self) }

    init(parameterCount: Int) {
        // Inputs: the tag to be thrown plus the arguments for each parameter type of the tag.
        super.init(
            numInputs: 1 + parameterCount, attributes: [.isJump], requiredContext: [.wasmFunction])
    }
}

final class WasmThrowRef: WasmOperation {
    override var opcode: Opcode { .wasmThrowRef(self) }

    init() {
        super.init(numInputs: 1, attributes: [.isJump], requiredContext: [.wasmFunction])
    }
}

// The rethrow instruction of the legacy exception-handling proposal. This operation is replaced
// with the throw_ref instruction in the updated proposal.
final class WasmRethrow: WasmOperation {
    override var opcode: Opcode { .wasmRethrow(self) }

    init() {
        super.init(numInputs: 1, attributes: [.isJump], requiredContext: [.wasmFunction])
    }
}

final class WasmBranch: WasmOperation {
    override var opcode: Opcode { .wasmBranch(self) }

    init(parameterCount: Int) {
        super.init(
            numInputs: 1 + parameterCount,
            requiredContext: [.wasmFunction])
    }

    var parameterCount: Int { numInputs - 1 }
}

final class WasmBranchIf: WasmOperation {
    override var opcode: Opcode { .wasmBranchIf(self) }
    let hint: WasmBranchHint

    init(parameterCount: Int, hint: WasmBranchHint) {
        self.hint = hint
        // The inputs are the label, the arguments and the condition.
        super.init(
            numInputs: 1 + parameterCount + 1, numOutputs: parameterCount,
            attributes: [.isMutable], requiredContext: [.wasmFunction])
    }

    var parameterCount: Int { numInputs - 2 }
}

final class WasmBranchTable: WasmOperation {
    override var opcode: Opcode { .wasmBranchTable(self) }
    // The number of cases in the br_table. Note that the number of labels is one higher as each
    // br_table has a default label.
    let valueCount: Int

    init(parameterCount: Int, valueCount: Int) {
        self.valueCount = valueCount
        // Inputs: the case labels, the default label, the arguments and the condition.
        super.init(numInputs: valueCount + 1 + parameterCount + 1, requiredContext: [.wasmFunction])
    }

    var parameterCount: Int { numInputs - valueCount - 2 }
}

final class WasmBranchOnNull: WasmOperation {
    override var opcode: Opcode { .wasmBranchOnNull(self) }

    init(parameterCount: Int) {
        // The inputs are the label, the arguments and the reference.
        // The outputs are the non-null reference and the arguments (with branch target types).
        super.init(
            numInputs: 1 + parameterCount + 1, numOutputs: parameterCount + 1,
            requiredContext: [.wasmFunction])
    }

    var parameterCount: Int { numInputs - 2 }
}

final class WasmBranchOnCast: WasmOperation {
    override var opcode: Opcode { .wasmBranchOnCast(self) }
    let targetType: ILType

    init(parameterCount: Int, targetRefType: ILType) {
        self.targetType = targetRefType
        // Inputs: label, args, ref, type definition
        // Outputs: args, original ref
        super.init(
            numInputs: 1 + parameterCount + 1 + targetType.requiredInputCount(),
            numOutputs: parameterCount + 1,
            requiredContext: [.wasmFunction])
    }

    var parameterCount: Int { numInputs - 2 - targetType.requiredInputCount() }
}

final class WasmBranchOnCastFail: WasmOperation {
    override var opcode: Opcode { .wasmBranchOnCastFail(self) }
    let targetType: ILType

    init(parameterCount: Int, targetRefType: ILType) {
        self.targetType = targetRefType
        // Inputs: label, args, ref, type definition
        // Outputs: args, targetRef
        super.init(
            numInputs: 1 + parameterCount + 1 + targetType.requiredInputCount(),
            numOutputs: parameterCount + 1,
            requiredContext: [.wasmFunction])
    }

    var parameterCount: Int { numInputs - 2 - targetType.requiredInputCount() }
}

final class WasmBranchOnCastDescEq: WasmOperation {
    override var opcode: Opcode { .wasmBranchOnCastDescEq(self) }
    let targetType: ILType

    init(parameterCount: Int, targetRefType: ILType) {
        self.targetType = targetRefType
        // Inputs: label, args, structRef, descriptorRef
        // Outputs: args, original ref
        super.init(
            numInputs: 1 + parameterCount + 2,
            numOutputs: parameterCount + 1,
            requiredContext: [.wasmFunction])
    }

    var parameterCount: Int { numInputs - 3 }
}

final class WasmBranchOnCastDescEqFail: WasmOperation {
    override var opcode: Opcode { .wasmBranchOnCastDescEqFail(self) }
    let targetType: ILType

    init(parameterCount: Int, targetRefType: ILType) {
        self.targetType = targetRefType
        // Inputs: label, args, structRef, descriptorRef
        // Outputs: args, targetRef
        super.init(
            numInputs: 1 + parameterCount + 2,
            numOutputs: parameterCount + 1,
            requiredContext: [.wasmFunction])
    }

    var parameterCount: Int { numInputs - 3 }
}

final class WasmBranchOnNonNull: WasmOperation {
    override var opcode: Opcode { .wasmBranchOnNonNull(self) }

    init(parameterCount: Int) {
        // The inputs are the label, the arguments and the reference.
        // The outputs are the arguments again (with branch target types).
        super.init(
            numInputs: 1 + parameterCount + 1, numOutputs: parameterCount,
            requiredContext: [.wasmFunction])
    }

    var parameterCount: Int { numInputs - 2 }
}

// TODO: make this comprehensive, currently only works for locals, or assumes every thing it reassigns to is a local.
// This should be doable in the lifter, where we can see what we reassign to.
final class WasmReassign: WasmOperation {
    override var opcode: Opcode { .wasmReassign(self) }

    init() {
        super.init(numInputs: 2, attributes: [.isNotInputMutable], requiredContext: [.wasmFunction])
    }
}

//
// Fuzzilli Wasm Instructions.
// These are internal, such that we have more information in the IL for mutation.
// They should all require at least .wasm.
//

final class BeginWasmFunction: WasmOperation {
    override var opcode: Opcode { .beginWasmFunction(self) }

    init(parameterCount: Int) {
        super.init(
            numInputs: 1, numInnerOutputs: 1 + parameterCount, attributes: [.isBlockStart],
            requiredContext: [.wasm], contextOpened: [.wasmFunction])
    }

    var parameterCount: Int { numInnerOutputs - 1 }
}

final class EndWasmFunction: WasmOperation {
    override var opcode: Opcode { .endWasmFunction(self) }

    init(outputCount: Int) {
        super.init(
            numInputs: 1 + outputCount, numOutputs: 1, attributes: [.isBlockEnd],
            requiredContext: [.wasmFunction])
    }

    var outputCount: Int { numInputs - 1 }
}

/// This class is used to indicate nops in the wasm world, this makes handling of minimization much easier.
final class WasmNop: WasmOperation {
    let outputType: ILType
    let innerOutputTypes: [ILType]

    override var opcode: Opcode { .wasmNop(self) }
    init(outputType: ILType, innerOutputTypes: [ILType]) {
        self.outputType = outputType
        self.innerOutputTypes = innerOutputTypes
        super.init(
            numOutputs: outputType != .nothing ? 1 : 0, numInnerOutputs: innerOutputTypes.count,
            attributes: [.isInternal, .isNop], requiredContext: [.wasmFunction])
    }
}

final class WasmUnreachable: WasmOperation {
    override var opcode: Opcode { .wasmUnreachable(self) }
    init() {
        super.init(attributes: [], requiredContext: [.wasmFunction])
    }
}

final class ConstSimd128: WasmOperation {
    override var opcode: Opcode { .constSimd128(self) }
    let value: [UInt8]

    init(value: [UInt8]) {
        self.value = value
        super.init(numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

// This array must be kept in sync with the Comparator Enum in operations.proto
public enum WasmSimd128CompareOpKind {
    case iKind(value: WasmIntegerCompareOpKind)
    case fKind(value: WasmFloatCompareOpKind)

    func toInt() -> Int {
        switch self {
        case .iKind(let value):
            return Int(value.rawValue)
        case .fKind(let value):
            return Int(value.rawValue)
        }
    }
}

extension WasmSimd128CompareOpKind: CustomStringConvertible {
    public var description: String {
        switch self {
        case .iKind(let value):
            return "\(value)"
        case .fKind(let value):
            return "\(value)"
        }
    }
}

public enum WasmSimd128Shape: UInt8, CaseIterable {
    case i8x16 = 0
    case i16x8 = 1
    case i32x4 = 2
    case i64x2 = 3
    case f32x4 = 4
    case f64x2 = 5

    func isFloat() -> Bool {
        switch self {
        case .i8x16,
            .i16x8,
            .i32x4,
            .i64x2:
            return false
        case .f32x4,
            .f64x2:
            return true
        }
    }
}

final class WasmSimd128Compare: WasmOperation {
    override var opcode: Opcode { .wasmSimd128Compare(self) }
    let shape: WasmSimd128Shape
    let compareOpKind: WasmSimd128CompareOpKind

    init(shape: WasmSimd128Shape, compareOpKind: WasmSimd128CompareOpKind) {
        self.shape = shape
        self.compareOpKind = compareOpKind
        super.init(
            numInputs: 2, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

public enum WasmSimd128IntegerUnOpKind: Int, CaseIterable {
    // The offsets are added to a base value for each shape:
    // i8x16: 0x5C + offset
    // i16x8: 0x7C + offset
    // i32x4: 0x9C + offset
    // i64x2: 0xBC + offset
    case extadd_pairwise_i8x16_s = 0
    case extadd_pairwise_i8x16_u = 1
    case extadd_pairwise_i16x8_s = -30
    case extadd_pairwise_i16x8_u = -29
    // Shape-agnostic v128.* operations are pinned to .i8x16 (base 0x5C).
    case not = -15  // 0x4D (v128.not)
    case any_true = -9  // 0x53 (v128.any_true)
    case abs = 4
    case neg = 5
    case popcnt = 6
    case all_true = 7
    case bitmask = 8
    case extend_low_s = 11
    case extend_high_s = 12
    case extend_low_u = 13
    case extend_high_u = 14

    case trunc_sat_f32x4_s = 92
    case trunc_sat_f32x4_u = 93
    case trunc_sat_f64x2_s_zero = 96
    case trunc_sat_f64x2_u_zero = 97

    case relaxed_trunc_f32x4_s = 101
    case relaxed_trunc_f32x4_u = 102
    case relaxed_trunc_f64x2_s_zero = 103
    case relaxed_trunc_f64x2_u_zero = 104

    func isValidForShape(shape: WasmSimd128Shape) -> Bool {
        if shape.isFloat() { return false }
        switch self {
        case .extadd_pairwise_i8x16_s: return shape == .i16x8
        case .extadd_pairwise_i8x16_u: return shape == .i16x8
        case .extadd_pairwise_i16x8_s: return shape == .i32x4
        case .extadd_pairwise_i16x8_u: return shape == .i32x4
        case .not: return shape == .i8x16
        case .any_true: return shape == .i8x16
        case .abs: return true
        case .neg: return true
        case .popcnt: return shape == .i8x16
        case .all_true: return true
        case .bitmask: return true
        case .extend_low_s: return shape != .i8x16
        case .extend_high_s: return shape != .i8x16
        case .extend_low_u: return shape != .i8x16
        case .extend_high_u: return shape != .i8x16

        case .trunc_sat_f32x4_s: return shape == .i32x4
        case .trunc_sat_f32x4_u: return shape == .i32x4
        case .trunc_sat_f64x2_s_zero: return shape == .i32x4
        case .trunc_sat_f64x2_u_zero: return shape == .i32x4

        case .relaxed_trunc_f32x4_s: return shape == .i32x4
        case .relaxed_trunc_f32x4_u: return shape == .i32x4
        case .relaxed_trunc_f64x2_s_zero: return shape == .i32x4
        case .relaxed_trunc_f64x2_u_zero: return shape == .i32x4
        }
    }

    func outputType() -> ILType {
        switch self {
        case .any_true, .all_true, .bitmask:
            // Tests and bitmasks produce a boolean i32 result.
            return .wasmi32
        default:
            return .wasmSimd128
        }
    }
}

final class WasmSimd128IntegerUnOp: WasmOperation {
    override var opcode: Opcode { .wasmSimd128IntegerUnOp(self) }
    let shape: WasmSimd128Shape
    let unOpKind: WasmSimd128IntegerUnOpKind

    init(shape: WasmSimd128Shape, unOpKind: WasmSimd128IntegerUnOpKind) {
        assert(unOpKind.isValidForShape(shape: shape))
        self.shape = shape
        self.unOpKind = unOpKind
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

public enum WasmSimd128IntegerBinOpKind: Int, CaseIterable {
    // The offsets are added to a base value for each shape:
    // i8x16: 0x5C + offset
    // i16x8: 0x7C + offset
    // i32x4: 0x9C + offset
    // i64x2: 0xBC + offset
    case swizzle = -78  // 0x0E (i8x16.swizzle)
    // Shape-agnostic v128.* operations are pinned to .i8x16 (base 0x5C).
    case and = -14  // 0x4E (v128.and)
    case andnot = -13  // 0x4F (v128.andnot)
    case or = -12  // 0x50 (v128.or)
    case xor = -11  // 0x51 (v128.xor)
    case q15mulr_sat_s = 6
    case narrow_s = 9
    case narrow_u = 10

    case shl = 15
    case shr_s = 16
    case shr_u = 17
    case add = 18
    case add_sat_s = 19
    case add_sat_u = 20
    case sub = 21
    case sub_sat_s = 22
    case sub_sat_u = 23

    case mul = 25
    case min_s = 26
    case min_u = 27
    case max_s = 28
    case max_u = 29
    case dot_i16x8_s = 30
    case avgr_u = 31
    case extmul_low_s = 32
    case extmul_high_s = 33
    case extmul_low_u = 34
    case extmul_high_u = 35

    case relaxed_q15_mulr_s = 149
    case relaxed_dot_i8x16_i7x16_s = 150

    case relaxed_swizzle = 164

    func isShift() -> Bool {
        switch self {
        case .shl, .shr_s, .shr_u:
            return true
        default:
            return false
        }
    }

    func isValidForShape(shape: WasmSimd128Shape) -> Bool {
        if shape.isFloat() { return false }
        switch self {
        case .swizzle, .and, .andnot, .or, .xor: return shape == .i8x16
        case .q15mulr_sat_s: return shape == .i16x8
        case .narrow_s: return shape == .i8x16 || shape == .i16x8
        case .narrow_u: return shape == .i8x16 || shape == .i16x8
        case .shl: return true
        case .shr_s: return true
        case .shr_u: return true
        case .add: return true
        case .add_sat_s: return shape == .i8x16 || shape == .i16x8
        case .add_sat_u: return shape == .i8x16 || shape == .i16x8
        case .sub: return true
        case .sub_sat_s: return shape == .i8x16 || shape == .i16x8
        case .sub_sat_u: return shape == .i8x16 || shape == .i16x8
        case .mul: return shape != .i8x16
        case .min_s: return shape != .i64x2
        case .min_u: return shape != .i64x2
        case .max_s: return shape != .i64x2
        case .max_u: return shape != .i64x2
        case .dot_i16x8_s: return shape == .i32x4
        case .avgr_u: return shape == .i8x16 || shape == .i16x8
        case .extmul_low_s: return shape != .i8x16
        case .extmul_high_s: return shape != .i8x16
        case .extmul_low_u: return shape != .i8x16
        case .extmul_high_u: return shape != .i8x16

        case .relaxed_q15_mulr_s: return shape == .i16x8
        case .relaxed_dot_i8x16_i7x16_s: return shape == .i16x8
        case .relaxed_swizzle: return shape == .i8x16
        }
    }
}

final class WasmSimd128IntegerBinOp: WasmOperation {
    override var opcode: Opcode { .wasmSimd128IntegerBinOp(self) }
    let shape: WasmSimd128Shape
    let binOpKind: WasmSimd128IntegerBinOpKind

    init(shape: WasmSimd128Shape, binOpKind: WasmSimd128IntegerBinOpKind) {
        assert(binOpKind.isValidForShape(shape: shape))
        self.shape = shape
        self.binOpKind = binOpKind
        super.init(
            numInputs: 2, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

public enum WasmSimd128IntegerTernaryOpKind: Int, CaseIterable {
    // i8x16: 0x100 + offset
    // i16x8: 0x101 + offset
    // i32x4: 0x102 + offset
    // i64x2: 0x103 + offset

    // Shape-agnostic v128.bitselect is pinned to .i8x16 (base 0x100).
    case bitselect = -174  // 0x52 (v128.bitselect)
    case relaxed_laneselect = 9
    case relaxed_dot_i8x16_i7x16_add_s = 17

    func isValidForShape(shape: WasmSimd128Shape) -> Bool {
        if shape.isFloat() { return false }
        switch self {
        case .bitselect: return shape == .i8x16
        case .relaxed_laneselect: return true
        case .relaxed_dot_i8x16_i7x16_add_s: return shape == .i32x4
        }
    }
}

final class WasmSimd128IntegerTernaryOp: WasmOperation {
    override var opcode: Opcode { .wasmSimd128IntegerTernaryOp(self) }
    let shape: WasmSimd128Shape
    let ternaryOpKind: WasmSimd128IntegerTernaryOpKind

    init(shape: WasmSimd128Shape, ternaryOpKind: WasmSimd128IntegerTernaryOpKind) {
        assert(ternaryOpKind.isValidForShape(shape: shape))
        self.shape = shape
        self.ternaryOpKind = ternaryOpKind
        super.init(
            numInputs: 3, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

public enum WasmSimd128FloatUnOpKind: Int, CaseIterable {
    case ceil
    case floor
    case trunc
    case nearest
    case abs
    case neg
    case sqrt
    case demote_f64x2_zero
    case convert_i32x4_s
    case convert_i32x4_u
    case promote_low_f32x4
    case convert_low_i32x4_s
    case convert_low_i32x4_u

    func isValidForShape(shape: WasmSimd128Shape) -> Bool {
        if !shape.isFloat() { return false }
        switch self {
        case .ceil, .floor, .trunc, .nearest, .abs, .neg, .sqrt:
            return true
        case .demote_f64x2_zero, .convert_i32x4_s, .convert_i32x4_u:
            return shape == .f32x4
        case .promote_low_f32x4, .convert_low_i32x4_s, .convert_low_i32x4_u:
            return shape == .f64x2
        }
    }
}

final class WasmSimd128FloatUnOp: WasmOperation {
    override var opcode: Opcode { .wasmSimd128FloatUnOp(self) }
    let shape: WasmSimd128Shape
    let unOpKind: WasmSimd128FloatUnOpKind

    init(shape: WasmSimd128Shape, unOpKind: WasmSimd128FloatUnOpKind) {
        assert(unOpKind.isValidForShape(shape: shape))
        self.shape = shape
        self.unOpKind = unOpKind
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

public enum WasmSimd128FloatBinOpKind: Int, CaseIterable {
    // The offsets are added to a base value for each shape:
    // f32x4: 0xE4 + offset
    // f64x2: 0xF0 + offset
    case add = 0
    case sub = 1
    case mul = 2
    case div = 3
    case min = 4
    case max = 5
    case pmin = 6
    case pmax = 7

    // f32x4: 0x100 + offset
    // f64x2: 0x102 + offset
    case relaxed_min = 13
    case relaxed_max = 14

    func isValidForShape(shape: WasmSimd128Shape) -> Bool {
        return shape.isFloat()
    }

    func isRelaxed() -> Bool {
        return self == .relaxed_min || self == .relaxed_max
    }
}

final class WasmSimd128FloatBinOp: WasmOperation {
    override var opcode: Opcode { .wasmSimd128FloatBinOp(self) }
    let shape: WasmSimd128Shape
    let binOpKind: WasmSimd128FloatBinOpKind

    init(shape: WasmSimd128Shape, binOpKind: WasmSimd128FloatBinOpKind) {
        assert(binOpKind.isValidForShape(shape: shape))
        self.shape = shape
        self.binOpKind = binOpKind
        super.init(
            numInputs: 2, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }

    func getOpcode() -> Int {
        let base =
            if binOpKind.isRelaxed() {
                shape == .f32x4 ? 0x100 : 0x102
            } else {
                shape == .f32x4 ? 0xE4 : 0xF0
            }
        return base + binOpKind.rawValue
    }
}

public enum WasmSimd128FloatTernaryOpKind: Int, CaseIterable {
    // f32x4: 0x100 + offset
    // f64x2: 0x102 + offset
    case madd = 5
    case nmadd = 6

    func isValidForShape(shape: WasmSimd128Shape) -> Bool {
        return shape.isFloat()
    }
}

final class WasmSimd128FloatTernaryOp: WasmOperation {
    override var opcode: Opcode { .wasmSimd128FloatTernaryOp(self) }
    let shape: WasmSimd128Shape
    let ternaryOpKind: WasmSimd128FloatTernaryOpKind

    init(shape: WasmSimd128Shape, ternaryOpKind: WasmSimd128FloatTernaryOpKind) {
        assert(ternaryOpKind.isValidForShape(shape: shape))
        self.shape = shape
        self.ternaryOpKind = ternaryOpKind
        super.init(
            numInputs: 3, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class WasmSimdSplat: WasmOperation {
    enum Kind: UInt8, CaseIterable {
        case I8x16 = 0x0F
        case I16x8 = 0x10
        case I32x4 = 0x11
        case I64x2 = 0x12
        case F32x4 = 0x13
        case F64x2 = 0x14

        func laneType() -> ILType {
            switch self {
            case .I8x16, .I16x8, .I32x4:
                return .wasmi32
            case .I64x2:
                return .wasmi64
            case .F32x4:
                return .wasmf32
            case .F64x2:
                return .wasmf64
            }
        }
    }

    override var opcode: Opcode { .wasmSimdSplat(self) }
    let kind: Kind

    init(_ kind: Kind) {
        self.kind = kind
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class WasmSimdExtractLane: WasmOperation {
    enum Kind: UInt8, CaseIterable {
        case I8x16S = 0x15
        case I8x16U = 0x16
        case I16x8S = 0x18
        case I16x8U = 0x19
        case I32x4 = 0x1B
        case I64x2 = 0x1D
        case F32x4 = 0x1F
        case F64x2 = 0x21

        func laneType() -> ILType {
            switch self {
            case .I8x16S, .I8x16U, .I16x8S, .I16x8U, .I32x4:
                return .wasmi32
            case .I64x2:
                return .wasmi64
            case .F32x4:
                return .wasmf32
            case .F64x2:
                return .wasmf64
            }
        }

        func laneCount() -> Int {
            switch self {
            case .I8x16S, .I8x16U:
                return 16
            case .I16x8S, .I16x8U:
                return 8
            case .I32x4, .F32x4:
                return 4
            case .I64x2, .F64x2:
                return 2
            }
        }
    }

    override var opcode: Opcode { .wasmSimdExtractLane(self) }
    let kind: Kind
    let lane: Int

    init(kind: Kind, lane: Int) {
        self.kind = kind
        self.lane = lane
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class WasmSimdReplaceLane: WasmOperation {
    enum Kind: UInt8, CaseIterable {
        case I8x16 = 0x17
        case I16x8 = 0x1A
        case I32x4 = 0x1C
        case I64x2 = 0x1E
        case F32x4 = 0x20
        case F64x2 = 0x22

        func laneCount() -> Int {
            switch self {
            case .I8x16:
                return 16
            case .I16x8:
                return 8
            case .I32x4, .F32x4:
                return 4
            case .I64x2, .F64x2:
                return 2
            }
        }

        func laneType() -> ILType {
            switch self {
            case .I8x16, .I16x8, .I32x4:
                return .wasmi32
            case .I64x2:
                return .wasmi64
            case .F32x4:
                return .wasmf32
            case .F64x2:
                return .wasmf64
            }
        }
    }

    override var opcode: Opcode { .wasmSimdReplaceLane(self) }
    let kind: Kind
    let lane: Int

    init(kind: Kind, lane: Int) {
        self.kind = kind
        self.lane = lane
        super.init(
            numInputs: 2, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class WasmSimdStoreLane: WasmOperation {
    enum Kind: UInt8, CaseIterable {
        case Store8 = 0x58
        case Store16 = 0x59
        case Store32 = 0x5A
        case Store64 = 0x5B

        func laneCount() -> Int {
            switch self {
            case .Store8:
                return 16
            case .Store16:
                return 8
            case .Store32:
                return 4
            case .Store64:
                return 2
            }
        }
    }

    override var opcode: Opcode { .wasmSimdStoreLane(self) }
    let kind: Kind
    let staticOffset: UInt64
    let lane: Int

    init(kind: Kind, staticOffset: UInt64, lane: Int) {
        self.kind = kind
        self.staticOffset = staticOffset
        self.lane = lane
        super.init(numInputs: 3, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class WasmSimdLoadLane: WasmOperation {
    enum Kind: UInt8, CaseIterable {
        case Load8 = 0x54
        case Load16 = 0x55
        case Load32 = 0x56
        case Load64 = 0x57

        func laneCount() -> Int {
            switch self {
            case .Load8:
                return 16
            case .Load16:
                return 8
            case .Load32:
                return 4
            case .Load64:
                return 2
            }
        }
    }

    override var opcode: Opcode { .wasmSimdLoadLane(self) }
    let kind: Kind
    let staticOffset: UInt64
    let lane: Int

    init(kind: Kind, staticOffset: UInt64, lane: Int) {
        self.kind = kind
        self.staticOffset = staticOffset
        self.lane = lane
        super.init(
            numInputs: 3, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class WasmSimdLoad: WasmOperation {
    enum Kind: UInt8, CaseIterable {
        case LoadS128 = 0x00
        case Load8x8S = 0x01
        case Load8x8U = 0x02
        case Load16x4S = 0x03
        case Load16x4U = 0x04
        case Load32x2S = 0x05
        case Load32x2U = 0x06
        case Load8Splat = 0x07
        case Load16Splat = 0x08
        case Load32Splat = 0x09
        case Load64Splat = 0x0A
        case Load32Zero = 0x5C
        case Load64Zero = 0x5D
    }

    override var opcode: Opcode { .wasmSimdLoad(self) }

    let kind: Kind
    let staticOffset: UInt64

    init(kind: Kind, staticOffset: UInt64) {
        self.kind = kind
        self.staticOffset = staticOffset
        super.init(
            numInputs: 2, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class WasmSimdShuffle: WasmOperation {
    override var opcode: Opcode { .wasmSimdShuffle(self) }
    let value: [UInt8]

    init(value: [UInt8]) {
        assert(value.count == 16 && value.allSatisfy { $0 < 32 })
        self.value = value
        super.init(
            numInputs: 2, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }

    static func randomLaneMask() -> [UInt8] {
        let laneBytes = chooseUniform(from: [1, 2, 4, 8])
        let maxLane = (probability(0.25) ? 16 : 32) / laneBytes
        return (0..<(16 / laneBytes)).flatMap { _ in
            let base = UInt8(Int.random(in: 0..<maxLane) * laneBytes)
            return (0..<UInt8(laneBytes)).map { base + $0 }
        }
    }
}

final class WasmArrayNew: WasmOperation {
    override var opcode: Opcode { .wasmArrayNew(self) }

    init() {
        // The inputs are the array type, the initial element value, and the array size.
        super.init(numInputs: 3, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmArrayNewFixed: WasmOperation {
    override var opcode: Opcode { .wasmArrayNewFixed(self) }

    let size: Int

    init(size: Int) {
        self.size = size
        super.init(
            numInputs: 1 + size, numOutputs: 1, firstVariadicInput: 1, attributes: [.isVariadic],
            requiredContext: [.wasmFunction])
    }
}

final class WasmArrayNewDefault: WasmOperation {
    override var opcode: Opcode { .wasmArrayNewDefault(self) }

    init() {
        super.init(numInputs: 2, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmArrayNewData: WasmOperation {
    override var opcode: Opcode { .wasmArrayNewData(self) }

    init() {
        // The inputs are the array type, the data segment, the data segment offset, and the array size.
        super.init(numInputs: 4, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmArrayNewElem: WasmOperation {
    override var opcode: Opcode { .wasmArrayNewElem(self) }

    init() {
        // The inputs are the array type, the element segment, the element segment offset, and the array size.
        super.init(numInputs: 4, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmArrayLen: WasmOperation {
    override var opcode: Opcode { .wasmArrayLen(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmArrayGet: WasmOperation {
    override var opcode: Opcode { .wasmArrayGet(self) }
    // For packed types this flag indicates whether to use signed or zero extension.
    let isSigned: Bool

    init(isSigned: Bool) {
        self.isSigned = isSigned
        super.init(
            numInputs: 2, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class WasmArraySet: WasmOperation {
    override var opcode: Opcode { .wasmArraySet(self) }

    init() {
        super.init(numInputs: 3, numOutputs: 0, requiredContext: [.wasmFunction])
    }
}

final class WasmArrayInitData: WasmOperation {
    override var opcode: Opcode { .wasmArrayInitData(self) }

    init() {
        // The inputs are the array reference, the array index, the data segment, the data segment offset, and the size.
        super.init(numInputs: 5, numOutputs: 0, requiredContext: [.wasmFunction])
    }
}

final class WasmArrayInitElem: WasmOperation {
    override var opcode: Opcode { .wasmArrayInitElem(self) }

    init() {
        // The inputs are the array reference, the array index, the element segment, the element segment offset, and the size.
        super.init(numInputs: 5, numOutputs: 0, requiredContext: [.wasmFunction])
    }
}

final class WasmStructNew: WasmOperation {
    override var opcode: Opcode { .wasmStructNew(self) }

    init(fieldCount: Int) {
        // The inputs are the struct type definition and the field values.
        super.init(numInputs: fieldCount + 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmStructNewDefault: WasmOperation {
    override var opcode: Opcode { .wasmStructNewDefault(self) }

    init() {
        // The input is the struct type definition.
        super.init(numInputs: 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmStructNewDefaultDesc: WasmOperation {
    override var opcode: Opcode { .wasmStructNewDefaultDesc(self) }

    init() {
        // The inputs are the struct type definition and a descriptor reference.
        super.init(numInputs: 2, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmStructNewDesc: WasmOperation {
    override var opcode: Opcode { .wasmStructNewDesc(self) }

    init(fieldCount: Int) {
        // The inputs are the struct type definition, the field values, and a descriptor reference.
        super.init(numInputs: fieldCount + 2, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmRefGetDesc: WasmOperation {
    override var opcode: Opcode { .wasmRefGetDesc(self) }

    init() {
        // The input is the struct reference.
        super.init(numInputs: 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmStructGet: WasmOperation {
    override var opcode: Opcode { .wasmStructGet(self) }
    let fieldIndex: Int
    // For packed types this flag indicates whether to use signed or zero extension.
    let isSigned: Bool

    init(fieldIndex: Int, isSigned: Bool) {
        self.fieldIndex = fieldIndex
        self.isSigned = isSigned
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class WasmStructSet: WasmOperation {
    override var opcode: Opcode { .wasmStructSet(self) }
    let fieldIndex: Int

    init(fieldIndex: Int) {
        self.fieldIndex = fieldIndex
        super.init(numInputs: 2, numOutputs: 0, requiredContext: [.wasmFunction])
    }
}

final class WasmRefNull: WasmOperation {
    override var opcode: Opcode { .wasmRefNull(self) }

    let type: ILType?  // Only present if this operation has no input.

    init(type: ILType?) {
        self.type = type
        assert(type == nil || type!.requiredInputCount() == 0)
        super.init(numInputs: type == nil ? 1 : 0, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmRefIsNull: WasmOperation {
    override var opcode: Opcode { .wasmRefIsNull(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmRefAsNonNull: WasmOperation {
    override var opcode: Opcode { .wasmRefAsNonNull(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmRefFunc: WasmOperation {
    override var opcode: Opcode { .wasmRefFunc(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmRefEq: WasmOperation {
    override var opcode: Opcode { .wasmRefEq(self) }

    init() {
        super.init(numInputs: 2, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmRefI31: WasmOperation {
    override var opcode: Opcode { .wasmRefI31(self) }
    let isShared: Bool

    init(isShared: Bool) {
        self.isShared = isShared
        super.init(numInputs: 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmI31Get: WasmOperation {
    override var opcode: Opcode { .wasmI31Get(self) }
    let isSigned: Bool

    init(isSigned: Bool) {
        self.isSigned = isSigned
        super.init(
            numInputs: 1, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class WasmAnyConvertExtern: WasmOperation {
    override var opcode: Opcode { .wasmAnyConvertExtern(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmExternConvertAny: WasmOperation {
    override var opcode: Opcode { .wasmExternConvertAny(self) }

    init() {
        super.init(numInputs: 1, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

final class WasmRefTest: WasmOperation {
    override var opcode: Opcode { .wasmRefTest(self) }
    let type: ILType

    init(refType: ILType) {
        self.type = refType
        super.init(
            numInputs: 1 + type.requiredInputCount(), numOutputs: 1,
            attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class WasmRefCast: WasmOperation {
    override var opcode: Opcode { .wasmRefCast(self) }
    let type: ILType
    init(refType: ILType) {
        self.type = refType
        super.init(
            numInputs: 1 + type.requiredInputCount(), numOutputs: 1,
            requiredContext: [.wasmFunction])
    }
}

final class WasmRefCastDescEq: WasmOperation {
    override var opcode: Opcode { .wasmRefCastDescEq(self) }
    let type: ILType
    init(refType: ILType) {
        self.type = refType
        // The inputs are the source struct reference and the descriptor reference.
        // The target struct type is implicitly determined by the descriptor's describes type.
        super.init(
            numInputs: 2, numOutputs: 1,
            requiredContext: [.wasmFunction])
    }
}

/// An atomic load from Wasm memory.
/// The accessed address is base + offset.
final class WasmAtomicLoad: WasmOperation {
    override var opcode: Opcode { .wasmAtomicLoad(self) }

    /// The type of the loaded value.
    let loadType: WasmAtomicLoadType
    /// The static offset from the base address.
    let offset: UInt64
    /// The memory ordering of the load.
    let ordering: WasmMemoryOrdering

    init(
        loadType: WasmAtomicLoadType, offset: UInt64,
        ordering: WasmMemoryOrdering = .sequentiallyConsistent
    ) {
        self.loadType = loadType
        self.offset = offset
        self.ordering = ordering
        super.init(
            numInputs: 2, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

/// An atomic store to Wasm memory.
/// The accessed address is base + offset.
final class WasmAtomicStore: WasmOperation {
    override var opcode: Opcode { .wasmAtomicStore(self) }

    /// The type of the stored value.
    let storeType: WasmAtomicStoreType
    /// The static offset from the base address.
    let offset: UInt64
    /// The memory ordering of the store.
    let ordering: WasmMemoryOrdering

    init(
        storeType: WasmAtomicStoreType, offset: UInt64,
        ordering: WasmMemoryOrdering = .sequentiallyConsistent
    ) {
        self.storeType = storeType
        self.offset = offset
        self.ordering = ordering
        super.init(
            numInputs: 3, numOutputs: 0, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class WasmAtomicRMW: WasmOperation {
    override var opcode: Opcode { .wasmAtomicRMW(self) }

    let op: WasmAtomicRMWType
    let offset: UInt64
    let ordering: WasmMemoryOrdering

    init(
        op: WasmAtomicRMWType, offset: UInt64,
        ordering: WasmMemoryOrdering = .sequentiallyConsistent
    ) {
        self.op = op
        self.offset = offset
        self.ordering = ordering
        super.init(
            numInputs: 3, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

public enum WasmAtomicCmpxchgType: UInt8, CaseIterable {
    case i32Cmpxchg = 0x48
    case i64Cmpxchg = 0x49
    case i32Cmpxchg8U = 0x4a
    case i32Cmpxchg16U = 0x4b
    case i64Cmpxchg8U = 0x4c
    case i64Cmpxchg16U = 0x4d
    case i64Cmpxchg32U = 0x4e

    func type() -> ILType {
        switch self {
        case .i32Cmpxchg, .i32Cmpxchg8U, .i32Cmpxchg16U:
            return .wasmi32
        case .i64Cmpxchg, .i64Cmpxchg8U, .i64Cmpxchg16U, .i64Cmpxchg32U:
            return .wasmi64
        }
    }

    func naturalAlignment() -> Int64 {
        switch self {
        case .i32Cmpxchg8U, .i64Cmpxchg8U:
            return 1
        case .i32Cmpxchg16U, .i64Cmpxchg16U:
            return 2
        case .i32Cmpxchg, .i64Cmpxchg32U:
            return 4
        case .i64Cmpxchg:
            return 8
        }
    }
}

final class WasmAtomicCmpxchg: WasmOperation {
    override var opcode: Opcode { .wasmAtomicCmpxchg(self) }

    let op: WasmAtomicCmpxchgType
    let offset: UInt64
    let ordering: WasmMemoryOrdering

    init(
        op: WasmAtomicCmpxchgType, offset: UInt64,
        ordering: WasmMemoryOrdering = .sequentiallyConsistent
    ) {
        self.op = op
        self.offset = offset
        self.ordering = ordering
        super.init(
            numInputs: 4, numOutputs: 1, attributes: [.isMutable], requiredContext: [.wasmFunction])
    }
}

final class WasmDefineAdHocSignatureType: WasmOperation {
    override var opcode: Opcode { .wasmDefineAdHocSignatureType(self) }
    let signature: WasmSignature

    init(signature: WasmSignature) {
        self.signature = signature
        let numInputs = (signature.outputTypes + signature.parameterTypes).map {
            $0.requiredInputCount()
        }.reduce(0) { $0 + $1 }
        super.init(numInputs: numInputs, numOutputs: 1, requiredContext: [.wasmFunction])
    }
}

// Same as WasmDefineAdHocSignatureType but not on the .wasmFunction context but .wasm (module).
// This is needed in cases where we aren't in the JS context any more but need a Wasm signature.
// TODO(mliedtke): We should explore alternative options. Right now this is a much better compromise
// than failing often to generate operations that require a signature, e.g. something simple like a
// Wasm function.
final class WasmDefineAdHocModuleSignatureType: WasmOperation {
    override var opcode: Opcode { .wasmDefineAdHocModuleSignatureType(self) }
    let signature: WasmSignature

    init(signature: WasmSignature) {
        self.signature = signature
        let numInputs = (signature.outputTypes + signature.parameterTypes).map {
            $0.requiredInputCount()
        }.reduce(0) { $0 + $1 }
        super.init(numInputs: numInputs, numOutputs: 1, requiredContext: [.wasm])
    }
}
