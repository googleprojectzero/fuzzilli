// Copyright 2019 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
// https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import Foundation

/// Supported versions of the ECMA standard.
public enum ECMAScriptVersion {
    case es5
    case es6
}

/// Lifts a FuzzIL program to JavaScript.
public class JavaScriptLifter: Lifter {
    public static let wasmProxyPrefix = """
        const fuzzing_imports = new Proxy({}, {
            get: (target, moduleName) => {
                return new Proxy({}, {
                    get: (target, fieldName) => {
                        if (moduleName === 'fuzzing-support') {
                            if (fieldName === 'wasmtag') {
                                return new WebAssembly.Tag({ 'parameters': ['i32'] });
                            }
                            if (fieldName === 'jstag') {
                                return WebAssembly.JSTag;
                            }
                        }
                        return () => undefined;
                    }
                });
            }
        });
        """

    /// Prefix and suffix to surround the emitted code in
    private let prefix: String
    private let suffix: String

    private let logger: Logger
    private var wasmLiftingFailures = 0
    private var liftedSamples = 0

    /// The version of the ECMAScript standard that this lifter generates code for.
    let version: ECMAScriptVersion

    /// This environment is used if we need to re-type a program before we compile Wasm code.
    private var environment: JavaScriptEnvironment

    /// Force emission of variables even if the result is unused.
    private let alwaysEmitVariables: Bool

    /// Stack of for-loop header parts. A for-loop's header consists of three different blocks (initializer, condition, afterthought), which
    /// are lifted independently but should then typically be combined into a single line. This helper stack makes that possible.
    struct ForLoopHeader {
        var initializer = ""
        var condition = ""
        // No need for the afterthought string since this struct will be consumed
        // by the handler for the afterthought block.
        var loopVariables = [String]()
    }
    private var forLoopHeaderStack = Stack<ForLoopHeader>()

    // Stack for object literals.
    private var objectLiteralStack = Stack<ObjectLiteralWriter>()
    private var currentObjectLiteral: ObjectLiteralWriter {
        get {
            return objectLiteralStack.top
        }
        set(newValue) {
            objectLiteralStack.top = newValue
        }
    }

    struct FunctionLiftingState {
        let outputVariable: Variable
        // If true, the function refers to itself (e.g. recursion), preventing inlining.
        let isSelfReferencing: Bool
        // For inlineable functions:
        var parameters: String = ""
        var isAsync: Bool = false
        let startInstructionIndex: Int
    }
    private var functionLiftingStack = Stack<FunctionLiftingState>()

    struct ClassComputedPropertyKey {
        let blockDepth: Int
        let isStatic: Bool
        let value: String?
        let containsYield: Bool
        let containsAwait: Bool
    }
    private var classComputedPropertyKeyStack = Stack<ClassComputedPropertyKey>()

    private var functionExpressionStack = Stack<(outputVariable: Variable, header: String)?>()

    // Mapping from the Variable which holds the module (output of EndBundleModule) to the module name.
    private var moduleNames: [Variable: String] = [:]

    public init(
        prefix: String = "",
        suffix: String = "",
        ecmaVersion: ECMAScriptVersion,
        environment: JavaScriptEnvironment,
        alwaysEmitVariables: Bool = false
    ) {
        self.prefix = prefix
        self.suffix = suffix
        self.version = ecmaVersion
        self.environment = environment
        self.logger = Logger(withLabel: "JavaScriptLifter")
        self.alwaysEmitVariables = alwaysEmitVariables
    }

    func isUsedInBlock(variable: Variable, blockStart: Int, blockEnd: Int, analyzer: DefUseAnalyzer)
        -> Bool
    {
        // Check if any use of 'variable' is inside [blockStart, blockEnd]
        // Note: The variable is defined at blockStart, so we only care about uses strictly after that.
        // And strictly before or at blockEnd (the EndInstruction itself can use the variable).
        return analyzer.uses(of: variable).contains {
            $0.index > blockStart && $0.index <= blockEnd
        }
    }

    public func lift(_ program: Program, withOptions options: LiftingOptions) -> String {
        liftedSamples += 1
        // Perform some analysis on the program, for example to determine variable uses
        var needToSupportExploration = false
        var needToSupportProbing = false
        var needToSupportFixup = false
        var needToSupportWasm = false
        var needToSupportWasmProxy = false
        var analyzer = DefUseAnalyzer(for: program)
        // If this program has a WasmModule, i.e. has a BeginWasmModule / EndWasmModule instruction, we need a typer to collect type information for lifting of that module.
        // This typer is shared across WasmLifters and a WasmLifter is only valid for a single WasmModule.
        var typer: JSTyper? = nil
        // The currently active WasmLifter, we can only have one of them.
        var wasmInstructions = Code(isBundle: false)

        // Map block start index to end index.
        let blockEndIndices = program.code.reduce(
            into: (indices: [Int: Int](), stack: Stack<Int>())
        ) { context, instr in
            if instr.isBlockEnd {
                let start = context.stack.pop()
                context.indices[start] = instr.index
            }
            if instr.isBlockStart {
                context.stack.push(instr.index)
            }
        }.indices

        var reservedNames = Set<String>()
        for instr in program.code {
            analyzer.analyze(instr)
            if instr.op is Explore { needToSupportExploration = true }
            if instr.op is Probe { needToSupportProbing = true }
            if instr.op is Fixup { needToSupportFixup = true }
            if instr.op is BeginWasmModule { needToSupportWasm = true }
            if instr.op is RawWasmModule { needToSupportWasmProxy = true }
            switch instr.op.opcode {
            case .createNamedVariable(let op):
                reservedNames.insert(op.variableName)
            case .createNamedDisposableVariable(let op):
                reservedNames.insert(op.variableName)
            case .createNamedAsyncDisposableVariable(let op):
                reservedNames.insert(op.variableName)
            default:
                if let op = instr.op as? BeginAnyNamedFunction, let name = op.functionName {
                    reservedNames.insert(name)
                }
            }
        }
        analyzer.finishAnalysis()

        if needToSupportWasm {
            // If we need to support Wasm we need to type all instructions outside of Wasm such that the WasmLifter can access extra type information during lifting.
            typer = JSTyper(for: environment)
        }

        var w = JavaScriptWriter(
            analyzer: analyzer, version: version,
            stripComments: !options.contains(.includeComments),
            includeLineNumbers: options.contains(.includeLineNumbers),
            alwaysEmitVariables: alwaysEmitVariables,
            reservedNames: reservedNames)

        var wasmCodeStarts: Int? = nil
        var wasmTypeGroupStarts: Int? = nil

        if options.contains(.includeComments), let header = program.comments.at(.header) {
            w.emitComment(header)
        }

        let hasPrefixScript =
            !prefix.isEmpty || needToSupportExploration || needToSupportProbing
            || needToSupportFixup || needToSupportWasmProxy
        if program.code.isBundle && hasPrefixScript {
            // Put the profile prefix and the prefixCodes below into a separate bundle script at the start.
            w.emitBundleScriptStart()
        }

        w.emitBlock(prefix)

        if needToSupportExploration {
            w.emitBlock(JavaScriptExploreLifting.prefixCode)
        }

        if needToSupportProbing {
            w.emitBlock(JavaScriptProbeLifting.prefixCode)
        }

        if needToSupportFixup {
            w.emitBlock(JavaScriptFixupLifting.prefixCode)
        }

        if needToSupportWasmProxy {
            w.emitBlock(JavaScriptLifter.wasmProxyPrefix)
        }

        // Singular operation handling.
        // Singular operations (e.g. class constructors or switch default cases) should only occur once inside their surrounding blocks. If there are
        // multiple singular operations, then all but the first one are ignored. We implement this here simply by commenting them out, for which we
        // need some additional state tracking.
        struct Block {
            var seenSingularOperation = false
            var singularOperationName = ""
            var previouslyIgnoringCode: Bool
        }
        var activeBlocks = Stack([Block(previouslyIgnoringCode: false)])
        var currentlyIgnoringCode = false

        // Helper function to bind a variable to |this|. This requires special handling because |this| must never be reassigned (`this = 42;`) as that is a syntax error.
        func bindVariableToThis(_ v: Variable) {
            // Assignments to |this| are syntax errors, so we use assign() here (instead of declare()) which will make sure to emit a local variable if the FuzzIL variable is ever reassigned.
            w.assign(Identifier.new("this"), to: v)
        }

        func shouldLiftAsFunctionExpression(_ instr: Instruction) -> Bool {
            guard !classComputedPropertyKeyStack.isEmpty,
                classComputedPropertyKeyStack.top.blockDepth == activeBlocks.count - 1
            else {
                return false
            }
            guard let endIndex = blockEndIndices[instr.index] else {
                fatalError("Block analysis failed")
            }
            return !isUsedInBlock(
                variable: instr.output, blockStart: instr.index, blockEnd: endIndex,
                analyzer: analyzer)
        }

        for instr in program.code {
            if options.contains(.includeComments),
                let comment = program.comments.at(.instruction(instr.index))
            {
                w.emitComment(comment)
            }

            // Collect type information that we might pass to the WasmLifter.
            typer?.analyze(instr)

            // Singular operation handling:
            // All but the first singular operation in the same block are removed.
            // TODO(saelo): instead consider enforcing this in FuzzIL already.
            if currentlyIgnoringCode && !activeBlocks.top.previouslyIgnoringCode {
                currentlyIgnoringCode = false
            }
            if instr.isSingular {
                if activeBlocks.top.seenSingularOperation {
                    currentlyIgnoringCode = true
                    assert(activeBlocks.top.singularOperationName == instr.op.name)
                }
                activeBlocks.top.seenSingularOperation = true
                activeBlocks.top.singularOperationName = instr.op.name
            }
            if instr.isBlockEnd {
                currentlyIgnoringCode = activeBlocks.pop().previouslyIgnoringCode
            }
            if instr.isBlockStart {
                activeBlocks.push(Block(previouslyIgnoringCode: currentlyIgnoringCode))
            }
            if currentlyIgnoringCode {
                continue
            }

            // Pass Wasm instructions to the WasmLifter
            if instr.op is WasmOperation {
                // Forward all the Wasm related instructions to the WasmLifter,
                // they will be emitted once we see the end of the module.
                wasmInstructions.append(instr)
                continue
            }

            if instr.op is WasmTypeOperation {
                if instr.op is WasmBeginTypeGroup {
                    assert(wasmTypeGroupStarts == nil)
                    wasmTypeGroupStarts = instr.index
                } else if instr.op is WasmEndTypeGroup {
                    w.emitComment("Wasm type group:")
                    let code = Code(
                        program.code[wasmTypeGroupStarts!...instr.index], isBundle: false)
                    wasmTypeGroupStarts = nil
                    w.emitComment(FuzzILLifter().lift(code))
                }
                continue
            }

            // Handling of guarded operations, part 1: we emit a try-catch around guarded operations so prepare for that.
            var guarding = false
            if instr.isGuarded {
                assert(!instr.isBlock, "Cannot wrap block headers/footers in try-catch")
                guarding = true

                // Emit all pending expressions so that the guarded operation is guaranteed to lift to a single line.
                w.emitPendingExpressions()

                // We need to declare all outputs of the guarded operation before the try-catch so that they are
                // visible to subsequent code.
                assert(
                    instr.numInnerOutputs == 0,
                    "Inner outputs are not currently supported in guarded operations")
                let neededOutputs = instr.allOutputs.filter({ analyzer.numUses(of: $0) > 0 })
                if !neededOutputs.isEmpty {
                    let VARS = w.declareAll(neededOutputs).joined(separator: ", ")
                    let LET = w.varKeyword
                    w.emit("\(LET) \(VARS);")
                }

                // Lift the operation into a temporary buffer, then wrap the resulting code into try-catch afterwards.
                w.pushTemporaryOutputBuffer(initialIndentionLevel: 0)
            }

            // Retrieve all input expressions.
            //
            // Here we assume that the input expressions are evaluated exactly in the order that they appear in the instructions inputs array.
            // If that is not the case, it may change the program's semantics as inlining could reorder operations, see JavaScriptWriter.retrieve
            // for more details.
            // We also have some lightweight checking logic to ensure that the input expressions are retrieved in the correct order.
            // This does not guarantee that they will also _evaluate_ in that order at runtime, but it's probably a decent approximation.
            let inputsToRetrieve: ArraySlice<Variable> =
                instr.op is EndWasmModule ? [] : instr.inputs
            guard let inputs = w.retrieve(expressionsFor: inputsToRetrieve) else {
                fatalError(
                    "Missing one or more expressions for inputs \(instr.inputs) of \(instr).\n"
                        + "Program is \(FuzzILLifter().lift(program, withOptions: .includeComments))\n"
                        + "Dying now.")
            }
            var nextExpressionToFetch = 0
            func input(_ i: Int) -> Expression {
                assert(i == nextExpressionToFetch)
                nextExpressionToFetch += 1
                return inputs[i]
            }
            // Retrieves the expression for the given input and makes sure that it is an identifier. If necessary, this will create a temporary variable.
            func inputAsIdentifier(_ i: Int) -> Expression {
                let expr = input(i)
                let identifier = w.ensureIsIdentifier(expr, for: instr.input(i))
                assert(identifier.type === Identifier)
                return identifier
            }

            switch instr.op.opcode {
            case .loadInteger(let op):
                let expr: Expression
                if op.value < 0 {
                    expr = NegativeNumberLiteral.new(String(op.value))
                } else {
                    expr = NumberLiteral.new(String(op.value))
                }
                w.assign(expr, to: instr.output)

            case .loadBigInt(let op):
                let expr: Expression
                if op.value < 0 {
                    expr = NegativeNumberLiteral.new(String(op.value) + "n")
                } else {
                    expr = NumberLiteral.new(String(op.value) + "n")
                }
                w.assign(expr, to: instr.output)

            case .loadFloat(let op):
                let expr = liftFloatValue(op.value)
                w.assign(expr, to: instr.output)

            case .loadString(let op):
                let escaped = op.value.replacingOccurrences(of: "\"", with: "\\\"")
                w.assign(StringLiteral.new("\"\(escaped)\""), to: instr.output)

            case .loadRegExp(let op):
                let flags = op.flags.asString()
                w.assign(RegExpLiteral.new() + "/" + op.pattern + "/" + flags, to: instr.output)

            case .loadBoolean(let op):
                w.assign(Literal.new(op.value ? "true" : "false"), to: instr.output)

            case .loadUndefined:
                w.assign(Identifier.new("undefined"), to: instr.output)

            case .loadNull:
                w.assign(Literal.new("null"), to: instr.output)

            case .loadThis:
                bindVariableToThis(instr.output)

            case .loadArguments:
                w.assign(Identifier.new("arguments"), to: instr.output)

            case .createNamedVariable(let op):
                assert(op.declarationMode == .none || op.hasInitialValue)
                if op.hasInitialValue {
                    switch op.declarationMode {
                    case .none:
                        fatalError("This declaration mode doesn't have an initial value")
                    case .global:
                        w.emit("\(op.variableName) = \(input(0));")
                    case .var:
                        // Small optimization: turn `var x = undefined;` into just `var x;`
                        let initialValue = input(0).text
                        if initialValue == "undefined" {
                            w.emit("var \(op.variableName);")
                        } else {
                            w.emit("var \(op.variableName) = \(initialValue);")
                        }
                    case .let:
                        // Small optimization: turn `let x = undefined;` into just `let x;`
                        let initialValue = input(0).text
                        if initialValue == "undefined" {
                            w.emit("let \(op.variableName);")
                        } else {
                            w.emit("let \(op.variableName) = \(initialValue);")
                        }
                    case .const:
                        w.emit("const \(op.variableName) = \(input(0));")
                    }
                    w.declare(instr.output, sourceName: op.variableName)
                } else {
                    // Emit an explicit declaration if we're going to use the variable in an export.
                    // This avoids "export {SomeBuiltin as foo}" and forces "const v1 = SomeBuiltin; export {v1 as foo}".
                    if analyzer.uses(of: instr.output).contains(where: { $0.op is ExportVariables })
                    {
                        let V = w.declare(instr.output)
                        w.emit("const \(V) = \(op.variableName);")
                    } else {
                        w.declare(instr.output, sourceName: op.variableName)
                    }
                }

            case .createNamedDisposableVariable(let op):
                w.emit("using \(op.variableName) = \(input(0));")
                w.declare(instr.output, sourceName: op.variableName)

            case .createNamedAsyncDisposableVariable(let op):
                w.emit("await using \(op.variableName) = \(input(0));")
                w.declare(instr.output, sourceName: op.variableName)

            case .loadDisposableVariable:
                let V = w.declare(instr.output)
                w.emit("using \(V) = \(input(0));")

            case .loadAsyncDisposableVariable:
                let V = w.declare(instr.output)
                w.emit("await using \(V) = \(input(0));")

            case .beginObjectLiteral:
                // We force all expressions to evaluate before the object literal.
                // Technically we could allow expression inlining into object literals, but
                // in practice it wouldn't work a lot of the time (e.g. whenever we have
                // more than one value to inline) so isn't all that useful and adds complexity.
                w.emitPendingExpressions()

                objectLiteralStack.push(ObjectLiteralWriter())

                // Push a dummy script writer so we can assert that nothing writes to it (which shouldn't happen).
                w.pushTemporaryOutputBuffer(initialIndentionLevel: 0)

            case .objectLiteralAddProperty(let op):
                let PROPERTY = quoteIdentifierIfNeeded(op.propertyName)
                let VALUE = input(0)
                currentObjectLiteral.addField("\(PROPERTY): \(VALUE)")

            case .objectLiteralAddElement(let op):
                let INDEX = op.index < 0 ? "[\(op.index)]" : String(op.index)
                let VALUE = input(0)
                currentObjectLiteral.addField("\(INDEX): \(VALUE)")

            case .objectLiteralAddComputedProperty:
                let PROPERTY = input(0)
                let VALUE = input(1)
                currentObjectLiteral.addField("[\(PROPERTY)]: \(VALUE)")

            case .objectLiteralCopyProperties:
                let EXPR = SpreadExpression.new() + "..." + input(0)
                currentObjectLiteral.addField("\(EXPR)")

            case .objectLiteralSetPrototype:
                let PROTO = input(0)
                currentObjectLiteral.addField("__proto__: \(PROTO)")

            case .beginObjectLiteralMethod(let op):
                let vars = w.declareAll(instr.innerOutputs.dropFirst(), usePrefix: "a")
                var defaultValues = [String?](repeating: nil, count: op.parameters.count)
                for (inputIdx, paramIdx) in op.parameters.defaultParameterIndices.enumerated() {
                    defaultValues[paramIdx] = inputs[inputIdx].text
                }
                let PARAMS = liftParameters(op.parameters, as: vars, defaultValues: defaultValues)
                let METHOD = quoteIdentifierIfNeeded(op.methodName)
                let generator = op.isGenerator ? "*" : ""
                let asyncStr = op.isAsync ? "async " : ""
                currentObjectLiteral.beginMethod(
                    "\(asyncStr)\(generator)\(METHOD)(\(PARAMS)) {", &w)
                bindVariableToThis(instr.innerOutput(0))

            case .endObjectLiteralMethod:
                currentObjectLiteral.endMethod(&w)

            case .beginObjectLiteralComputedMethod(let op):
                let vars = w.declareAll(instr.innerOutputs.dropFirst(), usePrefix: "a")
                var defaultValues = [String?](repeating: nil, count: op.parameters.count)
                for (inputIdx, paramIdx) in op.parameters.defaultParameterIndices.enumerated() {
                    defaultValues[paramIdx] = inputs[1 + inputIdx].text
                }
                let PARAMS = liftParameters(op.parameters, as: vars, defaultValues: defaultValues)
                let METHOD = input(0)
                let generator = op.isGenerator ? "*" : ""
                let asyncStr = op.isAsync ? "async " : ""
                currentObjectLiteral.beginMethod(
                    "\(asyncStr)\(generator)[\(METHOD)](\(PARAMS)) {", &w)
                bindVariableToThis(instr.innerOutput(0))

            case .endObjectLiteralComputedMethod:
                currentObjectLiteral.endMethod(&w)

            case .beginObjectLiteralGetter(let op):
                assert(instr.numInnerOutputs == 1)
                let PROPERTY = quoteIdentifierIfNeeded(op.propertyName)
                currentObjectLiteral.beginMethod("get \(PROPERTY)() {", &w)
                bindVariableToThis(instr.innerOutput(0))

            case .beginObjectLiteralComputedGetter:
                let PROPERTY = input(0)
                currentObjectLiteral.beginMethod("get [\(PROPERTY)]() {", &w)
                bindVariableToThis(instr.innerOutput(0))

            case .beginObjectLiteralSetter(let op):
                assert(instr.numInnerOutputs == 2)
                let vars = w.declareAll(instr.innerOutputs.dropFirst(), usePrefix: "a")
                let PARAMS = liftParameters(op.parameters, as: vars)
                let PROPERTY = quoteIdentifierIfNeeded(op.propertyName)
                currentObjectLiteral.beginMethod("set \(PROPERTY)(\(PARAMS)) {", &w)
                bindVariableToThis(instr.innerOutput(0))

            case .beginObjectLiteralComputedSetter:
                let vars = w.declareAll(instr.innerOutputs.dropFirst(), usePrefix: "a")
                let PARAMS = liftParameters(Parameters(count: 1), as: vars)
                let PROPERTY = input(0)
                currentObjectLiteral.beginMethod("set [\(PROPERTY)](\(PARAMS)) {", &w)
                bindVariableToThis(instr.innerOutput(0))

            case .endObjectLiteralGetter,
                .endObjectLiteralSetter,
                .endObjectLiteralComputedGetter,
                .endObjectLiteralComputedSetter:
                currentObjectLiteral.endMethod(&w)

            case .endObjectLiteral:
                // We don't expect anything to have been written to the dummy output buffer.
                // Everything needs to be written into the object literal writer.
                let dummy = w.popTemporaryOutputBuffer()
                // The dummy might still contain the comments.
                assert(
                    dummy.isEmpty || dummy.split(separator: "\n").allSatisfy({ $0.hasPrefix("//") })
                )

                let literal = objectLiteralStack.pop()
                if literal.isEmpty {
                    w.assign(ObjectLiteral.new("{}"), to: instr.output)
                } else if literal.canInline {
                    // In this case, we inline the object literal.
                    let code = "{ \(literal.fields.joined(separator: ", ")) }"
                    w.assign(ObjectLiteral.new(code), to: instr.output)
                } else {
                    let LET = w.declarationKeyword(for: instr.output)
                    let V = w.declare(instr.output)
                    w.emit("\(LET) \(V) = {")
                    w.enterNewBlock()
                    for field in literal.fields {
                        w.emitBlock("\(field),")
                    }
                    w.leaveCurrentBlock()
                    w.emit("};")
                }

            case .beginClassDefinition(let op):
                let EXTENDS = op.hasSuperclass ? " extends \(input(0))" : ""
                if op.isExpression {
                    // TODO(https://crbug.com/428620828): Enable inlining of class expressions.
                    let LET = w.declarationKeyword(for: instr.output)
                    let V = w.declare(instr.output)
                    w.emit("\(LET) \(V) = class\(EXTENDS) {")
                } else {
                    // The name of the class is set to the uppercased variable name. This ensures that the heuristics used by the JavaScriptExploreLifting code to detect constructors works correctly (see shouldTreatAsConstructor).
                    let NAME = w.declare(instr.output, as: "C\(instr.output.number)")
                    w.emit("class \(NAME)\(EXTENDS) {")
                }
                w.enterNewBlock()

            case .beginClassConstructor(let op):
                let vars = w.declareAll(instr.innerOutputs.dropFirst(), usePrefix: "a")
                var defaultValues = [String?](repeating: nil, count: op.parameters.count)
                for (inputIdx, paramIdx) in op.parameters.defaultParameterIndices.enumerated() {
                    defaultValues[paramIdx] = inputs[inputIdx].text
                }
                let PARAMS = liftParameters(op.parameters, as: vars, defaultValues: defaultValues)
                w.emit("constructor(\(PARAMS)) {")
                w.enterNewBlock()
                bindVariableToThis(instr.innerOutput(0))

            case .endClassConstructor:
                w.leaveCurrentBlock()
                w.emit("}")

            case .classAddProperty(let op):
                let PROPERTY = quoteIdentifierIfNeeded(op.propertyName)
                let staticStr = op.isStatic ? "static " : ""
                if op.hasValue {
                    let VALUE = input(0)
                    w.emit("\(staticStr)\(PROPERTY) = \(VALUE);")
                } else {
                    w.emit("\(staticStr)\(PROPERTY);")
                }

            case .classAddElement(let op):
                let INDEX = op.index < 0 ? "[\(op.index)]" : String(op.index)
                let staticStr = op.isStatic ? "static " : ""
                if op.hasValue {
                    let VALUE = input(0)
                    w.emit("\(staticStr)\(INDEX) = \(VALUE);")
                } else {
                    w.emit("\(staticStr)\(INDEX);")
                }

            case .classAddComputedProperty(let op):
                let PROPERTY = input(0)
                let staticStr = op.isStatic ? "static " : ""
                if op.hasValue {
                    let VALUE = input(1)
                    w.emit("\(staticStr)[\(PROPERTY)] = \(VALUE);")
                } else {
                    w.emit("\(staticStr)[\(PROPERTY)];")
                }

            case .beginClassStaticInitializer:
                w.emit("static {")
                w.enterNewBlock()
                bindVariableToThis(instr.innerOutput(0))

            case .endClassStaticInitializer:
                w.leaveCurrentBlock()
                w.emit("}")

            case .beginClassComputedPropertyKey(let op):
                guard let endIndex = blockEndIndices[instr.index] else {
                    fatalError("Block analysis failed")
                }
                var containsYield = false
                var containsAwait = false
                var nestedBlocksOpeningSubroutines = Stack<Bool>()
                var subroutineDepth = 0
                for nested in program.code[(instr.index + 1)..<endIndex] {
                    if nested.isBlockEnd && nestedBlocksOpeningSubroutines.pop() {
                        subroutineDepth -= 1
                    }
                    if subroutineDepth == 0 {
                        containsYield =
                            containsYield || nested.op.requiredContext.contains(.generatorFunction)
                        containsAwait = containsAwait || nested.op.requiredContext.contains(.async)
                    }
                    if nested.isBlockStart {
                        let opensSubroutine = nested.op.contextOpened.contains(.subroutine)
                        nestedBlocksOpeningSubroutines.push(opensSubroutine)
                        subroutineDepth += opensSubroutine ? 1 : 0
                    }
                }
                classComputedPropertyKeyStack.push(
                    ClassComputedPropertyKey(
                        blockDepth: activeBlocks.count, isStatic: op.isStatic,
                        value: op.hasValue ? input(0).text : nil, containsYield: containsYield,
                        containsAwait: containsAwait))
                handleBeginSingleExpressionContext(with: &w, initialIndentionLevel: 2)

            case .endClassComputedPropertyKey:
                let field = classComputedPropertyKeyStack.pop()
                var KEY: String
                if !w.isCurrentTemporaryBufferEmpty && (field.containsYield || field.containsAwait) {
                    w.emitPendingExpressions()
                    w.emit("return \(input(0));")
                    let CODE = w.popTemporaryOutputBuffer()
                    if field.containsYield {
                        let ASYNC = field.containsAwait ? "async " : ""
                        KEY = "yield* (\(ASYNC)function* () {\n\(CODE)    }).call(this)"
                    } else {
                        KEY = "await (async () => {\n\(CODE)    })()"
                    }
                } else {
                    let isCommaExpression =
                        w.isCurrentTemporaryBufferEmpty && w.numPendingExpressions > 0
                    KEY = handleEndSingleExpressionContext(result: input(0), with: &w)
                    if isCommaExpression {
                        KEY = "(\(KEY))"
                    }
                }
                let staticStr = field.isStatic ? "static " : ""
                if let VALUE = field.value {
                    w.emit("\(staticStr)[\(KEY)] = \(VALUE);")
                } else {
                    w.emit("\(staticStr)[\(KEY)];")
                }

            case .beginClassMethod(let op):
                let vars = w.declareAll(instr.innerOutputs.dropFirst(), usePrefix: "a")
                var defaultValues = [String?](repeating: nil, count: op.parameters.count)
                for (inputIdx, paramIdx) in op.parameters.defaultParameterIndices.enumerated() {
                    defaultValues[paramIdx] = inputs[inputIdx].text
                }
                let PARAMS = liftParameters(op.parameters, as: vars, defaultValues: defaultValues)
                let METHOD = quoteIdentifierIfNeeded(op.methodName)
                let staticStr = op.isStatic ? "static " : ""
                let generator = op.isGenerator ? "*" : ""
                let asyncStr = op.isAsync ? "async " : ""
                w.emit("\(staticStr)\(asyncStr)\(generator)\(METHOD)(\(PARAMS)) {")
                w.enterNewBlock()
                bindVariableToThis(instr.innerOutput(0))

            case .beginClassComputedMethod(let op):
                let vars = w.declareAll(instr.innerOutputs.dropFirst(), usePrefix: "a")
                var defaultValues = [String?](repeating: nil, count: op.parameters.count)
                for (inputIdx, paramIdx) in op.parameters.defaultParameterIndices.enumerated() {
                    defaultValues[paramIdx] = inputs[1 + inputIdx].text
                }
                let PARAMS = liftParameters(op.parameters, as: vars, defaultValues: defaultValues)
                let METHOD = input(0)
                let staticStr = op.isStatic ? "static " : ""
                let generator = op.isGenerator ? "*" : ""
                let asyncStr = op.isAsync ? "async " : ""
                w.emit("\(staticStr)\(asyncStr)\(generator)[\(METHOD)](\(PARAMS)) {")
                w.enterNewBlock()
                bindVariableToThis(instr.innerOutput(0))

            case .beginClassGetter(let op):
                let PROPERTY = quoteIdentifierIfNeeded(op.propertyName)
                let staticStr = op.isStatic ? "static " : ""
                w.emit("\(staticStr)get \(PROPERTY)() {")
                w.enterNewBlock()
                bindVariableToThis(instr.innerOutput(0))

            case .beginClassComputedGetter(let op):
                let PROPERTY = input(0)
                let staticStr = op.isStatic ? "static " : ""
                w.emit("\(staticStr)get [\(PROPERTY)]() {")
                w.enterNewBlock()
                bindVariableToThis(instr.innerOutput(0))

            case .beginClassSetter(let op):
                assert(instr.numInnerOutputs == 2)
                let vars = w.declareAll(instr.innerOutputs.dropFirst(), usePrefix: "a")
                let PARAMS = liftParameters(op.parameters, as: vars)
                let PROPERTY = quoteIdentifierIfNeeded(op.propertyName)
                let staticStr = op.isStatic ? "static " : ""
                w.emit("\(staticStr)set \(PROPERTY)(\(PARAMS)) {")
                w.enterNewBlock()
                bindVariableToThis(instr.innerOutput(0))

            case .beginClassComputedSetter(let op):
                let vars = w.declareAll(instr.innerOutputs.dropFirst(), usePrefix: "a")
                let PARAMS = liftParameters(op.parameters, as: vars)
                let PROPERTY = input(0)
                let staticStr = op.isStatic ? "static " : ""
                w.emit("\(staticStr)set [\(PROPERTY)](\(PARAMS)) {")
                w.enterNewBlock()
                bindVariableToThis(instr.innerOutput(0))

            case .endClassMethod,
                .endClassComputedMethod,
                .endClassGetter,
                .endClassComputedGetter,
                .endClassSetter,
                .endClassComputedSetter:
                w.leaveCurrentBlock()
                w.emit("}")

            case .classAddPrivateProperty(let op):
                let PROPERTY = op.propertyName
                let staticStr = op.isStatic ? "static " : ""
                if op.hasValue {
                    let VALUE = input(0)
                    w.emit("\(staticStr)#\(PROPERTY) = \(VALUE);")
                } else {
                    w.emit("\(staticStr)#\(PROPERTY);")
                }

            case .beginClassPrivateMethod(let op):
                let vars = w.declareAll(instr.innerOutputs.dropFirst(), usePrefix: "a")
                var defaultValues = [String?](repeating: nil, count: op.parameters.count)
                for (inputIdx, paramIdx) in op.parameters.defaultParameterIndices.enumerated() {
                    defaultValues[paramIdx] = inputs[inputIdx].text
                }
                let PARAMS = liftParameters(op.parameters, as: vars, defaultValues: defaultValues)
                let METHOD = op.methodName
                let staticStr = op.isStatic ? "static " : ""
                let generator = op.isGenerator ? "*" : ""
                let asyncStr = op.isAsync ? "async " : ""
                w.emit("\(staticStr)\(asyncStr)\(generator)#\(METHOD)(\(PARAMS)) {")
                w.enterNewBlock()
                bindVariableToThis(instr.innerOutput(0))

            case .endClassPrivateMethod:
                w.leaveCurrentBlock()
                w.emit("}")

            case .beginClassPrivateGetter(let op):
                let PROPERTY = op.propertyName
                let staticStr = op.isStatic ? "static " : ""
                w.emit("\(staticStr)get #\(PROPERTY)() {")
                w.enterNewBlock()
                bindVariableToThis(instr.innerOutput(0))

            case .endClassPrivateGetter:
                w.leaveCurrentBlock()
                w.emit("}")

            case .beginClassPrivateSetter(let op):
                assert(instr.numInnerOutputs == 2)
                let vars = w.declareAll(instr.innerOutputs.dropFirst(), usePrefix: "a")
                let PARAMS = liftParameters(op.parameters, as: vars)
                let PROPERTY = op.propertyName
                let staticStr = op.isStatic ? "static " : ""
                w.emit("\(staticStr)set #\(PROPERTY)(\(PARAMS)) {")
                w.enterNewBlock()
                bindVariableToThis(instr.innerOutput(0))

            case .endClassPrivateSetter:
                w.leaveCurrentBlock()
                w.emit("}")

            case .endClassDefinition:
                w.leaveCurrentBlock()
                w.emit("}")

            case .createArray:
                // When creating arrays, treat undefined elements as holes. This also relies on literals always being inlined.
                var elems = inputs.map({ $0.text }).map({ $0 == "undefined" ? "" : $0 }).joined(
                    separator: ",")
                if elems.last == "," || (instr.inputs.count == 1 && elems == "") {
                    // If the last element is supposed to be a hole, we need one additional comma
                    elems += ","
                }
                w.assign(ArrayLiteral.new("[\(elems)]"), to: instr.output)

            case .createIntArray(let op):
                let values = op.values.map({ String($0) }).joined(separator: ",")
                w.assign(ArrayLiteral.new("[\(values)]"), to: instr.output)

            case .createFloatArray(let op):
                let values = op.values.map({ liftFloatValue($0).text }).joined(separator: ",")
                w.assign(ArrayLiteral.new("[\(values)]"), to: instr.output)

            case .createArrayWithSpread(let op):
                var elems = [String]()
                for (i, expr) in inputs.enumerated() {
                    if op.spreads[i] {
                        let expr = SpreadExpression.new() + "..." + expr
                        elems.append(expr.text)
                    } else {
                        let text = expr.text
                        elems.append(text == "undefined" ? "" : text)
                    }
                }
                var elemString = elems.joined(separator: ",")
                if elemString.last == "," || (instr.inputs.count == 1 && elemString == "") {
                    // If the last element is supposed to be a hole, we need one additional commas
                    elemString += ","
                }
                w.assign(ArrayLiteral.new("[" + elemString + "]"), to: instr.output)

            case .createTemplateString(let op):
                assert(!op.parts.isEmpty)
                assert(op.parts.count == instr.numInputs + 1)
                var parts = [op.parts[0]]
                for i in 1..<op.parts.count {
                    let VALUE = input(i - 1)
                    parts.append("${\(VALUE)}\(op.parts[i])")
                }
                let expr = TemplateLiteral.new("`" + parts.joined() + "`")
                w.assign(expr, to: instr.output)

            case .getProperty(let op):
                let obj = input(0)
                let expr =
                    MemberExpression.new() + obj
                    + (liftMemberAccess(op.propertyName, isOptional: op.isReceiverOptional))
                w.assign(expr, to: instr.output)

            case .setProperty(let op):
                // For aesthetic reasons, we don't want to inline the lhs of an assignment, so force it to be stored in a variable.
                let obj = inputAsIdentifier(0)
                let PROPERTY = MemberExpression.new() + obj + (liftMemberAccess(op.propertyName))
                let VALUE = input(1)
                w.emit("\(PROPERTY) = \(VALUE);")

            case .updateProperty(let op):
                // For aesthetic reasons, we don't want to inline the lhs of an assignment, so force it to be stored in a variable.
                let obj = inputAsIdentifier(0)
                let PROPERTY = MemberExpression.new() + obj + (liftMemberAccess(op.propertyName))
                let VALUE = input(1)
                w.emit("\(PROPERTY) \(op.op.token)= \(VALUE);")

            case .deleteProperty(let op):
                // For aesthetic reasons, we don't want to inline the lhs of a property deletion, so force it to be stored in a variable.
                let obj = inputAsIdentifier(0)
                let target =
                    MemberExpression.new() + obj
                    + (liftMemberAccess(op.propertyName, isOptional: op.isReceiverOptional))
                let expr = UnaryExpression.new() + "delete " + target
                w.assign(expr, to: instr.output)

            case .configureProperty(let op):
                let OBJ = input(0)
                let PROPERTY = op.propertyName
                let DESCRIPTOR = liftPropertyDescriptor(
                    flags: op.flags, type: op.type, values: inputs.dropFirst())
                w.emit("Object.defineProperty(\(OBJ), \"\(PROPERTY)\", \(DESCRIPTOR));")

            case .getElement(let op):
                let obj = input(0)
                let accessOperator = op.isReceiverOptional ? "?.[" : "["
                let expr = MemberExpression.new() + obj + accessOperator + op.index + "]"
                w.assign(expr, to: instr.output)

            case .setElement(let op):
                // For aesthetic reasons, we don't want to inline the lhs of an assignment, so force it to be stored in a variable.
                let obj = inputAsIdentifier(0)
                let ELEMENT = MemberExpression.new() + obj + "[" + op.index + "]"
                let VALUE = input(1)
                w.emit("\(ELEMENT) = \(VALUE);")

            case .updateElement(let op):
                // For aesthetic reasons, we don't want to inline the lhs of an assignment, so force it to be stored in a variable.
                let obj = inputAsIdentifier(0)
                let ELEMENT = MemberExpression.new() + obj + "[" + op.index + "]"
                let VALUE = input(1)
                w.emit("\(ELEMENT) \(op.op.token)= \(VALUE);")

            case .deleteElement(let op):
                // For aesthetic reasons, we don't want to inline the lhs of an element deletion, so force it to be stored in a variable.
                let obj = inputAsIdentifier(0)
                let accessOperator = op.isReceiverOptional ? "?.[" : "["
                let target = MemberExpression.new() + obj + accessOperator + op.index + "]"
                let expr = UnaryExpression.new() + "delete " + target
                w.assign(expr, to: instr.output)

            case .configureElement(let op):
                let OBJ = input(0)
                let INDEX = op.index
                let DESCRIPTOR = liftPropertyDescriptor(
                    flags: op.flags, type: op.type, values: inputs.dropFirst())
                w.emit("Object.defineProperty(\(OBJ), \(INDEX), \(DESCRIPTOR));")

            case .getComputedProperty(let op):
                let obj = input(0)
                let accessOperator = op.isReceiverOptional ? "?.[" : "["
                let expr = MemberExpression.new() + obj + accessOperator + input(1).text + "]"
                w.assign(expr, to: instr.output)

            case .setComputedProperty:
                // For aesthetic reasons, we don't want to inline the lhs of an assignment, so force it to be stored in a variable.
                let obj = inputAsIdentifier(0)
                let PROPERTY = MemberExpression.new() + obj + "[" + input(1).text + "]"
                let VALUE = input(2)
                w.emit("\(PROPERTY) = \(VALUE);")

            case .updateComputedProperty(let op):
                // For aesthetic reasons, we don't want to inline the lhs of an assignment, so force it to be stored in a variable.
                let obj = inputAsIdentifier(0)
                let PROPERTY = MemberExpression.new() + obj + "[" + input(1).text + "]"
                let VALUE = input(2)
                w.emit("\(PROPERTY) \(op.op.token)= \(VALUE);")

            case .deleteComputedProperty(let op):
                // For aesthetic reasons, we don't want to inline the lhs of a property deletion, so force it to be stored in a variable.
                let obj = inputAsIdentifier(0)
                let accessOperator = op.isReceiverOptional ? "?.[" : "["
                let target = MemberExpression.new() + obj + accessOperator + input(1).text + "]"
                let expr = UnaryExpression.new() + "delete " + target
                w.assign(expr, to: instr.output)

            case .configureComputedProperty(let op):
                let OBJ = input(0)
                let PROPERTY = input(1)
                let DESCRIPTOR = liftPropertyDescriptor(
                    flags: op.flags, type: op.type, values: inputs.dropFirst(2))
                w.emit("Object.defineProperty(\(OBJ), \(PROPERTY), \(DESCRIPTOR));")

            case .typeOf:
                let expr = UnaryExpression.new() + "typeof " + input(0)
                w.assign(expr, to: instr.output)

            case .void:
                let expr = UnaryExpression.new() + "void " + input(0)
                w.assign(expr, to: instr.output)

            case .testInstanceOf:
                let lhs = input(0)
                let rhs = input(1)
                let expr = BinaryExpression.new() + lhs + " instanceof " + rhs
                w.assign(expr, to: instr.output)

            case .testIn:
                let lhs = input(0)
                let rhs = input(1)
                let expr = BinaryExpression.new() + lhs + " in " + rhs
                w.assign(expr, to: instr.output)

            case .beginPlainFunction,
                .beginWorkerFunction:
                liftFunctionDefinitionBegin(
                    instr, keyword: "function", withInputs: inputs, using: &w,
                    asExpression: instr.op is BeginPlainFunction
                        && shouldLiftAsFunctionExpression(instr))

            case .beginArrowFunction(let op):
                guard let endIndex = blockEndIndices[instr.index] else {
                    fatalError("Block analysis failed")
                }
                liftArrowFunctionDefinitionBegin(
                    instr, withInputs: inputs, parameters: op.parameters, isAsync: false, using: &w,
                    functionEndIndex: endIndex, analyzer: analyzer)

            case .beginGeneratorFunction:
                liftFunctionDefinitionBegin(
                    instr, keyword: "function*", withInputs: inputs, using: &w,
                    asExpression: shouldLiftAsFunctionExpression(instr))

            case .beginAsyncFunction:
                liftFunctionDefinitionBegin(
                    instr, keyword: "async function", withInputs: inputs, using: &w,
                    asExpression: shouldLiftAsFunctionExpression(instr))

            case .beginAsyncArrowFunction(let op):
                guard let endIndex = blockEndIndices[instr.index] else {
                    fatalError("Block analysis failed")
                }
                liftArrowFunctionDefinitionBegin(
                    instr, withInputs: inputs, parameters: op.parameters, isAsync: true, using: &w,
                    functionEndIndex: endIndex, analyzer: analyzer)

            case .beginAsyncGeneratorFunction:
                liftFunctionDefinitionBegin(
                    instr, keyword: "async function*", withInputs: inputs, using: &w,
                    asExpression: shouldLiftAsFunctionExpression(instr))

            case .endArrowFunction(_),
                .endAsyncArrowFunction:
                let state = functionLiftingStack.pop()
                if state.isSelfReferencing {
                    w.leaveCurrentBlock()
                    w.emit("};")
                } else {
                    w.emitPendingExpressions()
                    let body = w.popTemporaryOutputBuffer()

                    let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
                    var conciseBody: String?

                    let lastInstr = program.code[instr.index - 1]
                    if lastInstr.index > state.startInstructionIndex,
                        let returnOp = lastInstr.op as? Return,
                        returnOp.hasReturnValue,
                        !trimmedBody.contains("\n"),
                        !trimmedBody.contains("//"),
                        trimmedBody.hasPrefix("return ")
                    {
                        let content = trimmedBody.dropFirst("return ".count).trimmingCharacters(
                            in: .whitespaces.union(.init(charactersIn: ";")))
                        conciseBody = content.hasPrefix("{") ? "(\(content))" : content
                    }

                    let implementation = conciseBody ?? "{\n\(body)}"
                    let asyncPrefix = state.isAsync ? "async " : ""
                    let arrowFuncCode = "\(asyncPrefix)(\(state.parameters)) => \(implementation)"

                    let expr = ArrowFunctionExpression.new(arrowFuncCode)
                    w.assign(expr, to: state.outputVariable)
                }

            case .endPlainFunction(_),
                .endWorkerFunction(_),
                .endGeneratorFunction(_),
                .endAsyncFunction(_),
                .endAsyncGeneratorFunction:
                liftFunctionDefinitionEnd(using: &w)

            case .beginConstructor(let op):
                // Make the constructor name uppercased so that the difference to a plain function is visible, but also so that the heuristics to determine which functions are constructors in the ExplorationMutator work correctly.
                let NAME = w.declare(instr.output, as: "F\(instr.output.number)")
                let vars = w.declareAll(instr.innerOutputs.dropFirst(), usePrefix: "a")
                var defaultValues = [String?](repeating: nil, count: op.parameters.count)
                for (inputIdx, paramIdx) in op.parameters.defaultParameterIndices.enumerated() {
                    defaultValues[paramIdx] = inputs[inputIdx].text
                }
                let PARAMS = liftParameters(op.parameters, as: vars, defaultValues: defaultValues)
                w.emit("function \(NAME)(\(PARAMS)) {")
                w.enterNewBlock()
                // Disallow invoking constructors without `new` (i.e. Construct in FuzzIL).
                w.emit("if (!new.target) { throw 'must be called with new'; }")
                bindVariableToThis(instr.innerOutput(0))

            case .endConstructor:
                w.leaveCurrentBlock()
                w.emit("}")

            case .directive(let op):
                assert(!op.content.contains("'"))
                w.emit("'\(op.content)';")

            case .return(let op):
                if op.hasReturnValue {
                    let VALUE = input(0)
                    w.emit("return \(VALUE);")
                } else {
                    w.emit("return;")
                }

            case .yield(let op):
                let expr: Expression
                if op.hasArgument {
                    expr = YieldExpression.new() + "yield " + input(0)
                } else {
                    expr = YieldExpression.new() + "yield"
                }
                w.assign(expr, to: instr.output)

            case .yieldEach:
                let VALUES = input(0)
                w.emit("yield* \(VALUES);")

            case .await:
                let expr = UnaryExpression.new() + "await " + input(0)
                w.assign(expr, to: instr.output)

            case .callFunction(let op):
                // Avoid inlining of the function expression. This is mostly for aesthetic reasons, but is also required if the expression for
                // the function is a MemberExpression since it would otherwise be interpreted as a method call, not a function call.
                let f = inputAsIdentifier(0)
                let args = inputs.dropFirst()
                let expr =
                    CallExpression.new() + f + (op.isCallOptional ? "?.(" : "(")
                    + liftCallArguments(args) + ")"
                w.assign(expr, to: instr.output)

            case .callFunctionWithSpread(let op):
                let f = inputAsIdentifier(0)
                let args = inputs.dropFirst()
                let expr =
                    CallExpression.new() + f + (op.isCallOptional ? "?.(" : "(")
                    + liftCallArguments(args, spreading: op.spreads)
                    + ")"
                w.assign(expr, to: instr.output)

            case .construct:
                let f = inputAsIdentifier(0)
                let args = inputs.dropFirst()
                let expr = NewExpression.new() + "new " + f + "(" + liftCallArguments(args) + ")"
                // For aesthetic reasons we disallow inlining "new" expressions so that their result is always assigned to a new variable.
                w.assign(expr, to: instr.output, allowInlining: false)

            case .constructWithSpread(let op):
                let f = inputAsIdentifier(0)
                let args = inputs.dropFirst()
                let expr =
                    NewExpression.new() + "new " + f + "("
                    + liftCallArguments(args, spreading: op.spreads) + ")"
                // For aesthetic reasons we disallow inlining "new" expressions so that their result is always assigned to a new variable.
                w.assign(expr, to: instr.output, allowInlining: false)

            case .callMethod(let op):
                let obj = input(0)
                let method =
                    MemberExpression.new() + obj
                    + (liftMemberAccess(op.methodName, isOptional: op.isReceiverOptional))
                let args = inputs.dropFirst()
                let expr =
                    CallExpression.new() + method + (op.isCallOptional ? "?.(" : "(")
                    + liftCallArguments(args) + ")"
                w.assign(expr, to: instr.output)

            case .callMethodWithSpread(let op):
                let obj = input(0)
                let method =
                    MemberExpression.new() + obj
                    + (liftMemberAccess(op.methodName, isOptional: op.isReceiverOptional))
                let args = inputs.dropFirst()
                let expr =
                    CallExpression.new() + method + (op.isCallOptional ? "?.(" : "(")
                    + liftCallArguments(args, spreading: op.spreads) + ")"
                w.assign(expr, to: instr.output)

            case .callComputedMethod(let op):
                let obj = input(0)
                let accessOperator = op.isReceiverOptional ? "?.[" : "["
                let method = MemberExpression.new() + obj + accessOperator + input(1).text + "]"
                let args = inputs.dropFirst(2)
                let expr =
                    CallExpression.new() + method + (op.isCallOptional ? "?.(" : "(")
                    + liftCallArguments(args) + ")"
                w.assign(expr, to: instr.output)

            case .callComputedMethodWithSpread(let op):
                let obj = input(0)
                let accessOperator = op.isReceiverOptional ? "?.[" : "["
                let method = MemberExpression.new() + obj + accessOperator + input(1).text + "]"
                let args = inputs.dropFirst(2)
                let expr =
                    CallExpression.new() + method + (op.isCallOptional ? "?.(" : "(")
                    + liftCallArguments(args, spreading: op.spreads) + ")"
                w.assign(expr, to: instr.output)

            case .unaryOperation(let op):
                var input = input(0)
                let expr: Expression
                // Special case: we need parenthesis when performing a unary negation on a negative number literal, otherwise we'd end up with something like `--42`.
                if op.op == .Minus && input.type === NegativeNumberLiteral {
                    input = NumberLiteral.new("(\(input.text))")
                }
                if op.op.isPostfix {
                    expr = PostfixExpression.new() + input + op.op.token
                } else {
                    expr = UnaryExpression.new() + op.op.token + input
                }
                w.assign(expr, to: instr.output)

            case .binaryOperation(let op):
                var lhs = input(0)
                let rhs = input(1)
                // Special case: we need parenthesis when performing an exponentiation on a negative number literal or a unary expression, otherwise we get a syntax error:
                // "Unary operator used immediately before exponentiation expression. Parenthesis must be used to disambiguate operator precedence"
                if op.op == .Exp
                    && (lhs.type === NegativeNumberLiteral || lhs.type === UnaryExpression)
                {
                    lhs = NumberLiteral.new("(\(lhs.text))")
                }
                let expr = BinaryExpression.new() + lhs + " " + op.op.token + " " + rhs
                w.assign(expr, to: instr.output)

            case .ternaryOperation:
                let cond = input(0)
                let value1 = input(1)
                let value2 = input(2)
                let expr = TernaryExpression.new() + cond + " ? " + value1 + " : " + value2
                w.assign(expr, to: instr.output)

            case .reassign:
                let dest = input(0)
                assert(dest.type === Identifier)
                let expr = AssignmentExpression.new() + dest + " = " + input(1)
                w.reassign(instr.input(0), to: expr)

            case .update(let op):
                let dest = input(0)
                assert(dest.type === Identifier)
                let expr = AssignmentExpression.new() + dest + " \(op.op.token)= " + input(1)
                w.reassign(instr.input(0), to: expr)

            case .dup:
                let LET = w.declarationKeyword(for: instr.output)
                let V = w.declare(instr.output)
                let VALUE = input(0)
                w.emit("\(LET) \(V) = \(VALUE);")

            case .destruct(let op):
                let outputs = w.declareAll(instr.outputs)
                let OBJ = input(0)
                let inputIter = Ref(
                    zip(instr.inputs.dropFirst(), inputs.dropFirst()).makeIterator())
                let outputIter = Ref(outputs.makeIterator())
                let PATTERN = liftDestructuringPattern(
                    op.pattern, isReassign: false,
                    inputIterator: inputIter, outputIterator: outputIter)
                let LET = w.varKeyword
                w.emit("\(LET) \(PATTERN) = \(OBJ);")

            case .destructAndReassign(let op):
                let OBJ = input(0)
                let inputIter = Ref(
                    zip(instr.inputs.dropFirst(), inputs.dropFirst()).makeIterator())
                let outputIter = Ref([String]().makeIterator())
                let PATTERN = liftDestructuringPattern(
                    op.pattern, isReassign: true,
                    inputIterator: inputIter, outputIterator: outputIter,
                    resolveTarget: { v, expr in w.ensureIsIdentifier(expr, for: v).text })
                if case .object = op.pattern {
                    w.emit("(\(PATTERN) = \(OBJ));")
                } else {
                    w.emit("\(PATTERN) = \(OBJ);")
                }

            case .compare(let op):
                let lhs = input(0)
                let rhs = input(1)
                let expr = BinaryExpression.new() + lhs + " " + op.op.token + " " + rhs
                w.assign(expr, to: instr.output)

            case .eval(let op):
                // Woraround until Strings implement the CVarArg protocol in the linux Foundation library...
                // TODO can make this permanent, but then use different placeholder pattern
                var EXPR = op.code
                for expr in inputs {
                    let range = EXPR.range(of: "%@")!
                    EXPR.replaceSubrange(range, with: expr.text)
                }
                if op.hasOutput {
                    let LET = w.declarationKeyword(for: instr.output)
                    let V = w.declare(instr.output)
                    w.emit("\(LET) \(V) = \(EXPR);")
                } else {
                    w.emit("\(EXPR);")
                }

            case .explore(let op):
                let EXPLORE = JavaScriptExploreLifting.exploreFunc
                let ID = op.id
                let VALUE = input(0)
                let ARGS = inputs.dropFirst().map({ $0.text }).joined(separator: ", ")
                let RNGSEED = op.rngSeed
                w.emit("\(EXPLORE)(\"\(ID)\", \(VALUE), this, [\(ARGS)], \(RNGSEED));")

            case .probe(let op):
                let PROBE = JavaScriptProbeLifting.probeFunc
                let ID = op.id
                let VALUE = input(0)
                w.emit("\(PROBE)(\"\(ID)\", \(VALUE));")

            case .fixup(let op):
                let FIXUP = JavaScriptFixupLifting.fixupFunc
                let ID = op.id
                // The action is encoded as JSON, so we can directly emit it here. No need to encode it as string and JSON.parse it on the other side.
                let ACTION = op.action
                let ARGS = inputs.map({ $0.text }).joined(separator: ", ")
                if op.hasOutput {
                    let LET = w.declarationKeyword(for: instr.output)
                    let V = w.declare(instr.output)
                    w.emit("\(LET) \(V) = \(FIXUP)(\"\(ID)\", \(ACTION), [\(ARGS)], this);")
                } else {
                    w.emit("\(FIXUP)(\"\(ID)\", \(ACTION), [\(ARGS)], this);")
                }

            case .beginWith:
                let OBJ = input(0)
                w.emit("with (\(OBJ)) {")
                w.enterNewBlock()

            case .endWith:
                w.leaveCurrentBlock()
                w.emit("}")

            case .nop:
                break

            case .callSuperConstructor:
                let EXPR = CallExpression.new() + "super(" + liftCallArguments(inputs) + ")"
                w.emit("\(EXPR);")

            case .callSuperMethod(let op):
                let method = MemberExpression.new() + "super" + liftMemberAccess(op.methodName)
                let callOp = op.isCallOptional ? "?.(" : "("
                let expr = CallExpression.new() + method + callOp + liftCallArguments(inputs) + ")"
                w.assign(expr, to: instr.output)

            case .getPrivateProperty(let op):
                let obj = input(0)
                let opToken = op.isReceiverOptional ? "?.#" : ".#"
                let expr = MemberExpression.new() + obj + opToken + op.propertyName
                w.assign(expr, to: instr.output)

            case .setPrivateProperty(let op):
                // For aesthetic reasons, we don't want to inline the lhs of an assignment, so force it to be stored in a variable.
                let obj = inputAsIdentifier(0)
                let PROPERTY = MemberExpression.new() + obj + ".#" + op.propertyName
                let VALUE = input(1)
                w.emit("\(PROPERTY) = \(VALUE);")

            case .updatePrivateProperty(let op):
                // For aesthetic reasons, we don't want to inline the lhs of an assignment, so force it to be stored in a variable.
                let obj = inputAsIdentifier(0)
                let PROPERTY = MemberExpression.new() + obj + ".#" + op.propertyName
                let VALUE = input(1)
                w.emit("\(PROPERTY) \(op.op.token)= \(VALUE);")

            case .callPrivateMethod(let op):
                let obj = input(0)
                let opToken = op.isReceiverOptional ? "?.#" : ".#"
                let method = MemberExpression.new() + obj + opToken + op.methodName
                let args = inputs.dropFirst()
                let expr =
                    CallExpression.new() + method + (op.isCallOptional ? "?.(" : "(")
                    + liftCallArguments(args) + ")"
                w.assign(expr, to: instr.output)

            case .callPrivateMethodWithSpread(let op):
                let obj = input(0)
                let opToken = op.isReceiverOptional ? "?.#" : ".#"
                let method = MemberExpression.new() + obj + opToken + op.methodName
                let args = inputs.dropFirst()
                let expr =
                    CallExpression.new() + method + (op.isCallOptional ? "?.(" : "(")
                    + liftCallArguments(args, spreading: op.spreads) + ")"
                w.assign(expr, to: instr.output)

            case .getSuperProperty(let op):
                let expr = MemberExpression.new() + "super" + liftMemberAccess(op.propertyName)
                w.assign(expr, to: instr.output)

            case .setSuperProperty(let op):
                let PROPERTY = liftMemberAccess(op.propertyName)
                let VALUE = input(0)
                w.emit("super\(PROPERTY) = \(VALUE);")

            case .getComputedSuperProperty(_):
                let expr = MemberExpression.new() + "super[" + input(0).text + "]"
                w.assign(expr, to: instr.output)

            case .setComputedSuperProperty(_):
                let PROPERTY = input(0).text
                let VALUE = input(1)
                w.emit("super[\(PROPERTY)] = \(VALUE);")

            case .updateSuperProperty(let op):
                let PROPERTY = liftMemberAccess(op.propertyName)
                let VALUE = input(0)
                w.emit("super\(PROPERTY) \(op.op.token)= \(VALUE);")

            case .beginIf(let op):
                var COND = input(0)
                if op.inverted {
                    COND = UnaryExpression.new() + "!" + COND
                }

                let labelIf = instr.innerOutput
                let labelElse = program.code.blockgroup(startedBy: instr).blockInstructionIndices
                    .map({ program.code[$0] })
                    .first(where: { $0.op is BeginElse })?.innerOutput

                let labelIsUsed =
                    analyzer.numUses(of: labelIf) > 0
                    || (labelElse != nil && analyzer.numUses(of: labelElse!) > 0)
                if labelIsUsed {
                    let label = w.declare(labelIf, as: "L" + String(labelIf.number))
                    let prefix = "\(label): "
                    w.emit("\(prefix)if (\(COND)) {")
                } else {
                    w.emit("if (\(COND)) {")
                }
                w.enterNewBlock()

            case .beginElse:
                w.leaveCurrentBlock()
                // Rewire the else-label to the if-label such that break statements always reference the if-label.
                let labelElse = instr.innerOutput
                if analyzer.numUses(of: labelElse) > 0 {
                    let labelIf = program.code.findBlockGroupHead(around: instr).innerOutput
                    w.link(labelElse, to: labelIf)
                }
                w.emit("} else {")
                w.enterNewBlock()

            case .endIf:
                w.leaveCurrentBlock()
                w.emit("}")

            case .beginSwitch:
                let VALUE = input(0)
                let prefix = w.labelPrefix(for: instr.innerOutput)
                w.emit("\(prefix)switch (\(VALUE)) {")
                w.enterNewBlock()

            case .beginSwitchCase:
                let VALUE = input(0)
                w.emit("case \(VALUE):")
                w.enterNewBlock()

            case .beginSwitchDefaultCase:
                w.emit("default:")
                w.enterNewBlock()

            case .endSwitchCase(let op):
                if !op.fallsThrough {
                    w.emit("break;")
                }
                w.leaveCurrentBlock()

            case .endSwitch:
                w.leaveCurrentBlock()
                w.emit("}")

            case .beginWhileLoopHeader:
                // Must not inline across loop boundaries as that would change the program's semantics.
                w.emitPendingExpressions()
                handleBeginSingleExpressionContext(with: &w, initialIndentionLevel: 2)

            case .beginWhileLoopBody:
                let COND = handleEndSingleExpressionContext(result: input(0), with: &w)
                let prefix = w.labelPrefix(for: instr.innerOutput)
                w.emitBlock("\(prefix)while (\(COND)) {")
                w.enterNewBlock()

            case .endWhileLoop:
                w.leaveCurrentBlock()
                w.emit("}")

            case .beginDoWhileLoopBody:
                let prefix = w.labelPrefix(for: instr.innerOutput)
                w.emitBlock("\(prefix)do {")
                w.enterNewBlock()

            case .beginDoWhileLoopHeader:
                w.leaveCurrentBlock()
                handleBeginSingleExpressionContext(with: &w, initialIndentionLevel: 2)

            case .endDoWhileLoop:
                let COND = handleEndSingleExpressionContext(result: input(0), with: &w)
                w.emitBlock("} while (\(COND))")

            case .beginForLoopInitializer:
                // While we could inline into the loop header, we probably don't want to do that as it will often lead
                // to the initializer block becoming an arrow function, which is not very readable. So instead force
                // all pending expressions to be emitted now, before the loop.
                w.emitPendingExpressions()

                // The loop initializer is a bit odd: it may be a single expression (`for (foo(); ...)`), but it
                // could also be a variable declaration containing multiple expressions (`for (let i = X, j = Y; ...`).
                // However, we'll figure this out at the end of the block in the .beginForLoopCondition case.
                handleBeginSingleExpressionContext(with: &w, initialIndentionLevel: 2)

            case .beginForLoopCondition(let op):
                let loopVars = w.declareAll(instr.innerOutputs, usePrefix: "i")

                // The logic for a for-loop's initializer block is a little different from the lifting logic for other block headers.
                let initializer: String
                if op.numLoopVariables == 0 {
                    assert(loopVars.isEmpty)
                    // In this case the initializer really is a single expression where the result is unused.
                    initializer = handleEndSingleExpressionContext(with: &w)
                } else {
                    // In this case, the initializer declares one or more variables. We first try to lift the variable declarations
                    // as `let i = X, j = Y, ...`, however, this is _only_ possible if we have as many expressions as we have
                    // variables to declare _and_ if they are in the correct order.
                    // In particular, the following syntax is invalid: `let i = foo(), bar(), j = baz()` and so we cannot chain
                    // independent expressions using the comma operator as we do for the other loop headers.
                    // In all other cases, we lift the initializer to something like `let [i, j] = (() => { CODE })()`.
                    if w.isCurrentTemporaryBufferEmpty && w.numPendingExpressions == 0 {
                        // The "good" case: we can emit `let i = X, j = Y, ...`
                        assert(loopVars.count == inputs.count)
                        let declarations = zip(loopVars, inputs).map({ "\($0) = \($1)" }).joined(
                            separator: ", ")
                        initializer = "let \(declarations)"
                        let code = w.popTemporaryOutputBuffer()
                        assert(code.isEmpty)
                    } else {
                        // In this case, we have to emit a temporary arrow function that returns all initial values in an array
                        w.emitPendingExpressions()
                        if op.numLoopVariables == 1 {
                            // Emit a `let i = (() => { ...; return X; })()`
                            w.emit("return \(input(0));")
                            let I = loopVars[0]
                            let CODE = w.popTemporaryOutputBuffer()
                            initializer = "let \(I) = (() => {\n\(CODE)    })()"
                        } else {
                            // Emit a `let [i, j, k] = (() => { ...; return [X, Y, Z]; })()`
                            let initialLoopVarValues = inputs.map({ $0.text }).joined(
                                separator: ", ")
                            w.emit("return [\(initialLoopVarValues)];")
                            let VARS = loopVars.joined(separator: ", ")
                            let CODE = w.popTemporaryOutputBuffer()
                            initializer = "let [\(VARS)] = (() => {\n\(CODE)    })()"
                        }
                    }
                }

                forLoopHeaderStack.push(
                    ForLoopHeader(initializer: initializer, loopVariables: loopVars))
                handleBeginSingleExpressionContext(with: &w, initialIndentionLevel: 2)

            case .beginForLoopAfterthought:
                var condition = handleEndSingleExpressionContext(result: input(0), with: &w)
                // Small syntactic "optimization": an empty condition is always true, so we can replace the constant "true" with an empty condition.
                if condition == "true" {
                    condition = ""
                }

                forLoopHeaderStack.top.condition = condition

                w.declareAll(instr.innerOutputs, as: forLoopHeaderStack.top.loopVariables)
                handleBeginSingleExpressionContext(with: &w, initialIndentionLevel: 2)

            case .beginForLoopBody:
                let header = forLoopHeaderStack.pop()
                let INITIALIZER = header.initializer
                var CONDITION = header.condition
                var AFTERTHOUGHT = handleEndSingleExpressionContext(with: &w)

                let labelVar = instr.innerOutput(instr.numInnerOutputs - 1)
                let prefix = w.labelPrefix(for: labelVar)

                if !INITIALIZER.contains("\n") && !CONDITION.contains("\n")
                    && !AFTERTHOUGHT.contains("\n")
                {
                    if !CONDITION.isEmpty { CONDITION = " " + CONDITION }
                    if !AFTERTHOUGHT.isEmpty { AFTERTHOUGHT = " " + AFTERTHOUGHT }
                    w.emit("\(prefix)for (\(INITIALIZER);\(CONDITION);\(AFTERTHOUGHT)) {")
                } else {
                    w.emitBlock(
                        """
                        \(prefix)for (\(INITIALIZER);
                            \(CONDITION);
                            \(AFTERTHOUGHT)) {
                        """)
                }

                w.declareAll(instr.innerOutputs.dropLast(), as: header.loopVariables)
                w.enterNewBlock()

            case .beginForLoop(let op):
                let OBJ = input(0)
                let labelVar = instr.innerOutputs.last!
                let prefix = w.labelPrefix(for: labelVar)

                let loopKeyword = op.isAsync ? "for await" : "for"

                if op.isForIn {
                    let LET = w.declarationKeyword(for: instr.innerOutput(0))
                    let V = w.declare(instr.innerOutput(0))
                    w.emit("\(prefix)\(loopKeyword) (\(LET) \(V) in \(OBJ)) {")
                } else {
                    switch op.header {
                    case .simple:
                        let LET =
                            op.usingType != .none
                            ? op.usingType.rawValue
                            : w.declarationKeyword(for: instr.innerOutput(0))
                        let V = w.declare(instr.innerOutput(0))
                        w.emit("\(prefix)\(loopKeyword) (\(LET) \(V) of \(OBJ)) {")
                    case .destruct(let pattern):
                        let LET = w.varKeyword
                        let outputs = w.declareAll(instr.innerOutputs.dropLast())
                        // Note: ForLoop patterns don't have inputs for computed keys or defaults right now.
                        let inputIter = Ref(
                            zip(instr.inputs.dropFirst(), inputs.dropFirst()).makeIterator())
                        let outputIter = Ref(outputs.makeIterator())
                        let PATTERN = liftDestructuringPattern(
                            pattern, isReassign: false,
                            inputIterator: inputIter, outputIterator: outputIter)
                        w.emit("\(prefix)\(loopKeyword) (\(LET) \(PATTERN) of \(OBJ)) {")
                    }
                }
                w.enterNewBlock()

            case .endForLoop:
                w.leaveCurrentBlock()
                w.emit("}")

            case .beginRepeatLoop(let op):
                let LET = w.varKeyword
                let I: String
                if op.exposesLoopCounter {
                    I = w.declare(instr.innerOutput(0))
                } else {
                    I = "i"
                }

                let labelVar = instr.innerOutputs.last!
                let prefix = w.labelPrefix(for: labelVar)

                let ITERATIONS = op.iterations
                w.emit("\(prefix)for (\(LET) \(I) = 0; \(I) < \(ITERATIONS); \(I)++) {")
                w.enterNewBlock()

            case .endRepeatLoop:
                w.leaveCurrentBlock()
                w.emit("}")

            case .loopBreak(_):
                if instr.hasInputs {
                    w.emit("break \(input(0));")
                } else {
                    w.emit("break;")
                }

            case .blockBreak(_):
                w.emit("break \(input(0));")

            case .switchBreak:
                w.emit("break;")

            case .loopContinue:
                if instr.hasInputs {
                    w.emit("continue \(input(0));")
                } else {
                    w.emit("continue;")
                }

            case .beginTry:
                w.emit("try {")
                w.enterNewBlock()

            case .beginCatch:
                w.leaveCurrentBlock()
                let E = w.declare(instr.innerOutput, as: "e\(instr.innerOutput.number)")
                w.emit("} catch(\(E)) {")
                w.enterNewBlock()

            case .beginFinally:
                w.leaveCurrentBlock()
                w.emit("} finally {")
                w.enterNewBlock()

            case .endTryCatchFinally:
                w.leaveCurrentBlock()
                w.emit("}")

            case .throwException:
                let VALUE = input(0)
                w.emit("throw \(VALUE);")

            case .beginCodeString,
                .beginRealmCodeString:
                let V = w.declare(instr.output)
                let LET = w.declarationKeyword(for: instr.output)
                w.emit("\(LET) \(V) = `")
                w.enterNewBlock()

                // Set a temporary output buffer so that we can escape the contents of the code
                // string correctly.
                w.pushTemporaryOutputBuffer(initialIndentionLevel: 0)

            case .endCodeString,
                .endRealmCodeString:
                w.emitPendingExpressions()

                // Escape \, ` and ${ inside the code string. Use .literal so that the characters
                // are matched also when they're followed by a combining character.
                let code = w.popTemporaryOutputBuffer()
                    .replacingOccurrences(of: "\\", with: "\\\\", options: .literal)
                    .replacingOccurrences(of: "`", with: "\\`", options: .literal)
                    .replacingOccurrences(of: "${", with: "\\${", options: .literal)
                w.emit(code)

                w.leaveCurrentBlock()
                w.emit("`;")

            case .beginBlockStatement:
                let prefix = w.labelPrefix(for: instr.innerOutput)
                w.emitBlock("\(prefix){")
                w.enterNewBlock()

            case .endBlockStatement:
                w.leaveCurrentBlock()
                w.emit("}")

            case .beginBundleScript:
                w.emitBundleScriptStart()

            case .endBundleScript:
                break

            case .beginBundleModule(let op):
                w.emitRaw("// JS_BUNDLE_MODULE:\(op.moduleName)")

            case .endBundleModule(let op):
                moduleNames[instr.output] = op.moduleName
                w.declare(instr.output)
                break

            case .declarePendingBundleModule(let op):
                moduleNames[instr.output] = op.moduleName
                w.declare(instr.output)
                break

            case .beginPendingBundleModule:
                // The 1st input is the DeclarePendingBundleModule operation.
                let moduleName = moduleNames[instr.input(0)]!
                w.emitRaw("// JS_BUNDLE_MODULE:\(moduleName)")

            case .endPendingBundleModule:
                break

            case .beginBundleModuleEntryPoint:
                w.emitRaw("// JS_BUNDLE_MODULE_ENTRYPOINT")

            case .endBundleModuleEntryPoint:
                break

            case .exportVariables(let op):
                assert(op.exportNames.count == instr.numInputs)
                let exportSpecs = op.exportNames.enumerated().map { (i, name) in
                    "\(inputAsIdentifier(i).text) as \(name)"
                }
                let specsStr = exportSpecs.joined(separator: ", ")
                w.emit("export { \(specsStr) };")

            case .importVariables(let op):
                let outputs = w.declareAll(instr.outputs)
                assert(op.importNames.count == outputs.count)
                let importSpecs =
                    zip(op.importNames, outputs).map { (exportName, outputName) in
                        "\(exportName) as \(outputName)"
                    }
                let specsStr = importSpecs.joined(separator: ", ")
                let moduleName = moduleNames[instr.input(0)]!
                w.emit("import { \(specsStr) } from \"\(moduleName)\";")

            case .importNamespace(let op):
                let output = w.declare(instr.output)
                let moduleName = moduleNames[instr.input(0)]!
                let deferKeyword = op.isDeferred ? "defer " : ""
                w.emit("import \(deferKeyword)* as \(output) from \"\(moduleName)\";")

            case .dynamicImport(let op):
                let importKeyword = op.isDeferred ? "import.defer" : "import"
                let expr =
                    if let moduleName = moduleNames[instr.input(0)] {
                        CallExpression.new() + importKeyword + "(\"\(moduleName)\")"
                    } else {
                        CallExpression.new() + importKeyword + "(" + inputAsIdentifier(0) + ")"
                    }
                w.assign(expr, to: instr.output)

            case .loadNewTarget:
                w.assign(Identifier.new("new.target"), to: instr.output)

            case .print:
                let VALUE = input(0)
                w.emit("fuzzilli('FUZZILLI_PRINT', \(VALUE));")

            case .createMap:
                let elems = inputs.map({ $0.text }).joined(separator: ",")
                w.assign(NewExpression.new("new Map([\(elems)])"), to: instr.output)

            case .createWasmGlobal(let op):
                let V = w.declare(instr.output)
                let LET = w.varKeyword
                let type = op.value.typeString()
                let value = op.hasInitialValue ? input(0).text : op.value.valueToString()
                w.emit(
                    "\(LET) \(V) = new WebAssembly.Global({ value: \"\(type)\", mutable: \(op.isMutable) }, \(value));"
                )

            case .createWasmMemory(let op):
                let V = w.declare(instr.output)
                let LET = w.varKeyword
                let isMemory64 = op.memType.isMemory64
                let minPageStr = String(op.memType.limits.min) + (isMemory64 ? "n" : "")
                var maxPagesStr = ""
                if let maxPages = op.memType.limits.max {
                    maxPagesStr = ", maximum: \(maxPages)" + (isMemory64 ? "n" : "")
                }
                var sharedStr = ""
                if op.memType.isShared {
                    sharedStr = ", shared: true"
                }
                let addressType = isMemory64 ? "'i64'" : "'i32'"
                w.emit(
                    "\(LET) \(V) = new WebAssembly.Memory({ initial: \(minPageStr)\(maxPagesStr)\(sharedStr), address: \(addressType) });"
                )

            case .wrapSuspending(_):
                let V = w.declare(instr.output)
                let FUNCTION = input(0)
                let LET = w.varKeyword
                w.emit("\(LET) \(V) = new WebAssembly.Suspending(\(FUNCTION));")

            case .wrapPromising(_):
                let V = w.declare(instr.output)
                let FUNCTION = input(0)
                let LET = w.varKeyword
                w.emit("\(LET) \(V) = WebAssembly.promising(\(FUNCTION));")

            case .bindMethod(let op):
                let V = w.declare(instr.output)
                let LET = w.varKeyword
                let method = MemberExpression.new() + input(0) + liftMemberAccess(op.methodName)
                w.emit("\(LET) \(V) = Function.prototype.call.bind(\(method));")

            case .bindFunction(_):
                let V = w.declare(instr.output)
                let function = input(0)
                let args = inputs.dropFirst()
                w.emit("\(w.varKeyword) \(V) = \(function).bind(\(liftCallArguments(args)));")

            case .beginWasmModule:
                wasmCodeStarts = instr.index
                assert(wasmInstructions.isEmpty)

            case .endWasmModule(let op):
                let startFunction = op.hasStartFunction ? instr.input(0) : nil
                // Lift the FuzzILCode of this Block first.
                w.emitComment("WasmModule Code:")
                let code = Code(program.code[wasmCodeStarts!...instr.index], isBundle: false)

                wasmCodeStarts = nil
                w.emitComment(FuzzILLifter().lift(code))
                let LET = w.declarationKeyword(for: instr.output)
                let V = w.declare(instr.output, as: "v\(instr.output.number)")
                // TODO: support a better diagnostics mode which stores the .wasm binary file alongside the samples.
                do {
                    // The typer has already analyzed this EndWasmModule instruction above.
                    let moduleInterface = typer!.wasmModuleInterface(of: instr.output)!
                    let (bytecode, importRefs, usedBuiltins, didImportStringConstants) =
                        try WasmLifter(
                            withTyper: typer!, withWasmCode: wasmInstructions,
                            moduleInterface: moduleInterface, startFunction: startFunction
                        ).lift()
                    // Get and check that we have the imports here as expressions and fail otherwise.
                    let imports: [(Variable, Expression)] = try importRefs.map { ref in
                        if let expr = w.retrieve(expressionsFor: [ref]) {
                            return (ref, expr[0])
                        } else {
                            throw WasmLifter.CompileError.failedRetrieval
                        }
                    }
                    w.emit(
                        "\(LET) \(V) = new WebAssembly.Instance(new WebAssembly.Module(new Uint8Array(["
                    )
                    w.enterNewBlock()
                    liftByteArray([UInt8](bytecode), to: &w)
                    w.leaveCurrentBlock()

                    var options: [String] = []
                    if !usedBuiltins.isEmpty {
                        let builtinsList = usedBuiltins.map { "'\($0)'" }.joined(separator: ", ")
                        options.append("builtins: [\(builtinsList)]")
                    }
                    if didImportStringConstants {
                        options.append("importedStringConstants: '\"'")
                    }
                    let moduleOptions =
                        options.isEmpty ? "" : ", { \(options.joined(separator: ", ")) }"
                    if importRefs.isEmpty {
                        w.emit("])\(moduleOptions)));")
                    } else {
                        w.emit("])\(moduleOptions)),")
                        w.emit("{ imports: {")
                        w.enterNewBlock()
                        for (idx, (importRef, expr)) in imports.enumerated() {
                            w.emit("import_\(idx)_\(importRef): \(expr),")
                        }
                        w.leaveCurrentBlock()
                        w.emit("} });")
                    }
                } catch WasmLifter.CompileError.fatalError(let errorMsg) {
                    fatalError(
                        "\(errorMsg)\nFor program:\n\(FuzzILLifter().lift(program, withOptions: [.includeComments]))\nWith contributors: \(program.contributors.map {$0.name})"
                    )
                } catch {
                    wasmLiftingFailures += 1
                    logger.warning(
                        "WasmLifting failed with error \(error), current failure count:  \(wasmLiftingFailures) (failure rate: \(String(format: "%.5f", Double(wasmLiftingFailures) / Double(liftedSamples) * 100.0))%)"
                    )
                    do {
                        // Try to save this failed program for further analysis if diagnostics are enabled.
                        if let fuzzer = Fuzzer.current {
                            fuzzer.dispatchEvent(
                                fuzzer.events.DiagnosticsEvent,
                                data: (
                                    name: "FailedWasmLifting-\(error)",
                                    content: try program.asProtobuf().serializedData()
                                ))
                        } else {
                            logger.warning("Not saving sample because no fuzzer was found.")
                        }
                    } catch {
                        logger.warning("Could not serialize program.")
                    }
                    // Emit a throwing operation such that we don't keep this sample.
                    w.emit("throw \"Wasmlifting failed\";")
                }
                wasmInstructions.removeAll()

            case .rawWasmModule(let op):
                let LET = w.declarationKeyword(for: instr.output)
                let V = w.declare(instr.output, as: "v\(instr.output.number)")
                w.emit(
                    "\(LET) \(V) = new WebAssembly.Instance(new WebAssembly.Module(new Uint8Array(["
                )
                w.enterNewBlock()
                liftByteArray(op.bytes, to: &w)
                w.leaveCurrentBlock()
                // TODO(rezvan, mliedtke): Support string constants in the binaryen integration.
                // We always include 'js-string' and 'js-prototypes' here because we don't know if
                // the builtins are used.
                w.emit(
                    "]), { builtins: ['js-string', 'js-prototypes'] }), fuzzing_imports);"
                )

            case .createWasmTable(let op):
                let V = w.declare(instr.output)
                let LET = w.varKeyword
                let type: String
                switch op.tableType.elementType {
                case .wasmExternRef(), .wasmJSStringRef():
                    type = "externref"
                case .wasmFuncRef():
                    type = "anyfunc"
                case .wasmI31Ref():
                    type = "i31ref"
                case .wasmAnyRef():
                    type = "anyref"
                case .wasmEqRef():
                    type = "eqref"
                case .wasmStructRef():
                    type = "structref"
                case .wasmArrayRef():
                    type = "arrayref"
                // TODO(pawkra): add shared ref variants.
                default:
                    fatalError("Unknown table type: \(op.tableType.elementType)")
                }

                let isTable64: Bool = op.tableType.isTable64
                let minSizeStr = String(op.tableType.limits.min) + (isTable64 ? "n" : "")
                var maxSizeStr = ""
                if let maxSize = op.tableType.limits.max {
                    maxSizeStr = ", maximum: \(maxSize)" + (isTable64 ? "n" : "")
                }
                let addressType = isTable64 ? "'i64'" : "'i32'"

                w.emit(
                    "\(LET) \(V) = new WebAssembly.Table({ element: \"\(type)\", initial: \(minSizeStr)\(maxSizeStr), address: \(addressType) });"
                )

            case .createWasmJSTag(_):
                let V = w.declare(instr.output)
                let LET = w.varKeyword
                w.emit("\(LET) \(V) = WebAssembly.JSTag;")

            case .createWasmTag(let op):
                let V = w.declare(instr.output)
                let LET = w.varKeyword
                let types = op.parameterTypes.map { type in
                    switch type {
                    case .wasmf32:
                        return "\"f32\""
                    case .wasmf64:
                        return "\"f64\""
                    case .wasmi32:
                        return "\"i32\""
                    case .wasmi64:
                        return "\"i64\""
                    case .wasmSimd128:
                        return "\"v128\""
                    case ILType.wasmExternRef(), ILType.wasmJSStringRef():
                        return "\"externref\""
                    case ILType.wasmFuncRef():
                        return "\"anyfunc\""
                    case ILType.wasmAnyRef():
                        return "\"anyref\""
                    case ILType.wasmEqRef():
                        return "\"eqref\""
                    case ILType.wasmI31Ref():
                        return "\"i31ref\""
                    case ILType.wasmStructRef():
                        return "\"structref\""
                    case ILType.wasmArrayRef():
                        return "\"arrayref\""
                    case ILType.wasmExnRef():
                        return "\"exnref\""

                    default:
                        fatalError("Unhandled wasm type \(type)")
                    }
                }.joined(separator: ", ")
                w.emit("\(LET) \(V) = new WebAssembly.Tag({parameters: [\(types)]});")

            case .consti64(_),
                .consti32(_),
                .constf32(_),
                .constf64(_),
                .wasmReturn(_),
                .wasmJsCall(_),
                .wasmi32CompareOp(_),
                .wasmi64CompareOp(_),
                .wasmf32CompareOp(_),
                .wasmf64CompareOp(_),
                .wasmi64BinOp(_),
                .wasmi32BinOp(_),
                .wasmi64WideBinOp(_),
                .wasmi64WideMulOp(_),
                .wasmi32UnOp(_),
                .wasmi64UnOp(_),
                .wasmf32UnOp(_),
                .wasmf64UnOp(_),
                .wasmf32BinOp(_),
                .wasmf64BinOp(_),
                .wasmi32EqualZero(_),
                .wasmi64EqualZero(_),
                .wasmWrapi64Toi32(_),
                .wasmJSStringLength(_),
                .wasmJSStringFromCharCodeArray(_),
                .wasmJSStringFromCharCode(_),
                .wasmJSStringFromCodePoint(_),
                .wasmJSStringCharCodeAt(_),
                .wasmJSStringCodePointAt(_),
                .wasmJSStringIntoCharCodeArray(_),
                .wasmJSStringCast(_),
                .wasmJSStringTest(_),
                .wasmJSStringConcat(_),
                .wasmJSStringSubstring(_),
                .wasmJSStringEquals(_),
                .wasmJSStringCompare(_),
                .wasmStringConstant(_),
                .wasmJSPrototypesConfigureAll(_),
                .wasmTruncatef32Toi32(_),
                .wasmTruncatef64Toi32(_),
                .wasmExtendi32Toi64(_),
                .wasmTruncatef32Toi64(_),
                .wasmTruncatef64Toi64(_),
                .wasmConverti32Tof32(_),
                .wasmConverti64Tof32(_),
                .wasmDemotef64Tof32(_),
                .wasmConverti32Tof64(_),
                .wasmConverti64Tof64(_),
                .wasmPromotef32Tof64(_),
                .wasmReinterpretf32Asi32(_),
                .wasmReinterpretf64Asi64(_),
                .wasmReinterpreti32Asf32(_),
                .wasmReinterpreti64Asf64(_),
                .wasmSignExtend8Intoi32(_),
                .wasmSignExtend16Intoi32(_),
                .wasmSignExtend8Intoi64(_),
                .wasmSignExtend16Intoi64(_),
                .wasmSignExtend32Intoi64(_),
                .wasmTruncateSatf32Toi32(_),
                .wasmTruncateSatf64Toi32(_),
                .wasmTruncateSatf32Toi64(_),
                .wasmTruncateSatf64Toi64(_),
                .wasmReassign(_),
                .wasmDefineGlobal(_),
                .wasmDefineTable(_),
                .wasmDefineElementSegment(_),
                .wasmDropElementSegment(_),
                .wasmTableInit(_),
                .wasmTableCopy(_),
                .wasmTableFill(_),
                .wasmDefineMemory(_),
                .wasmDefineDataSegment(_),
                .wasmLoadGlobal(_),
                .wasmStoreGlobal(_),
                .wasmTableGet(_),
                .wasmTableSet(_),
                .wasmTableSize(_),
                .wasmTableGrow(_),
                .wasmCallIndirect(_),
                .wasmCallDirect(_),
                .wasmCallRef(_),
                .wasmReturnCallRef(_),
                .wasmReturnCallDirect(_),
                .wasmReturnCallIndirect(_),
                .wasmMemoryLoad(_),
                .wasmMemoryStore(_),
                .wasmAtomicLoad(_),
                .wasmAtomicStore(_),
                .wasmAtomicRMW(_),
                .wasmAtomicCmpxchg(_),
                .wasmMemorySize(_),
                .wasmMemoryGrow(_),
                .wasmMemoryCopy(_),
                .wasmMemoryFill(_),
                .wasmMemoryInit(_),
                .wasmDropDataSegment(_),
                .beginWasmFunction(_),
                .endWasmFunction(_),
                .wasmBeginBlock(_),
                .wasmEndBlock(_),
                .wasmBeginLoop(_),
                .wasmEndLoop(_),
                .wasmBeginTryTable(_),
                .wasmEndTryTable(_),
                .wasmBeginTry(_),
                .wasmBeginCatchAll(_),
                .wasmBeginCatch(_),
                .wasmEndTry(_),
                .wasmBeginTryDelegate(_),
                .wasmEndTryDelegate(_),
                .wasmThrow(_),
                .wasmThrowRef(_),
                .wasmRethrow(_),
                .wasmDefineTag(_),
                .wasmBranch(_),
                .wasmBranchIf(_),
                .wasmBranchOnNull(_),
                .wasmBranchOnNonNull(_),
                .wasmBranchOnCast(_),
                .wasmBranchOnCastDescEq(_),
                .wasmBranchOnCastDescEqFail(_),
                .wasmBranchOnCastFail(_),
                .wasmBranchTable(_),
                .wasmBeginIf(_),
                .wasmBeginElse(_),
                .wasmEndIf(_),
                .wasmNop(_),
                .wasmUnreachable(_),
                .wasmSelect(_),
                .constSimd128(_),
                .wasmSimdShuffle(_),
                .wasmSimd128IntegerUnOp(_),
                .wasmSimd128IntegerBinOp(_),
                .wasmSimd128IntegerTernaryOp(_),
                .wasmSimd128FloatUnOp(_),
                .wasmSimd128FloatBinOp(_),
                .wasmSimd128FloatTernaryOp(_),
                .wasmSimd128Compare(_),
                .wasmSimdSplat(_),
                .wasmSimdExtractLane(_),
                .wasmSimdReplaceLane(_),
                .wasmSimdStoreLane(_),
                .wasmSimdLoadLane(_),
                .wasmSimdLoad(_),
                .wasmBeginTypeGroup(_),
                .wasmEndTypeGroup(_),
                .wasmDefineSignatureType(_),
                .wasmDefineAdHocSignatureType(_),
                .wasmDefineAdHocModuleSignatureType(_),
                .wasmDefineArrayType(_),
                .wasmDefineStructType(_),
                .wasmDefineForwardOrSelfReference(_),
                .wasmResolveForwardReference(_),
                .wasmArrayNew(_),
                .wasmArrayNewFixed(_),
                .wasmArrayNewDefault(_),
                .wasmArrayNewData(_),
                .wasmArrayNewElem(_),
                .wasmArrayLen(_),
                .wasmArrayGet(_),
                .wasmArraySet(_),
                .wasmArrayInitData(_),
                .wasmArrayInitElem(_),
                .wasmStructNew(_),
                .wasmStructNewDefault(_),
                .wasmStructNewDesc(_),
                .wasmStructNewDefaultDesc(_),
                .wasmRefGetDesc(_),
                .wasmStructGet(_),
                .wasmStructSet(_),
                .wasmRefNull(_),
                .wasmRefIsNull(_),
                .wasmRefAsNonNull(_),
                .wasmRefFunc(_),
                .wasmRefEq(_),
                .wasmRefI31(_),
                .wasmI31Get(_),
                .wasmAnyConvertExtern(_),
                .wasmExternConvertAny(_),
                .wasmRefTest(_),
                .wasmRefCast(_),
                .wasmRefCastDescEq(_):
                fatalError("unreachable")
            }

            // Handling of guarded operations, part 2: emit the guarded operation and surround it with a try-catch.
            if guarding {
                w.emitPendingExpressions()
                let code = w.popTemporaryOutputBuffer().trimmingCharacters(
                    in: .whitespacesAndNewlines)
                assert(!code.isEmpty)
                let lines = code.split(separator: "\n")
                if lines.count == 1 {
                    w.emit("try { \(code) } catch (e) {}")
                } else {
                    assert(lines.count > 1)
                    w.emit("try {")
                    lines.forEach({ w.emit(String($0)) })
                    w.emit("} catch (e) {}")
                }
            }
        }

        w.emitPendingExpressions()

        if program.code.isBundle && (needToSupportProbing || !suffix.isEmpty) {
            // Put the probing suffixCode and the profile suffix into a separate bundle script at the end.
            w.emitBundleScriptStart()
        }

        if needToSupportProbing {
            w.emitBlock(JavaScriptProbeLifting.suffixCode)
        }

        w.emitBlock(suffix)

        if options.contains(.includeComments), let footer = program.comments.at(.footer) {
            w.emitComment(footer)
        }

        return w.code
    }

    // Signal that the following code needs to be lifted into a single expression.
    private func handleBeginSingleExpressionContext(
        with w: inout JavaScriptWriter, initialIndentionLevel: Int
    ) {
        // Lift the following code into a temporary buffer so that it can either be emitted
        // as a single expression, or as body of a temporary function, see below.
        w.pushTemporaryOutputBuffer(initialIndentionLevel: initialIndentionLevel)
    }

    // Lift all code between the begin and end of the single expression context (e.g. a loop header) into a single expression.
    // The optional result parameter contains the value to which the entire expression must ultimately evaluate.
    private func handleEndSingleExpressionContext(
        result maybeResult: Expression? = nil, with w: inout JavaScriptWriter
    ) -> String {
        if w.isCurrentTemporaryBufferEmpty {
            // This means that the code consists entirely of expressions that can be inlined, and that the result
            // variable is either not an inlined expression (but instead e.g. the identifier for a local variable), or that
            // it is the most recent pending expression (in which case previously pending expressions are not emitted).
            //
            // In this case, we can emit a single expression by combining all pending expressions using the comma operator.
            var COND = CommaExpression.new()
            let expressions =
                w.takePendingExpressions() + (maybeResult != nil ? [maybeResult!] : [])
            for expr in expressions {
                if COND.text.isEmpty {
                    COND = COND + expr
                } else {
                    COND = COND + ", " + expr
                }
            }

            let headerContent = w.popTemporaryOutputBuffer()
            assert(headerContent.isEmpty)

            return COND.text
        } else {
            // The code is more complicated, so emit a temporary function and call it.
            w.emitPendingExpressions()
            if let result = maybeResult {
                w.emit("return \(result);")
            }
            let CODE = w.popTemporaryOutputBuffer()
            assert(CODE.contains("\n"))
            assert(CODE.hasSuffix("\n"))
            return "(() => {\n\(CODE)    })()"
        }
    }

    func quoteIdentifierIfNeeded(_ name: String) -> String {
        if environment.isValidIdentifierOrIndex(name) {
            return name
        }
        return "\"\(name)\""
    }

    // TODO: Inlined optional accesses (`o?.a.b`) short-circuit the remainder of the chain
    // under ECMA-262 §13.3.9, whereas uninlined FuzzIL (`const v1 = o?.a; v1.b`) throws TypeError.
    // Consider parenthesizing inlined optional expressions `(o?.a).b` or propagating optionality.
    private func liftMemberAccess(_ name: String, isOptional: Bool = false) -> String {
        if environment.isValidDotNotationName(name) {
            return (isOptional ? "?." : ".") + name
        }
        let safeName = environment.isValidPropertyIndex(name) ? name : "\"\(name)\""
        return (isOptional ? "?." : "") + "[" + safeName + "]"
    }

    private func liftParameterDestructuringPattern<Iter: IteratorProtocol>(
        _ pattern: DestructuringPattern, iterator: Ref<Iter>
    ) -> String where Iter.Element == String {
        return pattern.lift(
            formatStringKey: { $0 },
            formatComputedKey: {
                fatalError("Computed keys in parameter destructuring are not yet supported")
            },
            formatTarget: { target in
                switch target {
                case .flatBinding:
                    return iterator.val.next()!
                case .pattern(let p):
                    return self.liftParameterDestructuringPattern(p, iterator: iterator)
                default:
                    fatalError("Invalid parameter destructuring target")
                }
            },
            formatDefaultValue: {
                fatalError("Default values in parameter destructuring are not yet supported")
            }
        )
    }

    private func liftParameters(
        _ parameters: Parameters, as variables: [String], defaultValues: [String?] = []
    ) -> String {
        let actualDefaultValues =
            defaultValues.isEmpty
            ? [String?](repeating: nil, count: parameters.count) : defaultValues
        assert(actualDefaultValues.count == parameters.count)
        let iter = Ref(variables.makeIterator())
        var paramList = [String]()
        for (i, defaultValue) in actualDefaultValues.enumerated() {
            let p: String
            if let dp = parameters.destructuringParameters[i] {
                p = liftParameterDestructuringPattern(dp, iterator: iter)
            } else {
                p = iter.val.next()!
            }

            if parameters.hasRestParameter && i == parameters.count - 1 {
                assert(defaultValue == nil)
                paramList.append("..." + p)
            } else if let defaultValue {
                paramList.append(p + " = " + defaultValue)
            } else {
                paramList.append(p)
            }
        }
        assert(
            iter.val.next() == nil,
            "Mismatch between mapped inner outputs and destructuring pattern bindings"
        )
        return paramList.joined(separator: ", ")
    }

    private func liftFunctionDefinitionBegin(
        _ instr: Instruction, keyword FUNCTION: String, withInputs inputs: [Expression],
        using w: inout JavaScriptWriter, asExpression: Bool = false
    ) {
        // Function are lifted as `function f3(a4, a5, a6) { ...`.
        // This will produce functions with a recognizable .name property, which the JavaScriptExploreLifting code makes use of (see shouldTreatAsConstructor).
        guard let op = instr.op as? BeginAnyFunction else {
            fatalError("Invalid operation passed to liftFunctionDefinitionBegin")
        }
        let sourceName = (instr.op as? BeginAnyNamedFunction)?.functionName
        let NAME: String
        if asExpression {
            NAME = sourceName ?? w.uniqueName("f\(instr.output.number)")
        } else if let sourceName {
            NAME = w.declare(instr.output, sourceName: sourceName)
        } else {
            NAME = w.declare(instr.output, as: "f\(instr.output.number)")
        }
        let vars = w.declareAll(instr.innerOutputs, usePrefix: "a")

        var defaultValues = [String?](repeating: nil, count: op.parameters.count)
        for (inputIdx, paramIdx) in op.parameters.defaultParameterIndices.enumerated() {
            defaultValues[paramIdx] = inputs[inputIdx].text
        }

        let PARAMS = liftParameters(op.parameters, as: vars, defaultValues: defaultValues)
        if asExpression {
            functionExpressionStack.push(
                (outputVariable: instr.output, header: "\(FUNCTION) \(NAME)(\(PARAMS))"))
            w.emitPendingExpressions()
            w.pushTemporaryOutputBuffer(initialIndentionLevel: 1)
        } else {
            functionExpressionStack.push(nil)
            w.emit("\(FUNCTION) \(NAME)(\(PARAMS)) {")
            w.enterNewBlock()
        }
    }

    private func liftFunctionDefinitionEnd(using w: inout JavaScriptWriter) {
        if let function = functionExpressionStack.pop() {
            w.emitPendingExpressions()
            let BODY = w.popTemporaryOutputBuffer()
            let expr = FunctionExpression.new("\(function.header) {\n\(BODY)}")
            w.assign(expr, to: function.outputVariable)
        } else {
            w.leaveCurrentBlock()
            w.emit("}")
        }
    }

    private func liftArrowFunctionDefinitionBegin(
        _ instr: Instruction,
        withInputs inputs: [Expression],
        parameters: Parameters,
        isAsync: Bool,
        using w: inout JavaScriptWriter,
        functionEndIndex: Int,
        analyzer: DefUseAnalyzer
    ) {
        let isSelfReferencing = isUsedInBlock(
            variable: instr.output,
            blockStart: instr.index,
            blockEnd: functionEndIndex,
            analyzer: analyzer
        )

        let vars = w.declareAll(instr.innerOutputs, usePrefix: "a")

        var defaultValues = [String?](repeating: nil, count: parameters.count)
        for (inputIdx, paramIdx) in parameters.defaultParameterIndices.enumerated() {
            defaultValues[paramIdx] = inputs[inputIdx].text
        }

        let params = liftParameters(parameters, as: vars, defaultValues: defaultValues)

        functionLiftingStack.push(
            FunctionLiftingState(
                outputVariable: instr.output,
                isSelfReferencing: isSelfReferencing,
                parameters: params,
                isAsync: isAsync,
                startInstructionIndex: instr.index
            ))

        if isSelfReferencing {
            let keyword = w.declarationKeyword(for: instr.output)
            let varName = w.declare(instr.output)

            w.emit("\(keyword) \(varName) = \(isAsync ? "async " : "")(\(params)) => {")
            w.enterNewBlock()
        } else {
            w.emitPendingExpressions()
            w.pushTemporaryOutputBuffer(initialIndentionLevel: 1)
        }
    }

    private func liftCallArguments<Arguments: Sequence>(
        _ args: Arguments, spreading spreads: [Bool] = []
    ) -> String where Arguments.Element == Expression {
        var arguments = [String]()
        for (i, a) in args.enumerated() {
            if spreads.count > i && spreads[i] {
                let expr = SpreadExpression.new() + "..." + a
                arguments.append(expr.text)
            } else {
                arguments.append(a.text)
            }
        }
        return arguments.joined(separator: ", ")
    }

    private func liftPropertyDescriptor(
        flags: PropertyFlags, type: PropertyType, values: ArraySlice<Expression>
    ) -> String {
        assert(values.count <= 2)
        var parts = [String]()
        if flags.contains(.writable) {
            parts.append("writable: true")
        }
        if flags.contains(.configurable) {
            parts.append("configurable: true")
        }
        if flags.contains(.enumerable) {
            parts.append("enumerable: true")
        }
        let first = values.startIndex
        let second = values.index(after: first)
        switch type {
        case .value:
            parts.append("value: \(values[first])")
        case .getter:
            parts.append("get: \(values[first])")
        case .setter:
            parts.append("set: \(values[first])")
        case .getterSetter:
            parts.append("get: \(values[first])")
            parts.append("set: \(values[second])")
        }
        return "{ \(parts.joined(separator: ", ")) }"
    }

    private func liftByteArray(_ bytes: [UInt8], to w: inout JavaScriptWriter, blockSize: Int = 10)
    {
        let byteStrings = bytes.map { String(format: "0x%02X", $0) }
        for i in stride(from: 0, to: byteStrings.count, by: blockSize) {
            let chunk = byteStrings[i..<Swift.min(i + blockSize, byteStrings.count)]
            let line = chunk.joined(separator: ", ")
            w.emit("\(line),")
        }
    }

    private func liftArrayDestructPattern(indices: [Int64], outputs: [String], hasRestElement: Bool)
        -> String
    {
        assert(indices.count == outputs.count)

        var arrayPattern = ""
        var lastIndex = 0
        for (index64, output) in zip(indices, outputs) {
            let index = Int(index64)
            let skipped = index - lastIndex
            lastIndex = index
            let dots = index == indices.last! && hasRestElement ? "..." : ""
            arrayPattern += String(repeating: ",", count: skipped) + dots + output
        }

        return arrayPattern
    }

    private func liftObjectDestructPattern(
        properties: [String], outputs: [String], hasRestElement: Bool
    ) -> String {
        assert(outputs.count == properties.count + (hasRestElement ? 1 : 0))

        var props = [String]()
        for (property, output) in zip(properties, outputs) {
            props.append("\"\(property)\":\(output)")
        }
        if hasRestElement {
            props.append("...\(outputs.last!)")
        }

        return props.joined(separator: ",")
    }

    private func liftDestructuringTarget<InputIter: IteratorProtocol, OutputIter: IteratorProtocol>(
        _ target: DestructuringPattern.Target, isReassign: Bool,
        inputIterator: Ref<InputIter>, outputIterator: Ref<OutputIter>,
        resolveTarget: (((Variable, Expression)) -> String)? = nil
    ) -> String where InputIter.Element == (Variable, Expression), OutputIter.Element == String {
        switch target {
        case .flatBinding:
            if isReassign {
                let (v, expr) = inputIterator.val.next()!
                return resolveTarget?((v, expr)) ?? expr.text
            } else {
                return outputIterator.val.next()!
            }
        case .pattern(let p):
            return liftDestructuringPattern(
                p, isReassign: isReassign,
                inputIterator: inputIterator, outputIterator: outputIterator,
                resolveTarget: resolveTarget)
        case .property(let s):
            let (v, expr) = inputIterator.val.next()!
            let obj = resolveTarget?((v, expr)) ?? expr.text
            return "\(obj).\(s)"
        case .element(let i):
            let (v, expr) = inputIterator.val.next()!
            let obj = resolveTarget?((v, expr)) ?? expr.text
            return "\(obj)[\(i)]"
        case .computedProperty:
            let (v, expr) = inputIterator.val.next()!
            let obj = resolveTarget?((v, expr)) ?? expr.text
            let key = inputIterator.val.next()!.1.text
            return "\(obj)[\(key)]"
        case .superProperty(let s):
            return "super.\(s)"
        case .superElement(let i):
            return "super[\(i)]"
        case .superComputedProperty:
            let key = inputIterator.val.next()!.1.text
            return "super[\(key)]"
        case .privateProperty(let p):
            let (v, expr) = inputIterator.val.next()!
            let obj = resolveTarget?((v, expr)) ?? expr.text
            return "\(obj).#\(p)"
        }
    }

    private func liftDestructuringPattern<
        InputIter: IteratorProtocol, OutputIter: IteratorProtocol
    >(
        _ pattern: DestructuringPattern, isReassign: Bool,
        inputIterator: Ref<InputIter>, outputIterator: Ref<OutputIter>,
        resolveTarget: (((Variable, Expression)) -> String)? = nil
    ) -> String where InputIter.Element == (Variable, Expression), OutputIter.Element == String {
        return pattern.lift(
            formatStringKey: { "\"\($0)\"" },
            formatComputedKey: {
                inputIterator.val.next()!.1.text
            },
            formatTarget: { target in
                self.liftDestructuringTarget(
                    target, isReassign: isReassign,
                    inputIterator: inputIterator, outputIterator: outputIterator,
                    resolveTarget: resolveTarget)
            },
            formatDefaultValue: {
                inputIterator.val.next()!.1.text
            }
        )
    }

    private func liftFloatValue(_ value: Double) -> Expression {
        if value.isNaN {
            return Identifier.new("NaN")
        } else if value.isEqual(to: -Double.infinity) {
            return UnaryExpression.new("-Infinity")
        } else if value.isEqual(to: Double.infinity) {
            return Identifier.new("Infinity")
        } else if value.sign == .minus {
            return NegativeNumberLiteral.new(String(value))
        } else {
            return NumberLiteral.new(String(value))
        }
    }

    /// A wrapper around a ScriptWriter. It's main responsibility is expression inlining.
    ///
    /// Expression inlining roughly works as follows:
    /// - FuzzIL operations that map to a single JavaScript expressions are lifted to these expressions and associated with the output FuzzIL variable using assign()
    /// - If an expression is pure, such as for example a number literal, it will be inlined into all its uses
    /// - On the other hand, if an expression is effectful, it can only be inlined if there is a single use of the FuzzIL variable (otherwise, the expression would execute multiple times), _and_ if there is no other effectful expression before that use (otherwise, the execution order of instructions would change)
    /// - To achieve that, pending effectful expressions are kept in a list of expressions which must execute in FIFO order at runtime
    /// - To retrieve the expression for an input FuzzIL variable, the retrieve() function is used. If an inlined expression is returned, this function takes care of first emitting pending expressions if necessary (to ensure correct execution order)
    public struct JavaScriptWriter {
        private var writer: ScriptWriter
        private var analyzer: DefUseAnalyzer

        /// Variable declaration keywords to use.
        let varKeyword: String
        let constKeyword: String

        // Forces the writer to also emit variables for unused expressions.
        let alwaysEmitVariables: Bool

        /// Code can be emitted into a temporary buffer instead of into the final script. This is mainly useful for inlining entire blocks.
        /// The typical way to use this would be to call pushTemporaryOutputBuffer() when handling a BeginXYZBlock, then calling
        /// popTemporaryOutputBuffer() when handling the corresponding EndXYZBlock and then either inlining the block's body
        /// or assigning it to a local variable.
        var temporaryOutputBufferStack = Stack<ScriptWriter>()

        var code: String {
            assert(pendingExpressions.isEmpty)
            assert(temporaryOutputBufferStack.isEmpty)
            return writer.code
        }

        // Maps each FuzzIL variable to its JavaScript expression.
        // The expression for a FuzzIL variable can generally either be
        //  * an identifier like "v42" if the FuzzIL variable is mapped to a JavaScript variable OR
        //  * an arbitrary expression if the expression producing the FuzzIL variable is a candidate for inlining
        private var expressions = VariableMap<Expression>()

        // List of effectful expressions that are still waiting to be inlined. In the order that they need to be executed at runtime.
        // The expressions are identified by the FuzzIL output variable that they generate. The actual expression is stored in the expressions dictionary.
        private var pendingExpressions = [Variable]()
        private var pendingExpressionsStack = Stack<[Variable]>()

        // We also try to inline reassignments once, into the next use of the reassigned FuzzIL variable. However, for all subsequent uses we have to use the
        // identifier of the JavaScript variable again (the lhs of the reassignment). This map is used to remember these identifiers.
        // See `reassign()` for more details about reassignment inlining.
        private var inlinedReassignments = VariableMap<Expression>()
        private let reservedNames: Set<String>

        init(
            analyzer: DefUseAnalyzer, version: ECMAScriptVersion, stripComments: Bool = false,
            includeLineNumbers: Bool = false, indent: Int = 4, alwaysEmitVariables: Bool = false,
            reservedNames: Set<String> = []
        ) {
            self.writer = ScriptWriter(
                stripComments: stripComments, includeLineNumbers: includeLineNumbers, indent: indent
            )
            self.analyzer = analyzer
            self.varKeyword = version == .es6 ? "let" : "var"
            self.constKeyword = version == .es6 ? "const" : "var"
            self.alwaysEmitVariables = alwaysEmitVariables
            self.reservedNames = reservedNames
        }

        func uniqueName(_ name: String) -> String {
            var name = name
            while reservedNames.contains(name) {
                name += "_"
            }
            return name
        }

        /// Assign a JavaScript expression to a FuzzIL variable.
        ///
        /// If the expression can be inlined, it will be associated with the variable and returned at its use. If the expression cannot be inlined,
        /// the expression will be emitted either as part of a variable definition or as an expression statement (if the value isn't subsequently used).
        mutating func assign(_ expr: Expression, to v: Variable, allowInlining: Bool = true) {
            if let V = expressions[v] {
                // In some situations, for example in the case of guarded operations that require a try-catch around them,
                // the output variable is declared up-front and so we lift to a variable assignment.
                assert(V.type === Identifier)
                emit("\(V) = \(expr);")
            } else if allowInlining && shouldTryInlining(expr, producing: v) {
                expressions[v] = expr
                // If this is an effectful expression, it must be the next expression to be evaluated. To ensure that, we
                // keep a list of all "pending" effectful expressions, which must be executed in FIFO order.
                if expr.isEffectful {
                    pendingExpressions.append(v)
                }
            } else {
                // The expression cannot be inlined. Now decide whether to define the output variable or not. The output variable can be omitted if:
                //  * It is not used by any following instructions, and
                //  * It is not an Object literal, as that would not be valid syntax (it would mistakenly be interpreted as a block statement)
                if analyzer.numUses(of: v) == 0 && expr.type !== ObjectLiteral
                    && !alwaysEmitVariables
                {
                    emit("\(expr);")
                } else {
                    let LET = declarationKeyword(for: v)
                    let V = declare(v)
                    emit("\(LET) \(V) = \(expr);")
                }
            }
        }

        /// Reassign a FuzzIL variable to a new JavaScript expression.
        /// The given expression is expected to be an AssignmentExpression.
        ///
        /// Variable reassignments such as `a = b` or `c += d` can be inlined once into the next use of the reassigned variable. All subsequent uses then again use the variable.
        /// For example:
        ///
        ///     a += b;
        ///     foo(a);
        ///     bar(a);
        ///
        /// Can also be lifted as:
        ///
        ///     foo(a += b);
        ///     bar(a);
        ///
        /// However, this is only possible if the next use is not again a reassignment, otherwise it'd lead to something like `(a = b) = c;`which is invalid.
        /// To simplify things, we therefore only allow the inlining if there is exactly one reassignment.
        mutating func reassign(_ v: Variable, to expr: Expression) {
            assert(expr.type === AssignmentExpression)
            assert(analyzer.numAssignments(of: v) > 1)
            guard analyzer.numAssignments(of: v) == 2 else {
                // There are multiple (re-)assignments, so we cannot inline the assignment expression.
                return emit("\(expr);")
            }

            guard let identifier = expressions[v] else {
                fatalError("Missing identifier for reassignment")
            }
            assert(identifier.type === Identifier)
            expressions[v] = expr
            pendingExpressions.append(v)
            assert(!inlinedReassignments.contains(v))
            inlinedReassignments[v] = identifier
        }

        /// Retrieve the JavaScript expressions assigned to the given FuzzIL variables.
        ///
        /// The returned expressions _must_ subsequently execute exactly in the order that they are returned (i.e. in the order of the input variables).
        /// Otherwise, expression inlining will change the semantics of the program.
        ///
        /// This is a mutating operation as it can modify the list of pending expressions or emit pending expression to retain the correct ordering.
        mutating func retrieve(expressionsFor queriedVariables: ArraySlice<Variable>)
            -> [Expression]?
        {
            // If any of the expression for the variables is pending, then one of two things will happen:
            //
            // 1. Iff the pending expressions that are being retrieved are an exact suffix match of the pending expressions list, then these pending expressions
            //    are removed but no code is emitted here.
            //    For example, if pendingExpressions = [v1, v2, v3, v4], and retrievedExpressions = [v3, v0, v4], then v3 and v4 are removed from the pending
            //    expressions list and returned, but no expressions are emitted, and so now pendingExpressions = [v1, v2] (v0 was not a pending expression
            //    and so is ignored). This works because no matter what the lifter now does with the expressions for v3 and v4, they will still executed
            //    _after_ v1 and v2, and so the correct order is maintainted (see also the explanation below).
            //
            // 2. In all other cases, some pending expressions must now be emitted. If there is a suffix match, then only the pending expressions
            //    before the matching suffix are emitted, otherwise, all of them are.
            //    For example, if pendingExpressions = [v1, v2, v3, v4, v5], and retrievedExpressions = [v0, v2, v5], then we would emit the expressions for
            //    v1, v2, v3, and v4 now. Otherwise, something like the following can happen: v0, v2, and v5 are inlined into a new expression, which is
            //    emitted as part of a variable declaraion (or appended to the pending expressions list, the outcome is the same). During the emit() call, all
            //    remaining pending expressions are now emitted, and so v1, v3, and v4 are emitted. However, this has now changed the execution order: v3 and
            //    v4 execute prior to v2. As such, v3 and v4 (in general, all instructions before a matching suffix) must be emitted during the retrieval,
            //    which then requires that all preceeding pending expressions (i.e. v1 in the above example) are emitted as well.
            //
            // This logic works because one of the following two cases must happen with the returned expressions:
            // 1. The handler for the instruction being lifted will emit a single expression for it. In that case, either that expression will be added to the
            //    end of the pending expression list and thereby effectively replace the suffix that is being removed, or it will cause a variable declaration
            //    to be emitted, in which case earlier pending expressions will also be emitted.
            // 2. The handler for the instruction being lifted will emit a statement. In that case, it will call emit() which will take care of emitting all
            //    pending expressions in the correct order.
            //
            // As such, in every possible case the correct ordering of the pending expressions is maintained.
            var results = [Expression]()

            var matchingSuffixLength = 0
            // Filter the queried variables for the suffix matching: for that we only care about
            //  - variables for which the expressions are currently pending (i.e. are being inlined)
            //  - the first occurance of every variable. This is irrelevant for "normal" pending expressions
            //    since they can only occur once (otherwise, they wouldn't be inlined), but is important
            //    for inlined reassignments, e.g. to be able to correctly handle `foo(a = 42, a, bar(), a);`
            var queriedPendingExpressions = [Variable]()
            for v in queriedVariables
            where pendingExpressions.contains(v) && !queriedPendingExpressions.contains(v) {
                queriedPendingExpressions.append(v)
            }
            for v in queriedPendingExpressions.reversed() {
                assert(matchingSuffixLength < pendingExpressions.count)
                let currentSuffixPosition = pendingExpressions.count - 1 - matchingSuffixLength
                if matchingSuffixLength < pendingExpressions.count
                    && v == pendingExpressions[currentSuffixPosition]
                {
                    matchingSuffixLength += 1
                }
            }

            if matchingSuffixLength == queriedPendingExpressions.count {
                // This is case 1. from above, so we don't need to emit any pending expressions here \o/
            } else {
                // Case 2, so we need to emit (some) pending expressions.
                let numExpressionsToEmit = pendingExpressions.count - matchingSuffixLength
                for v in pendingExpressions.prefix(upTo: numExpressionsToEmit) {
                    emitPendingExpression(forVariable: v)
                }
                pendingExpressions.removeFirst(numExpressionsToEmit)
            }
            pendingExpressions.removeLast(matchingSuffixLength)

            for v in queriedVariables {
                guard let expression = expressions[v] else {
                    return nil
                }
                if expression.isEffectful {
                    usePendingExpression(expression, forVariable: v)
                }
                results.append(expression)
            }

            return results
        }

        /// If the given expression is not an identifier, create a temporary variable and assign the expression to it.
        ///
        /// Mostly used for aesthetical reasons, if an expression is more readable if some subexpression is always an identifier.
        mutating func ensureIsIdentifier(_ expr: Expression, for v: Variable) -> Expression {
            if expr.type === Identifier {
                return expr
            } else if expr.type === AssignmentExpression {
                // Just need to emit the assignment now and return the lhs.
                emit("\(expr);")
                guard let identifier = inlinedReassignments[v] else {
                    fatalError("Don't have an identifier for a reassignment")
                }
                return identifier
            } else {
                let LET = constKeyword
                // We use a different naming scheme for these temporary variables since we may end up defining
                // them multiple times (if the same expression is "un-inlined" multiple times).
                // We could instead remember the existing local variable for as long as it is visible, but it's
                // probably not worth the effort.
                let V = uniqueName("t" + String(writer.currentLineNumber))
                emit("\(LET) \(V) = \(expr);")
                return Identifier.new(V)
            }
        }

        /// Declare the given FuzzIL variable as a JavaScript variable with the given name.
        /// Whenever the variable is used in a FuzzIL instruction, the given identifier will be used in the lifted JavaScript code.
        ///
        /// Note that there is a difference between declaring a FuzzIL variable as a JavaScript identifier and assigning it to the current value of that identifier.
        /// Consider the following FuzzIL code:
        ///
        ///     v0 <- LoadUndefined
        ///     v1 <- LoadInt 42
        ///     Reassign v0 v1
        ///
        /// This code should be lifted to:
        ///
        ///     let v0 = undefined;
        ///     v0 = 42;
        ///
        /// And not:
        ///
        ///     undefined = 42;
        ///
        /// The first (correct) example corresponds to assign()ing v0 the expression 'undefined', while the second (incorrect) example corresponds to declare()ing v0 as 'undefined'.
        @discardableResult
        mutating func declare(_ v: Variable, as maybeName: String? = nil) -> String {
            assert(!expressions.contains(v))
            let name = uniqueName(maybeName ?? "v" + String(v.number))
            expressions[v] = Identifier.new(name)
            return name
        }

        @discardableResult
        mutating func declare(_ v: Variable, sourceName: String) -> String {
            assert(!expressions.contains(v))
            guard reservedNames.contains(sourceName) else {
                fatalError("Source name \(sourceName) must be in reservedNames")
            }
            expressions[v] = Identifier.new(sourceName)
            return sourceName
        }

        mutating func link(_ v2: Variable, to v1: Variable) {
            assert(
                expressions.contains(v1),
                "Linking v2 to v1 is not possible because v1 is not declared")
            expressions[v2] = expressions[v1]!
        }

        /// Declare all of the given variables. Equivalent to calling declare() for each of them.
        /// The variable names will be constructed as prefix + v.number. By default, the prefix "v" is used.
        @discardableResult
        mutating func declareAll<Variables: Sequence>(
            _ vars: Variables, usePrefix prefix: String = "v"
        ) -> [String] where Variables.Element == Variable {
            return vars.map({ declare($0, as: prefix + String($0.number)) })
        }

        /// Declare all of the given variables. Equivalent to calling declare() for each of them.
        mutating func declareAll(_ vars: ArraySlice<Variable>, as names: [String]) {
            assert(vars.count == names.count)
            zip(vars, names).forEach({ declare($0, as: $1) })
        }

        /// Determine the correct variable declaration keyword (e.g. 'let' or 'const') for the given variable.
        mutating func declarationKeyword(for v: Variable) -> String {
            if analyzer.numAssignments(of: v) == 1 {
                return constKeyword
            } else {
                assert(analyzer.numAssignments(of: v) > 1)
                return varKeyword
            }
        }

        /// Returns a label prefix (e.g. "L1: ") if the label variable is used, otherwise an empty string.
        mutating func labelPrefix(for labelVar: Variable) -> String {
            if analyzer.numUses(of: labelVar) > 0 {
                let label = declare(labelVar, as: "L" + String(labelVar.number))
                return "\(label): "
            }
            return ""
        }

        mutating func enterNewBlock() {
            emitPendingExpressions()
            writer.increaseIndentionLevel()
        }

        mutating func leaveCurrentBlock() {
            emitPendingExpressions()
            writer.decreaseIndentionLevel()
        }

        mutating func emit(_ line: String) {
            emitPendingExpressions()
            writer.emitBlock(line)
        }

        mutating func emitRaw(_ line: String) {
            emitPendingExpressions()
            writer.emit(line)
        }

        mutating func emitBundleScriptStart() {
            emitRaw("// JS_BUNDLE_SCRIPT")
        }

        /// Emit a (potentially multi-line) comment.
        mutating func emitComment(_ comment: String) {
            writer.emitComment(comment)
        }

        /// Emit one or more lines of code.
        mutating func emitBlock(_ block: String) {
            emitPendingExpressions()
            writer.emitBlock(block)
        }

        /// Emit all expressions that are still waiting to be inlined.
        /// This is usually used because some other effectful piece of code is about to be emitted, so the pending expression must execute first.
        mutating func emitPendingExpressions() {
            for v in pendingExpressions {
                emitPendingExpression(forVariable: v)
            }
            pendingExpressions.removeAll()
        }

        mutating func pushTemporaryOutputBuffer(initialIndentionLevel: Int) {
            temporaryOutputBufferStack.push(writer)
            pendingExpressionsStack.push(pendingExpressions)
            pendingExpressions = []
            writer = ScriptWriter(
                stripComments: writer.stripComments, includeLineNumbers: false,
                indent: writer.indent.count, initialIndentionLevel: initialIndentionLevel)
        }

        mutating func popTemporaryOutputBuffer() -> String {
            assert(pendingExpressions.isEmpty)
            let code = writer.code
            writer = temporaryOutputBufferStack.pop()
            pendingExpressions = pendingExpressionsStack.pop()
            return code
        }

        var isCurrentTemporaryBufferEmpty: Bool {
            return writer.code.isEmpty
        }

        var numPendingExpressions: Int {
            return pendingExpressions.count
        }

        // The following methods are mostly useful for lifting loop headers. See the corresponding for more details.
        mutating func takePendingExpressions() -> [Expression] {
            var result = [Expression]()
            for v in pendingExpressions {
                guard let expr = expressions[v] else {
                    fatalError("Missing expression for variable \(v)")
                }
                usePendingExpression(expr, forVariable: v)
                result.append(expr)
            }
            pendingExpressions.removeAll()
            return result
        }

        mutating func lastPendingExpressionIsFor(_ v: Variable) -> Bool {
            return pendingExpressions.last == v
        }

        mutating func isExpressionPending(for v: Variable) -> Bool {
            return pendingExpressions.contains(v)
        }

        /// Emit the pending expression for the given variable.
        /// Note: this does _not_ remove the variable from the pendingExpressions list. It is the caller's responsibility to do so (as the caller can usually batch multiple removals together).
        private mutating func emitPendingExpression(forVariable v: Variable) {
            guard let EXPR = expressions[v] else {
                fatalError("Missing expression for variable \(v)")
            }

            usePendingExpression(EXPR, forVariable: v)

            if EXPR.type === AssignmentExpression {
                // Reassignments require special handling: there is already a variable declared for the lhs,
                // so we only need to emit the AssignmentExpression as an expression statement.
                writer.emitBlock("\(EXPR);")
            } else if analyzer.numUses(of: v) > 0 {
                let LET = declarationKeyword(for: v)
                let V = declare(v)
                writer.emitBlock("\(LET) \(V) = \(EXPR);")
            } else {
                // Pending expressions with no uses are allowed and are for example necessary to be able to
                // combine multiple expressions into a single comma-expression for e.g. a loop header.
                // See the loop header lifting code and tests for examples.
                if EXPR.type === ObjectLiteral || alwaysEmitVariables {
                    // Special case: we cannot just emit these as expression statements as they would
                    // not be distinguishable from block statements. So create a dummy variable.
                    let LET = constKeyword
                    let V = declare(v)
                    writer.emitBlock("\(LET) \(V) = \(EXPR);")
                } else {
                    writer.emitBlock("\(EXPR);")
                }
            }
        }

        /// When a pending expression is used (either emitted or attached to another expression), it should be removed from the list of
        /// available expressions. Further, inlined reassignments require additional handling, see `reassign` for more details.
        /// This function takes care of both of these things.
        private mutating func usePendingExpression(_ expr: Expression, forVariable v: Variable) {
            // Inlined expressions must only be used once, so delete it from the list of available expressions.
            expressions.removeValue(forKey: v)

            // If the inlined expression is an assignment expression, we now have to restore the previous
            // expression for that variable (which must be an identifier). See `reassign` for more details.
            if let lhs = inlinedReassignments[v] {
                assert(expr.type === AssignmentExpression)
                expressions[v] = lhs
            }
        }

        /// Decide if we should attempt to inline the given expression. We do that if:
        ///  * The output variable is not reassigned later on (otherwise, that reassignment would fail as the variable was never defined)
        ///  * The output variable is pure OR
        ///  * The output variable is effectful and at most one use. However, in this case, the expression will only be inlined if it is still the next expression to be evaluated at runtime.
        private func shouldTryInlining(_ expression: Expression, producing v: Variable) -> Bool {
            if analyzer.numAssignments(of: v) > 1 {
                // Can never inline an expression when the output variable is reassigned again later.
                return false
            }

            // Do not inline if the variable is exported.
            if analyzer.uses(of: v).contains(where: { $0.op is ExportVariables }) {
                return false
            }

            switch expression.characteristic {
            case .pure:
                // We always inline these, which also means that we may not emit them at all if there is no use of them.
                return true
            case .effectful:
                // We also attempt to inline expressions for variables that are unused. This may seem strange since it
                // usually will just lead to the expression being emitted as soon as the next line of code is emitted,
                // however it is necessary to be able to combime multiple expressions into a single comma-expression as
                // is done for example when lifting loop headers.
                return analyzer.numUses(of: v) <= 1
            }
        }
    }

    // Helper class for formatting object literals.
    private struct ObjectLiteralWriter {
        var fields: [String] = []
        var canInline = true

        var isEmpty: Bool { fields.isEmpty }

        mutating func addField(_ fieldDefinition: String) {
            fields.append(fieldDefinition)
            canInline = canInline && fields.count < 5
        }

        mutating func beginMethod(_ header: String, _ writer: inout JavaScriptWriter) {
            // We don't inline object literals if they have any methods
            canInline = false

            fields.append(header + "\n")
            // We must now emit pending expressions to prevent them from being inlined
            // into the method's body (which would not be semantically correct).
            writer.emitPendingExpressions()
            writer.pushTemporaryOutputBuffer(initialIndentionLevel: 0)
            writer.enterNewBlock()
        }

        mutating func endMethod(_ writer: inout JavaScriptWriter) {
            writer.leaveCurrentBlock()
            let body = writer.popTemporaryOutputBuffer()
            fields[fields.count - 1] += body + "}"
        }
    }
}
