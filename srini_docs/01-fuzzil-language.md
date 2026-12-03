# 01 — The FuzzIL language

## 1. What FuzzIL is

FuzzIL is the intermediate language of Fuzzilli. The fuzzer generates,
mutates, stores, and minimizes FuzzIL code. The lifter translates FuzzIL code
into the target language.

FuzzIL has a property that makes fuzzing safe: a mutator keeps FuzzIL code
structurally valid with little effort. The source files for FuzzIL are in
[`Sources/Fuzzilli/FuzzIL/`](../Sources/Fuzzilli/FuzzIL/).

## 2. The core types

FuzzIL has five core data types. They form a layered structure:

| Type | File | Role |
|------|------|------|
| `Variable` | [`Variable.swift`](../Sources/Fuzzilli/FuzzIL/Variable.swift) | A value slot |
| `Operation` | [`Operation.swift`](../Sources/Fuzzilli/FuzzIL/Operation.swift) | A kind of action |
| `Instruction` | [`Instruction.swift`](../Sources/Fuzzilli/FuzzIL/Instruction.swift) | An operation plus its variables |
| `Code` | [`Code.swift`](../Sources/Fuzzilli/FuzzIL/Code.swift) | A list of instructions |
| `Program` | [`Program.swift`](../Sources/Fuzzilli/FuzzIL/Program.swift) | Code plus metadata |

## 3. The variable

A `Variable` is a slot for a value. A variable has a number. The fuzzer prints
a variable as `v` plus the number, for example `v3`.

A variable number is a `UInt16`. A program can therefore have at most 65536
variables. The code type holds this limit in `Code.maxNumberOfVariables`.

Variable numbers are local to one program. The same number in two programs
means two different things.

## 4. The operation

An `Operation` is one kind of action, for example "load an integer" or "call a
function". An operation does not hold program-specific data such as variables.
Two programs can therefore share one operation object.

An operation holds this fixed data:

- `numInputs` — the count of input variables.
- `numOutputs` — the count of output variables in the outer scope.
- `numInnerOutputs` — the count of output variables in the inner scope.
- `requiredContext` — the context that the operation needs.
- `contextOpened` — the context that the operation opens, if it is a block start.
- `attributes` — a set of flags.
- `opcode` — a value of the `Opcode` enum for fast type tests.

### 4.1 The attributes

The `Operation.Attributes` option set holds flags. The important flags are
these:

- `isMutable` — a mutator can change the operation in a useful way.
- `isCall` — the operation calls a subroutine.
- `isBlockStart` and `isBlockEnd` — the operation starts or ends a block.
- `isInternal` — the operation must not reach the corpus or the output.
- `isJump` — the operation is a jump, so the code after it is dead code.
- `isVariadic` — the operation can take a variable number of inputs.
- `isSingular` — only the first operation of this kind in a block runs.
- `propagatesSurroundingContext` — the block keeps the outer context active.
- `resumesSurroundingContext` — the block resumes the context from two levels up.
- `isNop` — the operation is a no-operation.
- `isNotInputMutable` — the input mutator must not change the inputs. Wasm
  operations use this flag to keep types correct.

### 4.2 The Nop operation

`Nop` is a special operation. It does nothing. A `Nop` can have pseudo-outputs.
These outputs are not visible and are not lifted. The minimizer uses `Nop` to
replace instructions, and it keeps the variable numbers contiguous.

## 5. The instruction

An `Instruction` is an operation together with its input and output variables.
The instruction stores the variables in one array, `inouts_`. The order in the
array is this:

1. The input variables, count `numInputs`.
2. The outer output variables, count `numOutputs`.
3. The inner output variables, count `numInnerOutputs`.

The instruction gives typed access to each group through computed properties,
for example `inputs`, `outputs`, `innerOutputs`, and `allOutputs`.

An instruction also stores its index in the code. The index is a `UInt16`. An
instruction that does not belong to a code has the index `UInt16.max`.

The instruction has many flag properties, for example `isBlock`, `isCall`,
`isJump`, and `isGuarded`. These properties read the attributes of the
operation. `isGuarded` is true when the operation is a `GuardableOperation` and
its guard is active.

## 6. The code

`Code` is a flat list of instructions. It conforms to the `Collection`
protocol. The code holds a flag, `isBundle`. A bundle holds several scripts or
modules.

### 6.1 The validity rules

A code is "statically valid" when it obeys these rules. The method
`Code.check()` tests the rules:

1. Each input variable is defined before its use.
2. The variables have contiguous numbers from zero, with no gaps.
3. A variable is used only while it is visible.
4. The blocks are balanced. Each block start matches its block end.
5. An output variable is always new. It never overwrites a variable.
6. Each operation appears only in a valid context.

The method `check()` walks the code once. It tracks the defined variables, the
active scopes, and the context. It raises a `FuzzilliError.codeVerificationError`
on any broken rule.

### 6.2 The block navigation

The code gives methods to navigate blocks. A block starts at a "head" and ends
at a "tail". The methods `findBlockEnd` and `findBlockBegin` walk the code and
count the nesting depth. The method `findAllBlockGroups` returns every block
group.

### 6.3 The variable renumbering

After the minimizer removes instructions, the variable numbers can have gaps.
The method `renumberVariables` gives the variables new, contiguous numbers. The
method `removeNops` removes every `Nop` and then renumbers the variables.

## 7. The program

A `Program` is an immutable unit. It holds a `Code`, a parent program, a set of
comments, and a set of contributors. Each program has a unique `id` of type
`UUID`.

The parent program is the program that the fuzzer mutated to make this program.
The fuzzer builds a chain of parents only when inspection mode is on.

The property `Program.description` lifts the program to FuzzIL text with the
`FuzzILLifter`. A program also offers `storeToDisk` and a load initializer for
debugging.

The static property `Program.protobufVersion` holds the version of the
serialization format. The fuzzer rejects a program with a different version.

## 8. The context

The `Context` option set (see
[`Context.swift`](../Sources/Fuzzilli/FuzzIL/Context.swift)) describes where in
a program the fuzzer is. A context is a set of flags. The flags include
`javascript`, `subroutine`, `generatorFunction`, `async`, `method`,
`classDefinition`, `loop`, `objectLiteral`, `switchBlock`, `switchCase`,
`wasm`, `wasmFunction`, `wasmTypeGroup`, `bundle`, and more.

The context controls what an operation can do. For example, a `yield` operation
needs the `generatorFunction` context. An `await` operation needs the `async`
context. A `super` access needs the `method` context.

## 9. The block structures

A `Block` (see [`Blocks.swift`](../Sources/Fuzzilli/FuzzIL/Blocks.swift)) is the
range of instructions from a block start to the matching block end. A loop is an
example of a block.

A `BlockGroup` is a sequence of blocks. An if-else statement is an example of a
block group. The group starts with a `BeginIf`, continues with a `BeginElse`,
and ends with an `EndIf`. The intermediate instructions are both a block end and
a block start.

## 10. The opcodes

The `Opcode` enum (see [`Opcodes.swift`](../Sources/Fuzzilli/FuzzIL/Opcodes.swift))
lists every operation. There is one case for each `Operation` subclass. The
enum gives fast and type-safe tests, as in this example:

```swift
switch instr.op.opcode {
case .loadInteger(let op): ...
case .callFunction(let op): ...
}
```

The enum has more than 390 cases. The cases cover JavaScript operations and
WebAssembly operations. New cases go at the end of the enum, so that the
existing Protobuf encoding stays valid.

## 11. The operation groups

FuzzIL has operations for all common JavaScript features. The main groups are
these:

- **Load operations** — `LoadInteger`, `LoadFloat`, `LoadString`,
  `LoadBoolean`, `LoadNull`, `LoadRegExp`, and more.
- **Object operations** — `BeginObjectLiteral`, `ObjectLiteralAddProperty`, and
  the getters, setters, and methods.
- **Class operations** — `BeginClassDefinition` and the members, methods, and
  private fields.
- **Property access** — `GetProperty`, `SetProperty`, `GetElement`,
  `GetComputedProperty`, and the delete and configure variants.
- **Function operations** — `BeginPlainFunction`, `BeginArrowFunction`,
  `BeginAsyncFunction`, `BeginGeneratorFunction`, and `BeginConstructor`.
- **Call operations** — `CallFunction`, `CallMethod`, `Construct`, and the
  spread variants.
- **Control flow** — `BeginIf`, loops, `BeginTry`, `BeginSwitch`, and `Return`.
- **Arithmetic** — `UnaryOperation`, `BinaryOperation`, `Compare`, and `Update`.
- **Internal operations** — `Explore`, `Probe`, and `Fixup`. See
  [document 05](05-mutators.md).
- **Wasm operations** — many operations with a `Wasm` prefix. See
  [document 14](14-wasm.md).

The JavaScript operation classes are in
[`JsOperations.swift`](../Sources/Fuzzilli/FuzzIL/JsOperations.swift). The Wasm
operation classes are in
[`WasmOperations.swift`](../Sources/Fuzzilli/FuzzIL/WasmOperations.swift).

## 12. The analyzers

An analyzer walks a program instruction by instruction. The `Analyzer` protocol
(see [`Analyzer.swift`](../Sources/Fuzzilli/FuzzIL/Analyzer.swift)) has one
method, `analyze`. FuzzIL has four analyzers:

- **`DefUseAnalyzer`** — finds where each variable is defined, assigned, and
  used.
- **`VariableAnalyzer`** — tracks the visible variables and the open scopes.
- **`ContextAnalyzer`** — tracks the current context. It handles the propagation
  of the surrounding context into a new block.
- **`DeadCodeAnalyzer`** — tracks dead code. Code after a jump is dead until the
  next block end.

The mutators and the program builder use these analyzers often.

## 13. The semantics helpers

The file [`Semantics.swift`](../Sources/Fuzzilli/FuzzIL/Semantics.swift) holds
helper methods about the meaning of operations:

- `mayMutate(input:)` — true when the operation can change an input value. A
  call or a property set can change an input.
- `reassigns(input:)` — true when the operation assigns a new value to an input
  variable. A `Reassign` operation does this.
- `canFold` — true when two pure load instructions are identical and the fuzzer
  can merge them.
- `isMatchingEnd` and `isMatchingStart` — true when a block start and a block
  end match, for example `BeginIf` and `EndIf`.
