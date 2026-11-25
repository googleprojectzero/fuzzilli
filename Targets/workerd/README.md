# Target: workerd

To build [workerd](https://github.com/cloudflare/workerd/) for fuzzing:

1. Clone workerd and follow its [getting started](https://github.com/cloudflare/workerd/blob/main/README.md#getting-started) instructions.
2. Run `fuzzbuild.sh` from the workerd root directory. It builds workerd with `--config=fuzzilli` (ASan plus coverage instrumentation). Set `CC` to override the default `clang-19`.
3. Check that REPRL works, using one of the sample configs in workerd's [`fuzzilli/`](https://github.com/cloudflare/workerd/tree/main/fuzzilli) directory:

        swift run REPRLRun <workerd-repo>/bazel-bin/src/workerd/server/workerd fuzzilli <workerd-repo>/fuzzilli/config.capnp --experimental

4. Run Fuzzilli:

        swift run -c release FuzzilliCli --profile=workerd <workerd-repo>/bazel-bin/src/workerd/server/workerd --additionalArguments=<workerd-repo>/fuzzilli/config.capnp,--experimental
