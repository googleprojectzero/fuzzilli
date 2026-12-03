# 09 — Evaluation and coverage

## 1. Purpose

The evaluator scores a program run. The score is the set of new code-coverage
edges. A program with a new edge is interesting. The fuzzer keeps interesting
programs in the corpus. The source files are in
[`Sources/Fuzzilli/Evaluation/`](../Sources/Fuzzilli/Evaluation/) and
[`Sources/libcoverage/`](../Sources/libcoverage/).

## 2. The program aspects

A `ProgramAspects` object (see
[`ProgramAspects.swift`](../Sources/Fuzzilli/Evaluation/ProgramAspects.swift))
holds the special aspects of a program. The base class holds only the outcome.
The subclass `CovEdgeSet` holds the set of new coverage edges.

The property `count` gives the number of aspects. For `CovEdgeSet`, this is the
number of new edges.

## 3. The evaluator protocol

The `ProgramEvaluator` protocol (see
[`ProgramEvaluator.swift`](../Sources/Fuzzilli/Evaluation/ProgramEvaluator.swift))
has these methods:

- `evaluate(_:)` — return the special aspects of a run, or `nil`.
- `evaluateCrash(_:)` — return the aspects of a crash, or `nil`.
- `hasAspects(_:_:)` — test whether a run still has the given aspects.
- `computeAspectIntersection(of:with:)` — run a program again and compute the
  common aspects.
- `exportState` and `importState` — transfer the state.
- `currentScore` — the total coverage so far.

## 4. The coverage evaluator

The `ProgramCoverageEvaluator` (see
[`ProgramCoverageEvaluator.swift`](../Sources/Fuzzilli/Evaluation/ProgramCoverageEvaluator.swift))
measures control-flow-graph edge coverage. It is a wrapper around the C library
`libcoverage`.

### 4.1 The shared memory

The evaluator and the target engine share a memory region. The evaluator creates
the region with `cov_initialize`. It passes the region name to the target
through the `SHM_ID` environment variable. The target writes the covered edges
into the region during a run.

### 4.2 The initialization

The method `initialize` does these steps:

1. It registers a `PreExecute` listener that clears the bitmap before each run.
2. It runs one empty program. This run lets the target report the number of
   edges.
3. It calls `cov_finish_initialization`, which allocates the "virgin bits" and
   the "crash bits".

### 4.3 The evaluate method

The method `evaluate` calls `cov_evaluate`. The C function compares the edges of
the last run against the virgin bits. If the run covered a new edge, the
function returns the set of new edges. The evaluator wraps the set in a
`CovEdgeSet`. If there is no new edge, the method returns `nil`.

### 4.4 The crash evaluation

The method `evaluateCrash` uses the separate crash bits. A crash is unique when
it covers a crash edge that no earlier crash covered. For a crash, the fuzzer
cares only about the outcome, not the exact edges.

## 5. The determinism handling

A new edge can be non-deterministic. The method `computeAspectIntersection`
removes the noise:

1. It resets the edges of the first run, so the target can trigger them again.
2. It runs the program again.
3. It computes the intersection of the two edge sets.
4. It resets any edge that only one run triggered.
5. It returns the common edges.

The fuzzer calls this method several times until the aspects are stable. See the
determinism check in [document 00](00-overview.md).

### 5.1 The reset limit

An edge can be set and cleared many times. Such an edge is probably
non-deterministic. The evaluator counts the resets per edge in `resetCounts`.
After the limit `maxResetCount` (1000), the evaluator ignores the edge. The edge
stays marked as found but is no longer an aspect of a program.

## 6. The state transfer

The evaluator can export and import its coverage state. The state is a header
plus the virgin bits plus the crash bits. The header holds the edge count, the
bitmap size, and the found-edge count.

The method `mergeCoverageStates` merges the states of several instances. It takes
the union of the covered edges. The distributed fuzzing uses this to combine the
coverage of parallel import workers.

## 7. The C coverage library

The file [`libcoverage.h`](../Sources/libcoverage/include/libcoverage.h) and
[`coverage.c`](../Sources/libcoverage/coverage.c) hold the C library. The design
is this:

- The shared memory region has a maximum size, `SHM_SIZE` (2 megabytes). This
  sets the maximum edge count.
- The target engine uses LLVM SanitizerCoverage. The instrumentation stores a
  bitmap index in each edge guard.
- The library ignores the zeroth edge, because a zero guard means "no edge" in
  the sanitizer.
- The "virgin bits" bitmap records every edge found so far. A clear bit means
  the edge is found.
- The `cov_evaluate` function finds the new edges and clears their virgin bits.

With edge-count tracking on, the library also counts how often each edge runs.
The Markov corpus and the rarity corpus use these counts. See
[document 10](10-corpus.md).

## 8. The coverage bitmap object

The `CoverageBitmap` class is a copy of one run's coverage. The evaluator uses
it to collect the deterministic coverage of a program over several runs, and to
pass the final coverage to the corpus. This avoids an extra run of the final
program.
