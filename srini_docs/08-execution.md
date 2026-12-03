# 08 — Execution

## 1. Purpose

Execution runs a lifted program in the target engine and returns the result.
The result includes the outcome, the standard output, the standard error, the
special `fuzzout` output, and the run time. The source files are in
[`Sources/Fuzzilli/Execution/`](../Sources/Fuzzilli/Execution/) and
[`Sources/libreprl/`](../Sources/libreprl/).

## 2. The script runner protocol

The `ScriptRunner` protocol (see
[`ScriptRunner.swift`](../Sources/Fuzzilli/Execution/ScriptRunner.swift)) is the
interface to run a script. It has these members:

- `processArguments` — the command and its arguments.
- `env` — the environment variables.
- `run(_:withTimeout:)` — run a script and return an `Execution`.
- `setEnvironmentVariable(_:to:)` — set a variable before initialization.

The only production runner is `REPRL`.

## 3. The execution result

The `Execution` protocol (see
[`Execution.swift`](../Sources/Fuzzilli/Execution/Execution.swift)) gives the
result of a run. It has an `outcome`, three output strings, and an `execTime`.

The `ExecutionOutcome` enum has these cases:

- `succeeded` — the program ran and the exit code was zero.
- `failed(code)` — the program threw an uncaught exception.
- `crashed(signal)` — the target crashed with a signal.
- `timedOut` — the program ran longer than the timeout.
- `differential` — two runs gave different results. This supports differential
  fuzzing.

## 4. The REPRL runner

`REPRL` means "Read-Eval-Print-Reset-Loop" (see
[`REPRL.swift`](../Sources/Fuzzilli/Execution/REPRL.swift)). It reuses one child
process for many scripts, but it resets the global state between runs. This is
much faster than a new process for each script.

The Swift class is a thin wrapper around the C library `libreprl`. The C API is
in [`libreprl.h`](../Sources/libreprl/include/libreprl.h).

### 4.1 The run method

The method `run` does these steps:

1. It checks that the script fits the maximum data size (16 megabytes).
2. It counts the runs since the last reset. After a maximum, it forces a fresh
   child process.
3. It calls `reprl_execute` with the script, the timeout, and the fresh flag.
4. On a failure, it waits one second and retries once with a fresh process.
5. After too many consecutive failures, it stops the fuzzer.
6. It decodes the status into an `ExecutionOutcome`.

### 4.2 The REPRL execution object

The `REPRLExecution` class reads the output streams lazily. The output is valid
only before the next run, because the next run overwrites the shared buffers.
The class asserts this condition.

## 5. The REPRL C library

The POSIX implementation is in
[`libreprl-posix.c`](../Sources/libreprl/libreprl-posix.c). The mechanism is
this:

### 5.1 The communication channels

The library and the child process communicate through four channels:

- A control pipe from the fuzzer to the child (`REPRL_CHILD_CTRL_IN`).
- A control pipe from the child to the fuzzer (`REPRL_CHILD_CTRL_OUT`).
- A data channel from the fuzzer to the child (`REPRL_CHILD_DATA_IN`).
- A data channel from the child to the fuzzer (`REPRL_CHILD_DATA_OUT`).

The data channels are memory-mapped files of 16 megabytes. The child reads the
script from the data-in channel. The child writes `fuzzout` to the data-out
channel.

### 5.2 The child process

The library starts the child with `fork` (or `vfork` on Linux for speed). The
child maps the four channels to the fixed file descriptors with `dup2`. Then the
child calls `execve` to start the target engine. The target engine must support
the REPRL protocol.

### 5.3 The run protocol

For each run, the fuzzer writes the script to the data channel and sends a
command on the control pipe. The child reads the script, runs it, and resets its
state. The child sends the status back on the control pipe. The fuzzer reads the
status and decodes it with `RIFEXITED`, `RIFSIGNALED`, and `RIFTIMEDOUT`.

The library captures the standard output and the standard error through their
own memory-mapped files.

## 6. The socket library

The file [`libsocket.h`](../Sources/libsocket/include/libsocket.h) and its
implementations hold a small cross-platform socket library. The distributed
fuzzing uses it for network synchronization. See
[document 16](16-modules-distributed.md).

## 7. The standalone executor

The `JavaScriptExecutor` (see
[`Util/JavaScriptExecutor.swift`](../Sources/Fuzzilli/Util/JavaScriptExecutor.swift))
runs a script once in a normal child process, not through REPRL. The fuzzer uses
it during startup to check the command-line flags. Several tools also use it.
See [document 18](18-cli-tools.md).

## 8. The execute method on the fuzzer

The method `Fuzzer.execute` is the single entry point for a run. It does these
steps:

1. It lifts the program to the target language.
2. It dispatches the `PreExecute` event. The coverage evaluator clears the
   bitmap here.
3. It calls `runner.run` with the timeout.
4. It dispatches the `PostExecute` event.
5. If the fuzzer does differential fuzzing and the run succeeded, it runs the
   reference engine and compares the results.

The method takes an `ExecutionPurpose`, for example `.fuzzing`, `.minimization`,
or `.startup`. The purpose controls some behavior, for example whether a
differential run happens.
