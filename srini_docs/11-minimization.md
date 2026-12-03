# 11 — Minimization

## 1. Purpose

Minimization makes a program smaller while it keeps the special behavior. The
special behavior is the crash, the differential, or the new coverage. A small
program is easier to understand and faster to run. The source files are in
[`Sources/Fuzzilli/Minimization/`](../Sources/Fuzzilli/Minimization/).

## 2. The two principles

Minimization follows two principles (see
[`Minimizer.swift`](../Sources/Fuzzilli/Minimization/Minimizer.swift)):

1. A reduction may remove only a feature that a mutation can add back later. For
   example, the minimizer can remove a variadic input, because the
   `OperationMutator` can add it back.
2. A reduction should be as strong as possible, to find the smallest program.

## 3. The minimizer

The `Minimizer` is a `ComponentBase`. It runs on a separate dispatch queue, so
the main queue stays responsive.

The method `withMinimizedCopy` minimizes a program and calls a block with the
result on the fuzzer queue. The method does not change the input program. It
produces a new program.

## 4. The reducer loop

The method `internalMinimize` runs the reducers until a fixpoint. A fixpoint is
the state where no reducer changes the code. The method runs these reducers in a
fixed order:

1. `GenericInstructionReducer`
2. `BlockReducer`
3. `InstructionSimplifier`
4. `LoopSimplifier`
5. `InliningReducer`
6. `ReassignmentReducer`
7. `DataFlowSimplifier`
8. `VariadicInputReducer`
9. `DeduplicatingReducer`
10. `WasmTypeGroupReducer`

The order matters. For example, the `InliningReducer` runs before the
`ReassignmentReducer`, because inlining produces new `Reassign` instructions. The
loop stops when every reducer runs once with no change. The loop also stops
after 100 iterations, to avoid an infinite loop from a buggy reducer.

After the loop, the method removes every `Nop`. Then it runs the
`MinimizationPostProcessor`.

## 5. The minimization helper

The `MinimizationHelper` (see
[`MinimizationHelper.swift`](../Sources/Fuzzilli/Minimization/MinimizationHelper.swift))
is the tool that each reducer uses. It holds the current code and the aspects to
preserve. It provides these main methods:

- `tryReplacing(instructionAt:with:)` — replace one instruction.
- `tryReplacements(_:)` — replace several instructions at once.
- `tryNopping(_:)` — replace instructions with a `Nop`.
- `tryInserting(_:at:)` — insert an instruction.
- `testAndCommit(_:)` — run a candidate and keep it if it still has the aspects.

### 5.1 The test-and-commit logic

The method `testAndCommit` does these steps:

1. It checks that the candidate code is statically valid.
2. It runs the candidate with a timeout.
3. It asks the evaluator whether the run still has the aspects.
4. If yes, it commits the candidate as the new code.

A reducer may produce code with unused outputs or an unneeded block. The helper
checks the static validity, so the reducers do not need to be careful. This
keeps the reducers simple.

### 5.2 The timeout

The helper cuts a candidate that runs much longer than the parent. The timeout
is twice the parent run time plus a small margin. This keeps minimization fast.
The flag `--fixedMinimizationTimeout` uses a fixed timeout instead.

### 5.3 The failed-set cache

The helper caches the instruction sets whose removal already failed. This avoids
a repeat of the same failed attempt.

## 6. The reducers

| Reducer | Role |
|---------|------|
| `GenericInstructionReducer` | Removes single instructions. |
| `BlockReducer` | Removes whole blocks and simplifies block structures. |
| `InstructionSimplifier` | Replaces a complex instruction with a simpler one. |
| `LoopSimplifier` | Simplifies loops. |
| `InliningReducer` | Inlines a function into its one call site. |
| `ReassignmentReducer` | Removes unneeded reassignments. |
| `DataFlowSimplifier` | Simplifies the data flow between instructions. |
| `VariadicInputReducer` | Removes variadic inputs, for example call arguments. |
| `DeduplicatingReducer` | Removes duplicate, foldable instructions. |
| `WasmTypeGroupReducer` | Removes unused Wasm type definitions. |
| `DefUseClosedReducer` | A helper for def-use closed reductions. |

The files are in the same directory.

## 7. The post-processor

The `MinimizationPostProcessor` (see
[`MinimizationPostProcessor.swift`](../Sources/Fuzzilli/Minimization/MinimizationPostProcessor.swift))
adds features back after the fixpoint. Minimization can remove a feature that is
useful for a later mutation. The post-processor adds such features back. The
minimizer runs the post-processor for both crashes and interesting samples.

## 8. The coverage collection

The helper can collect the coverage of each committed reduction. The minimizer
passes the coverage of the final program back to the corpus. This avoids an
extra run of the final program. The rarity corpus uses this coverage. See
[document 10](10-corpus.md).
