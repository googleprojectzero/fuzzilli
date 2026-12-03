# 05 — The mutators

## 1. Purpose

A mutator takes a program and makes a new program. The mutators are the primary
source of new programs during the main fuzzing phase. The source files are in
[`Sources/Fuzzilli/Mutators/`](../Sources/Fuzzilli/Mutators/).

## 2. The mutator base class

`Mutator` (see [`Mutator.swift`](../Sources/Fuzzilli/Mutators/Mutator.swift)) is
the base class. It is a `Contributor`, so the fuzzer tracks its statistics. The
public method `mutate(_:for:)` does these steps:

1. It makes a program builder for the parent program.
2. It records a trace header for inspection.
3. It calls the overridden method `mutate(_:using:for:)`.
4. It records this mutator as a contributor to the new program.
5. It returns the new program, or `nil` on failure.

A mutator returns `nil` when it cannot change the program. The engine then tries
a different mutator.

## 3. The instruction mutator base class

`BaseInstructionMutator` (see
[`BaseInstructionMutator.swift`](../Sources/Fuzzilli/Mutators/BaseInstructionMutator.swift))
is a base class for mutators that work on single instructions. It does these
steps:

1. It calls `beginMutation` for setup.
2. It finds every instruction that `canMutate` accepts.
3. It picks a random subset of these instructions.
4. It copies the program with `adopting`, and it mutates the chosen
   instructions.

A subclass overrides `canMutate` and `mutate`. The field
`maxSimultaneousMutations` controls the subset size.

## 4. The mutator settings

The file
[`MutatorSettings.swift`](../Sources/Fuzzilli/Mutators/MutatorSettings.swift)
holds shared constants:

- `defaultMaxSimultaneousMutations` is 7.
- `defaultMaxSimultaneousCodeGenerations` is 3.
- `defaultCodeGenerationAmount` is 5.
- `defaultWasmFunctionCodeGenerationAmount` is 10.

The comment in the file states the goal of a correctness rate near 75 percent. A
higher rate makes samples too similar. A lower rate makes too many samples
invalid.

## 5. The structural mutators

### 5.1 The InputMutator

The `InputMutator` changes the input variables of instructions. It has two
modes:

- `.loose` — it picks any visible JavaScript variable as a replacement.
- `.aware` — it picks a variable of a compatible type. It is twice as aggressive
  as the loose mode.

In a Wasm context, the mutator uses strict typing. It has special rules for Wasm
operations such as `WasmStructGet` and `WasmCallRef`, to keep the types correct.

### 5.2 The OperationMutator

The `OperationMutator` changes the operation of an instruction. It handles
mutable operations and variadic operations. For a mutable operation, it changes
a value, for example the integer of a `LoadInteger` or the pattern of a
`LoadRegExp`. For a variadic operation, it adds or removes an input. This is the
largest mutator, with a case for each opcode.

### 5.3 The CodeGenMutator

The `CodeGenMutator` inserts new code at random points. For each chosen point,
it runs `build(n:by:.generating)` with the default budget. It only runs where
there are enough visible variables and where the code is not dead.

### 5.4 The SpliceMutator

The `SpliceMutator` copies code from another corpus program. For each chosen
point, it runs `build(n:by:.splicing)`. It skips dead code and Wasm type-group
interiors.

### 5.5 The CombineMutator

The `CombineMutator` inserts a whole corpus program into the current program. It
inserts at a point where the context is correct.

### 5.6 The ConcatMutator

The `ConcatMutator` joins two programs end to end. It is a simpler version of
the combine mutator. The default fuzzer does not enable it.

### 5.7 The PropertyAccessorMutator

The `PropertyAccessorMutator` replaces a property definition with a getter and a
setter. The accessors can run arbitrary code on access. This triggers corner
cases in the target engine.

## 6. The runtime-assisted mutators

A runtime-assisted mutator uses feedback from a real run. The base class is
`RuntimeAssistedMutator` (see
[`RuntimeAssistedMutator.swift`](../Sources/Fuzzilli/Mutators/RuntimeAssistedMutator.swift)).
It does these three steps:

1. **Instrument** — it adds special operations to the program.
2. **Execute** — it runs the instrumented program and reads the output through
   the `fuzzout` channel.
3. **Process** — it reads the output and builds the final program.

A subclass overrides `instrument` and `process`. The method `isKnownRuntimeError`
ignores expected errors such as stack exhaustion and out-of-memory.

### 6.1 The ExplorationMutator

The `ExplorationMutator` explores what the fuzzer can do with a variable. The
precise type of a variable is often unknown at generation time. This mutator
finds the type at run time.

The mutator does these steps:

1. It inserts an `Explore` operation for selected variables.
2. The run inspects each variable at run time. It uses `typeof` and
   `Object.getOwnPropertyNames`. It selects a useful action, for example a
   property load or a method call.
3. The run reports each action through the `fuzzout` channel.
4. The mutator replaces each `Explore` operation with the concrete action.

The result program is deterministic. It no longer inspects objects at run time.
The lifting logic is in
[`Lifting/JavaScriptExploreLifting.swift`](../Sources/Fuzzilli/Lifting/JavaScriptExploreLifting.swift).

### 6.2 The ProbingMutator

The `ProbingMutator` finds which non-existent properties a program accesses on
an object. The mutator can then add these properties.

The mutator does these steps:

1. It inserts a `Probe` operation for selected variables.
2. The run replaces the object prototype with a `Proxy`. The proxy records every
   access to a non-existent property.
3. The run reports the property names through the `fuzzout` channel.
4. The mutator installs selected properties as a value or an accessor.

The lifting logic is in
[`Lifting/JavaScriptProbeLifting.swift`](../Sources/Fuzzilli/Lifting/JavaScriptProbeLifting.swift).

### 6.3 The FixupMutator

The `FixupMutator` fixes invalid or uninteresting code. Its main task is the
removal of unnecessary guards. A guard is a try-catch that protects an
operation. If an operation does not throw, the guard is not needed.

The mutator does these steps:

1. It converts fixable instructions into `Fixup` operations.
2. The run inspects each action. It can change the action, for example it can
   replace a non-existent property with an existent one. The run finds whether a
   guard is needed.
3. The run reports the modified actions.
4. The mutator replaces each `Fixup` operation with the modified action.

The `HybridEngine` uses the fixup mutator after code generation. The corpus
import also uses it. See [document 06](06-engines.md).

## 7. The BinaryenWasmMutator

The `BinaryenWasmMutator` mutates a raw Wasm module. It accepts a `RawWasmModule`
operation. It runs the Binaryen `wasm-opt` tool with a fuzzing flag on the
module bytes. It keeps the original metadata, such as the signatures and the
exports. The fuzzer enables this mutator only when a `wasm-opt` path is set. See
[document 14](14-wasm.md).

## 8. The default mutator set

The command-line driver builds the default mutator set with weights (see
[`FuzzilliCli/main.swift`](../Sources/FuzzilliCli/main.swift)):

| Mutator | Weight |
|---------|--------|
| `ExplorationMutator` | 3 |
| `CodeGenMutator` | 2 |
| `SpliceMutator` | 2 |
| `ProbingMutator` | 2 |
| `InputMutator(.loose)` | 2 |
| `InputMutator(.aware)` | 1 |
| `OperationMutator` | 1 |
| `PropertyAccessorMutator` | 1 |
| `CombineMutator` | 1 |

A profile can disable a mutator. The fuzzer adds the `BinaryenWasmMutator` when
`wasm-opt` is available.
