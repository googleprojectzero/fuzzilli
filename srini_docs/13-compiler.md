# 13 — The compiler

## 1. Purpose

The compiler translates JavaScript source text into a FuzzIL program. This is
the reverse of lifting. The fuzzer uses the compiler to import a corpus of
real-world JavaScript, for example an engine test suite. The source files are in
[`Sources/Fuzzilli/Compiler/`](../Sources/Fuzzilli/Compiler/).

## 2. The two stages

The compiler has two stages:

1. The parser reads the JavaScript text and produces an abstract syntax tree
   (AST). The AST is a Protobuf message.
2. The compiler reads the AST and produces a FuzzIL program.

## 3. The parser

The parser is a Node.js program that uses the Babel library. The source is in
[`Sources/Fuzzilli/Compiler/Parser/`](../Sources/Fuzzilli/Compiler/Parser/). The
file [`parser.js`](../Sources/Fuzzilli/Compiler/Parser/parser.js) reads a
JavaScript file and writes the AST as a Protobuf file.

The Swift class `JavaScriptParser` (see
[`JavaScriptParser.swift`](../Sources/Fuzzilli/Compiler/JavaScriptParser.swift))
is the front end to this parser. It runs the Node.js parser with the
`JavaScriptExecutor`. The parser needs Node.js in the path and its npm
dependencies. The class checks that the parser works at construction.

## 4. The AST format

The file [`ast.proto`](../Sources/Fuzzilli/Protobuf/ast.proto) defines the AST
messages. There is a message for each syntax form, for example
`VariableDeclaration`, `FunctionDeclaration`, `IfStatement`, `WhileLoop`,
`ClassDeclaration`, and the expression nodes. The top message is `AST`. The file
[`ast.pb.swift`](../Sources/Fuzzilli/Protobuf/ast.pb.swift) is the generated
Swift code.

## 5. The compiler class

The `JavaScriptCompiler` (see
[`Compiler.swift`](../Sources/Fuzzilli/Compiler/Compiler.swift)) reads an AST and
builds a FuzzIL program with a program builder. The method `compile(_ ast:)` is
the entry point. The compiler walks the AST top to bottom.

### 5.1 The compile methods

The compiler has one method per node kind:

- `compileStatement` — compile a statement node.
- `compileClass` — compile a class declaration.
- expression compile methods — compile the expression nodes.

Each method emits the matching FuzzIL operations through the builder. For
example, an `IfStatement` becomes a `buildIfElse` call. A `CallExpression`
becomes a `callFunction` call.

### 5.2 The error handling

The compiler throws a `CompilerError` for a problem:

- `invalidASTError` — the AST is malformed.
- `invalidNodeError` — a node is missing a required field.
- `unsupportedFeatureError` — the feature is not yet supported, for example some
  labels.

The compiler does not support every JavaScript feature. An unsupported feature
raises the error. The import logic can skip or fix such a program.

## 6. The role in corpus import

The command-line driver can compile a directory of JavaScript files. The
compiled programs become the import corpus. The import then runs each program,
and it keeps the programs with new coverage. See the corpus import in
[document 00](00-overview.md) and [document 10](10-corpus.md).

A compiled program often uses functions that the fuzzing environment does not
have, for example test helpers. The import-with-fixup logic removes calls to
these functions. See [document 00](00-overview.md).
