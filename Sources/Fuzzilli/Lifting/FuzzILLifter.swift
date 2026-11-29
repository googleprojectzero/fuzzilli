// Copyright 2020 Google LLC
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

/// Lifter to convert FuzzIL into its human readable text format
public class FuzzILLifter: Lifter {

    public init() {}

    private func lift(_ v: Variable) -> String {
        return "v\(v.number)"
    }

    private func lift(_ instr: Instruction, with w: inout ScriptWriter) {
        func input(_ n: Int) -> String {
            return lift(instr.input(n))
        }

        func output() -> String {
            return lift(instr.output)
        }

        func innerOutput() -> String {
            return lift(instr.innerOutput)
        }

        func liftDefaultParameters(_ parameters: Parameters, _ defaultValues: ArraySlice<Variable>)
            -> String
        {
            guard !defaultValues.isEmpty else { return "" }
            let defaults = zip(parameters.defaultParameterIndices, defaultValues).map {
                "\($0): \(lift($1))"
            }.joined(separator: ", ")
            return " [\(defaults)]"
        }

        func formatFlags(
            guarded: Bool = false, receiverOptional: Bool = false, callOptional: Bool = false
        ) -> String {
            var flags: [String] = []
            if guarded { flags.append("guarded") }
            if receiverOptional { flags.append("receiverOptional") }
            if callOptional { flags.append("callOptional") }
            return flags.isEmpty ? "" : " (\(flags.joined(separator: ", ")))"
        }

        func liftParametersWithThis(_ parameters: Parameters, as variables: [String]) -> String {
            guard !variables.isEmpty else { return "" }
            let thisVar = variables[0]
            let params = liftParameters(parameters, as: Array(variables.dropFirst()))
            return params.isEmpty ? thisVar : "\(thisVar), \(params)"
        }

        func liftParameters(_ parameters: Parameters, as variables: [String]) -> String {
            let iter = Ref(variables.makeIterator())
            let paramList = (0..<parameters.count).map { i -> String in
                let p: String
                if let dp = parameters.destructuringParameters[i] {
                    p = liftParameterDestructuringPattern(dp, iterator: iter)
                } else {
                    p = iter.val.next()!
                }

                if parameters.hasRestParameter && i == parameters.count - 1 {
                    return "...\(p)"
                } else {
                    return p
                }
            }
            assert(
                iter.val.next() == nil,
                "Mismatch between mapped inner outputs and destructuring pattern bindings")
            return paramList.joined(separator: ", ")
        }

        switch instr.op.opcode {
        case .loadInteger(let op):
            if let customName = op.customName {
                w.emit("\(output()) <- LoadInteger '\(op.value)' [\(customName)]")
            } else {
                w.emit("\(output()) <- LoadInteger '\(op.value)'")
            }

        case .loadBigInt(let op):
            w.emit("\(output()) <- LoadBigInt '\(op.value)'")

        case .loadFloat(let op):
            w.emit("\(output()) <- LoadFloat '\(op.value)'")

        case .loadString(let op):
            if let customName = op.customName {
                w.emit("\(output()) <- LoadString '\(op.value)' [\(customName)]")
            } else {
                w.emit("\(output()) <- LoadString '\(op.value)'")
            }

        case .loadRegExp(let op):
            w.emit("\(output()) <- LoadRegExp '\(op.pattern)' '\(op.flags.asString())'")

        case .loadBoolean(let op):
            w.emit("\(output()) <- LoadBoolean '\(op.value)'")

        case .loadUndefined:
            w.emit("\(output()) <- LoadUndefined")

        case .loadNull:
            w.emit("\(output()) <- LoadNull")

        case .loadThis:
            w.emit("\(output()) <- LoadThis")

        case .loadArguments:
            w.emit("\(output()) <- LoadArguments")

        case .createNamedVariable(let op):
            if op.hasInitialValue {
                w.emit(
                    "\(output()) <- CreateNamedVariable '\(op.variableName)', '\(op.declarationMode)', \(input(0))"
                )
            } else {
                w.emit(
                    "\(output()) <- CreateNamedVariable '\(op.variableName)', '\(op.declarationMode)'"
                )
            }

        case .createNamedDisposableVariable(let op):
            w.emit("\(output()) <- CreateNamedDisposableVariable '\(op.variableName)', \(input(0))")

        case .createNamedAsyncDisposableVariable(let op):
            w.emit(
                "\(output()) <- CreateNamedAsyncDisposableVariable '\(op.variableName)', \(input(0))"
            )

        case .loadDisposableVariable:
            w.emit("\(output()) <- LoadDisposableVariable \(input(0))")

        case .loadAsyncDisposableVariable:
            w.emit("\(output()) <- LoadAsyncDisposableVariable \(input(0))")

        case .beginObjectLiteral:
            w.emit("BeginObjectLiteral")
            w.increaseIndentionLevel()

        case .objectLiteralAddProperty(let op):
            w.emit("ObjectLiteralAddProperty `\(op.propertyName)`, \(input(0))")

        case .objectLiteralAddElement(let op):
            w.emit("ObjectLiteralAddElement `\(op.index)`, \(input(0))")

        case .objectLiteralAddComputedProperty:
            w.emit("ObjectLiteralAddComputedProperty \(input(0)), \(input(1))")

        case .objectLiteralSetPrototype:
            w.emit("ObjectLiteralSetPrototype \(input(0))")

        case .beginObjectLiteralMethod(let op):
            let params = liftParametersWithThis(op.parameters, as: instr.innerOutputs.map(lift))
            let inputs = liftDefaultParameters(op.parameters, instr.inputs)
            let generator = op.isGenerator ? "generator " : ""
            let async = op.isAsync ? "async " : ""
            w.emit(
                "BeginObjectLiteralMethod \(async)\(generator)`\(op.methodName)`\(inputs) -> \(params)"
            )
            w.increaseIndentionLevel()

        case .endObjectLiteralMethod:
            w.decreaseIndentionLevel()
            w.emit("EndObjectLiteralMethod")

        case .beginObjectLiteralComputedMethod(let op):
            let params = liftParametersWithThis(op.parameters, as: instr.innerOutputs.map(lift))
            let inputs = liftDefaultParameters(op.parameters, instr.inputs.dropFirst())
            let generator = op.isGenerator ? "generator " : ""
            let async = op.isAsync ? "async " : ""
            w.emit(
                "BeginObjectLiteralComputedMethod \(async)\(generator)\(input(0))\(inputs) -> \(params)"
            )
            w.increaseIndentionLevel()

        case .endObjectLiteralComputedMethod:
            w.decreaseIndentionLevel()
            w.emit("EndObjectLiteralComputedMethod")

        case .beginObjectLiteralGetter(let op):
            let params = instr.innerOutputs.map(lift).joined(separator: ", ")
            w.emit("BeginObjectLiteralGetter `\(op.propertyName)` -> \(params)")
            w.increaseIndentionLevel()

        case .endObjectLiteralGetter:
            w.decreaseIndentionLevel()
            w.emit("EndObjectLiteralGetter")

        case .beginObjectLiteralComputedGetter:
            let params = instr.innerOutputs.map(lift).joined(separator: ", ")
            w.emit("BeginObjectLiteralComputedGetter \(input(0)) -> \(params)")
            w.increaseIndentionLevel()

        case .endObjectLiteralComputedGetter:
            w.decreaseIndentionLevel()
            w.emit("EndObjectLiteralComputedGetter")

        case .beginObjectLiteralSetter(let op):
            let params = instr.innerOutputs.map(lift).joined(separator: ", ")
            w.emit("BeginObjectLiteralSetter `\(op.propertyName)` -> \(params)")
            w.increaseIndentionLevel()

        case .endObjectLiteralSetter:
            w.decreaseIndentionLevel()
            w.emit("EndObjectLiteralSetter")

        case .beginObjectLiteralComputedSetter:
            let params = instr.innerOutputs.map(lift).joined(separator: ", ")
            w.emit("BeginObjectLiteralComputedSetter \(input(0)) -> \(params)")
            w.increaseIndentionLevel()

        case .endObjectLiteralComputedSetter:
            w.decreaseIndentionLevel()
            w.emit("EndObjectLiteralComputedSetter")

        case .objectLiteralCopyProperties:
            w.emit("ObjectLiteralCopyProperties \(input(0))")

        case .endObjectLiteral:
            w.decreaseIndentionLevel()
            w.emit("\(output()) <- EndObjectLiteral")

        case .beginClassDefinition(let op):
            let type = op.isExpression ? "exp" : "decl"
            var line = "\(output()) <- BeginClassDefinition (\(type))"
            if op.hasSuperclass {
                line += " \(input(0))"
            }
            w.emit(line)
            w.increaseIndentionLevel()

        case .beginClassConstructor(let op):
            let params = liftParametersWithThis(op.parameters, as: instr.innerOutputs.map(lift))
            let inputs = liftDefaultParameters(op.parameters, instr.inputs)
            w.emit("BeginClassConstructor\(inputs) -> \(params)")
            w.increaseIndentionLevel()

        case .endClassConstructor:
            w.decreaseIndentionLevel()
            w.emit("EndClassConstructor")

        case .classAddProperty(let op):
            let maybeStatic = op.isStatic ? "static " : ""
            if op.hasValue {
                w.emit("ClassAddProperty '\(maybeStatic)\(op.propertyName)' \(input(0))")
            } else {
                w.emit("ClassAddProperty '\(maybeStatic)\(op.propertyName)'")
            }

        case .classAddElement(let op):
            let maybeStatic = op.isStatic ? "static " : ""
            if op.hasValue {
                w.emit("ClassAddElement '\(maybeStatic)\(op.index)' \(input(0))")
            } else {
                w.emit("ClassAddElement '\(maybeStatic)\(op.index)'")
            }

        case .classAddComputedProperty(let op):
            let maybeStatic = op.isStatic ? "static " : ""
            if op.hasValue {
                w.emit("ClassAddComputedProperty \(maybeStatic)\(input(0)) \(input(1))")
            } else {
                w.emit("ClassAddComputedProperty \(maybeStatic)\(input(0))")
            }

        case .beginClassMethod(let op):
            let maybeStatic = op.isStatic ? "static " : ""
            let params = liftParametersWithThis(op.parameters, as: instr.innerOutputs.map(lift))
            let inputs = liftDefaultParameters(op.parameters, instr.inputs)
            let generator = op.isGenerator ? "generator " : ""
            let async = op.isAsync ? "async " : ""
            w.emit(
                "BeginClassMethod \(async)\(generator)'\(maybeStatic)\(op.methodName)'\(inputs) -> \(params)"
            )
            w.increaseIndentionLevel()

        case .endClassMethod:
            w.decreaseIndentionLevel()
            w.emit("EndClassMethod")

        case .beginClassComputedMethod(let op):
            let maybeStatic = op.isStatic ? "static " : ""
            let params = liftParametersWithThis(op.parameters, as: instr.innerOutputs.map(lift))
            let inputs = liftDefaultParameters(op.parameters, instr.inputs.dropFirst())
            let generator = op.isGenerator ? "generator " : ""
            let async = op.isAsync ? "async " : ""
            w.emit(
                "BeginClassComputedMethod \(async)\(generator)\(maybeStatic)\(input(0))\(inputs) -> \(params)"
            )
            w.increaseIndentionLevel()

        case .endClassComputedMethod:
            w.decreaseIndentionLevel()
            w.emit("EndClassComputedMethod")

        case .beginClassGetter(let op):
            let maybeStatic = op.isStatic ? "static " : ""
            let params = instr.innerOutputs.map(lift).joined(separator: ", ")
            w.emit("BeginClassGetter '\(maybeStatic)\(op.propertyName)' -> \(params)")
            w.increaseIndentionLevel()

        case .endClassGetter:
            w.decreaseIndentionLevel()
            w.emit("EndClassGetter")

        case .beginClassSetter(let op):
            let maybeStatic = op.isStatic ? "static " : ""
            let params = instr.innerOutputs.map(lift).joined(separator: ", ")
            w.emit("BeginClassSetter '\(maybeStatic)\(op.propertyName)' -> \(params)")
            w.increaseIndentionLevel()

        case .endClassSetter:
            w.decreaseIndentionLevel()
            w.emit("EndClassSetter")

        case .beginClassStaticInitializer:
            w.emit("BeginClassStaticInitializer -> \(innerOutput())")
            w.increaseIndentionLevel()

        case .endClassStaticInitializer:
            w.decreaseIndentionLevel()
            w.emit("EndClassStaticInitializer")

        case .beginClassComputedPropertyKey(let op):
            let maybeStatic = op.isStatic ? " static" : ""
            let maybeValue = op.hasValue ? " \(input(0))" : ""
            w.emit("BeginClassComputedPropertyKey\(maybeStatic)\(maybeValue)")
            w.increaseIndentionLevel()

        case .endClassComputedPropertyKey:
            w.decreaseIndentionLevel()
            w.emit("EndClassComputedPropertyKey \(input(0))")

        case .beginClassComputedGetter(let op):
            let maybeStatic = op.isStatic ? "static " : ""
            let params = instr.innerOutputs.map(lift).joined(separator: ", ")
            w.emit("BeginClassComputedGetter \(maybeStatic)\(input(0)) -> \(params)")
            w.increaseIndentionLevel()

        case .endClassComputedGetter:
            w.decreaseIndentionLevel()
            w.emit("EndClassComputedGetter")

        case .beginClassComputedSetter(let op):
            let maybeStatic = op.isStatic ? "static " : ""
            let params = instr.innerOutputs.map(lift).joined(separator: ", ")
            w.emit("BeginClassComputedSetter \(maybeStatic)\(input(0)) -> \(params)")
            w.increaseIndentionLevel()

        case .endClassComputedSetter:
            w.decreaseIndentionLevel()
            w.emit("EndClassComputedSetter")

        case .classAddPrivateProperty(let op):
            let maybeStatic = op.isStatic ? "static " : ""
            if op.hasValue {
                w.emit("ClassAddPrivateProperty '\(maybeStatic)\(op.propertyName)' \(input(0))")
            } else {
                w.emit("ClassAddPrivateProperty '\(maybeStatic)\(op.propertyName)'")
            }

        case .beginClassPrivateMethod(let op):
            let maybeStatic = op.isStatic ? "static " : ""
            let params = liftParametersWithThis(op.parameters, as: instr.innerOutputs.map(lift))
            let inputs = liftDefaultParameters(op.parameters, instr.inputs)
            let generator = op.isGenerator ? "generator " : ""
            let async = op.isAsync ? "async " : ""
            w.emit(
                "BeginClassPrivateMethod \(async)\(generator)'\(maybeStatic)\(op.methodName)'\(inputs) -> \(params)"
            )
            w.increaseIndentionLevel()

        case .endClassPrivateMethod:
            w.decreaseIndentionLevel()
            w.emit("EndClassPrivateMethod")

        case .beginClassPrivateGetter(let op):
            let maybeStatic = op.isStatic ? "static " : ""
            let params = liftParametersWithThis(
                Parameters(count: 0), as: instr.innerOutputs.map(lift))
            w.emit("BeginClassPrivateGetter '\(maybeStatic)\(op.propertyName)' -> \(params)")
            w.increaseIndentionLevel()

        case .endClassPrivateGetter:
            w.decreaseIndentionLevel()
            w.emit("EndClassPrivateGetter")

        case .beginClassPrivateSetter(let op):
            let maybeStatic = op.isStatic ? "static " : ""
            let params = liftParametersWithThis(
                Parameters(count: 1), as: instr.innerOutputs.map(lift))
            w.emit("BeginClassPrivateSetter '\(maybeStatic)\(op.propertyName)' -> \(params)")
            w.increaseIndentionLevel()

        case .endClassPrivateSetter:
            w.decreaseIndentionLevel()
            w.emit("EndClassPrivateSetter")
        case .endClassDefinition:
            w.decreaseIndentionLevel()
            w.emit("EndClassDefinition")

        case .createArray:
            let elems = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("\(output()) <- CreateArray [\(elems)]")

        case .createIntArray(let op):
            w.emit("\(instr.output) <- CreateIntArray \(op.values)")

        case .createFloatArray(let op):
            w.emit("\(instr.output) <- CreateFloatArray \(op.values)")

        case .createArrayWithSpread(let op):
            var elems = [String]()
            for (i, v) in instr.inputs.enumerated() {
                if op.spreads[i] {
                    elems.append("...\(lift(v))")
                } else {
                    elems.append(lift(v))
                }
            }
            w.emit("\(output()) <- CreateArrayWithSpread [\(elems.joined(separator: ", "))]")

        case .createTemplateString(let op):
            let parts = op.parts.map({ "'\($0)'" }).joined(separator: ", ")
            let values = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("\(output()) <- CreateTemplateString [\(parts)], [\(values)]")

        case .getProperty(let op):
            let flagsStr = op.isReceiverOptional ? " (isReceiverOptional)" : ""
            w.emit("\(output()) <- GetProperty\(flagsStr) \(input(0)), '\(op.propertyName)'")

        case .setProperty(let op):
            let opcode = op.isGuarded ? "SetProperty (guarded)" : "SetProperty"
            w.emit("\(opcode) \(input(0)), '\(op.propertyName)', \(input(1))")

        case .updateProperty(let op):
            let opcode = op.isGuarded ? "UpdateProperty (guarded)" : "UpdateProperty"
            w.emit("\(opcode) \(input(0)), '\(op.propertyName)', '\(op.op.token)', \(input(1))")

        case .deleteProperty(let op):
            let flagsStr = op.isReceiverOptional ? " (isReceiverOptional)" : ""
            w.emit("\(output()) <- DeleteProperty\(flagsStr) \(input(0)), '\(op.propertyName)'")

        case .configureProperty(let op):
            w.emit(
                "ConfigureProperty \(input(0)), '\(op.propertyName)', '\(op.flags)', '\(op.type)' [\(instr.inputs.suffix(from: 1).map(lift))]"
            )

        case .getElement(let op):
            let flagsStr = op.isReceiverOptional ? " (isReceiverOptional)" : ""
            w.emit("\(output()) <- GetElement\(flagsStr) \(input(0)), '\(op.index)'")

        case .setElement(let op):
            let opcode = op.isGuarded ? "SetElement (guarded)" : "SetElement"
            w.emit("\(opcode) \(input(0)), '\(op.index)', \(input(1))")

        case .updateElement(let op):
            let opcode = op.isGuarded ? "UpdateElement (guarded)" : "UpdateElement"
            w.emit("\(opcode) \(input(0)), '\(op.index)', '\(op.op.token)', \(input(1))")

        case .deleteElement(let op):
            let flagsStr = op.isReceiverOptional ? " (isReceiverOptional)" : ""
            w.emit("\(output()) <- DeleteElement\(flagsStr) \(input(0)), '\(op.index)'")

        case .configureElement(let op):
            w.emit(
                "ConfigureElement \(input(0)), '\(op.index)', '\(op.flags)', '\(op.type)' [\(instr.inputs.suffix(from: 1).map(lift))]"
            )

        case .getComputedProperty(let op):
            let flagsStr = op.isReceiverOptional ? " (isReceiverOptional)" : ""
            w.emit("\(output()) <- GetComputedProperty\(flagsStr) \(input(0)), \(input(1))")

        case .setComputedProperty(let op):
            let opcode = op.isGuarded ? "SetComputedProperty (guarded)" : "SetComputedProperty"
            w.emit("\(opcode) \(input(0)), \(input(1)), \(input(2))")

        case .updateComputedProperty(let op):
            let opcode =
                op.isGuarded ? "UpdateComputedProperty (guarded)" : "UpdateComputedProperty"
            w.emit("\(opcode) \(input(0)), \(input(1)), '\(op.op.token)', \(input(2))")

        case .deleteComputedProperty(let op):
            let flagsStr = op.isReceiverOptional ? " (isReceiverOptional)" : ""
            w.emit("\(output()) <- DeleteComputedProperty\(flagsStr) \(input(0)), \(input(1))")

        case .configureComputedProperty(let op):
            w.emit(
                "ConfigureComputedProperty \(input(0)), \(input(1)), '\(op.flags)', '\(op.type)' [\(instr.inputs.suffix(from: 2).map(lift))]"
            )

        case .typeOf:
            w.emit("\(output()) <- TypeOf \(input(0))")

        case .void:
            w.emit("\(output()) <- Void_ \(input(0))")

        case .testInstanceOf:
            w.emit("\(output()) <- TestInstanceOf \(input(0)), \(input(1))")

        case .testIn:
            w.emit("\(output()) <- TestIn \(input(0)), \(input(1))")

        case .beginPlainFunction(let op as BeginAnyFunction),
            .beginWorkerFunction(let op as BeginAnyFunction),
            .beginArrowFunction(let op as BeginAnyFunction),
            .beginGeneratorFunction(let op as BeginAnyFunction),
            .beginAsyncFunction(let op as BeginAnyFunction),
            .beginAsyncArrowFunction(let op as BeginAnyFunction),
            .beginAsyncGeneratorFunction(let op as BeginAnyFunction):
            let params = liftParameters(op.parameters, as: instr.innerOutputs.map(lift))
            let inputs = liftDefaultParameters(op.parameters, instr.inputs)
            w.emit("\(output()) <- \(op.name)\(inputs) -> \(params)")
            w.increaseIndentionLevel()

        case .endPlainFunction(let op as EndAnyFunction),
            .endWorkerFunction(let op as EndAnyFunction),
            .endArrowFunction(let op as EndAnyFunction),
            .endGeneratorFunction(let op as EndAnyFunction),
            .endAsyncFunction(let op as EndAnyFunction),
            .endAsyncArrowFunction(let op as EndAnyFunction),
            .endAsyncGeneratorFunction(let op as EndAnyFunction):
            w.decreaseIndentionLevel()
            w.emit("\(op.name)")

        case .beginConstructor(let op):
            let params = liftParametersWithThis(op.parameters, as: instr.innerOutputs.map(lift))
            let inputs = liftDefaultParameters(op.parameters, instr.inputs)
            w.emit("\(output()) <- \(op.name)\(inputs) -> \(params)")
            w.increaseIndentionLevel()

        case .endConstructor(let op):
            w.decreaseIndentionLevel()
            w.emit("\(op.name)")

        case .directive(let op):
            w.emit("Directive '\(op.content)'")

        case .return(let op):
            if op.hasReturnValue {
                w.emit("Return \(input(0))")
            } else {
                w.emit("Return")
            }

        case .yield(let op):
            if op.hasArgument {
                w.emit("\(output()) <- Yield \(input(0))")
            } else {
                w.emit("\(output()) <- Yield")
            }

        case .yieldEach:
            w.emit("YieldEach \(input(0))")

        case .await:
            w.emit("\(output()) <- Await \(input(0))")

        case .callFunction(let op):
            let flagsStr = formatFlags(guarded: op.isGuarded, callOptional: op.isCallOptional)
            w.emit(
                "\(output()) <- CallFunction\(flagsStr) \(input(0)), [\(liftCallArguments(instr.variadicInputs))]"
            )

        case .callFunctionWithSpread(let op):
            let flagsStr = formatFlags(guarded: op.isGuarded, callOptional: op.isCallOptional)
            w.emit(
                "\(output()) <- CallFunctionWithSpread\(flagsStr) \(input(0)), [\(liftCallArguments(instr.variadicInputs, spreading: op.spreads))]"
            )

        case .construct(let op):
            let flagsStr = formatFlags(guarded: op.isGuarded)
            w.emit(
                "\(output()) <- Construct\(flagsStr) \(input(0)), [\(liftCallArguments(instr.variadicInputs))]"
            )

        case .constructWithSpread(let op):
            let flagsStr = formatFlags(guarded: op.isGuarded)
            w.emit(
                "\(output()) <- ConstructWithSpread\(flagsStr) \(input(0)), [\(liftCallArguments(instr.variadicInputs, spreading: op.spreads))]"
            )

        case .callMethod(let op):
            let flagsStr = formatFlags(
                guarded: op.isGuarded, receiverOptional: op.isReceiverOptional,
                callOptional: op.isCallOptional)
            w.emit(
                "\(output()) <- CallMethod\(flagsStr) \(input(0)), '\(op.methodName)', [\(liftCallArguments(instr.variadicInputs))]"
            )

        case .callMethodWithSpread(let op):
            let flagsStr = formatFlags(
                guarded: op.isGuarded, receiverOptional: op.isReceiverOptional,
                callOptional: op.isCallOptional)
            w.emit(
                "\(output()) <- CallMethodWithSpread\(flagsStr) \(input(0)), '\(op.methodName)', [\(liftCallArguments(instr.variadicInputs, spreading: op.spreads))]"
            )

        case .callComputedMethod(let op):
            let flagsStr = formatFlags(
                guarded: op.isGuarded, receiverOptional: op.isReceiverOptional,
                callOptional: op.isCallOptional)
            w.emit(
                "\(output()) <- CallComputedMethod\(flagsStr) \(input(0)), \(input(1)), [\(liftCallArguments(instr.variadicInputs))]"
            )

        case .callComputedMethodWithSpread(let op):
            let flagsStr = formatFlags(
                guarded: op.isGuarded, receiverOptional: op.isReceiverOptional,
                callOptional: op.isCallOptional)
            w.emit(
                "\(output()) <- CallComputedMethodWithSpread\(flagsStr) \(input(0)), \(input(1)), [\(liftCallArguments(instr.variadicInputs, spreading: op.spreads))]"
            )

        case .unaryOperation(let op):
            if op.op.isPostfix {
                w.emit("\(output()) <- UnaryOperation \(input(0)), '\(op.op.token)'")
            } else {
                w.emit("\(output()) <- UnaryOperation '\(op.op.token)', \(input(0))")
            }

        case .binaryOperation(let op):
            w.emit("\(output()) <- BinaryOperation \(input(0)), '\(op.op.token)', \(input(1))")

        case .ternaryOperation:
            w.emit("\(output()) <- TernaryOperation \(input(0)), \(input(1)), \(input(2))")

        case .reassign:
            w.emit("Reassign \(input(0)), \(input(1))")

        case .update(let op):
            w.emit("Update \(instr.input(0)), '\(op.op.token)', \(input(1))")

        case .dup:
            w.emit("\(output()) <- Dup \(input(0))")

        case .destruct(let op):
            let outputs = instr.outputs.map(lift)
            let inputIter = Ref(instr.inputs.dropFirst().makeIterator())
            let outputIter = Ref(outputs.makeIterator())
            w.emit(
                "\(liftDestructuringPattern(op.pattern, isReassign: false, inputIterator: inputIter, outputIterator: outputIter)) <- Destruct \(input(0))"
            )

        case .destructAndReassign(let op):
            let inputIter = Ref(instr.inputs.dropFirst().makeIterator())
            let outputs = [String]()
            let outputIter = Ref(outputs.makeIterator())
            w.emit(
                "\(liftDestructuringPattern(op.pattern, isReassign: true, inputIterator: inputIter, outputIterator: outputIter)) <- DestructAndReassign \(input(0))"
            )

        case .compare(let op):
            w.emit("\(output()) <- Compare \(input(0)), '\(op.op.token)', \(input(1))")

        case .eval(let op):
            let args = instr.inputs.map(lift).joined(separator: ", ")
            if op.hasOutput {
                w.emit("\(output()) <- Eval '\(op.code)', [\(args)]")
            } else {
                w.emit("Eval '\(op.code)', [\(args)]")
            }

        case .explore(let op):
            let arguments = instr.inputs.suffix(from: 1).map(lift).joined(separator: ", ")
            w.emit("Explore '\(op.id)', \(op.rngSeed), \(input(0)), [\(arguments)]")

        case .probe(let op):
            w.emit("Probe '\(op.id)', \(input(0))")

        case .fixup(let op):
            let out = op.hasOutput ? "\(output()) <- " : ""
            w.emit("\(out)Fixup '\(op.id)', '\(op.action)', '\(op.originalOperation)'")

        case .beginWith:
            w.emit("BeginWith \(input(0))")
            w.increaseIndentionLevel()

        case .endWith:
            w.decreaseIndentionLevel()
            w.emit("EndWith")

        case .nop:
            if instr.hasOutputs {
                let outputs = instr.outputs.map(lift).joined(separator: ", ")
                w.emit("\(outputs) <- Nop")
            } else {
                w.emit("Nop")
            }

        case .beginIf(let op):
            let mode = op.inverted ? "(inverted) " : ""
            w.emit("BeginIf \(mode)\(input(0)) -> \(innerOutput())")
            w.increaseIndentionLevel()

        case .beginElse:
            w.decreaseIndentionLevel()
            w.emit("BeginElse -> \(innerOutput())")
            w.increaseIndentionLevel()

        case .endIf:
            w.decreaseIndentionLevel()
            w.emit("EndIf")

        case .beginSwitch:
            w.emit("BeginSwitch \(input(0)) -> \(innerOutput())")
            w.increaseIndentionLevel()

        case .beginSwitchCase:
            w.emit("BeginSwitchCase \(input(0))")
            w.increaseIndentionLevel()

        case .beginSwitchDefaultCase:
            w.emit("BeginSwitchDefaultCase")
            w.increaseIndentionLevel()

        case .endSwitchCase(let op):
            w.decreaseIndentionLevel()
            w.emit("EndSwitchCase \(op.fallsThrough ? "fallsThrough" : "")")

        case .endSwitch:
            w.decreaseIndentionLevel()
            w.emit("EndSwitch")

        case .callSuperConstructor:
            w.emit("CallSuperConstructor [\(liftCallArguments(instr.variadicInputs))]")

        case .callSuperMethod(let op):
            let flagsStr = formatFlags(guarded: op.isGuarded, callOptional: op.isCallOptional)
            w.emit(
                "\(output()) <- CallSuperMethod\(flagsStr) '\(op.methodName)', [\(liftCallArguments(instr.variadicInputs))]"
            )

        case .getPrivateProperty(let op):
            let flagsStr = formatFlags(
                guarded: op.isGuarded, receiverOptional: op.isReceiverOptional)
            w.emit("\(output()) <- GetPrivateProperty\(flagsStr) \(input(0)), '\(op.propertyName)'")

        case .setPrivateProperty(let op):
            let opcode = op.isGuarded ? "SetPrivateProperty (guarded)" : "SetPrivateProperty"
            w.emit("\(opcode) \(input(0)), '\(op.propertyName)', \(input(1))")

        case .updatePrivateProperty(let op):
            let opcode =
                op.isGuarded ? "UpdatePrivateProperty (guarded)" : "UpdatePrivateProperty"
            w.emit(
                "\(opcode) \(input(0)), '\(op.propertyName)', '\(op.op.token)', \(input(1))"
            )

        case .callPrivateMethod(let op):
            let flagsStr = formatFlags(
                guarded: op.isGuarded, receiverOptional: op.isReceiverOptional,
                callOptional: op.isCallOptional)
            w.emit(
                "\(output()) <- CallPrivateMethod\(flagsStr) \(input(0)), '\(op.methodName)', [\(liftCallArguments(instr.variadicInputs))]"
            )

        case .callPrivateMethodWithSpread(let op):
            let flagsStr = formatFlags(
                guarded: op.isGuarded, receiverOptional: op.isReceiverOptional,
                callOptional: op.isCallOptional)
            w.emit(
                "\(output()) <- CallPrivateMethodWithSpread\(flagsStr) \(input(0)), '\(op.methodName)', [\(liftCallArguments(instr.variadicInputs, spreading: op.spreads))]"
            )

        case .getSuperProperty(let op):
            w.emit("\(output()) <- GetSuperProperty '\(op.propertyName)'")

        case .setSuperProperty(let op):
            w.emit("SetSuperProperty '\(op.propertyName)', \(input(0))")

        case .getComputedSuperProperty(_):
            w.emit("\(output()) <- GetComputedSuperProperty \(input(0))")

        case .setComputedSuperProperty(_):
            w.emit("SetComputedSuperProperty \(input(0)), \(input(1))")

        case .updateSuperProperty(let op):
            w.emit("UpdateSuperProperty '\(op.propertyName)', '\(op.op.token)', \(input(0))")

        case .beginWhileLoopHeader:
            w.emit("BeginWhileLoopHeader")
            w.increaseIndentionLevel()

        case .beginWhileLoopBody:
            w.decreaseIndentionLevel()
            w.emit("BeginWhileLoopBody \(input(0)) -> \(lift(instr.innerOutputs.last!))")
            w.increaseIndentionLevel()

        case .endWhileLoop:
            w.decreaseIndentionLevel()
            w.emit("EndWhileLoop")

        case .beginDoWhileLoopBody:
            w.emit("BeginDoWhileLoopBody -> \(lift(instr.innerOutputs.last!))")
            w.increaseIndentionLevel()

        case .beginDoWhileLoopHeader:
            w.decreaseIndentionLevel()
            w.emit("BeginDoWhileLoopHeader")
            w.increaseIndentionLevel()

        case .endDoWhileLoop:
            w.decreaseIndentionLevel()
            w.emit("EndDoWhileLoop \(input(0))")

        case .beginForLoopInitializer:
            w.emit("BeginForLoopInitializer")
            w.increaseIndentionLevel()

        case .beginForLoopCondition(let op):
            w.decreaseIndentionLevel()
            if op.numLoopVariables > 0 {
                let loopVariables = instr.innerOutputs.map(lift).joined(separator: ", ")
                w.emit("BeginForLoopCondition -> \(loopVariables)")
            } else {
                w.emit("BeginForLoopCondition")
            }
            w.increaseIndentionLevel()

        case .beginForLoopAfterthought(let op):
            w.decreaseIndentionLevel()
            if op.numLoopVariables > 0 {
                let loopVariables = instr.innerOutputs.map(lift).joined(separator: ", ")
                w.emit("BeginForLoopAfterthought \(input(0)) -> \(loopVariables)")
            } else {
                w.emit("BeginForLoopAfterthought \(input(0))")
            }
            w.increaseIndentionLevel()

        case .beginForLoopBody(_):
            w.decreaseIndentionLevel()
            let loopVariablesAndLabel = instr.innerOutputs.map(lift).joined(separator: ", ")
            w.emit("BeginForLoopBody -> \(loopVariablesAndLabel)")
            w.increaseIndentionLevel()

        case .beginForLoop(let op):
            let label = lift(instr.innerOutputs.last!)
            var line = "BeginForLoop type='\(op.type)' async='\(op.isAsync)'"
            if op.usingType != .none {
                line += " usingType='\(op.usingType)'"
            }

            switch op.header {
            case .simple:
                let allOutputs = instr.innerOutputs.map(lift).joined(separator: ", ")
                w.emit("\(line) \(input(0)) -> \(allOutputs)")
            case .destruct(let pattern):
                let outputs = instr.innerOutputs.dropLast().map(lift)
                let inputIter = Ref(instr.inputs.dropFirst().makeIterator())
                let outputIter = Ref(outputs.makeIterator())
                let patStr = liftDestructuringPattern(
                    pattern, isReassign: false,
                    inputIterator: inputIter, outputIterator: outputIter)
                w.emit("\(line) \(input(0)) -> \(patStr), \(label)")
            }
            w.increaseIndentionLevel()

        case .endForLoop:
            w.decreaseIndentionLevel()
            w.emit("EndForLoop")

        case .beginRepeatLoop(let op):
            let outputs = instr.innerOutputs.map(lift).joined(separator: ", ")
            assert(!outputs.isEmpty)
            w.emit("BeginRepeatLoop '\(op.iterations)' -> \(outputs)")
            w.increaseIndentionLevel()

        case .endRepeatLoop:
            w.decreaseIndentionLevel()
            w.emit("EndRepeatLoop")

        case .loopBreak,
            .switchBreak:
            if instr.hasInputs {
                w.emit("Break \(input(0))")
            } else {
                w.emit("Break")
            }

        case .blockBreak:
            w.emit("BlockBreak \(input(0))")

        case .loopContinue:
            if instr.hasInputs {
                w.emit("Continue \(input(0))")
            } else {
                w.emit("Continue")
            }

        case .beginTry:
            w.emit("BeginTry")
            w.increaseIndentionLevel()

        case .beginCatch:
            w.decreaseIndentionLevel()
            w.emit("BeginCatch -> \(innerOutput())")
            w.increaseIndentionLevel()

        case .beginFinally:
            w.decreaseIndentionLevel()
            w.emit("BeginFinally")
            w.increaseIndentionLevel()

        case .endTryCatchFinally:
            w.decreaseIndentionLevel()
            w.emit("EndTryCatch")

        case .throwException:
            w.emit("ThrowException \(input(0))")

        case .beginCodeString:
            w.emit("\(output()) <- BeginCodeString")
            w.increaseIndentionLevel()

        case .endCodeString:
            w.decreaseIndentionLevel()
            w.emit("EndCodeString")

        case .beginRealmCodeString:
            w.emit("\(output()) <- BeginRealmCodeString")
            w.increaseIndentionLevel()

        case .endRealmCodeString:
            w.decreaseIndentionLevel()
            w.emit("EndRealmCodeString")

        case .beginBlockStatement:
            w.emit("BeginBlockStatement  -> \(innerOutput())")
            w.increaseIndentionLevel()

        case .endBlockStatement:
            w.decreaseIndentionLevel()
            w.emit("EndBlockStatement")

        case .beginBundleScript:
            w.emit("BeginBundleScript")
            w.increaseIndentionLevel()

        case .endBundleScript:
            w.decreaseIndentionLevel()
            w.emit("EndBundleScript")

        case .beginBundleModule(let op):
            w.emit("BeginBundleModule '\(op.moduleName)'")
            w.increaseIndentionLevel()

        case .endBundleModule(let op):
            w.decreaseIndentionLevel()
            w.emit("\(output()) <- EndBundleModule '\(op.moduleName)'")

        case .declarePendingBundleModule(let op):
            w.emit(
                "\(output()) <- DeclarePendingBundleModule '\(op.moduleName)' exports: \(op.exportNames)"
            )

        case .beginPendingBundleModule:
            w.emit("BeginPendingBundleModule \(input(0))")
            w.increaseIndentionLevel()

        case .endPendingBundleModule:
            w.decreaseIndentionLevel()
            w.emit("EndPendingBundleModule")

        case .beginBundleModuleEntryPoint:
            w.emit("BeginBundleModuleEntryPoint")
            w.increaseIndentionLevel()

        case .endBundleModuleEntryPoint:
            w.decreaseIndentionLevel()
            w.emit("EndBundleModuleEntryPoint")

        case .exportVariables(let op):
            assert(op.exportNames.count == instr.numInputs)
            let exportSpecs = op.exportNames.enumerated().map { (i, name) in
                "\(lift(instr.inputs[i])) as \(name)"
            }
            let specsStr = exportSpecs.joined(separator: ", ")
            w.emit("ExportVariables [\(specsStr)]")

        case .importVariables(let op):
            let outputs = instr.outputs.map(lift).joined(separator: ", ")
            let names = op.importNames.joined(separator: ", ")
            w.emit("\(outputs) <- ImportVariables \(input(0)), [\(names)]")

        case .importNamespace(let op):
            let deferKeyword = op.isDeferred ? "Deferred" : ""
            w.emit("\(output()) <- \(deferKeyword)ImportNamespace \(input(0))")

        case .dynamicImport(let op):
            let deferKeyword = op.isDeferred ? "Deferred" : ""
            w.emit("\(output()) <- \(deferKeyword)DynamicImport \(input(0))")

        case .loadNewTarget:
            w.emit("\(output()) <- LoadNewTarget")

        case .createMap:
            let elems = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("\(output()) <- CreateMap [\(elems)]")

        case .beginWasmModule:
            w.emit("BeginWasmModule")
            w.increaseIndentionLevel()

        case .endWasmModule(let op):
            w.decreaseIndentionLevel()
            if op.hasStartFunction {
                w.emit("\(output()) <- EndWasmModule \(input(0))")
            } else {
                w.emit("\(output()) <- EndWasmModule")
            }

        case .createWasmGlobal(let op):
            let isMutable = op.isMutable ? ", mutable" : ""
            let value = op.hasInitialValue ? input(0) : op.value.valueToString()
            w.emit(
                "\(output()) <- CreateWasmGlobal \(op.value.typeString()): \(value)\(isMutable)"
            )

        case .createWasmMemory(let op):
            let maxPagesStr = op.memType.limits.max != nil ? "\(op.memType.limits.max!)" : ""
            let isMem64Str = op.memType.isMemory64 ? " memory64" : ""
            let sharedStr = op.memType.isShared ? " shared" : ""
            w.emit(
                "\(output()) <- CreateWasmMemory [\(op.memType.limits.min),\(maxPagesStr)],\(isMem64Str)\(sharedStr)"
            )

        case .createWasmTable(let op):
            var maxSizeStr = ""
            if let maxSize = op.tableType.limits.max {
                maxSizeStr = "\(maxSize)"
            }
            let isTable64Str = op.tableType.isTable64 ? ", table64" : ""
            w.emit(
                "\(output()) <- CreateWasmTable \(op.tableType.elementType) [\(op.tableType.limits.min),\(maxSizeStr)\(isTable64Str)]"
            )

        case .createWasmJSTag(_):
            w.emit("\(output()) <- CreateWasmJSTag")

        case .createWasmTag(let op):
            w.emit("\(output()) <- CreateWasmTag \(op.parameterTypes)")

        case .wrapPromising(_):
            w.emit("\(output()) <- WrapPromising \(input(0))")

        case .wrapSuspending(_):
            w.emit("\(output()) <- WrapSuspending \(input(0))")

        case .bindMethod(let op):
            w.emit("\(output()) <- BindMethod \(input(0)), '\(op.methodName)'")

        case .bindFunction(_):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("\(output()) <- BindFunction \(inputs)")

        // Wasm Instructions

        case .beginWasmFunction(_):
            // TODO(cffsmith): do this properly?
            w.emit(
                "BeginWasmFunction \(input(0)) -> L:\(instr.innerOutput(0)) [\(liftCallArguments(instr.innerOutputs(1...)))]"
            )
            w.increaseIndentionLevel()

        case .endWasmFunction:
            w.decreaseIndentionLevel()
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("\(output()) <- EndWasmFunction \(inputs)")

        case .wasmDefineGlobal(let op):
            let isMutable = op.isMutable ? ", mutable" : ""
            if case .indexRef = op.wasmGlobal {
                w.emit("\(output()) <- WasmDefineGlobal (ref null \(input(0)))\(isMutable)")
            } else if case .indexExactRef = op.wasmGlobal {
                w.emit("\(output()) <- WasmDefineGlobal (ref null exact \(input(0)))\(isMutable)")
            } else {
                w.emit("\(output()) <- WasmDefineGlobal \(op.wasmGlobal)\(isMutable)")
            }

        case .wasmDefineTable(let op):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            let isTable64Str = op.isTable64 ? ", table64" : ""
            w.emit(
                "\(output()) <- WasmDefineTable \(op.elementType)\(isTable64Str), (\(op.limits.min), \(String(describing: op.limits.max))), [\(inputs)]"
            )

        case .wasmDefineElementSegment(let op):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("\(output()) <- WasmDefineElementSegment \(op.elementType), [\(inputs)]")

        case .wasmDropElementSegment:
            w.emit("WasmDropElementSegment \(input(0))")

        case .wasmTableInit:
            w.emit("WasmTableInit \(input(0)), \(input(1)), \(input(2)), \(input(3)), \(input(4))")

        case .wasmTableCopy:
            w.emit("WasmTableCopy \(input(0)), \(input(1)), \(input(2)), \(input(3)), \(input(4))")

        case .wasmTableFill:
            w.emit("WasmTableFill \(input(0)), \(input(1)), \(input(2)), \(input(3))")

        case .wasmDefineMemory(let op):
            assert(op.wasmMemory.isWasmMemoryType)
            let mem = op.wasmMemory.wasmMemoryType!
            let maxPagesStr = mem.limits.max != nil ? "\(mem.limits.max!)" : ""
            let isMem64Str = mem.isMemory64 ? " memory64" : ""
            let sharedStr = mem.isShared ? " shared" : ""
            w.emit(
                "\(output()) <- WasmDefineMemory [\(mem.limits.min),\(maxPagesStr)],\(isMem64Str)\(sharedStr)"
            )

        case .wasmDefineDataSegment(let op):
            w.emit("\(output()) <- WasmDefineDataSegment [\(op.segment.count) bytes]")

        case .wasmDefineTag(_):
            w.emit("\(output()) <- WasmDefineTag \(input(0))")

        case .wasmLoadGlobal(_):
            w.emit("\(output()) <- WasmLoadGlobal \(input(0))")

        case .wasmTableGet(let op):
            w.emit("\(output()) <- WasmTableGet \(op.elementType) \(input(0))[\(input(1))]")

        case .wasmTableSet(_):
            w.emit("WasmTabletSet \(input(0))[\(input(1))] <- \(input(2))")

        case .wasmTableSize(_):
            w.emit("\(output()) <- WasmTableSize \(input(0))")

        case .wasmTableGrow(_):
            w.emit("\(output()) <- WasmTableGrow \(input(0)), \(input(1)), \(input(2))")

        case .wasmMemoryLoad(let op):
            w.emit(
                "\(output()) <- WasmMemoryLoad '\(op.loadType)' \(input(0))[\(input(1)) + \(op.staticOffset)]"
            )

        case .wasmMemoryStore(let op):
            w.emit(
                "WasmMemoryStore '\(op.storeType)' \(input(0))[\(input(1)) + \(op.staticOffset)] <- \(input(2))"
            )

        case .wasmAtomicLoad(let op):
            w.emit(
                "\(output()) <- WasmAtomicLoad \(op.ordering) \(input(0))[\(input(1)) + \(op.offset)] [\(op.loadType)]"
            )

        case .wasmAtomicStore(let op):
            w.emit(
                "WasmAtomicStore \(op.ordering) \(input(0))[\(input(1)) + \(op.offset)] <- \(input(2)) [\(op.storeType)]"
            )

        case .wasmAtomicRMW(let op):
            w.emit(
                "\(output()) <- WasmAtomicRMW \(op.ordering) \(input(0))[\(input(1)) + \(op.offset)] \(op.op) \(input(2))"
            )

        case .wasmAtomicCmpxchg(let op):
            w.emit(
                "\(output()) <- WasmAtomicCmpxchg \(op.ordering) \(input(0))[\(input(1)) + \(op.offset)], \(input(2)), \(input(3)) [\(op.op)]"
            )

        case .wasmMemorySize(_):
            w.emit("\(output()) <- WasmMemorySize \(input(0))")

        case .wasmMemoryGrow(_):
            w.emit("\(output()) <- WasmMemoryGrow \(input(0)), \(input(1))")

        case .wasmMemoryFill(_):
            w.emit("WasmMemoryFill \(input(0)), \(input(1)), \(input(2)), \(input(3))")

        case .wasmMemoryCopy(_):
            w.emit("WasmMemoryCopy \(input(0)), \(input(1)), \(input(2)), \(input(3)), \(input(4))")

        case .wasmMemoryInit(_):
            w.emit("WasmMemoryInit \(input(0)), \(input(1)), \(input(2)), \(input(3)), \(input(4))")

        case .wasmDropDataSegment(_):
            w.emit("WasmDropDataSegment \(input(0))")

        case .wasmStoreGlobal(_):
            w.emit("WasmStoreGlobal \(input(0)) <- \(input(1))")

        case .consti64(let op):
            w.emit("\(output()) <- Consti64 '\(op.value)'")

        case .consti32(let op):
            w.emit("\(output()) <- Consti32 '\(op.value)'")

        case .constf32(let op):
            w.emit("\(output()) <- Constf32 '\(op.value)'")

        case .constf64(let op):
            w.emit("\(output()) <- Constf64 '\(op.value)'")

        case .wasmi64BinOp(let op):
            w.emit("\(output()) <- Wasmi64BinOp \(input(0)) \(op.binOpKind) \(input(1))")

        case .wasmi64WideBinOp(let op):
            let outputs = instr.outputs.map(lift).joined(separator: ", ")
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("\(outputs) <- Wasmi64WideBinOp \(op.binOpKind) [\(inputs)]")

        case .wasmi64WideMulOp(let op):
            let outputs = instr.outputs.map(lift).joined(separator: ", ")
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("\(outputs) <- Wasmi64WideMulOp \(op.mulOpKind) [\(inputs)]")

        case .wasmi32BinOp(let op):
            w.emit("\(output()) <- Wasmi32BinOp \(input(0)) \(op.binOpKind) \(input(1))")

        case .wasmf64BinOp(let op):
            w.emit("\(output()) <- Wasmf64BinOp \(input(0)) \(op.binOpKind) \(input(1))")

        case .wasmf32BinOp(let op):
            w.emit("\(output()) <- Wasmf32BinOp \(input(0)) \(op.binOpKind) \(input(1))")

        case .wasmi64CompareOp(let op):
            w.emit("\(output()) <- Wasmi64CompareOp \(input(0)) \(op.compareOpKind) \(input(1))")

        case .wasmi32CompareOp(let op):
            w.emit("\(output()) <- Wasmi32CompareOp \(input(0)) \(op.compareOpKind) \(input(1))")

        case .wasmf64CompareOp(let op):
            w.emit("\(output()) <- Wasmf64CompareOp \(input(0)) \(op.compareOpKind) \(input(1))")

        case .wasmf32CompareOp(let op):
            w.emit("\(output()) <- Wasmf32CompareOp \(input(0)) \(op.compareOpKind) \(input(1))")

        case .wasmi64EqualZero(_):
            w.emit("\(output()) <- Wasmi64EqualZero \(input(0))")

        case .wasmi32EqualZero(_):
            w.emit("\(output()) <- Wasmi32EqualZero \(input(0))")

        case .wasmi64UnOp(let op):
            w.emit("\(output()) <- Wasmi64UnOp \(op.unOpKind)(\(input(0)))")

        case .wasmi32UnOp(let op):
            w.emit("\(output()) <- Wasmi32UnOp \(op.unOpKind)(\(input(0)))")

        case .wasmf64UnOp(let op):
            w.emit("\(output()) <- Wasmf64UnOp \(op.unOpKind)(\(input(0)))")

        case .wasmf32UnOp(let op):
            w.emit("\(output()) <- Wasmf32UnOp \(op.unOpKind)(\(input(0)))")

        // Numerical Conversion Operations
        case .wasmWrapi64Toi32(_):
            w.emit("\(output()) <- WasmWrapi64Toi32 \(input(0))")
        case .wasmTruncatef32Toi32(let op):
            w.emit(
                "\(output()) <- WasmTruncatef32Toi32 \(input(0)) (\(op.isSigned ? "signed" : "unsigned"))"
            )
        case .wasmTruncatef64Toi32(let op):
            w.emit(
                "\(output()) <- WasmTruncatef64Toi32 \(input(0)) (\(op.isSigned ? "signed" : "unsigned"))"
            )
        case .wasmExtendi32Toi64(let op):
            w.emit(
                "\(output()) <- WasmExtendi32Toi64 \(input(0)) (\(op.isSigned ? "signed" : "unsigned"))"
            )
        case .wasmTruncatef32Toi64(let op):
            w.emit(
                "\(output()) <- WasmTruncatef32Toi64 \(input(0)) (\(op.isSigned ? "signed" : "unsigned"))"
            )
        case .wasmTruncatef64Toi64(let op):
            w.emit(
                "\(output()) <- WasmTruncatef64Toi64 \(input(0)) (\(op.isSigned ? "signed" : "unsigned"))"
            )
        case .wasmConverti32Tof32(let op):
            w.emit(
                "\(output()) <- WasmConverti32Tof32 \(input(0)) (\(op.isSigned ? "signed" : "unsigned"))"
            )
        case .wasmConverti64Tof32(let op):
            w.emit(
                "\(output()) <- WasmConverti64Tof32 \(input(0)) (\(op.isSigned ? "signed" : "unsigned"))"
            )
        case .wasmDemotef64Tof32(_):
            w.emit("\(output()) <- WasmDemotef64Tof32 \(input(0))")
        case .wasmConverti32Tof64(let op):
            w.emit(
                "\(output()) <- WasmConverti32Tof64 \(input(0)) (\(op.isSigned ? "signed" : "unsigned"))"
            )
        case .wasmConverti64Tof64(let op):
            w.emit(
                "\(output()) <- WasmConverti64Tof64 \(input(0)) (\(op.isSigned ? "signed" : "unsigned"))"
            )
        case .wasmPromotef32Tof64(_):
            w.emit("\(output()) <- WasmPromotef32Tof64 \(input(0))")
        case .wasmReinterpretf32Asi32(_):
            w.emit("\(output()) <- WasmReinterpretf32Asi32 \(input(0))")
        case .wasmReinterpretf64Asi64(_):
            w.emit("\(output()) <- WasmReinterpretf64Asi64 \(input(0))")
        case .wasmReinterpreti32Asf32(_):
            w.emit("\(output()) <- WasmReinterpreti32Asf32 \(input(0))")
        case .wasmReinterpreti64Asf64(_):
            w.emit("\(output()) <- WasmReinterpreti64Asf64 \(input(0))")
        case .wasmSignExtend8Intoi32(_):
            w.emit("\(output()) <- WasmSignExtend8Intoi32 \(input(0))")
        case .wasmSignExtend16Intoi32(_):
            w.emit("\(output()) <- WasmSignExtend16Intoi32 \(input(0))")
        case .wasmSignExtend8Intoi64(_):
            w.emit("\(output()) <- WasmSignExtend8Intoi64 \(input(0))")
        case .wasmSignExtend16Intoi64(_):
            w.emit("\(output()) <- WasmSignExtend16Intoi64 \(input(0))")
        case .wasmSignExtend32Intoi64(_):
            w.emit("\(output()) <- WasmSignExtend32Intoi64 \(input(0))")
        case .wasmTruncateSatf32Toi32(let op):
            w.emit(
                "\(output()) <- WasmTruncateSatf32Toi32 \(input(0)) (\(op.isSigned ? "signed" : "unsigned"))"
            )
        case .wasmTruncateSatf64Toi32(let op):
            w.emit(
                "\(output()) <- WasmTruncateSatf64Toi32 \(input(0)) (\(op.isSigned ? "signed" : "unsigned"))"
            )
        case .wasmTruncateSatf32Toi64(let op):
            w.emit(
                "\(output()) <- WasmTruncateSatf32Toi64 \(input(0)) (\(op.isSigned ? "signed" : "unsigned"))"
            )
        case .wasmTruncateSatf64Toi64(let op):
            w.emit(
                "\(output()) <- WasmTruncateSatf64Toi64 \(input(0)) (\(op.isSigned ? "signed" : "unsigned"))"
            )

        case .wasmReturn(let op):
            if op.numInputs > 0 {
                let inputs = instr.inputs.map(lift).joined(separator: ", ")
                w.emit("WasmReturn \(inputs)")
            } else {
                w.emit("WasmReturn")
            }

        case .wasmJsCall(let op):
            var arguments: [Variable] = []
            for i in 0..<op.parameterCount {
                arguments.append(instr.input(i + 2))
            }
            if op.outputCount == 0 {
                w.emit("WasmJsCall \(instr.input(1)) [\(liftCallArguments(arguments[...]))]")
            } else {
                w.emit(
                    "\(output()) <- WasmJsCall \(instr.input(1)) [\(liftCallArguments(arguments[...]))]"
                )
            }

        case .wasmCallIndirect(_):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            if instr.outputs.isEmpty {
                w.emit("WasmCallIndirect \(inputs)")
            } else {
                let outputs = instr.outputs.map(lift).joined(separator: ", ")
                w.emit("\(outputs) <- WasmCallIndirect \(inputs)")
            }

        case .wasmCallDirect(_):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            if instr.outputs.isEmpty {
                w.emit("WasmCallDirect \(inputs)")
            } else {
                let outputs = instr.outputs.map(lift).joined(separator: ", ")
                w.emit("\(outputs) <- WasmCallDirect \(inputs)")
            }

        case .wasmCallRef(_):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            if instr.outputs.isEmpty {
                w.emit("WasmCallRef \(inputs)")
            } else {
                let outputs = instr.outputs.map(lift).joined(separator: ", ")
                w.emit("\(outputs) <- WasmCallRef \(inputs)")
            }

        case .wasmReturnCallRef(_):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("WasmReturnCallRef \(inputs)")

        case .wasmReturnCallDirect(_):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("WasmReturnCallDirect \(inputs)")

        case .wasmReturnCallIndirect(_):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("WasmReturnCallIndirect \(inputs)")

        case .wasmBeginBlock(_):
            // TODO(cffsmith): Maybe lift labels as e.g. L7 or something like that?
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit(
                "WasmBeginBlock [\(inputs)] -> L:\(instr.innerOutput(0)) [\(liftCallArguments(instr.innerOutputs(1...)))]"
            )
            w.increaseIndentionLevel()

        case .wasmEndBlock(let op):
            w.decreaseIndentionLevel()
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            if op.numOutputs > 0 {
                let outputs = instr.outputs.map(lift).joined(separator: ", ")
                w.emit("\(outputs) <- WasmEndBlock \(inputs)")
            } else {
                w.emit("WasmEndBlock \(inputs)")
            }

        case .wasmBeginLoop(_):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit(
                "WasmBeginLoop [\(inputs)] -> L:\(instr.innerOutput(0)) [\(liftCallArguments(instr.innerOutputs(1...)))]"
            )
            w.increaseIndentionLevel()

        case .wasmEndLoop(let op):
            w.decreaseIndentionLevel()
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            if op.numOutputs > 0 {
                let outputs = instr.outputs.map(lift).joined(separator: ", ")
                w.emit("\(outputs) <- WasmEndLoop \(inputs)")
            } else {
                w.emit("WasmEndLoop \(inputs)")
            }

        case .wasmBeginTryTable(let op):
            let args = instr.inputs.map(lift)
            let blockArgs = args.prefix(1 + op.parameterCount).joined(separator: ", ")
            w.emit(
                "WasmBeginTryTable [\(blockArgs)] -> L:\(instr.innerOutput(0)) [\(liftCallArguments(instr.innerOutputs(1...)))]"
            )
            w.increaseIndentionLevel(by: 2)
            var inputIndex = 1 + op.parameterCount
            op.catches.forEach { kind in
                if kind == .Ref || kind == .NoRef {
                    w.emit("catching \(kind) \(args[inputIndex]) to \(args[inputIndex + 1])")
                    inputIndex += 2
                } else {
                    w.emit("catching \(kind) to \(args[inputIndex])")
                    inputIndex += 1
                }
            }
            w.decreaseIndentionLevel()

        case .wasmEndTryTable(let op):
            w.decreaseIndentionLevel()
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            if op.numOutputs > 0 {
                let outputs = instr.outputs.map(lift).joined(separator: ", ")
                w.emit("\(outputs) <- WasmEndTryTable \(inputs)")
            } else {
                w.emit("WasmEndTryTable \(inputs)")
            }

        case .wasmBeginTry(_):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit(
                "WasmBeginTry [\(inputs)] -> L:\(instr.innerOutput(0)) [\(liftCallArguments(instr.innerOutputs(1...)))]"
            )
            w.increaseIndentionLevel()

        case .wasmBeginCatchAll(_):
            assert(instr.numOutputs == 0)
            w.decreaseIndentionLevel()
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("WasmBeginCatchAll [\(inputs)] -> L:\(instr.innerOutput(0))")
            w.increaseIndentionLevel()

        case .wasmBeginCatch(_):
            assert(instr.numOutputs == 0)
            w.decreaseIndentionLevel()
            w.emit(
                "WasmBeginCatch \(input(0)) [\(instr.numInputs > 1 ? input(1) : "")] -> L:\(instr.innerOutput(0)) E:\(instr.innerOutput(1)) [\(liftCallArguments(instr.innerOutputs(2...)))]"
            )
            w.increaseIndentionLevel()

        case .wasmEndTry(let op):
            w.decreaseIndentionLevel()
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            if op.numOutputs > 0 {
                let outputs = instr.outputs.map(lift).joined(separator: ", ")
                w.emit("\(outputs) <- WasmEndTry [\(inputs)]")
            } else {
                w.emit("WasmEndTry [\(inputs)]")
            }

        case .wasmThrow(_):
            w.emit("WasmThrow \(instr.inputs.map(lift).joined(separator: ", "))")

        case .wasmThrowRef(_):
            w.emit("WasmThrowRef \(instr.input(0))")

        case .wasmRethrow(_):
            w.emit("WasmRethrow \(instr.input(0))")

        case .wasmBeginTryDelegate(_):
            w.emit(
                "WasmBeginTryDelegate -> L:\(instr.innerOutput(0)) [\(liftCallArguments(instr.innerOutputs(1...)))]"
            )
            w.increaseIndentionLevel()

        case .wasmEndTryDelegate(_):
            w.decreaseIndentionLevel()
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            if instr.outputs.isEmpty {
                w.emit("WasmEndTryDelegate [\(inputs)]")
            } else {
                let outputs = instr.outputs.map(lift).joined(separator: ", ")
                w.emit("\(outputs) <- WasmEndTryDelegate [\(inputs)]")
            }

        case .wasmReassign(_):
            w.emit("\(input(0)) <- WasmReassign \(input(1))")

        case .wasmBranch(_):
            let label = instr.inputs.first!
            let args = instr.inputs.dropFirst().map(lift).joined(separator: ", ")
            w.emit("WasmBranch to \(label) [\(args)]")

        case .wasmBranchIf(let op):
            let hint =
                switch op.hint {
                case .None: ""
                case .Likely: "likely "
                case .Unlikely: "unlikely "
                }
            let condition = instr.inputs.last!
            let label = instr.inputs.first!
            let args = instr.inputs.dropFirst().dropLast().map(lift).joined(separator: ", ")
            if instr.outputs.isEmpty {
                w.emit("WasmBranchIf \(hint)\(condition) to \(label) [\(args)]")
            } else {
                let outputs = instr.outputs.map(lift).joined(separator: ", ")
                w.emit("\(outputs) <- WasmBranchIf \(hint)\(condition) to \(label) [\(args)]")
            }

        case .wasmBranchOnNull(_):
            let ref = instr.inputs.last!
            let label = instr.inputs.first!
            let args = instr.inputs.dropFirst().dropLast().map(lift).joined(separator: ", ")
            let outputs = instr.outputs.map(lift).joined(separator: ", ")
            w.emit(
                "\(outputs) <- WasmBranchOnNull \(ref) to \(label) [\(args)]"
            )

        case .wasmBranchOnNonNull(_):
            let ref = instr.inputs.last!
            let label = instr.inputs.first!
            let args = instr.inputs.dropFirst().dropLast().map(lift).joined(separator: ", ")
            if instr.outputs.isEmpty {
                w.emit("WasmBranchOnNonNull \(ref) to \(label) [\(args)]")
            } else {
                let outputs = instr.outputs.map(lift).joined(separator: ", ")
                w.emit(
                    "\(outputs) <- WasmBranchOnNonNull \(ref) to \(label) [\(args)]"
                )
            }

        case .wasmBranchOnCast(let op):
            let typeDefCount = op.targetType.requiredInputCount()  // 0 or 1
            let ref = instr.inputs.dropLast(typeDefCount).last!
            let label = instr.inputs.first!
            let args = instr.inputs.dropFirst().dropLast(1 + typeDefCount).map(lift).joined(
                separator: ", ")
            let typeInput =
                typeDefCount > 0
                ? " (IndexType: \(instr.inputs.last!))" : ""

            let outputs = instr.outputs.map(lift).joined(separator: ", ")
            w.emit(
                "\(outputs) <- WasmBranchOnCast \(op.targetType) \(ref) to \(label) [\(args)]\(typeInput)"
            )

        case .wasmBranchOnCastDescEq(let op):
            let descriptorRef = instr.inputs.last!
            let structRef = instr.inputs.dropLast().last!
            let label = instr.inputs.first!
            let args = instr.inputs.dropFirst().dropLast(2).map(lift).joined(separator: ", ")

            let outputs = instr.outputs.map(lift).joined(separator: ", ")
            w.emit(
                "\(outputs) <- WasmBranchOnCastDescEq \(op.targetType) structRef:\(structRef) descRef:\(descriptorRef) to \(label) [\(args)]"
            )

        case .wasmBranchOnCastDescEqFail(let op):
            let descriptorRef = instr.inputs.last!
            let structRef = instr.inputs.dropLast().last!
            let label = instr.inputs.first!
            let args = instr.inputs.dropFirst().dropLast(2).map(lift).joined(separator: ", ")

            let outputs = instr.outputs.map(lift).joined(separator: ", ")
            w.emit(
                "\(outputs) <- WasmBranchOnCastDescEqFail \(op.targetType) structRef:\(structRef) descRef:\(descriptorRef) to \(label) [\(args)]"
            )

        case .wasmBranchOnCastFail(let op):
            let typeDefCount = op.targetType.requiredInputCount()  // 0 or 1
            let ref = instr.inputs.dropLast(typeDefCount).last!
            let label = instr.inputs.first!
            let args = instr.inputs.dropFirst().dropLast(1 + typeDefCount).map(lift).joined(
                separator: ", ")
            let typeInput =
                typeDefCount > 0
                ? " (IndexType: \(instr.inputs.last!))" : ""

            let outputs = instr.outputs.map(lift).joined(separator: ", ")
            w.emit(
                "\(outputs) <- WasmBranchOnCastFail \(op.targetType) \(ref) to \(label) [\(args)]\(typeInput)"
            )

        case .wasmBranchTable(let op):
            let table =
                (0..<op.valueCount).enumerated().map { "\($0) => \(instr.input($1)), " }.joined()
                + "default => \(instr.input(op.valueCount))"
            w.emit(
                "WasmBranchTable on \(instr.input(op.valueCount+1)) [\(table)] args: \(Array(instr.inputs)[(op.valueCount+2)...])"
            )

        case .wasmBeginIf(let op):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            let hint =
                switch op.hint {
                case .None: ""
                case .Likely: "likely "
                case .Unlikely: "unlikely "
                }
            w.emit(
                "WasmBeginIf \(op.inverted ? "inverted " : "")\(hint) [\(inputs)] -> L:\(instr.innerOutput(0)) [\(liftCallArguments(instr.innerOutputs(1...)))]"
            )
            w.increaseIndentionLevel()

        case .wasmBeginElse(_):
            w.decreaseIndentionLevel()
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit(
                "WasmBeginElse [\(inputs)] -> L:\(instr.innerOutput(0)) [\(liftCallArguments(instr.innerOutputs(1...)))]"
            )
            w.increaseIndentionLevel()

        case .wasmEndIf(let op):
            w.decreaseIndentionLevel()
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            if op.numOutputs > 0 {
                let outputs = instr.outputs.map(lift).joined(separator: ", ")
                w.emit("\(outputs) <- WasmEndIf \(inputs)")
            } else {
                w.emit("WasmEndIf \(inputs)")
            }

        case .print:
            w.emit("Print \(input(0))")

        case .wasmNop:
            if instr.hasOutputs {
                let outputs = instr.outputs.map(lift).joined(separator: ", ")
                w.emit("\(outputs) <- WasmNop")
            } else {
                w.emit("WasmNop")
            }

        case .wasmUnreachable:
            w.emit("WasmUnreachable")

        case .wasmSelect(_):
            w.emit("\(output()) <- WasmSelect \(input(2)) ? \(input(0)) : \(input(1))")

        case .constSimd128(let op):
            w.emit("\(output()) <- ConstSimd128 \(op.value)")
        case .wasmSimdShuffle(let op):
            w.emit("\(output()) <- WasmSimdShuffle \(input(0)) \(input(1)) \(op.value)")

        case .wasmSimd128IntegerUnOp(let op):
            w.emit("\(output()) <- WasmSimd128IntegerUnOp \(op.shape) \(op.unOpKind) \(input(0))")

        case .wasmSimd128IntegerBinOp(let op):
            w.emit(
                "\(output()) <- WasmSimd128IntegerBinOp \(op.shape) \(op.binOpKind) \(input(0)) \(input(1))"
            )

        case .wasmSimd128IntegerTernaryOp(let op):
            w.emit(
                "\(output()) <- WasmSimd128IntegerTernaryOp \(op.shape) \(op.ternaryOpKind) \(input(0)) \(input(1)) \(input(2))"
            )

        case .wasmSimd128FloatUnOp(let op):
            w.emit("\(output()) <- WasmSimd128FloatUnOp \(op.shape).\(op.unOpKind) \(input(0))")

        case .wasmSimd128FloatBinOp(let op):
            w.emit(
                "\(output()) <- WasmSimd128FloatBinOp \(op.shape).\(op.binOpKind) \(input(0)) \(input(1))"
            )

        case .wasmSimd128FloatTernaryOp(let op):
            w.emit(
                "\(output()) <- WasmSimd128FloatTernaryOp \(op.shape).\(op.ternaryOpKind) \(input(0)) \(input(1)) \(input(2))"
            )

        case .wasmSimd128Compare(let op):
            w.emit(
                "\(output()) <- WasmSimd128Compare \(op.shape) \(op.compareOpKind) \(input(0)) \(input(1))"
            )

        case .wasmSimdSplat(let op):
            w.emit("\(output()) <- WasmSimdSplat \(op.kind) \(input(0))")

        case .wasmSimdExtractLane(let op):
            w.emit("\(output()) <- WasmSimdExtractLane \(op.kind) \(input(0)) lane \(op.lane)")

        case .wasmSimdReplaceLane(let op):
            w.emit(
                "\(output()) <- WasmSimdReplaceLane \(op.kind) \(input(0)) \(input(1)) lane \(op.lane)"
            )

        case .wasmSimdStoreLane(let op):
            w.emit(
                "WasmSimdStoreLane \(op.kind) \(input(0)), \(input(1)) + \(op.staticOffset), \(input(2)) lane \(op.lane)"
            )

        case .wasmSimdLoadLane(let op):
            w.emit(
                "\(output()) <- WasmSimdLoadLane \(op.kind) \(input(0)), \(input(1)) + \(op.staticOffset), \(input(2)) lane \(op.lane)"
            )

        case .wasmSimdLoad(let op):
            w.emit(
                "\(output()) <- WasmSimdLoad \(op.kind) \(input(0)), \(input(1)) + \(op.staticOffset)"
            )

        case .wasmArrayNew(_):
            w.emit("\(output()) <- WasmArrayNew [\(input(0)), \(input(1)), \(input(2))]")

        case .wasmArrayNewFixed(_):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("\(output()) <- WasmArrayNewFixed [\(inputs)]")

        case .wasmArrayNewDefault(_):
            w.emit("\(output()) <- WasmArrayNewDefault [\(input(0)), \(input(1))]")

        case .wasmArrayNewData(_):
            w.emit(
                "\(output()) <- WasmArrayNewData [\(input(0)), \(input(1)), \(input(2)), \(input(3))]"
            )

        case .wasmArrayNewElem(_):
            w.emit(
                "\(output()) <- WasmArrayNewElem [\(input(0)), \(input(1)), \(input(2)), \(input(3))]"
            )

        case .wasmArrayLen(_):
            w.emit("\(output()) <- WasmArrayLen \(input(0))")

        case .wasmArrayGet(let op):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("\(output()) <- WasmArrayGet \(op.isSigned ? "signed" : "unsigned") [\(inputs)]")

        case .wasmArraySet(_):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("WasmArraySet [\(inputs)]")

        case .wasmArrayInitData(_):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("WasmArrayInitData [\(inputs)]")

        case .wasmArrayInitElem(_):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("WasmArrayInitElem [\(inputs)]")

        case .wasmStructNew(_):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("\(output()) <- WasmStructNew [\(inputs)]")

        case .wasmStructNewDefault(_):
            w.emit("\(output()) <- WasmStructNewDefault [\(input(0))]")

        case .wasmStructNewDesc(_):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("\(output()) <- WasmStructNewDesc [\(inputs)]")

        case .wasmRefGetDesc(_):
            w.emit("\(output()) <- WasmRefGetDesc [\(input(0))]")

        case .wasmStructNewDefaultDesc(_):
            w.emit("\(output()) <- WasmStructNewDefaultDesc [\(input(0)), \(input(1))]")

        case .wasmStructGet(let op):
            w.emit(
                "\(output()) <- WasmStructGet \(op.isSigned ? "signed" : "unsigned") [\(input(0))].\(op.fieldIndex)"
            )

        case .wasmStructSet(let op):
            w.emit("WasmStructSet [\(input(0))].\(op.fieldIndex) = [\(input(1))]")

        case .wasmRefNull(let op):
            let typeStr = op.type == nil ? "\(input(0))" : "\(op.type!)"
            w.emit("\(output()) <- WasmRefNull \(typeStr)")

        case .wasmRefIsNull(_):
            w.emit("\(output()) <- WasmRefIsNull \(input(0))")

        case .wasmRefAsNonNull(_):
            w.emit("\(output()) <- WasmRefAsNonNull \(input(0))")

        case .wasmRefFunc(_):
            w.emit("\(output()) <- WasmRefFunc \(input(0))")

        case .wasmRefEq(_):
            w.emit("\(output()) <- WasmRefEq \(input(0)) \(input(1))")

        case .wasmRefI31(let op):
            let sharedStr = op.isShared ? " shared" : ""
            w.emit("\(output()) <- WasmRefI31\(sharedStr) \(input(0))")

        case .wasmI31Get(let op):
            w.emit("\(output()) <- WasmI31Get \(op.isSigned ? "signed" : "unsigned") \(input(0))")

        case .wasmAnyConvertExtern(_):
            w.emit("\(output()) <- WasmAnyConvertExtern \(input(0))")

        case .wasmExternConvertAny(_):
            w.emit("\(output()) <- WasmExternConvertAny \(input(0))")

        case .wasmRefTest(let op):
            let typeInput = op.type.requiredInputCount() > 0 ? " (IndexType: \(input(1)))" : ""
            w.emit("\(output()) <- WasmRefTest \(op.type) \(input(0))\(typeInput)")

        case .wasmRefCast(let op):
            let typeInput = op.type.requiredInputCount() > 0 ? " (IndexType: \(input(1)))" : ""
            w.emit("\(output()) <- WasmRefCast \(op.type) \(input(0))\(typeInput)")

        case .wasmRefCastDescEq(let op):
            w.emit(
                "\(output()) <- WasmRefCastDescEq \(op.type) \(input(0)) \(input(1))"
            )

        case .wasmBeginTypeGroup(_):
            w.emit("WasmBeginTypeGroup")
            w.increaseIndentionLevel()

        case .wasmEndTypeGroup(_):
            w.decreaseIndentionLevel()
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            let outputs = instr.outputs.map(lift).joined(separator: ", ")
            w.emit("\(outputs) <- WasmEndTypeGroup [\(inputs)]")

        case .wasmDefineSignatureType(let op):
            let superTypeInput = op.hasSuperType ? " superType=\(lift(instr.inputs.first!))" : ""
            let sigInputs = (op.hasSuperType ? instr.inputs.dropFirst() : instr.inputs).map(lift)
                .joined(separator: ", ")
            w.emit(
                "\(output()) <- WasmDefineSignatureType(\(op.signature))\(superTypeInput) isFinal=\(op.isFinal) [\(sigInputs)]"
            )

        case .wasmDefineAdHocSignatureType(let op):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("\(output()) <- WasmDefineAdHocSignatureType(\(op.signature)) [\(inputs)]")

        case .wasmDefineAdHocModuleSignatureType(let op):
            let inputs = instr.inputs.map(lift).joined(separator: ", ")
            w.emit("\(output()) <- WasmDefineAdHocModuleSignatureType(\(op.signature)) [\(inputs)]")

        case .wasmDefineArrayType(let op):
            let superTypeInput = op.hasSuperType ? " superType=\(lift(instr.inputs.first!))" : ""
            let typeInput =
                op.elementType.requiredInputCount() == 1 ? " \(lift(instr.inputs.last!))" : ""
            w.emit(
                "\(output()) <- WasmDefineArrayType \(op.elementType) mutability=\(op.mutability)\(superTypeInput) isFinal=\(op.isFinal)\(typeInput)"
            )

        case .wasmDefineStructType(let op):
            let fields = op.fields.map { "\($0.type) mutability=\($0.mutability)" }.joined(
                separator: ", ")
            var inputIndex = 0
            let superTypeInput =
                op.hasSuperType ? " superType=\(lift(instr.input(inputIndex)))" : ""
            if op.hasSuperType { inputIndex += 1 }
            let describesInput =
                op.hasDescribes ? " describes=\(lift(instr.input(inputIndex)))" : ""
            if op.hasDescribes { inputIndex += 1 }

            let structInputs = instr.inputs.dropFirst(inputIndex).map(lift)
                .joined(separator: ", ")
            w.emit(
                "\(output()) <- WasmDefineStructType(\(fields))\(superTypeInput)\(describesInput) isFinal=\(op.isFinal) [\(structInputs)]"
            )

        case .wasmDefineForwardOrSelfReference(_):
            w.emit("\(output()) <- WasmDefineForwardOrSelfReference")

        case .wasmResolveForwardReference(_):
            w.emit("WasmResolveForwardReference [\(input(0)) => \(input(1))]")

        case .rawWasmModule(let op):
            w.emit("\(output()) <- RawWasmModule [\(op.bytes.count) bytes]")

        // Wasm JS String Builtins
        case .wasmJSStringLength(_):
            w.emit("\(output()) <- WasmJSStringLength \(input(0))")
        case .wasmJSStringFromCharCodeArray(_):
            w.emit(
                "\(output()) <- WasmJSStringFromCharCodeArray \(input(0)), \(input(1)), \(input(2))"
            )
        case .wasmJSStringFromCharCode(_):
            w.emit("\(output()) <- WasmJSStringFromCharCode \(input(0))")
        case .wasmJSStringFromCodePoint(_):
            w.emit("\(output()) <- WasmJSStringFromCodePoint \(input(0))")
        case .wasmJSStringCharCodeAt(_):
            w.emit("\(output()) <- WasmJSStringCharCodeAt \(input(0)), \(input(1))")
        case .wasmJSStringCodePointAt(_):
            w.emit("\(output()) <- WasmJSStringCodePointAt \(input(0)), \(input(1))")
        case .wasmJSStringIntoCharCodeArray(_):
            w.emit(
                "\(output()) <- WasmJSStringIntoCharCodeArray \(input(0)), \(input(1)), \(input(2))"
            )
        case .wasmJSStringCast(_):
            w.emit("\(output()) <- WasmJSStringCast \(input(0))")
        case .wasmJSStringTest(_):
            w.emit("\(output()) <- WasmJSStringTest \(input(0))")
        case .wasmJSStringConcat(_):
            w.emit("\(output()) <- WasmJSStringConcat \(input(0)), \(input(1))")
        case .wasmJSStringSubstring(_):
            w.emit("\(output()) <- WasmJSStringSubstring \(input(0)), \(input(1)), \(input(2))")
        case .wasmJSStringEquals(_):
            w.emit("\(output()) <- WasmJSStringEquals \(input(0)), \(input(1))")
        case .wasmJSStringCompare(_):
            w.emit("\(output()) <- WasmJSStringCompare \(input(0)), \(input(1))")
        case .wasmStringConstant(let op):
            w.emit("\(output()) <- WasmStringConstant '\(op.value)'")
        case .wasmJSPrototypesConfigureAll(_):
            w.emit(
                "WasmJSPrototypesConfigureAll \(input(0)), \(input(1)), \(input(2)), \(input(3))")
        }

    }

    public func lift(_ program: Program, withOptions options: LiftingOptions) -> String {
        var w = ScriptWriter()

        if options.contains(.includeComments), let header = program.comments.at(.header) {
            w.emitComment(header)
        }

        for instr in program.code {
            if options.contains(.includeComments),
                let comment = program.comments.at(.instruction(instr.index))
            {
                w.emitComment(comment)
            }

            lift(instr, with: &w)
        }

        if options.contains(.includeComments), let footer = program.comments.at(.footer) {
            w.emitComment(footer)
        }

        return w.code
    }

    public func lift(_ code: Code) -> String {
        var w = ScriptWriter(maxLineLength: 300)

        for instr in code {
            lift(instr, with: &w)
        }

        return w.code
    }

    private func liftCallArguments(_ args: ArraySlice<Variable>, spreading spreads: [Bool] = [])
        -> String
    {
        var arguments = [String]()
        for (i, v) in args.enumerated() {
            if spreads.count > i && spreads[i] {
                arguments.append("...\(lift(v))")
            } else {
                arguments.append(lift(v))
            }
        }
        return arguments.joined(separator: ", ")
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

        var objectPattern = ""
        for (property, output) in zip(properties, outputs) {
            objectPattern += "\(property):\(output),"
        }
        if hasRestElement {
            objectPattern += "...\(outputs.last!)"
        }

        return objectPattern
    }

    private func liftDestructuringTarget<InputIter: IteratorProtocol, OutputIter: IteratorProtocol>(
        _ target: DestructuringPattern.Target, isReassign: Bool,
        inputIterator: Ref<InputIter>, outputIterator: Ref<OutputIter>
    ) -> String where InputIter.Element == Variable, OutputIter.Element == String {
        switch target {
        case .flatBinding:
            let s = isReassign ? lift(inputIterator.val.next()!) : outputIterator.val.next()!
            return s
        case .pattern(let p):
            return liftDestructuringPattern(
                p, isReassign: isReassign,
                inputIterator: inputIterator, outputIterator: outputIterator)
        case .property(let s):
            let obj = lift(inputIterator.val.next()!)
            return "\(obj).\(s)"
        case .privateProperty(let s):
            let obj = lift(inputIterator.val.next()!)
            return "\(obj).#\(s)"
        case .element(let i):
            let obj = lift(inputIterator.val.next()!)
            return "\(obj)[\(i)]"
        case .computedProperty:
            let obj = lift(inputIterator.val.next()!)
            let key = lift(inputIterator.val.next()!)
            return "\(obj)[\(key)]"
        case .superProperty(let s):
            return "super.\(s)"
        case .superElement(let i):
            return "super[\(i)]"
        case .superComputedProperty:
            let key = lift(inputIterator.val.next()!)
            return "super[\(key)]"
        }
    }

    private func liftParameterDestructuringPattern<Iter: IteratorProtocol>(
        _ pattern: DestructuringPattern, iterator: Ref<Iter>
    ) -> String where Iter.Element == String {
        return pattern.lift(
            formatStringKey: { "\"\($0)\"" },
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

    private func liftDestructuringPattern<
        InputIter: IteratorProtocol, OutputIter: IteratorProtocol
    >(
        _ pattern: DestructuringPattern, isReassign: Bool,
        inputIterator: Ref<InputIter>, outputIterator: Ref<OutputIter>
    ) -> String where InputIter.Element == Variable, OutputIter.Element == String {
        return pattern.lift(
            formatStringKey: { "\"\($0)\"" },
            formatComputedKey: {
                self.lift(inputIterator.val.next()!)
            },
            formatTarget: { target in
                self.liftDestructuringTarget(
                    target, isReassign: isReassign,
                    inputIterator: inputIterator, outputIterator: outputIterator)
            },
            formatDefaultValue: {
                self.lift(inputIterator.val.next()!)
            }
        )
    }
}
