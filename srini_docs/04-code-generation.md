# 04 — Code generation and templates

## 1. Purpose

A code generator creates a small piece of FuzzIL code. A program template
creates a whole program. The program builder runs these to make new code. The
source files are in [`Sources/Fuzzilli/CodeGen/`](../Sources/Fuzzilli/CodeGen/).

## 2. The code generator

A `CodeGenerator` (see
[`CodeGenerator.swift`](../Sources/Fuzzilli/CodeGen/CodeGenerator.swift)) is a
named rule. A generator takes input variables, runs a Swift closure, and emits
FuzzIL instructions.

A generator declares this data:

- A name, for example `"MethodCallGenerator"`.
- The inputs that it needs, as a `GeneratorStub.Inputs` value.
- The types that it produces, as a list of constraints.
- The context that it needs, as a `ContextRequirement`.
- The context that it provides, as a list of `Context` values.
- A flag, `useInPrefix`, for value generators.

### 2.1 The input modes

A generator input has a mode:

- **`.loose`** — the generator prefers the given type, but it can accept any
  type, even an unknown type. This keeps most variables usable.
- **`.strict`** — the generator accepts only a variable of the exact type. Wasm
  generators use this mode, because Wasm needs correct types.

The convenience helpers are `.one`, `.two`, `.preferred(...)`, `.required(...)`,
and `.requiredComplex(...)`.

### 2.2 The generator parts

A generator can have several parts. Each part is a `GeneratorStub`. A part can
open a context, and a later part can run in that context. The parts share data
through the generator runtime data. See [document 03](03-program-builder.md).

The method `run(in:with:)` runs one stub. It measures the number of emitted
instructions and records the count in the contributor statistics.

### 2.3 The context requirement

A `ContextRequirement` is one of two cases:

- `.single(context)` — the generator needs one context.
- `.either([context, ...])` — the generator needs any one of several contexts.

The method `satisfied(by:)` tests the requirement against the current context.

## 3. The built-in code generators

The file
[`CodeGenerators.swift`](../Sources/Fuzzilli/CodeGen/CodeGenerators.swift)
defines the list `CodeGenerators`. There are about 105 built-in generators. The
groups are these:

- **Value generators** — `IntegerGenerator`, `FloatGenerator`,
  `StringGenerator`, `ArrayGenerator`, `TypedArrayGenerator`,
  `ClassDefinitionGenerator`, and more. These have `useInPrefix: true`.
- **Builtin generators** — `BuiltinGenerator`, `BuiltinObjectInstanceGenerator`,
  and the Temporal and Intl generators.
- **Property generators** — the get, set, update, and configure generators for
  properties and elements.
- **Call generators** — the function-call, method-call, and constructor
  generators.
- **Control-flow generators** — the if, loop, switch, and try-catch generators.
- **Wasm generators** — in a separate file. See section 7.

### 3.1 The value generator rules

A value generator has these rules:

- It must run with no visible variables.
- Together the value generators must cover the interesting types.
- It must produce values with a statically known type.
- It should produce several different values of the same type.

The constant `GeneratorStub.numberOfValuesToGenerateByValueGenerators` is the
target count of values.

## 4. The code generator weights

The file
[`CodeGeneratorWeights.swift`](../Sources/Fuzzilli/CodeGen/CodeGeneratorWeights.swift)
holds the default weight of each generator. The weight controls how often the
builder picks the generator. For example, `IntegerGenerator` has the weight 20,
and `MapGenerator` has the weight 1.

A startup check confirms that every generator has a weight. The fuzzer stops if
a weight is missing.

## 5. The weighted list

A `WeightedList` (see
[`Util/WeightedList.swift`](../Sources/Fuzzilli/Util/WeightedList.swift))
holds elements with weights. The method `randomElement` returns an element with
a probability proportional to its weight. The fuzzer stores its generators,
mutators, templates, and engines in weighted lists.

## 6. The program template

A `ProgramTemplate` (see
[`ProgramTemplate.swift`](../Sources/Fuzzilli/CodeGen/ProgramTemplate.swift))
builds a whole program with a closure. The `HybridEngine` uses templates. See
[document 06](06-engines.md).

A `WasmProgramTemplate` is a subclass. It marks a template that uses Wasm. The
fuzzer removes these templates when Wasm is off.

### 6.1 The built-in templates

The file
[`ProgramTemplates.swift`](../Sources/Fuzzilli/CodeGen/ProgramTemplates.swift)
defines the list `ProgramTemplates`. The examples are these:

- `Codegen100` and `Codegen50` — build a prefix and then generate code.
- `WasmCodegen50`, `WasmCodegen100`, and `MixedJsAndWasm1` — build a Wasm type
  group, a Wasm module, and surrounding JavaScript code.

The file
[`ProgramTemplateWeights.swift`](../Sources/Fuzzilli/CodeGen/ProgramTemplateWeights.swift)
holds the weight of each template.

## 7. The Wasm code generation

The file
[`WasmCodeGenerators.swift`](../Sources/Fuzzilli/CodeGen/WasmCodeGenerators.swift)
holds the Wasm code generators. These build Wasm modules, Wasm functions, Wasm
numeric operations, Wasm memory and table operations, and the garbage-collection
types. The file
[`WasmPrototypeConfiguration.swift`](../Sources/Fuzzilli/CodeGen/WasmPrototypeConfiguration.swift)
holds the generator and encoder for the Wasm JavaScript-interop prototype
configuration. See [document 14](14-wasm.md).

The file
[`BinaryenWasmGenerator.swift`](../Sources/Fuzzilli/CodeGen/BinaryenWasmGenerator.swift)
holds a generator that makes a raw Wasm module with the Binaryen tool. See
[document 14](14-wasm.md).
