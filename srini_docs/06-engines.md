# 06 — The fuzzing engines

## 1. Purpose

A fuzzing engine runs one round of fuzzing. The method `Fuzzer.fuzzOne` calls
`engine.fuzzOne()` for each round in the `fuzzing` state. The source files are
in [`Sources/Fuzzilli/Engines/`](../Sources/Fuzzilli/Engines/).

## 2. The engine base class

`FuzzEngine` (see
[`FuzzEngine.swift`](../Sources/Fuzzilli/Engines/FuzzEngine.swift)) is the base
class. It is a `ComponentBase`. The subclass must override `fuzzOne()`.

### 2.1 The execute method

The base class gives the method `execute(_:withTimeout:)`. Every engine calls it
to run a program. The method does these steps:

1. It runs the optional post-processor on the program.
2. It dispatches the `ProgramGenerated` event.
3. It calls `fuzzer.execute` to lift and run the program.
4. It reads the outcome and acts:
   - On a crash, it calls `processCrash` and records a crashing sample.
   - On a differential, it calls `processDifferential`.
   - On success, it dispatches `ValidProgramFound`, scores the run with the
     evaluator, and may call `processMaybeInteresting`.
   - On an exception, it dispatches `InvalidProgramFound`.
   - On a timeout, it dispatches `TimeOutFound`.
5. It updates the contributor statistics of the program.

### 2.2 The diagnostics check

When diagnostics mode is on, the method runs the program twice more. It warns if
the two runs give different outcomes. This finds non-deterministic execution,
for example a bug in the REPRL channel.

### 2.3 The post-processor

A `FuzzingPostProcessor` (see
[`FuzzingPostProcessor.swift`](../Sources/Fuzzilli/Engines/FuzzingPostProcessor.swift))
can change a program before the run. A profile can set one. The processor can
also reject a program.

## 3. The MutationEngine

The `MutationEngine` (see
[`MutationEngine.swift`](../Sources/Fuzzilli/Engines/MutationEngine.swift)) is
the primary engine. It is the only stable engine. Its algorithm is this:

1. It picks a parent program from the corpus.
2. It adds a prefix of new variables to the parent.
3. It repeats a set number of times (`numConsecutiveMutations`):
   a. It picks a random mutator.
   b. It mutates the parent. It tries up to ten times with different mutators.
   c. It executes the new program.
   d. If the run succeeds, the new program becomes the parent.

This design mutates a sample many times, as long as the result runs without an
exception.

## 4. The HybridEngine

The `HybridEngine` (see
[`HybridEngine.swift`](../Sources/Fuzzilli/Engines/HybridEngine.swift)) combines
code generation and mutation. Its algorithm is this:

1. It picks a program template and generates a whole program from it.
2. It executes the program with a higher timeout.
3. It runs the `FixupMutator` once. The fixup removes unnecessary guards with
   run-time information.
4. It mutates the program a set number of times, like the mutation engine.

The code generation is often conservative. It wraps operations in guards,
because it does not know the exact types. The fixup step then removes the guards
that are not needed. The later mutation step adds "weird" inputs and structures
that pure generation rarely makes.

The engine tracks statistics, for example the percentage of guarded operations
before and after the fixup.

## 5. The GenerativeEngine

The `GenerativeEngine` (see
[`GenerativeEngine.swift`](../Sources/Fuzzilli/Engines/GenerativeEngine.swift))
only generates code. The fuzzer uses it for the first corpus. In the
`corpusGeneration` state, the method `Fuzzer.fuzzOne` calls it.

Its algorithm is simple:

1. It builds a prefix of new variables.
2. It generates about ten instructions with `build(n:by:.generating)`.
3. It executes the program.

The fuzzer runs the generative engine until it finds no new coverage for a set
number of iterations. Then the fuzzer switches to the main `fuzzing` state.

## 6. The MultiEngine

The `MultiEngine` (see
[`MultiEngine.swift`](../Sources/Fuzzilli/Engines/MultiEngine.swift)) holds
several engines in a weighted list. It runs one engine for a set number of
iterations, then it switches to a random engine.

The command-line driver can build a multi-engine from a mutation engine and a
hybrid engine. It starts with the mutation engine, because the mutation engine
finds new samples fast and produces small samples.

## 7. The engine choice

The command-line flag `--engine` selects the engine:

- `mutation` is the default.
- `hybrid` uses the hybrid engine.
- `multi` uses the multi-engine with the mutation and hybrid engines.
