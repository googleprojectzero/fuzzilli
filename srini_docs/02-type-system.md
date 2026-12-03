# 02 — The type system

## 1. Purpose

The type system models the types of values in a FuzzIL program. The fuzzer uses
the type system for two tasks:

1. To find a variable of a required type during code generation. For example, a
   method-call generator needs an object, because only an object has methods.
2. To find the possible actions on a value. For example, the fuzzer can call a
   value that is a function.

The source files are
[`TypeSystem.swift`](../Sources/Fuzzilli/FuzzIL/TypeSystem.swift) and
[`JSTyper.swift`](../Sources/Fuzzilli/FuzzIL/JSTyper.swift).

## 2. The ILType structure

`ILType` is the type of a value. It is a value type (a struct). Internally, an
`ILType` is two bitsets:

- The **definite type** states what the value definitely is.
- The **possible type** states what the value could be.

A union type is a type where the possible type is larger than the definite type.

### 2.1 The base types

The base types are these:

- `.undefined`, `.integer`, `.bigint`, `.float`, `.boolean`, `.string`,
  `.regexp`.
- `.object(ofGroup:withProperties:withMethods:)` — a value with properties and
  methods, and an optional group name.
- `.function(signature:)` — a value that the fuzzer can call.
- `.constructor(signature:)` — a value that the fuzzer can construct.
- `.iterable` — a value that the fuzzer can iterate.

There are also special types:

- `.jsAnything` — the union of all JavaScript types.
- `.wasmAnything` — the union of all WebAssembly types.
- `.nothing` — the empty type.
- `.number` is `.integer | .float`. `.primitive` adds `.string` and `.boolean`.

### 2.2 The Wasm types

The type system also models WebAssembly types. The Wasm types include
`.wasmi32`, `.wasmi64`, `.wasmf32`, `.wasmf64`, `.wasmSimd128`, the packed types
`.wasmPackedI8` and `.wasmPackedI16`, and the reference types. See
[document 14](14-wasm.md) for the Wasm type model.

## 3. The type operations

The type system has three operations on types:

1. **Union (`|`)** — the result is one of the two types. The fuzzer uses this
   after a conditional branch or a reassignment.
2. **Intersection (`&`)** — the result is the common part of the two types. The
   query `MayBe` uses this. The intersection creates no new type.
3. **Merge (`+`)** — the result is both types at the same time. A JavaScript
   function is a merge of `.function` and `.constructor`. A string is a merge of
   `.string` and an object type.

## 4. The subsumption relation

The type system defines an "is a" relation. The relation uses the operators
`>=` and `Is`. A type `T1` subsumes a type `T2` when every instance of `T2` is
also an instance of `T1`. The examples are these:

- `.jsAnything` subsumes every JavaScript type.
- `.object()` subsumes every object type.
- `.object(withProperties: ["foo"])` subsumes every object that also has `foo`.
- `.object(ofGroup: G)` subsumes every object of the group `G`.
- `.primitive` subsumes `.integer`, `.float`, and `.string`.

The relation is not symmetric. The code generator uses the relation to find a
variable that fits an input requirement.

## 5. The type extensions

An `ILType` can carry extra data in an extension object. The subclasses of
`TypeExtension` and `WasmTypeExtension` hold the extra data. The examples are
these:

- `WasmFunctionDefinition`, `WasmGlobalType`, `WasmTagType`, and
  `WasmLabelType`.
- `WasmTypeDefinition`, `WasmReferenceType`, and `HeapTypeInfo` for the Wasm
  garbage-collection types.
- `WasmMemoryType`, `WasmTableType`, `WasmDataSegmentType`, and
  `WasmElementSegmentType`.

## 6. The signature and the parameters

A `Signature` describes a function. It holds a list of parameters and a return
type. A `Parameter` is one of these:

- `.plain(type)` — a normal parameter.
- a rest parameter or an optional parameter.

The `ParameterList` holds the parameters of a subroutine. The fuzzer uses the
signature to pick arguments for a call.

## 7. The JSTyper

`JSTyper` performs static type inference. It is an `Analyzer`. It walks a
program and computes the type of each variable at each point. The program
builder uses the typer during code generation. The lifter uses the typer for
Wasm modules.

### 7.1 The typer state

The typer holds this state:

- The current type of each visible variable, in an `AnalyzerState`.
- The parameter types of each subroutine, keyed by the start index.
- The active function definitions, in a stack.
- The dynamic object groups, in an `ObjectGroupManager`.
- The Wasm type groups, their dependencies, and the Wasm module interfaces.

### 7.2 The analyze method

The method `analyze(_ instr:)` is a large switch over the opcode. For each
operation, the method updates the types. The examples are these:

- `LoadInteger` sets the output type to `.integer`.
- `GetProperty` sets the output to the inferred type of the property.
- `CallFunction` sets the output to the inferred return type.
- `BeginPlainFunction` sets the output to a function type with the signature.
- A `Reassign` operation unions the old type with the new type.

### 7.3 The inference queries

The typer answers queries about types. The queries are these:

- `type(of:)` — the current type of a variable.
- `inferPropertyType(of:on:)` — the type of a property on an object.
- `inferMethodSignatures(of:on:)` — the signatures of a method on an object.
- `inferConstructedType(of:)` — the type that a constructor produces.

For a known object group, the typer reads the type from the environment model.
See [document 12](12-environment.md).

## 8. The dynamic object groups

A program can define its own object groups, for example a class, an object
literal, or a Wasm module. The `ObjectGroupManager` tracks these groups while
the typer analyzes the program.

The manager holds a stack of active object groups and a stack of active class
definitions. The method `finalize` closes the most recent group and returns its
type. A dynamic group has a name with a special prefix, for example `_fuzz_`.

## 9. The Wasm module interface

A `WasmModuleInterface` (see
[`WasmModuleInterface.swift`](../Sources/Fuzzilli/FuzzIL/WasmModuleInterface.swift))
records the imports and the definitions of a Wasm module. The typer builds the
interface while it analyzes a Wasm module.

A module imports every table, memory, global, function, and tag that it uses
but does not define. A module exports its imports and its definitions. The
interface gives each export a name, for example `wf0` for the first defined
function or `iwt1` for the second imported table.

The lifter builds the import and export sections of the module from this
interface. The interface keeps the typer's view of the exports in sync with the
real exports.
