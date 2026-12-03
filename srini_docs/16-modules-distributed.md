# 16 — Modules and distributed fuzzing

## 1. Purpose

A module adds a feature to the fuzzer, but the fuzzer can run without it. The
modules provide statistics, storage, and distributed fuzzing. The source files
are in [`Sources/Fuzzilli/Modules/`](../Sources/Fuzzilli/Modules/).

## 2. The module protocol

The `Module` protocol (see
[`Module.swift`](../Sources/Fuzzilli/Modules/Module.swift)) has one method,
`initialize(with:)`. The fuzzer calls it after full initialization.

The method `Module.instance(for:)` returns the module of a given type on a
fuzzer, if it exists. A component uses this to find an optional module, for
example the `Statistics` module.

The method `Fuzzer.addModule` adds a module. The fuzzer allows only one
distributed-fuzzing child node.

## 3. The statistics module

The `Statistics` module (see
[`Statistics.swift`](../Sources/Fuzzilli/Modules/Statistics.swift)) collects
statistics. It listens to events and counts the valid programs, the interesting
programs, the crashes, the execution rate, the coverage, and more.

The module can aggregate the statistics of the in-process workers and the child
nodes. It produces a Protobuf `Statistics` message. The terminal interface and
the storage module read these statistics.

The `ExecutionPurposeStatistics` module (see
[`ExecutionPurposeStatistics.swift`](../Sources/Fuzzilli/Modules/ExecutionPurposeStatistics.swift))
counts the executions by purpose, for example fuzzing, minimization, and the
determinism check. This shows where the fuzzer spends its run budget.

## 4. The storage module

The `Storage` module (see
[`Storage.swift`](../Sources/Fuzzilli/Modules/Storage.swift)) writes files to
disk. It creates a directory for each kind of output:

- `crashes` and `crashes/duplicates` — the crashing programs.
- `differentials` — the differential programs.
- `corpus` — the interesting programs.
- `failed` and `timeouts` — the failed and timed-out programs, for diagnostics.
- `stats` — the statistics exports.
- `state.bin` — the exported fuzzer state, for resume.
- `diagnostics`, `optimizedDump`, and `unoptimizedDump` — extra diagnostic data.

The module listens to events such as `CrashFound` and `InterestingProgramFound`.
It writes each program as a FuzzIL Protobuf file. It can export the statistics on
a timer.

## 5. The distributed fuzzing model

Fuzzilli can run many instances as a tree. A parent node has child nodes. A
child node can have its own children. The instances share corpus samples,
crashes, statistics, and logs.

### 5.1 The node classes

The file [`Sync.swift`](../Sources/Fuzzilli/Modules/Sync.swift) holds the common
logic:

- `DistributedFuzzingNode` is the base class.
- `DistributedFuzzingParentNode` is a parent. It accepts child connections.
- `DistributedFuzzingChildNode` is a child. It connects to a parent.

A node exports and imports the fuzzer state through `Fuzzer.exportState` and
`Fuzzer.importState`. See [document 00](00-overview.md).

### 5.2 The message types

The nodes exchange messages. The `MessageType` enum lists them:

- `shutdown` — the sender stops.
- `sync` — the parent sends its state to a new child.
- `importedProgram` — a program from a corpus import.
- `interestingProgram` — a program with new coverage.
- `crashingProgram` — a crash, sent from a child to its parent.
- `statistics` — a statistics package, sent from a child to its parent.
- `log` — a log message, forwarded up the tree.

### 5.3 The corpus synchronization mode

The `CorpusSynchronizationMode` enum controls the direction of corpus sharing:

- `up` — send samples only to parent nodes. This forces children to build their
  own corpus and promotes diversity.
- `down` — send samples only to child nodes.
- `full` — send samples in both directions.
- `none` — do not share samples.

## 6. The transports

A node uses a transport to send messages. There are two transports:

- The `ThreadSync` transport (see
  [`ThreadSync.swift`](../Sources/Fuzzilli/Modules/ThreadSync.swift)) connects
  instances in the same process. It uses the classes `ThreadParent` and
  `ThreadChild`. The command-line `--jobs` flag starts in-process workers with
  this transport.
- The `NetworkSync` transport (see
  [`NetworkSync.swift`](../Sources/Fuzzilli/Modules/NetworkSync.swift)) connects
  instances over a network. It uses the classes `NetworkParent` and
  `NetworkChild`. It uses the `libsocket` library. See
  [document 08](08-execution.md).

## 7. The parallel corpus import

A corpus import can be slow. The distributed fuzzing can split the import across
worker instances. The workers share a `ThreadSafeImportQueue`. Each worker
imports part of the queue. The main instance then merges the coverage states
with `ProgramCoverageEvaluator.mergeCoverageStates`. See
[document 09](09-evaluation-coverage.md). The command-line flag
`--parallelImport` turns this on.
