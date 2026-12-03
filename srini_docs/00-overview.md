# 00 — System overview

## 1. Purpose

Fuzzilli finds bugs in dynamic language engines. It targets JavaScript engines
and WebAssembly engines. It uses code coverage as feedback. The feedback tells
the fuzzer which programs are interesting.

Fuzzilli does not generate source text directly. Instead, it generates programs
in an intermediate language. This language is FuzzIL. FuzzIL makes mutation
safe and efficient, because every FuzzIL program is structurally valid by
construction.

## 2. The central idea

A text-based fuzzer must keep the source text syntactically valid after each
change. This is difficult. Fuzzilli solves the problem with a different data
model:

1. Fuzzilli represents each program as FuzzIL code.
2. FuzzIL code is a flat list of typed instructions with explicit variables.
3. A mutator changes the FuzzIL code, not the source text.
4. A lifter translates the FuzzIL code into the target language.
5. The fuzzer runs the lifted text in the target engine.
6. The fuzzer reads the code coverage of the run.
7. If the coverage is new, the fuzzer keeps the program in the corpus.

This cycle repeats many times each second.

## 3. The main components

The `Fuzzer` class (see [`Fuzzer.swift`](../Sources/Fuzzilli/Fuzzer.swift))
holds all components. It is the center of one fuzzer instance. Figure 1 shows
the components and the main data flow. The components are these:

```mermaid
flowchart TB
    subgraph instance["Fuzzer instance — one serial dispatch queue"]
        Fuzzer["Fuzzer<br/>(core orchestrator)"]

        subgraph gen["Program generation"]
            Engine["FuzzEngine"]
            Mutators["Mutators"]
            CodeGens["CodeGenerators"]
            Templates["ProgramTemplates"]
            Builder["ProgramBuilder"]
            CtxGraph["ContextGraph"]
        end

        subgraph trans["Translation and execution"]
            Lifter["Lifter<br/>(FuzzIL to JS/Wasm)"]
            Env["JavaScriptEnvironment"]
            Runner["ScriptRunner<br/>(REPRL)"]
        end

        subgraph feedback["Feedback and storage"]
            Evaluator["ProgramEvaluator<br/>(coverage)"]
            Corpus["Corpus"]
            Minimizer["Minimizer"]
        end

        subgraph support["Support"]
            Config["Configuration"]
            Events["Events"]
            Timers["Timers"]
            Modules["Modules:<br/>Statistics, Storage, Sync"]
        end
    end

    subgraph external["External process"]
        Target["Target engine<br/>(JS / Wasm)"]
    end

    Fuzzer --> Engine
    Fuzzer --> Evaluator
    Fuzzer --> Corpus
    Fuzzer --> Minimizer
    Fuzzer --> Lifter
    Fuzzer --> Runner
    Fuzzer --> Env
    Fuzzer --> Config
    Fuzzer --> Events
    Fuzzer --> Timers
    Fuzzer --> Modules

    Engine --> Mutators
    Engine --> Templates
    Mutators --> Builder
    CodeGens --> Builder
    Templates --> Builder
    Builder --> CtxGraph
    Builder --> Env

    Fuzzer -->|"FuzzIL program"| Lifter
    Lifter -->|"source text"| Runner
    Runner -->|"run via libreprl"| Target
    Target -->|"outcome and output"| Runner
    Target -.->|"coverage via libcoverage<br/>shared memory"| Evaluator
    Evaluator -->|"new coverage"| Corpus
    Corpus -->|"parent sample"| Engine
    Minimizer -->|"small sample"| Corpus
```

*Figure 1 — The components of one fuzzer instance and the main data flow. The
solid arrows show control and data. The dashed arrow shows the coverage that the
target writes to shared memory.*

| Component | Role |
|-----------|------|
| `FuzzEngine` | Runs one round of fuzzing. See [document 06](06-engines.md). |
| `WeightedList<Mutator>` | The mutators that change programs. See [document 05](05-mutators.md). |
| `WeightedList<CodeGenerator>` | The code generators that create code. See [document 04](04-code-generation.md). |
| `WeightedList<ProgramTemplate>` | The templates for whole programs. See [document 04](04-code-generation.md). |
| `ProgramEvaluator` | Scores a run with code coverage. See [document 09](09-evaluation-coverage.md). |
| `JavaScriptEnvironment` | The model of the target's builtins and types. See [document 12](12-environment.md). |
| `Lifter` | Translates FuzzIL to the target language. See [document 07](07-lifting.md). |
| `Corpus` | Stores interesting programs. See [document 10](10-corpus.md). |
| `Minimizer` | Makes crashing or interesting programs smaller. See [document 11](11-minimization.md). |
| `ScriptRunner` | Runs the lifted text in the target. See [document 08](08-execution.md). |
| `GenerativeEngine` | Builds the first corpus. See [document 06](06-engines.md). |
| `ContextGraph` | Finds paths between code contexts. See [document 03](03-program-builder.md). |

The `Fuzzer` also holds a `Configuration`, an `Events` object, a `Timers`
object, and a set of `Module` objects.

## 4. The component model

Most components follow the `Component` protocol (see
[`Base/Component.swift`](../Sources/Fuzzilli/Base/Component.swift)). The base
class `ComponentBase` gives each component a name, a logger, and a weak
reference to the fuzzer.

The fuzzer initializes the components in a fixed order. The method
`Fuzzer.initialize()` first initializes the script runner. Then it initializes
the engine, the evaluator, the environment, the corpus, the minimizer, and the
corpus-generation engine. Last, it initializes the modules.

A component must not do work before `initialize()`. After `initialize()`, a
component can install event listeners, schedule timers, and run programs.

## 5. The event system

Components do not call each other directly for most tasks. Instead, they
communicate through events. The `Events` class (see
[`Base/Events.swift`](../Sources/Fuzzilli/Base/Events.swift)) holds one `Event`
object for each event type.

A component registers a listener with `Fuzzer.registerEventListener`. The fuzzer
dispatches an event with `Fuzzer.dispatchEvent`. The important events are these:

- `Initialized` — the fuzzer is ready.
- `ProgramGenerated` — the engine made a new program.
- `ValidProgramFound` — a program ran without an error.
- `InterestingProgramFound` — a program triggered new coverage, after minimization.
- `CrashFound` — a program made the target crash.
- `DifferentialFound` — two runs of a program gave different results.
- `PreExecute` and `PostExecute` — a program is about to run, or has run.
- `Shutdown` and `ShutdownComplete` — the fuzzer stops.

The coverage evaluator, for example, listens to `PreExecute`. It clears the
coverage bitmap before each run.

## 6. The concurrency model

Each fuzzer instance runs on one serial `DispatchQueue`. All work on the fuzzer
happens on this queue. This makes the core logic single-threaded and free of
locks.

The method `Fuzzer.async` schedules work on the queue. The method `Fuzzer.sync`
runs work on the queue and waits. The static property `Fuzzer.current` returns
the fuzzer of the active queue.

Two tasks run on their own queues:

- The minimizer runs on a separate queue. It can be slow. See
  [document 11](11-minimization.md).
- The corpus import runs program by program on the fuzzer queue, but a parallel
  import can use worker instances.

The `fuzzGroup` is a `DispatchGroup`. It groups all tasks of one fuzzing round.
The next round starts only after all tasks of the current round finish.

## 7. The fuzzer state machine

A fuzzer instance has a state. The enum `Fuzzer.State` defines the states:

- `uninitialized` — the start state.
- `waiting` — a child node waits for a corpus from its parent node.
- `corpusImport` — the fuzzer imports an existing corpus.
- `corpusGeneration` — the fuzzer builds a first corpus from nothing.
- `fuzzing` — the fuzzer does the main work.

The method `fuzzOne()` reads the state and does one step for that state. It
schedules the next step after the current step finishes.

The state transitions are these:

1. From `uninitialized`, the fuzzer goes to `waiting`, `corpusImport`, or
   `corpusGeneration`.
2. From `corpusGeneration`, the fuzzer goes to `fuzzing` after it finds no new
   coverage for a set number of iterations.
3. From `corpusImport`, the fuzzer goes to `fuzzing` when the import queue is
   empty.
4. The fuzzer does not leave the `fuzzing` state.

## 8. The main data flow

This is the data flow of one fuzzing round in the `MutationEngine`:

1. The engine selects a parent program from the corpus.
2. The engine adds a prefix of new variables to the parent.
3. A mutator changes the program and makes a new program.
4. The `Fuzzer.execute` method lifts the program to the target language.
5. The script runner runs the lifted text in the target engine.
6. The method returns an `Execution` with the outcome.
7. The engine reads the outcome:
   - On a crash, the fuzzer minimizes the program and reports a crash.
   - On a timeout or an exception, the fuzzer ignores the program.
   - On success, the evaluator scores the run.
8. If the run has new coverage, the fuzzer checks the coverage for determinism.
9. The fuzzer then minimizes the program and adds it to the corpus.
10. If the run succeeds, the engine keeps the program as the new parent and
    repeats from step 3.

## 9. The determinism check

A new coverage edge can be non-deterministic. A non-deterministic edge is not
useful. The method `processMaybeInteresting` removes this noise.

The method runs the program several more times. After each run, it computes the
intersection of the interesting aspects. The method stops when the intersection
is stable. Only the stable aspects go into the corpus. This process is
"convergence". The method discards a program that does not converge.

## 10. The handling of a crash

The method `processCrash` handles a crash. It does these steps:

1. It minimizes the program if the origin requires minimization.
2. It adds crash information to the program footer (the signal, the output, and
   the arguments).
3. It runs the program again to check that the crash is deterministic.
4. It asks the evaluator if the crash is unique.
5. It dispatches the `CrashFound` event.

A module (the `Storage` module) listens to the event and writes the crashing
program to disk.

## 11. State export and import

A fuzzer can export its state and import it later. This supports distributed
fuzzing and the resume of a previous run.

The method `exportState` writes the corpus state and the evaluator state to a
Protobuf message. The method `importState` reads such a message. The two
instances must use the same build of the target and the same configuration.

A corpus and an evaluator that support fast synchronization export only their
internal state, not every program. This is quicker than the re-run of every
program.
