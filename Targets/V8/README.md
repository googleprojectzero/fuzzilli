# Target: v8

To build v8 for fuzzing:

1. Follow the instructions at https://v8.dev/docs/build
2. Run the fuzzbuild.sh script in the v8 root directory
3. out/fuzzbuild/d8 will be the JavaScript shell for the fuzzer

Note that sanitizer coverage for v8 is currently not supported on macOS as it is missing from v8's custom clang toolchain.

## Differential fuzzing (v8Dumpling profile)

The `v8Dumpling` profile compares frame dumps from the interpreter, Sparkplug, Maglev, and
Turbofan. It passes `--maglev-dumping`, `--turbofan-dumping`, `--sparkplug-dumping`,
`--interpreter-dumping`, and `--dump-out-filename` to d8. These flags are only available when
V8 is built with the `v8_dumpling=true` gn argument, which `fuzzbuild.sh` enables. Without it,
the flags are unknown to d8 and no dumps are written, so differential fuzzing cannot observe
any differences.
