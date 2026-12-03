# 15 — Target profiles

## 1. Purpose

A profile configures the fuzzer for one target engine. Each engine needs
different command-line flags, different startup checks, and different extra code
generators. The source files are in
[`Sources/Fuzzilli/Profiles/`](../Sources/Fuzzilli/Profiles/).

## 2. The profile structure

The `Profile` struct (see
[`Profile.swift`](../Sources/Fuzzilli/Profiles/Profile.swift)) holds this data:

- `processArgs` — a function that returns the command-line flags for the target.
- `processArgsReference` — the flags for the reference engine in differential
  fuzzing, or `nil`.
- `processEnv` — the environment variables for the target.
- `maxExecsBeforeRespawn` — the number of runs before a fresh process.
- `timeout` — a fixed timeout or an interval.
- `codePrefix` and `codeSuffix` — text that the lifter adds to every program.
- `ecmaVersion` — the ECMAScript version for the lifter.
- `startupTests` — snippets with an expected result.
- `additionalCodeGenerators` — extra generators with weights.
- `additionalProgramTemplates` — extra templates.
- `disabledCodeGenerators` and `disabledMutators` — names to remove.
- `additionalBuiltins`, `additionalObjectGroups`, `additionalEnumerations`, and
  `additionalOptionsBags` — extra environment data.
- `optionalPostProcessor` — an optional post-processor.

The property `isDifferential` is true when the profile sets the reference flags.

## 3. The available profiles

The `profiles` dictionary maps a name to a profile. The names are these:

`qtjs`, `qjs`, `jsc`, `spidermonkey`, `v8`, `v8Sandbox`, `v8Dumpling`,
`duktape`, `jerryscript`, `xs`, `v8holefuzzing`, `serenity`, `njs`, and
`workerd`.

The command-line flag `--profile` selects one. See
[document 18](18-cli-tools.md).

## 4. The startup tests

A startup test is a code snippet and an expected result. The result is
`shouldSucceed`, `shouldCrash`, or `shouldNotCrash`. The fuzzer runs the tests at
startup. The method `Fuzzer.runStartupTests` runs them.

The tests confirm that the setup is correct. For the V8 profile, the tests check
that the Fuzzilli integration works and that common crash types are detected.
For example, `fuzzilli('FUZZILLI_CRASH', 0)` must crash. If a test fails, the
fuzzer stops. This prevents a run with a wrong build.

## 5. The V8 profile example

The `v8Profile` (see
[`V8Profile.swift`](../Sources/Fuzzilli/Profiles/V8Profile.swift)) shows a full
profile. It does these things:

- It builds the V8 flags with a helper function.
- It respawns the process after 1000 runs.
- It uses a timeout interval of 300 to 900 milliseconds.
- It adds generators that force JIT compilation, for example
  `ForceTurboFanCompilationGenerator`.
- It adds V8-specific builtins and object groups.

## 6. The shared V8 configuration

The file
[`V8CommonProfile.swift`](../Sources/Fuzzilli/Profiles/V8CommonProfile.swift)
holds the shared code for the V8 profiles. The variants are these:

- `v8Profile` — the normal V8 profile.
- `v8SandboxProfile` — the V8 sandbox mode.
- `v8DumplingProfile` — the differential profile with the Dumpling tool.
- `v8HoleFuzzingProfile` — the profile for the hole-fuzzing technique.

The differential profile uses the `DumplingDiffOracle`. See section 8.

## 7. The extension of the model

A profile extends the environment model with its additional builtins, object
groups, enumerations, and options bags. The command-line driver passes these to
the `JavaScriptEnvironment` constructor. See [document 12](12-environment.md).

A profile also adds generators and templates. The command-line driver merges
these with the built-in lists. A profile can disable a generator or a mutator by
name.

## 8. The differential oracle

A differential profile compares two runs of a program: one optimized and one
unoptimized. The two runs should give the same result. A difference is a
possible bug.

The `DiffOracle` (see
[`DumplingDiffOracle/Oracle.swift`](../Sources/Fuzzilli/DumplingDiffOracle/Oracle.swift))
compares the two dump outputs. The method `Fuzzer.executeDifferentialIfNeeded`
runs the reference engine and calls the oracle. A difference gives the
`differential` outcome. See [document 08](08-execution.md).
