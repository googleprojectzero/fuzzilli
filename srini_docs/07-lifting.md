# 07 — Lifting

## 1. Purpose

Lifting translates a FuzzIL program into a target language. The result is text.
The fuzzer runs this text in the target engine. The source files are in
[`Sources/Fuzzilli/Lifting/`](../Sources/Fuzzilli/Lifting/).

## 2. The lifter protocol

The `Lifter` protocol (see
[`Lifter.swift`](../Sources/Fuzzilli/Lifting/Lifter.swift)) has one method:

```swift
func lift(_ program: Program, withOptions options: LiftingOptions) -> String
```

The `LiftingOptions` option set controls the output. The options are
`includeComments` and `includeLineNumbers`.

Fuzzilli has two lifters:

- `JavaScriptLifter` produces JavaScript. The fuzzer uses it for execution.
- `FuzzILLifter` produces FuzzIL text. The fuzzer uses it for debugging.

## 3. The expression model

The JavaScript lifter does not emit a statement for every instruction. Instead,
it builds expressions and inlines them where possible. This makes the output
compact and natural.

### 3.1 The expression type

An `ExpressionType` (see
[`Expression.swift`](../Sources/Fuzzilli/Lifting/Expression.swift)) describes a
kind of JavaScript expression. It holds a precedence, an associativity, and a
characteristic. The lifter defines an expression type for each syntax form, for
example a call, a binary operation, or a member access.

### 3.2 The characteristic

An expression is `pure` or `effectful`:

- A **pure** expression has no side effects. The lifter can inline it many
  times and across blocks.
- An **effectful** expression can have side effects. The lifter can inline it
  only once, only in the same block, and only if no other effectful expression
  comes between the expression and its use.

### 3.3 The bracket rules

The method `needsBrackets` decides when an expression needs parentheses. It
compares the precedence and the associativity of the two expressions. This keeps
the output correct and short.

## 4. The script writer

The `ScriptWriter` (see
[`ScriptWriter.swift`](../Sources/Fuzzilli/Lifting/ScriptWriter.swift)) builds
the output text line by line. It tracks the indentation level. It can strip
comments and add line numbers. It can split long lines, but not for JavaScript,
because a split could change the meaning.

## 5. The JavaScript lifter

The `JavaScriptLifter` (see
[`JavaScriptLifter.swift`](../Sources/Fuzzilli/Lifting/JavaScriptLifter.swift))
is the main lifter. It holds a code prefix, a code suffix, an ECMAScript
version, and the environment model.

### 5.1 The lift process

The method `lift` does these steps:

1. It runs a `DefUseAnalyzer` on the program.
2. It scans for special operations: `Explore`, `Probe`, `Fixup`,
   `BeginWasmModule`, and `RawWasmModule`. These need special prefix code.
3. It collects the reserved names from named variables and named functions.
4. If the program has a Wasm module, it makes a `JSTyper` for the type
   information.
5. It makes a `JavaScriptWriter`.
6. It walks the code and lifts each instruction.

### 5.2 The instruction lift

The lift step is a large switch over the opcode. For each operation, the lifter
builds an expression or emits a statement. For example:

- `LoadInteger` builds a numeric literal expression.
- `BinaryOperation` builds a binary expression.
- `CallMethod` builds a call expression.
- `BeginIf` emits an `if` statement and increases the indentation.

### 5.3 The JavaScript writer and inlining

The inner `JavaScriptWriter` struct manages the output and the variables. It
offers these methods:

- `declare` — give a FuzzIL variable a JavaScript identifier.
- `assign` — set a variable to an expression. It can inline the expression.
- `reassign` — reassign a variable. It can inline the reassignment once into the
  next use.
- `retrieve` — get the expressions for a list of variables.
- `emit` and `emitBlock` — write a line or a block of text.

The writer keeps pending expressions. It emits a pending expression only when a
later instruction uses it, or when an effectful expression forces the order. The
reassignment inlining is careful: it inlines a reassignment once, and it uses
the identifier for the later uses.

### 5.4 The ECMAScript version

The enum `ECMAScriptVersion` sets the target version. A profile sets the version
for its target engine.

## 6. The special lifting helpers

Four files hold the JavaScript code templates for the special operations:

- [`JavaScriptExploreLifting.swift`](../Sources/Fuzzilli/Lifting/JavaScriptExploreLifting.swift)
  — the run-time code for the `Explore` operation.
- [`JavaScriptProbeLifting.swift`](../Sources/Fuzzilli/Lifting/JavaScriptProbeLifting.swift)
  — the run-time code for the `Probe` operation.
- [`JavaScriptFixupLifting.swift`](../Sources/Fuzzilli/Lifting/JavaScriptFixupLifting.swift)
  — the run-time code for the `Fixup` operation.
- [`JavaScriptRuntimeAssistedMutatorLifting.swift`](../Sources/Fuzzilli/Lifting/JavaScriptRuntimeAssistedMutatorLifting.swift)
  — the shared `Action` model for the runtime-assisted mutators.

See [document 05](05-mutators.md) for the runtime-assisted mutators.

The file
[`JSExpressions.swift`](../Sources/Fuzzilli/Lifting/JSExpressions.swift) defines
the JavaScript expression types with their precedence and associativity.

## 7. The FuzzIL lifter

The `FuzzILLifter` (see
[`FuzzILLifter.swift`](../Sources/Fuzzilli/Lifting/FuzzILLifter.swift)) produces
a text form of FuzzIL. It writes one line per instruction. Each line shows the
output variables, the operation, and the input variables. The `FuzzILLifter`
helps a developer to read and debug a program. The `Program.description`
property uses it.

## 8. The Wasm lifter

The `WasmLifter` (see
[`WasmLifter.swift`](../Sources/Fuzzilli/Lifting/WasmLifter.swift)) produces a
Wasm binary module, not text. It encodes the FuzzIL Wasm operations into the
Wasm binary format. The JavaScript lifter calls the Wasm lifter for a
`BeginWasmModule` block. The JavaScript lifter then emits the module bytes and a
`WebAssembly.Module` construction. See [document 14](14-wasm.md).
