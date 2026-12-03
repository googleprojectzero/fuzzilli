# 17 — Serialization

## 1. Purpose

Serialization converts a FuzzIL program to bytes and back. The fuzzer uses
serialization to store programs on disk, to import a corpus, and to send
programs between instances. The format is Protocol Buffers (Protobuf). The
source files are in
[`Sources/Fuzzilli/Protobuf/`](../Sources/Fuzzilli/Protobuf/).

## 2. The schema files

There are four schema files:

| File | Content |
|------|---------|
| [`program.proto`](../Sources/Fuzzilli/Protobuf/program.proto) | The program and the instruction |
| [`operations.proto`](../Sources/Fuzzilli/Protobuf/operations.proto) | One message per operation |
| [`ast.proto`](../Sources/Fuzzilli/Protobuf/ast.proto) | The JavaScript AST for the compiler |
| [`sync.proto`](../Sources/Fuzzilli/Protobuf/sync.proto) | The distributed-fuzzing messages |

Each `.proto` file has a generated `.pb.swift` file. The script
[`gen_programproto.py`](../Sources/Fuzzilli/Protobuf/gen_programproto.py)
generates part of these files. The
[`README.md`](../Sources/Fuzzilli/Protobuf/README.md) explains the process.

## 3. The program message

The `Program` message (in `program.proto`) holds these fields:

- `uuid` — the unique id.
- `code` — the list of instructions.
- `comments` — the comments.
- `parent` — the parent program, for inspection.
- `isBundle` — the bundle flag.
- `version` — the schema version.

The field `version` must match `Program.protobufVersion`. The fuzzer rejects a
program with a different version. See [document 01](01-fuzzil-language.md).

## 4. The instruction message

The `Instruction` message holds the inout variables and the operation. The
operation is a `oneof`. The `oneof` has one case for each operation, more than
390 cases. A new operation case goes at the end, to keep the existing encoding
valid.

The operation can also be an index (`opIdx`) instead of a full message. The
index refers to an earlier operation in the same corpus. This avoids a repeat of
a shared operation.

## 5. The instruction conversion

The conversion logic is in
[`Instruction.swift`](../Sources/Fuzzilli/FuzzIL/Instruction.swift), not in the
generated code. The reason is this: an operation message often does not hold the
number of inputs. That count is only in the instruction. For example, the
`CreateArray` message does not hold the element count. The decoder reads the
count from the instruction inouts.

## 6. The operation cache

The `ProtoCache` (see
[`ProtoUtils.swift`](../Sources/Fuzzilli/Protobuf/ProtoUtils.swift)) is a cache
of operations. It supports the `opIdx` encoding. There are two kinds:

- The encoding cache maps an operation to an index.
- The decoding cache maps an index to an operation.

The cache makes a corpus smaller, because a shared operation appears only once.

## 7. The corpus encoding

The function `encodeProtobufCorpus` encodes a collection of programs with one
shared operation cache. The function `decodeProtobufCorpus` decodes the bytes
back. The encoding is deterministic, because the cache uses the index of the
first occurrence. The basic corpus uses these functions for its state. See
[document 10](10-corpus.md).

## 8. The sync messages

The `sync.proto` file holds the distributed-fuzzing messages:

- `LogMessage` — a forwarded log message.
- `FuzzerState` — the exported state: the corpus, the evaluator state, the Wasm
  flag, and the bundle flag.
- `Statistics` — the statistics package, with a `ContributorStats` message per
  contributor.

The `FuzzerState` message supports the fast state synchronization. See
[document 00](00-overview.md) and [document 16](16-modules-distributed.md).

## 9. The ProtobufConvertible protocol

A type that converts to Protobuf conforms to `ProtobufConvertible`. The protocol
has an associated `ProtobufType`, an `asProtobuf` method, and a decoding
initializer. The `Program` and the `Instruction` types conform to it.
