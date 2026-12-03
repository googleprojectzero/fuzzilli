# 14 — WebAssembly support

## 1. Purpose

Fuzzilli can fuzz WebAssembly engines. It generates Wasm modules inside
JavaScript programs. The JavaScript program creates the module, calls its
exports, and passes values between JavaScript and Wasm. This subsystem spans
several files.

## 2. The model of a Wasm module

A Wasm module is a block in FuzzIL. The block starts with a `BeginWasmModule`
operation and ends with an `EndWasmModule` operation. Inside the block, the
fuzzer defines functions, globals, memories, tables, and tags.

The program builder builds a module with `buildWasmModule`. It builds a type
group with `wasmDefineTypeGroup`. These create the block structure, and a
closure fills the body. See [document 03](03-program-builder.md).

## 3. The Wasm operations

The file
[`WasmOperations.swift`](../Sources/Fuzzilli/FuzzIL/WasmOperations.swift) defines
the Wasm operations. The base class is `WasmOperation`. There are more than 200
Wasm operations. The groups are these:

- **Constants** — `Consti32`, `Consti64`, `Constf32`, `Constf64`,
  `ConstSimd128`.
- **Numeric operations** — the binary, unary, and compare operations for each
  numeric type, and the conversions between types.
- **Control flow** — `WasmBeginBlock`, `WasmBeginLoop`, `WasmBeginIf`,
  `WasmBranch`, `WasmBranchIf`, `WasmBranchTable`, and the try-catch operations.
- **Memory and table** — the load, store, size, grow, fill, copy, and init
  operations.
- **Globals** — `WasmDefineGlobal`, `WasmLoadGlobal`, `WasmStoreGlobal`.
- **Calls** — `WasmCallDirect`, `WasmCallIndirect`, `WasmCallRef`, `WasmJsCall`.
- **Garbage collection** — the struct, array, and reference operations, and the
  type-definition operations.
- **SIMD** — the 128-bit vector operations.
- **JavaScript strings** — the `WasmJSString` operations for the string
  built-in proposal.

A Wasm operation needs the `wasm` or `wasmFunction` context. A type-definition
operation needs the `wasmTypeGroup` context. See [document 01](01-fuzzil-language.md).

## 4. The Wasm type system

The type system models the Wasm value types and the reference types. The value
types are `.wasmi32`, `.wasmi64`, `.wasmf32`, `.wasmf64`, and `.wasmSimd128`. The
reference types model the garbage-collection proposal, with struct types, array
types, signature types, and the abstract heap types. See
[document 02](02-type-system.md).

The Wasm type system needs strict typing. A Wasm operation must receive inputs
of the exact type. The code generators use the `.strict` input mode. The
`InputMutator` has special rules for Wasm. See [document 05](05-mutators.md).

## 5. The type groups

A Wasm recursive type group defines mutually recursive types. The typer tracks
the type groups and their dependencies. The `JSTyper` records a self-reference
and a forward reference and resolves them at the end of the group. See
[document 02](02-type-system.md).

## 6. The module interface

The `WasmModuleInterface` (see
[`WasmModuleInterface.swift`](../Sources/Fuzzilli/FuzzIL/WasmModuleInterface.swift))
records the imports and the definitions of a module. The module imports every
object that it uses but does not define. The module exports its imports and its
definitions with stable names. See [document 02](02-type-system.md).

## 7. The Wasm lifter

The `WasmLifter` (see
[`WasmLifter.swift`](../Sources/Fuzzilli/Lifting/WasmLifter.swift)) encodes a
Wasm module into the Wasm binary format. The JavaScript lifter calls the Wasm
lifter for each module block. The JavaScript lifter then emits the module bytes
and a `WebAssembly` construction.

### 7.1 The sections

The lifter builds the standard Wasm sections: the type section, the import
section, the function section, the table section, the memory section, the global
section, the export section, and the code section. The lifter uses the module
interface to build the import and export sections.

### 7.2 The compile errors

A mutation in the JavaScript part can invalidate the Wasm part. For example, a
reassignment can change the type of an import. The lifter raises a `CompileError`
in such a case, for example `unknownImportType`, `invalidInput`, or
`missingTypeInformation`. The fuzzer handles the error and drops the program.

### 7.3 The LEB128 encoding

The Wasm format uses the LEB128 variable-length integer encoding. The struct
`Leb128` (see [`Util/Leb128.swift`](../Sources/Fuzzilli/Util/Leb128.swift))
provides the signed and unsigned encoding.

## 8. The Binaryen integration

Fuzzilli can use the Binaryen `wasm-opt` tool. The tool generates and mutates
raw Wasm modules.

### 8.1 The runner

`BinaryenRunner` (see
[`Util/BinaryenRunner.swift`](../Sources/Fuzzilli/Util/BinaryenRunner.swift))
runs `wasm-opt` with temporary files. It passes feature flags. It returns the
output bytes.

### 8.2 The raw module

A `RawWasmModule` operation holds Wasm bytes and metadata. The
`BinaryenWasmGenerator` (see
[`CodeGen/BinaryenWasmGenerator.swift`](../Sources/Fuzzilli/CodeGen/BinaryenWasmGenerator.swift))
creates a raw module. The `BinaryenWasmMutator` mutates a raw module with
`wasm-opt`. See [document 05](05-mutators.md).

The fuzzer enables the Binaryen integration only when the command-line flag
`--wasmOptPath` gives a path to the tool.

## 9. The enablement

The command-line flag `--wasm` turns on the Wasm support. When Wasm is off, the
fuzzer removes the Wasm code generators and the Wasm program templates. A corpus
program that needs Wasm is not imported when Wasm is off; the fuzzer can store it
in a separate directory. See [document 00](00-overview.md).
