#!/bin/bash
set -e

# Run from the workerd root directory.
bazel --nohome_rc --nosystem_rc build --config=fuzzilli //src/workerd/server:workerd --action_env=CC="${CC:-clang-19}"
