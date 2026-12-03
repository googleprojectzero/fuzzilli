# 03 — The program builder

## 1. Purpose

The `ProgramBuilder` is the central API that builds FuzzIL code. Every mutator,
code generator, and template uses a program builder. The builder keeps the code
valid as it grows. The source file is
[`Base/ProgramBuilder.swift`](../Sources/Fuzzilli/Base/ProgramBuilder.swift).
It is the largest file in Fuzzilli.

## 2. The builder state

The builder holds the code that it builds. It also holds the analyzers that keep
the code valid:

- A `ContextAnalyzer` tracks the current context. The property `context` reads
  it.
- The `scopes` stack and the `variablesInScope` array track the visible
  variables.
- A `JSTyper` tracks the type of each variable. See
  [document 02](02-type-system.md).
- The `hiddenVariables` set tracks variables that the builder hides from random
  selection.

The builder makes a new program with `fuzzer.makeBuilder`. The method
`finalize` returns the finished program and resets the builder.

## 3. The variable selection

The code generators need input variables. The builder offers many selection
methods:

- `randomJsVariable()` — any visible JavaScript variable.
- `randomVariable(ofType:)` — a variable of exactly the given type.
- `randomVariable(forUseAs:)` — a variable that the fuzzer can use as the given
  type. This is the type-aware method. It can return a variable of unknown type.
- `randomVariable(preferablyNotOfType:)` — a variable that avoids a type.

The builder can hide a variable with `hide`. A hidden variable does not appear
in random selection. This prevents, for example, a function from calling itself
during its own definition.

## 4. The type access

The builder answers type queries through its typer:

- `type(of:)` — the current type of a variable.
- `type(ofProperty:on:)` — the type of a property on a variable.

A code generator reads the type to make correct code. For example, a method-call
generator reads the available methods on an object.

## 5. The adopt mechanism

A mutator copies instructions from one program into another. The builder uses
"adoption" for this. The method `adopt(_ variable:)` maps a variable of the old
program to a variable of the new program. The method `adopt(_ instr:)` copies a
whole instruction with its variables mapped.

A call to `adopting { ... }` sets up a mapping for the block. The input mutator
and the splice mutator, for example, use this mechanism.

## 6. The code building

The method `build(n:by:)` is the heart of random code generation. The parameter
`n` is a rough budget of instructions. The parameter `by` is a `BuildingMode`:

- `.generating` — run code generators.
- `.splicing` — copy code from a corpus program.
- `.generatingAndSplicing` — choose one of the two at random.

### 6.1 The build loop

The method `build` runs a loop until the budget is empty. In each step:

1. The method chooses a mode. If the corpus is empty, it must generate.
2. In the generate mode, the method picks a code generator and runs it.
3. In the splice mode, the method picks a corpus program and splices from it.
4. The method subtracts the emitted instruction count from the budget.
5. The method counts consecutive failures. After ten failures, it stops.

### 6.2 The context-aware generator choice

A code generator needs a specific context, for example `.wasmFunction`. The
current context may be different, for example `.javascript`. The builder solves
this with the `ContextGraph`. See section 9.

If the budget is low, the builder picks a generator that fits the current
context directly. If the budget is high, the builder can pick a generator for a
reachable context. The builder then wraps the generator in other generators
that open the needed context. This is the "synthetic generator".

### 6.3 The build log

In debug builds, the builder keeps a `BuildLog`. The log records each generator
run and its outcome. The log also checks that each generator produces the types
that it promised. This check finds bugs in the generators.

## 7. The splice operation

The method `splice(from:)` copies a part of another program into the current
program. The splice keeps only the instructions that are needed for the chosen
output. The splice remaps the variables with the adopt mechanism. The splice
respects the context, so it does not copy code that is not valid at the current
point.

## 8. The high-level build methods

The builder offers a build method for each language feature. A build method
takes a Swift closure for the block body. The examples are these:

- `buildPlainFunction`, `buildArrowFunction`, `buildAsyncFunction`,
  `buildGeneratorFunction`, and `buildConstructor`.
- `buildIf`, `buildIfElse`, and `buildSwitch`.
- `buildWhileLoop`, `buildDoWhileLoop`, `buildForLoop`, `buildForInOfLoop`, and
  `buildRepeatLoop`.
- `buildTryCatchFinally`.
- `buildObjectLiteral` and `buildClassDefinition`.
- `buildCodeString` and `buildBlockStatement`.
- `buildWasmModule`. See [document 14](14-wasm.md).
- `buildBundleModule`, `buildBundleModuleEntryPoint`, and
  `buildPendingBundleModule` for bundles.

A build method emits the block-start operation, runs the closure, and emits the
block-end operation. This design makes it easy to write a code generator in a
few lines of Swift.

## 9. The context graph

The `ContextGraph` (see
[`Base/ContextGraph.swift`](../Sources/Fuzzilli/Base/ContextGraph.swift))
is a graph of contexts. A node is a context. An edge is a transition that a code
generator provides. The fuzzer builds the graph from the active code generators.

### 9.1 The edges

An edge goes from a context to another context. A `GeneratorEdge` holds every
code generator that provides that edge. The edge also holds a weight. The weight
is the maximum number of generator parts for that edge.

### 9.2 The path search

The method `getShortestPath` finds the shortest path between two contexts. It
uses a breadth-first search with the edge weights. The method
`getReachableContexts` finds every context that is reachable from a context.

The build method uses the graph to go from the current context to a target
context. For example, the graph finds a path from `.javascript` to
`.wasmFunction` through a `BeginWasmModule` generator and a `BeginWasmFunction`
generator.

## 10. The prefix and values

A new program has no variables. A code generator needs input variables. The
method `buildPrefix` makes some initial variables. The method `buildValues`
runs the generators that are marked `useInPrefix` until there are enough
variables.

Only a value generator has the `useInPrefix` flag. A value generator takes no
inputs and produces at least one value. See [document 04](04-code-generation.md).

## 11. The generator runtime data

A code generator can have several parts. The parts of one generator share data
through `GeneratorRuntimeData`. A part pushes a variable with a key. A later part
pops the variable with the same key. The data is a stack per key. This lets one
generator open a block in one part and close it in a later part.
