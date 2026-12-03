# 18 — Command-line programs and tools

## 1. Purpose

Fuzzilli builds several executables. The main executable runs the fuzzer. The
other tools help a developer to debug and to maintain the fuzzer. The source
files are in [`Sources/`](../Sources/), one directory per executable.

## 2. The main fuzzer program

The program `FuzzilliCli` (see
[`FuzzilliCli/main.swift`](../Sources/FuzzilliCli/main.swift)) is the main
executable. It parses the command-line arguments, builds a fuzzer, and starts
the fuzzing. The file
[`FuzzilliCli/TerminalUI.swift`](../Sources/FuzzilliCli/TerminalUI.swift) draws
the status display in the terminal.

### 2.1 The argument parsing

The program reads the arguments with the `Arguments` helper. The important
options are these:

- `--profile=name` — select the target profile. This is required.
- `--jobs=n` — start `n` instances with in-process workers.
- `--engine=name` — select the engine: `mutation`, `hybrid`, or `multi`.
- `--corpus=name` — select the corpus: `basic`, `markov`, or `rarity`.
- `--timeout=n` — set the run timeout.
- `--maxIterations` and `--maxRuntime` — set an exit condition.
- `--storagePath` — set the output directory.
- `--resume` and `--importCorpus` — import an existing corpus.
- `--wasm` and `--wasmOptPath` — turn on the Wasm support.
- `--logLevel`, `--inspect`, and `--diagnostics` — control the output.

The positional argument is the path to the target shell.

### 2.2 The fuzzer assembly

The function `makeFuzzer` wires the components together. It does these steps:

1. It makes a `REPRL` runner for the target, and a reference runner for a
   differential profile.
2. It builds the default mutator set with weights, and it adds the Wasm mutator
   if `wasm-opt` is available. See [document 05](05-mutators.md).
3. It builds the engine. See [document 06](06-engines.md).
4. It builds the program templates and the code generators. See
   [document 04](04-code-generation.md).
5. It makes the `JavaScriptEnvironment` from the profile. See
   [document 12](12-environment.md).
6. It makes the `JavaScriptLifter`. See [document 07](07-lifting.md).
7. It makes the `ProgramCoverageEvaluator`. See
   [document 09](09-evaluation-coverage.md).
8. It makes the corpus. See [document 10](10-corpus.md).
9. It makes the `Minimizer`. See [document 11](11-minimization.md).
10. It returns the `Fuzzer` with all these components.

### 2.3 The run flow

The program does these steps after it builds the main fuzzer:

1. It makes a `TerminalUI`.
2. It installs signal handlers for a graceful stop.
3. It adds the modules: `Statistics`, `Storage`, and the sync modules.
4. It imports a corpus if a flag asks for it.
5. It initializes the fuzzer and runs the startup tests.
6. It starts the worker instances with a delay.
7. It starts the fuzzing.

The workers use the `ThreadSync` transport. See
[document 16](16-modules-distributed.md).

## 3. The FuzzIL tool

The program `FuzzILTool` (see
[`FuzzILTool/main.swift`](../Sources/FuzzILTool/main.swift)) works with FuzzIL
Protobuf files (the `.fzil` files). It can do these tasks:

- `--liftToFuzzIL` — lift a program to the FuzzIL text format.
- `--liftToJS` — lift a program to JavaScript.
- It can lift every program in a directory.

A developer uses this tool to inspect a stored program, for example a crashing
sample.

## 4. The REPRL run tool

The program `REPRLRun` (see
[`REPRLRun/main.swift`](../Sources/REPRLRun/main.swift)) runs a script in a
target shell through the REPRL protocol. It is a thin wrapper around
`libreprl`. A developer uses it to test the REPRL integration of a target build.
See [document 08](08-execution.md).

## 5. The relate tool

The program `RelateTool` (see
[`RelateTool/main.swift`](../Sources/RelateTool/main.swift)) supports the
differential fuzzing with V8. It runs a program with a set of V8 flags and
compares the output of the optimized and the unoptimized runs. It uses the
differential oracle. See [document 15](15-profiles.md).

## 6. The missing-builtins detector

The program `FuzzilliDetectMissingBuiltins` (see
[`FuzzilliDetectMissingBuiltins/main.swift`](../Sources/FuzzilliDetectMissingBuiltins/main.swift))
finds builtins that the environment model does not know. It runs the target and
reads the real set of global builtins. It then compares the set with the
environment model. It prints a warning for each builtin that is missing from the
model. A developer uses it to keep a profile up to date. See
[document 12](12-environment.md).
