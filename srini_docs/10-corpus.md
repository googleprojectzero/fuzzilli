# 10 — The corpus

## 1. Purpose

The corpus stores the interesting programs that the fuzzer finds. The fuzzer
mutates these programs to make new programs. The corpus also provides programs
for the splice mutators. The source files are in
[`Sources/Fuzzilli/Corpus/`](../Sources/Fuzzilli/Corpus/).

## 2. The corpus protocol

The `Corpus` protocol (see
[`Corpus.swift`](../Sources/Fuzzilli/Corpus/Corpus.swift)) is the interface. It
has these members:

- `size` and `isEmpty` — the count of programs.
- `add(_:_:)` — add a program with its aspects.
- `randomElementForMutating()` — return the next program to mutate.
- `randomElementForSplicing()` — return a program for splicing.
- `allPrograms()` — return every program.
- `exportState` and `importState` — transfer the state.
- `supportsFastStateSynchronization` — whether the corpus can transfer its state.

The corpus must never be empty after initialization. Other components depend on
this rule. The method `prepareProgramForInclusion` clears the parent chain and
the comments of a program before it enters the corpus.

## 3. The corpus choice

The command-line flag `--corpus` selects the corpus:

- `basic` is the default.
- `markov` uses the Markov corpus.
- `rarity` uses the rarity corpus.

## 4. The basic corpus

The `BasicCorpus` (see
[`BasicCorpus.swift`](../Sources/Fuzzilli/Corpus/BasicCorpus.swift)) is the
default. It stores programs in a ring buffer with a maximum size.

### 4.1 The selection

The method `randomElementForMutating` picks a uniform random program. It then
increases the age of that program. The age is the number of mutation rounds for
the program.

### 4.2 The eviction

A program leaves the corpus for two reasons:

1. The corpus is full. The ring buffer drops the oldest program.
2. A program has reached the minimum number of mutations
   (`minMutationsPerSample`).

A periodic cleanup task removes old, well-mutated programs. The corpus never
drops below the minimum size (`minCorpusSize`).

### 4.3 The state

The basic corpus supports fast state synchronization. The method `exportState`
encodes the programs to a Protobuf message. The method `importState` decodes the
message. A static corpus does not run the cleanup task.

## 5. The Markov corpus

The `MarkovCorpus` (see
[`MarkovCorpus.swift`](../Sources/Fuzzilli/Corpus/MarkovCorpus.swift)) favors
programs that trigger rare edges. It needs edge-count tracking, so it enables
that feature on the evaluator.

The scheduler works in rounds:

1. It starts with a baseline. It picks random programs for a while.
2. It then builds a queue of programs that hit rare edges.
3. It selects the fraction of programs with the least frequent edges. The
   constant `desiredSelectionProportion` (8) sets the fraction.
4. It returns one program several times. This "energy" compensates the overhead
   of the edge-count tracking.

The `dropoutRate` makes the instance skip some selections. This promotes
diversity between parallel instances.

## 6. The rarity corpus

The `RarityCorpus` (see
[`RarityCorpus.swift`](../Sources/Fuzzilli/Corpus/RarityCorpus.swift)) schedules
a program by its "energy". The energy is higher for a program that triggers rare
edges. The energy is lower for an old program and for a large program. The main
logic is in
[`RarityCorpusState.swift`](../Sources/Fuzzilli/Corpus/RarityCorpusState.swift).

### 6.1 The energy formula

The energy of a seed is this:

```
energy = rarity / ((age + 1)^ageExponent * (1 + ln(size)^sizeExponent))
```

The `rarity` is the sum of `1 / edgeSeenCount[e]^rarityExponent` over the rare
edges of the program. The `rareEdgeLimit` is the number of times an edge can
appear before its rarity weight drops to zero.

### 6.2 The eviction

A seed with zero energy leaves the corpus. All of its rare edges are saturated.
When the seed table is full, the corpus first evicts the zero-energy seeds, then
the seed with the lowest energy.

### 6.3 The crash edges

When a program causes a deterministic crash, the rarity corpus records the last
edges before the crash. This reduces the number of duplicate reports of the same
bug.

## 7. The corpus import

The fuzzer can import an existing corpus. The method
`Fuzzer.scheduleCorpusImport` sets up the import. The import has a mode
(`CorpusImportMode`):

- `full` — add every valid program, with no minimization.
- `interestingOnly(shouldMinimize:)` — add only programs with new coverage.

The import runs one program at a time in the `corpusImport` state. The import
can fix a program that fails. See the import-with-fixup logic in
[document 00](00-overview.md). A `ThreadSafeImportQueue` lets several worker
instances share the import work.
