// Copyright 2026 Google LLC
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

/// V8 runtime natives (`%...` / `%_...`) emitted by Fuzzilli's V8 profiles.
///
/// Raw values are V8's native names without the leading `%` (e.g. `"WasmTierUpFunction"`,
/// `"_DeoptimizeNow"`). Call sites should emit natives through `ProgramBuilder.v8Native`.
public enum V8RuntimeNative: String, CaseIterable {
    case allocateHeapNumberWithValue = "AllocateHeapNumberWithValue"
    case arrayBufferDetach = "ArrayBufferDetach"
    case arrayBufferSetDetachKey = "ArrayBufferSetDetachKey"
    case baselineOsr = "BaselineOsr"
    case compileBaseline = "CompileBaseline"
    case deoptimizeFunction = "DeoptimizeFunction"
    case deoptimizeNow = "DeoptimizeNow"
    case inlineDeoptimizeNow = "_DeoptimizeNow"
    case disableEagerInlining = "DisableEagerInlining"
    case flushLiftoffCode = "FlushLiftoffCode"
    case getHoleNaN = "GetHoleNaN"
    case getUndefinedNaN = "GetUndefinedNaN"
    case getUndetectable = "GetUndetectable"
    case heapObjectVerify = "HeapObjectVerify"
    case leakHole = "LeakHole"
    case majorGCForCompilerTesting = "MajorGCForCompilerTesting"
    case neverOptimizeFunction = "NeverOptimizeFunction"
    case optimizeFunctionOnNextCall = "OptimizeFunctionOnNextCall"
    case optimizeMaglevOnNextCall = "OptimizeMaglevOnNextCall"
    case optimizeOsr = "OptimizeOsr"
    case prepareFunctionForOptimization = "PrepareFunctionForOptimization"
    case scheduleGCInStackCheck = "ScheduleGCInStackCheck"
    case setAllocationTimeout = "SetAllocationTimeout"
    case setDispatchTableGCInterval = "SetDispatchTableGCInterval"
    case setForceSlowPath = "SetForceSlowPath"
    case shareObject = "ShareObject"
    case simulateNewspaceFull = "SimulateNewspaceFull"
    case wasmArray = "WasmArray"
    case wasmEnterDebugging = "WasmEnterDebugging"
    case wasmLeaveDebugging = "WasmLeaveDebugging"
    case wasmStruct = "WasmStruct"
    case wasmTierUpFunction = "WasmTierUpFunction"
    case wasmTriggerCodeGC = "WasmTriggerCodeGC"

    /// Additional `d8` flag required for this native to be enabled under `--fuzzing`, if any.
    public var requiredFlag: String? {
        switch self {
        case .leakHole:
            return "--hole-fuzzing"
        default:
            return nil
        }
    }
}

/// Typed helper for emitting V8 `%`-syntax runtime native calls on a `ProgramBuilder`.
public struct V8NativesBuilder {
    private let b: ProgramBuilder

    fileprivate init(_ b: ProgramBuilder) {
        self.b = b
    }

    private func emit(
        _ native: V8RuntimeNative,
        args: [Variable] = [],
        literalArgs: [String] = []
    ) {
        let formattedArgs =
            (Array(repeating: "%@", count: args.count) + literalArgs).joined(separator: ", ")
        b.eval("%\(native.rawValue)(\(formattedArgs))", with: args)
    }

    private func emitWithOutput(
        _ native: V8RuntimeNative,
        args: [Variable] = [],
        literalArgs: [String] = []
    ) -> Variable {
        let formattedArgs =
            (Array(repeating: "%@", count: args.count) + literalArgs).joined(separator: ", ")
        return b.eval("%\(native.rawValue)(\(formattedArgs))", with: args, hasOutput: true)!
    }

    @discardableResult
    public func allocateHeapNumberWithValue(_ value: Variable) -> Variable {
        emitWithOutput(.allocateHeapNumberWithValue, args: [value])
    }

    public func arrayBufferDetach(_ buffer: Variable, _ key: Variable? = nil) {
        emit(.arrayBufferDetach, args: key.map { [buffer, $0] } ?? [buffer])
    }

    public func arrayBufferSetDetachKey(_ buffer: Variable, _ key: Variable) {
        emit(.arrayBufferSetDetachKey, args: [buffer, key])
    }

    public func baselineOsr() {
        emit(.baselineOsr)
    }

    public func compileBaseline(_ f: Variable) {
        emit(.compileBaseline, args: [f])
    }

    public func deoptimizeFunction(_ f: Variable) {
        emit(.deoptimizeFunction, args: [f])
    }

    public func deoptimizeNow() {
        emit(.deoptimizeNow)
    }

    public func inlineDeoptimizeNow() {
        emit(.inlineDeoptimizeNow)
    }

    public func disableEagerInlining(_ f: Variable) {
        emit(.disableEagerInlining, args: [f])
    }

    public func flushLiftoffCode() {
        emit(.flushLiftoffCode)
    }

    @discardableResult
    public func getHoleNaN() -> Variable {
        emitWithOutput(.getHoleNaN)
    }

    @discardableResult
    public func getUndefinedNaN() -> Variable {
        emitWithOutput(.getUndefinedNaN)
    }

    @discardableResult
    public func getUndetectable() -> Variable {
        emitWithOutput(.getUndetectable)
    }

    public func heapObjectVerify(_ obj: Variable) {
        emit(.heapObjectVerify, args: [obj])
    }

    @discardableResult
    public func leakHole() -> Variable {
        emitWithOutput(.leakHole)
    }

    public func majorGCForCompilerTesting() {
        emit(.majorGCForCompilerTesting)
    }

    public func neverOptimizeFunction(_ f: Variable) {
        emit(.neverOptimizeFunction, args: [f])
    }

    public func optimizeFunctionOnNextCall(_ f: Variable) {
        emit(.optimizeFunctionOnNextCall, args: [f])
    }

    public func optimizeMaglevOnNextCall(_ f: Variable) {
        emit(.optimizeMaglevOnNextCall, args: [f])
    }

    public func optimizeOsr(_ depth: Variable? = nil) {
        emit(.optimizeOsr, args: depth.map { [$0] } ?? [])
    }

    public func prepareFunctionForOptimization(_ f: Variable) {
        emit(.prepareFunctionForOptimization, args: [f])
    }

    public func scheduleGCInStackCheck() {
        emit(.scheduleGCInStackCheck)
    }

    public func setAllocationTimeout(_ interval: Variable, _ timeout: Variable) {
        emit(.setAllocationTimeout, args: [interval, timeout])
    }

    public func setDispatchTableGCInterval(_ interval: Variable) {
        emit(.setDispatchTableGCInterval, args: [interval])
    }

    public func setForceSlowPath(_ enabled: Bool) {
        emit(.setForceSlowPath, literalArgs: [enabled ? "true" : "false"])
    }

    @discardableResult
    public func shareObject(_ obj: Variable) -> Variable {
        emitWithOutput(.shareObject, args: [obj])
    }

    public func simulateNewspaceFull() {
        emit(.simulateNewspaceFull)
    }

    @discardableResult
    public func wasmArray() -> Variable {
        emitWithOutput(.wasmArray)
    }

    public func wasmEnterDebugging() {
        emit(.wasmEnterDebugging)
    }

    public func wasmLeaveDebugging() {
        emit(.wasmLeaveDebugging)
    }

    @discardableResult
    public func wasmStruct() -> Variable {
        emitWithOutput(.wasmStruct)
    }

    public func wasmTierUpFunction(_ f: Variable) {
        emit(.wasmTierUpFunction, args: [f])
    }

    public func wasmTriggerCodeGC() {
        emit(.wasmTriggerCodeGC)
    }
}

extension ProgramBuilder {
    /// Typed namespace for emitting V8 `%`-syntax runtime natives.
    public var v8Native: V8NativesBuilder {
        V8NativesBuilder(self)
    }
}
