# 12 — The environment model

## 1. Purpose

The environment model describes the target engine to the fuzzer. It lists the
builtins, the object groups, the properties, the methods, and the interesting
values. The code generators and the typer read this model. The source file is
[`JavaScriptEnvironment.swift`](../Sources/Fuzzilli/Environment/JavaScriptEnvironment.swift).

## 2. The environment component

`JavaScriptEnvironment` is a `ComponentBase`. The fuzzer creates one instance.
The constructor takes the additional builtins, object groups, enumerations, and
options bags from the profile. See [document 15](15-profiles.md).

## 3. The builtins

A builtin is a global value, for example `Object`, `Array`, `Math`, or `print`.
The environment holds the type of each builtin. The methods are these:

- `hasBuiltin(_:)` — whether a builtin exists.
- `type(ofBuiltin:)` — the type of a builtin.

The environment also lists the typed-array constructors, the well-known symbols,
and the `typeof` result names.

## 4. The interesting values

The environment holds sets of values that often trigger bugs. These sets are
these:

- `interestingIntegers` — values near the limits of Int32, Uint32, and the
  double precision, and values near engine limits such as the V8 string maximum
  length.
- `interestingFloats` — infinity, not-a-number, zero, and values near the double
  limits.
- `interestingStrings` — the `typeof` names and the empty string.
- `interestingRegExps` — regular-expression patterns that stress the engine.

A value generator uses these sets. See [document 04](04-code-generation.md).

## 5. The object group

An `ObjectGroup` (see the same file) describes a kind of object. A group holds a
name, the properties with their types, the methods with their signatures, an
optional parent group, and an optional constructor path.

The property `instanceType` is the type of an instance of the group. The
environment builds the instance type from the properties and the methods, or the
caller provides it.

The typer uses the group to infer the type of a property access or a method
call. For example, the group for `Array` lists the methods `push`, `pop`, and
`slice` with their signatures.

### 5.1 The dynamic groups

A program can define its own groups, for example a class or a Wasm module. These
dynamic groups have a name with a special prefix, for example `_fuzz_`. The
prefix must be registered in `ILType.dynamicObjectGroupPrefixes`. See
[document 02](02-type-system.md).

## 6. The options bag

An `OptionsBag` (see the same file) describes an options object, for example the
options of a `Intl` constructor. The bag holds the type of each option and a
selection mode:

- `anySubset` — select any random subset of the options.
- `exactlyOne` — select exactly one option.

A code generator uses the bag to build a plausible options object.

## 7. The enumerations

An enumeration is a set of named values. The profile can add enumerations. The
`OperationMutator` uses an enumeration to pick a valid value for a named
variable, for example a time-zone name. See [document 05](05-mutators.md).

## 8. The named value generators

The environment can hold a generator for a named integer or a named string. The
`OperationMutator` uses these generators to produce a schema-correct value. For
example, a named-string generator can produce a valid locale string.

## 9. The role in fuzzing

The environment model is the key to correct code. Without the model, the fuzzer
would generate many programs that throw a type error. With the model, the fuzzer
picks a function for a call, an object for a method call, and a valid argument
for a built-in. This raises the correctness rate and finds deeper bugs.

The model is not complete and not always correct. The `ExplorationMutator` and
the `ProbingMutator` fill the gaps at run time. See [document 05](05-mutators.md).
