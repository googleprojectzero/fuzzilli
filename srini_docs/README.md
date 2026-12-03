# Fuzzilli Architecture Documentation

This folder contains the architecture documentation for Fuzzilli. Fuzzilli is a
coverage-guided fuzzer for dynamic language interpreters, and in particular for
JavaScript and WebAssembly engines.

The documentation describes what the source code in [`Sources/`](../Sources/)
does. Each document explains one subsystem. The author wrote the text from the
source code, not from the code comments.

## How to read this document set

Read the documents in this order. Each document is independent, but the later
documents refer to the earlier ones.

| # | Document | Subject |
|---|----------|---------|
| 00 | [System overview](00-overview.md) | The purpose, the components, and the data flow |
| 01 | [The FuzzIL language](01-fuzzil-language.md) | The intermediate language for programs |
| 02 | [The type system](02-type-system.md) | Static type inference for FuzzIL |
| 03 | [The program builder](03-program-builder.md) | The API that builds and mutates code |
| 04 | [Code generation and templates](04-code-generation.md) | Code generators and program templates |
| 05 | [The mutators](05-mutators.md) | The mutation strategies |
| 06 | [The fuzzing engines](06-engines.md) | The fuzzing loops |
| 07 | [Lifting](07-lifting.md) | Translation from FuzzIL to a target language |
| 08 | [Execution](08-execution.md) | The run of a program in the target engine |
| 09 | [Evaluation and coverage](09-evaluation-coverage.md) | The score of a program |
| 10 | [The corpus](10-corpus.md) | The store of interesting programs |
| 11 | [Minimization](11-minimization.md) | The reduction of programs |
| 12 | [The environment model](12-environment.md) | The model of the target engine |
| 13 | [The compiler](13-compiler.md) | Translation from JavaScript to FuzzIL |
| 14 | [WebAssembly support](14-wasm.md) | The Wasm subsystem |
| 15 | [Target profiles](15-profiles.md) | The configuration per target engine |
| 16 | [Modules and distributed fuzzing](16-modules-distributed.md) | Statistics, storage, and synchronization |
| 17 | [Serialization](17-serialization.md) | The Protobuf format |
| 18 | [Command-line programs and tools](18-cli-tools.md) | The executables |
| 19 | [Utilities](19-utilities.md) | The shared helper types |

## Conventions in this document set

The author writes this documentation in ASD-STE100 Simplified Technical English.
The rules of that standard are these:

- Each sentence is short.
- Each sentence has one idea.
- The text uses the active voice.
- The text uses the present tense where possible.
- The text uses one term for one thing.

The documentation uses these terms consistently:

- **The fuzzer** is one instance of the `Fuzzer` class.
- **A program** is one `Program` object, which holds FuzzIL code.
- **An instruction** is one `Instruction`, which is one `Operation` plus its variables.
- **The target** is the JavaScript or WebAssembly engine under test.
- **A sample** is a program that the fuzzer produces or imports.
- **An interesting program** is a program that triggers new code coverage.
