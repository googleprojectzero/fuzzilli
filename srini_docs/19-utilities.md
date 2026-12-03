# 19 — Utilities

## 1. Purpose

The utility layer holds the shared helper types. The other subsystems use these
helpers. The source files are in
[`Sources/Fuzzilli/Util/`](../Sources/Fuzzilli/Util/).

## 2. The collection helpers

| Type | File | Role |
|------|------|------|
| `WeightedList` | `WeightedList.swift` | A list of elements with weights. `randomElement` picks by weight. |
| `RingBuffer` | `RingBuffer.swift` | A fixed-size circular buffer. The basic corpus uses it. |
| `Stack` | `Stack.swift` | A stack. The analyzers and the builder use it. |
| `VariableMap` | `VariableMap.swift` | A map from a variable to a value. |
| `VariableSet` | `VariableSet.swift` | A set of variables. |

The `WeightedList` is central. The fuzzer stores its generators, mutators,
templates, and engines in weighted lists. See
[document 04](04-code-generation.md).

The `VariableMap` and the `VariableSet` are efficient, because a variable is a
small integer. The analyzers and the mutators use them often. See
[document 01](01-fuzzil-language.md).

## 3. The random helpers

The file `Random.swift` holds the random-choice helpers:

- `chooseUniform(from:)` — pick a uniform random element.
- `chooseBiased(from:factor:)` — pick with a bias toward the start.
- `probability(_:)` — return true with a probability.
- `withEqualProbability(...)` — run one of several closures at random.
- Extensions on `Int` and `String` for random values.

Every code generator and mutator uses these helpers.

## 4. The statistics helpers

- `MovingAverage` (`MovingAverage.swift`) — a moving average over the last `n`
  values. The engines and the mutators track their statistics with it.
- `Misc.swift` — small helpers such as `currentMillis`, `align`, and
  `measureTime`.

## 5. The concurrency helpers

- `ThreadSafeImportQueue` (`ThreadSafeImportQueue.swift`) — a thread-safe queue
  of programs for a parallel corpus import. It tracks the import statistics. See
  [document 10](10-corpus.md).
- `ParallelCorpusImporter` (`ParallelCorpusImporter.swift`) — the logic for a
  parallel corpus import with worker instances.
- `OutputBuffer` (`OutputBuffer.swift`) — a buffer that reads a pipe
  concurrently. The standalone executor uses it.

## 6. The process helpers

- `Arguments` (`Arguments.swift`) — the command-line argument parser.
- `CInterop.swift` — helpers to convert a Swift string array to a C array, for
  the C libraries.
- `JavaScriptExecutor` (`JavaScriptExecutor.swift`) — a runner that runs a
  script once in a normal child process. See [document 08](08-execution.md).
- `MockFuzzer` (`MockFuzzer.swift`) — a fuzzer with mock components, for the unit
  tests.

## 7. The error types

The file `Error.swift` defines the error types:

- `FuzzilliError` — the public errors, for example `codeVerificationError`,
  `programDecodingError`, `corpusImportError`, and `evaluatorStateImportError`.
- `InternalError` — the internal errors, for example `postProcessRejection`.

## 8. The WebAssembly helpers

- `Leb128` (`Leb128.swift`) — the LEB128 variable-length integer encoding for
  the Wasm binary format. See [document 14](14-wasm.md).
- `BinaryenRunner` (`BinaryenRunner.swift`) — runs the Binaryen `wasm-opt` tool.
  See [document 14](14-wasm.md).

## 9. The logging

The file [`Base/Logging.swift`](../Sources/Fuzzilli/Base/Logging.swift) defines
the `Logger` and the `LogLevel`. Each component has a logger. A log message
becomes a `Log` event, so the terminal interface and the storage module can
process it. See [document 00](00-overview.md).

## 10. The timers

The file [`Base/Timers.swift`](../Sources/Fuzzilli/Base/Timers.swift) defines the
`Timers` class. It schedules a task on the fuzzer queue, once or at an interval.
A component uses it for periodic work, for example the corpus cleanup and the
statistics export. The constants `Seconds`, `Minutes`, and `Hours` help to write
an interval.
