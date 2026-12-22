// Copyright 2022 Google LLC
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
import Testing

@testable import Fuzzilli

struct MinimizerTests {

    @Test func testInstructionSimplifierGuardedOperation() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            let obj = b.createObject(with: [:])
            let val = b.loadInt(42)
            b.setProperty("foo", of: obj, to: val)

            let originalProgram = b.finalize()

            evaluator.setOriginalProgram(originalProgram)
            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: originalProgram.code, of: fuzzer,
                runningOnFuzzerQueue: true)

            InstructionSimplifier().reduce(with: helper)

            #expect(!helper.didReduce)
        }
    }

    @Test func testDataFlowSimplifierKeepsWasmGlobalWithInitialValue() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            let proto = b.createObject(with: [:])
            let global = b.createWasmGlobal(
                value: .externref, isMutable: false, initialValue: proto)
            b.buildWasmModule { m in
                m.addWasmFunction(with: [] => [.wasmExternRef()]) { f, _, _ in
                    [f.wasmLoadGlobal(globalVariable: global)]
                }
            }

            let originalProgram = b.finalize()
            evaluator.setOriginalProgram(originalProgram)
            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: originalProgram.code, of: fuzzer,
                runningOnFuzzerQueue: true)

            // Replacing the global by its initial value would break the WasmLoadGlobal.
            DataFlowSimplifier().reduce(with: helper)

            #expect(!helper.didReduce)
        }
    }

    @Test func testGenericInstructionMinimization() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            var n1 = b.loadInt(42)
            let n2 = b.loadInt(43)
            // This will be removed and n3 replaced by n1 (an input of this instruction)
            let n3 = b.binary(n1, n1, with: .Add)
            let n4 = b.binary(n2, n2, with: .Add)

            evaluator.nextInstructionIsImportant(in: b)
            b.loadString("foo")
            var bar = b.loadString("bar")
            let baz = b.loadString("baz")

            var o1 = b.createObject(with: [:])
            evaluator.nextInstructionIsImportant(in: b)
            b.setComputedProperty(bar, of: o1, to: n3)
            let o2 = b.createObject(with: [:])
            b.setComputedProperty(baz, of: o2, to: n4)

            let originalProgram = b.finalize()

            // Build expected output program.
            n1 = b.loadInt(42)
            b.loadString("foo")
            bar = b.loadString("bar")
            o1 = b.createObject(with: [:])
            b.setComputedProperty(bar, of: o1, to: n1)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testObjectLiteralMinimization() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            let v = b.loadInt(42)
            var n = b.loadString("MyObject")
            // This object literal is important, but not all of its fields.
            var o = b.buildObjectLiteral { obj in
                evaluator.nextInstructionIsImportant(in: b)
                obj.addProperty("name", as: n)
                obj.addProperty("foo", as: v)
                evaluator.nextInstructionIsImportant(in: b)
                obj.addMethod("m", with: .parameters(n: 1)) { args in
                    let this = args[0]
                    let prefix = b.loadString("Hello World from ")
                    evaluator.nextInstructionIsImportant(in: b)
                    let name = b.getProperty("name", of: this)
                    evaluator.nextInstructionIsImportant(in: b)
                    let msg = b.binary(prefix, name, with: .Add)
                    evaluator.nextInstructionIsImportant(in: b)
                    b.doReturn(msg)
                }
                obj.addGetter(for: "bar") { this in
                    b.doReturn(b.loadString("baz"))
                }
            }

            evaluator.nextInstructionIsImportant(in: b)
            b.callMethod("m", on: o)

            // This object literal can be removed entirely.
            b.buildObjectLiteral { obj in
                obj.addGetter(for: "x") { this in
                    b.doReturn(b.loadInt(1337))
                }
                obj.addProperty("y", as: v)
                obj.addMethod("m", with: .parameters(n: 0)) { args in
                    let this = args[0]
                    let x = b.getProperty("x", of: this)
                    let y = b.getProperty("y", of: this)
                    let r = b.binary(x, y, with: .Add)
                    b.doReturn(r)
                }
            }

            let originalProgram = b.finalize()

            // Build expected output program.
            n = b.loadString("MyObject")
            o = b.buildObjectLiteral { obj in
                obj.addProperty("name", as: n)
                obj.addMethod("m", with: .parameters(n: 1)) { args in
                    let this = args[0]
                    let prefix = b.loadString("Hello World from ")
                    let name = b.getProperty("name", of: this)
                    let msg = b.binary(prefix, name, with: .Add)
                    b.doReturn(msg)
                }
            }

            b.callMethod("m", on: o)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testFunctionSimplification() {
        // We prefer plain functions over complex functions because they behave in a
        // more straight-forward way (e.g. return value doesn't become a Promise).

        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            let async = b.buildAsyncFunction(with: .parameters(n: 0)) { args in }
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(async)

            let generator = b.buildGeneratorFunction(with: .parameters(n: 0)) { args in }
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(generator)

            let asyncGenerator = b.buildAsyncGeneratorFunction(with: .parameters(n: 0)) { args in }
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(asyncGenerator)

            let originalProgram = b.finalize()

            // Build expected output program.
            let f1 = b.buildPlainFunction(with: .parameters(n: 0)) { args in }
            b.callFunction(f1)

            let f2 = b.buildPlainFunction(with: .parameters(n: 0)) { args in }
            b.callFunction(f2)

            let f3 = b.buildPlainFunction(with: .parameters(n: 0)) { args in }
            b.callFunction(f3)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            // Post-processing can insert return statements or function parameters, so skip that.
            let actualProgram = minimize(
                originalProgram, with: fuzzer, performPostprocessing: false)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testWorkerFunctionMinimization() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            evaluator.keepReturnsInFunctions = true

            // Build input program to be minimized.
            // Do not mark BeginWorkerFunction itself as important (which would pin its operation
            // identity in EvaluatorForMinimizationTests); instead keep it alive through a call so
            // InstructionSimplifier and InliningReducer can attempt to transform or inline it.
            let f = b.buildWorkerFunction(with: .parameters(n: 0)) { args in
                b.loadString("unused")
                evaluator.nextInstructionIsImportant(in: b)
                let v = b.loadInt(42)
                b.doReturn(v)
            }
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(f)

            let originalProgram = b.finalize()

            let expectedF = b.buildWorkerFunction(with: .parameters(n: 0)) { args in
                let v = b.loadInt(42)
                b.doReturn(v)
            }
            b.callFunction(expectedF)
            let expectedProgram = b.finalize()

            // Perform minimization and check that BeginWorkerFunction is preserved (neither
            // simplified to BeginPlainFunction nor inlined).
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testFunctionNameRemoval() {
        // We prefer functions with "flexible" names (automatically assigned during lifting)
        // as there's no risk of name collisions during mutations with those.

        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            let foo = b.buildPlainFunction(with: .parameters(n: 0), named: "foo") { args in }
            let bar = b.buildGeneratorFunction(with: .parameters(n: 0), named: "bar") { args in }
            let baz = b.buildAsyncFunction(with: .parameters(n: 0), named: "baz") { args in }
            let bla = b.buildAsyncGeneratorFunction(with: .parameters(n: 0), named: "bla") { args in
            }
            let qux = b.buildWorkerFunction(with: .parameters(n: 0), named: "qux") { args in }
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(foo)
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(bar)
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(baz)
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(bla)
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(qux)

            let originalProgram = b.finalize()

            // Build expected output program.
            // See test above for why the different function types (except worker functions)
            // also become plain functions.
            let f1 = b.buildPlainFunction(with: .parameters(n: 0)) { args in }
            let f2 = b.buildPlainFunction(with: .parameters(n: 0)) { args in }
            let f3 = b.buildPlainFunction(with: .parameters(n: 0)) { args in }
            let f4 = b.buildPlainFunction(with: .parameters(n: 0)) { args in }
            let f5 = b.buildWorkerFunction(with: .parameters(n: 0)) { args in }
            b.callFunction(f1)
            b.callFunction(f2)
            b.callFunction(f3)
            b.callFunction(f4)
            b.callFunction(f5)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            // Post-processing can insert return statements or function parameters, so skip that.
            let actualProgram = minimize(
                originalProgram, with: fuzzer, performPostprocessing: false)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testClassDefinitionMinimization() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            var s = b.loadString("foobar")
            // This class is important, but not all of its fields
            var class1 = b.buildClassDefinition { cls in
                evaluator.nextInstructionIsImportant(in: b)
                cls.addPrivateInstanceProperty("name", value: s)
                cls.addInstanceProperty("foo")
                cls.addInstanceElement(0)
                cls.addInstanceElement(1)
                evaluator.nextInstructionIsImportant(in: b)
                cls.addInstanceMethod("m", with: .parameters(n: 0)) { args in
                    let this = args[0]
                    evaluator.nextInstructionIsImportant(in: b)
                    let v = b.getPrivateProperty("name", of: this)
                    evaluator.nextInstructionIsImportant(in: b)
                    b.doReturn(v)
                }
                cls.addInstanceGetter(for: "bar") { this in
                    b.doReturn(b.loadInt(42))
                }
            }

            evaluator.nextInstructionIsImportant(in: b)
            b.construct(class1)

            // Only the body of a method of this class is important, the class itself should be removed
            let class2 = b.buildClassDefinition(withSuperclass: class1) { cls in
                cls.addConstructor(with: .parameters(n: 1)) { args in
                    let this = args[0]
                    b.setProperty("bar", of: this, to: args[1])
                }
                cls.addInstanceMethod("foo", with: .parameters(n: 0)) { args in
                    let importantFunction = b.createNamedVariable(forBuiltin: "ImportantFunction")
                    evaluator.nextInstructionIsImportant(in: b)
                    b.callFunction(importantFunction)
                }
                cls.addStaticMethod("bar", with: .parameters(n: 1)) { args in
                    let this = args[0]
                    b.setProperty("baz", of: this, to: args[1])
                }
                cls.addStaticProperty("baz")
            }
            let unusedInstance = b.construct(class2)
            b.callMethod("foo", on: unusedInstance)

            // This class can be removed entirely
            let supercls = b.createNamedVariable(forBuiltin: "SuperClass")
            let class3 = b.buildClassDefinition(withSuperclass: supercls) { cls in
                cls.addInstanceProperty("x", value: s)
                cls.addInstanceProperty("y")
                cls.addInstanceComputedProperty(s)
                cls.addInstanceMethod("m", with: .parameters(n: 0)) { args in
                    let this = args[0]
                    let x = b.getProperty("x", of: this)
                    let y = b.getProperty("y", of: this)
                    let r = b.binary(x, y, with: .Add)
                    b.doReturn(r)
                }
                cls.addStaticMethod("n", with: .parameters(n: 1)) { args in
                    let n = b.loadInt(1337)
                    b.doReturn(n)
                }
                cls.addStaticSetter(for: "bar") { this, v in
                }
                cls.addPrivateStaticProperty("bla")
                cls.addPrivateStaticMethod("m", with: .parameters(n: 1)) { args in
                    let this = args[0]
                    b.setPrivateProperty("bla", of: this, to: args[1])
                }
            }
            b.construct(class3)

            let originalProgram = b.finalize()

            // Build expected output program.
            s = b.loadString("foobar")
            class1 = b.buildClassDefinition { cls in
                cls.addPrivateInstanceProperty("name", value: s)
                cls.addInstanceMethod("m", with: .parameters(n: 0)) { args in
                    let this = args[0]
                    let v = b.getPrivateProperty("name", of: this)
                    b.doReturn(v)
                }
            }
            b.construct(class1)
            let importantFunction = b.createNamedVariable(forBuiltin: "ImportantFunction")
            b.callFunction(importantFunction)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testSwitchCaseMinimization1() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            var num = b.loadInt(1337)
            let cond1 = b.loadInt(1339)
            let cond2 = b.loadInt(1338)
            var cond3 = b.loadInt(1337)
            let one = b.loadInt(1)

            evaluator.nextInstructionIsImportant(in: b)
            b.buildSwitch(on: num) { swtch in
                swtch.addCase(cond1, fallsThrough: false) {
                    b.binary(num, one, with: .Add)
                }
                swtch.addCase(cond2, fallsThrough: false) {
                    b.binary(num, one, with: .Sub)
                }
                swtch.addCase(cond3, fallsThrough: false) {
                    let two = b.loadInt(2)
                    evaluator.nextInstructionIsImportant(in: b)
                    b.binary(num, two, with: .Mul)
                }
                swtch.addDefaultCase(fallsThrough: false) {
                    let x = b.loadString("foobar")
                    b.reassign(variable: num, value: x)
                }
            }

            let originalProgram = b.finalize()

            // Build expected output program.
            num = b.loadInt(1337)
            cond3 = b.loadInt(1337)

            b.buildSwitch(on: num) { swtch in
                swtch.addCase(cond3, fallsThrough: false) {
                    let two = b.loadInt(2)
                    b.binary(num, two, with: .Mul)
                }
            }

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testSwitchCaseMinimization2() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            var num = b.loadInt(1337)
            let cond1 = b.loadInt(1339)
            var cond2 = b.loadInt(1338)
            var cond3 = b.loadInt(1337)
            var one = b.loadInt(1)

            evaluator.nextInstructionIsImportant(in: b)
            b.buildSwitch(on: num) { swtch in
                swtch.addCase(cond1, fallsThrough: false) {
                    b.binary(num, one, with: .Add)
                }
                swtch.addCase(cond2, fallsThrough: false) {
                    evaluator.nextInstructionIsImportant(in: b)
                    b.binary(num, one, with: .Sub)
                }
                swtch.addCase(cond3, fallsThrough: false) {
                    let two = b.loadInt(2)
                    evaluator.nextInstructionIsImportant(in: b)
                    b.binary(num, two, with: .Mul)
                }
                swtch.addDefaultCase(fallsThrough: false) {
                    evaluator.nextInstructionIsImportant(in: b)
                    let x = b.loadString("foobar")
                    b.reassign(variable: num, value: x)
                }
            }

            let originalProgram = b.finalize()

            // Build expected output program.
            num = b.loadInt(1337)
            cond2 = b.loadInt(1338)
            cond3 = b.loadInt(1337)
            one = b.loadInt(1)

            b.buildSwitch(on: num) { swtch in
                swtch.addCase(cond2, fallsThrough: false) {
                    b.binary(num, one, with: .Sub)
                }
                swtch.addCase(cond3, fallsThrough: false) {
                    let two = b.loadInt(2)
                    b.binary(num, two, with: .Mul)
                }
                swtch.addDefaultCase(fallsThrough: false) {
                    let _ = b.loadString("foobar")
                }
            }

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testSwitchRemovalKeepContent() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            var num = b.loadInt(1337)
            let cond1 = b.loadInt(1339)
            let cond2 = b.loadInt(1338)
            let cond3 = b.loadInt(1337)
            let one = b.loadInt(1)

            b.buildSwitch(on: num) { swtch in
                swtch.addCase(cond1, fallsThrough: false) {
                    b.binary(num, one, with: .Add)
                }
                swtch.addCase(cond2, fallsThrough: false) {
                    b.binary(num, one, with: .Sub)
                }
                swtch.addCase(cond3, fallsThrough: false) {
                    let two = b.loadInt(2)
                    evaluator.nextInstructionIsImportant(in: b)
                    b.binary(num, two, with: .Mul)
                }
                swtch.addDefaultCase(fallsThrough: false) {
                    let x = b.loadString("foobar")
                    b.reassign(variable: num, value: x)
                }
            }

            let originalProgram = b.finalize()

            // Build expected output program.
            num = b.loadInt(1337)
            let two = b.loadInt(2)
            b.binary(num, two, with: .Mul)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testSwitchRemoval() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            let num = b.loadInt(1337)
            evaluator.nextInstructionIsImportant(in: b)
            var cond1 = b.loadInt(1339)
            let cond2 = b.loadInt(1338)
            let cond3 = b.loadInt(1337)
            let one = b.loadInt(1)

            b.buildSwitch(on: num) { swtch in
                swtch.addCase(cond1, fallsThrough: false) {
                    b.binary(num, one, with: .Add)
                }
                swtch.addCase(cond2, fallsThrough: false) {
                    b.binary(num, one, with: .Sub)
                }
                swtch.addCase(cond3, fallsThrough: false) {
                    let two = b.loadInt(2)
                    b.binary(num, two, with: .Mul)
                }
                swtch.addDefaultCase(fallsThrough: false) {
                    let x = b.loadString("foobar")
                    b.reassign(variable: num, value: x)
                }
            }

            let originalProgram = b.finalize()

            // Build expected output program.
            cond1 = b.loadInt(1339)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testCodeStringMinimization() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            var v = b.loadInt(42)
            var o = b.createObject(with: [:])
            let c = b.buildCodeString {
                evaluator.nextInstructionIsImportant(in: b)
                b.setProperty("foo", of: o, to: v)
            }
            let k = b.loadString("code")
            b.setComputedProperty(k, of: o, to: c)
            let eval = b.createNamedVariable(forBuiltin: "eval")
            b.callFunction(eval, withArgs: [c])
            b.deleteProperty("foo", of: o)

            let originalProgram = b.finalize()

            // Build expected output program.
            v = b.loadInt(42)
            o = b.createObject(with: [:])
            b.setProperty("foo", of: o, to: v)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testBasicInlining() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            var o = b.createObject(with: [:])
            var m = b.loadInt(42)
            let f = b.buildPlainFunction(with: .parameters(n: 2)) { args in
                let t = b.binary(m, args[0], with: .Mul)
                let r = b.binary(t, args[1], with: .Add)
                b.doReturn(r)
            }
            var x = b.loadInt(1337)
            var y = b.loadInt(1338)
            var r = b.callFunction(f, withArgs: [x, y])
            evaluator.nextInstructionIsImportant(in: b)
            b.setProperty("result", of: o, to: r)

            // Make sure to keep the binary operations.
            evaluator.operationIsImportant(BinaryOperation.self)
            // We also need to keep the return instruction as long as the function still exists. However, once the function has been inlined, the return should also disappear.
            evaluator.keepReturnsInFunctions = true

            let originalProgram = b.finalize()

            // Build expected output program.
            o = b.createObject(with: [:])
            m = b.loadInt(42)
            x = b.loadInt(1337)
            y = b.loadInt(1338)
            let t = b.binary(m, x, with: .Mul)
            r = b.binary(t, y, with: .Add)
            b.setProperty("result", of: o, to: r)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(FuzzILLifter().lift(expectedProgram) == FuzzILLifter().lift(actualProgram))
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testInliningWithConditionalReturn() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            b.loadString("unused")
            let f = b.buildPlainFunction(with: .parameters(n: 3)) { args in
                b.buildIfElse(
                    args[0],
                    ifBody: {
                        b.doReturn(args[1])
                    },
                    elseBody: {
                        b.doReturn(args[2])
                    })
            }
            var a1 = b.loadBool(true)
            var a2 = b.loadInt(1337)
            var r = b.callFunction(f, withArgs: [a1, a2])
            var o = b.createObject(with: [:])
            evaluator.nextInstructionIsImportant(in: b)
            b.setProperty("result", of: o, to: r)

            let originalProgram = b.finalize()

            // Need to keep various things alive, see also the comment in testBasicInlining
            evaluator.operationIsImportant(LoadInteger.self)
            evaluator.operationIsImportant(LoadBoolean.self)
            evaluator.operationIsImportant(BeginIf.self)
            evaluator.operationIsImportant(Reassign.self)
            evaluator.keepReturnsInFunctions = true

            // Build expected output program.
            a1 = b.loadBool(true)
            a2 = b.loadInt(1337)
            let u = b.loadUndefined()
            r = b.loadUndefined()
            b.buildIfElse(
                a1,
                ifBody: {
                    b.reassign(variable: r, value: a2)
                },
                elseBody: {
                    b.reassign(variable: r, value: u)
                })
            o = b.createObject(with: [:])
            b.setProperty("result", of: o, to: r)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testInliningWithSemiConditionalReturn() {
        /*
          Show that inlining with conditional returns migth not be
          semantically equivalent.

          Input:
          function f1() {
            if (true) {
              return 1;
            }
            return 2;
          }
          let v1 = f1();
          {result: v1}

          Is inlined to:
          var v1 = undefined;
          if (true) {
            v1 = 1;
          }
          v1 = 2;

          {result: 2}
        */
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            var a1 = b.loadBool(true)
            var a2 = b.loadInt(1)
            var a3 = b.loadInt(2)
            b.loadString("unused")
            let f = b.buildPlainFunction(with: .parameters(n: 0)) { args in
                b.buildIf(
                    a1,
                    ifBody: {
                        b.doReturn(a2)
                    })
                b.doReturn(a3)
            }

            var r = b.callFunction(f, withArgs: [])
            var o = b.createObject(with: [:])
            evaluator.nextInstructionIsImportant(in: b)
            b.setProperty("result", of: o, to: r)

            let originalProgram = b.finalize()

            // Need to keep various things alive, see also the comment in testBasicInlining
            evaluator.operationIsImportant(LoadInteger.self)
            evaluator.operationIsImportant(LoadBoolean.self)
            evaluator.operationIsImportant(BeginIf.self)
            evaluator.operationIsImportant(Reassign.self)
            evaluator.keepReturnsInFunctions = true

            // Build expected output program.
            a1 = b.loadBool(true)
            a2 = b.loadInt(1)
            a3 = b.loadInt(2)
            r = b.loadUndefined()
            b.buildIf(
                a1,
                ifBody: {
                    b.reassign(variable: r, value: a2)
                })
            b.reassign(variable: r, value: a3)
            o = b.createObject(with: [:])
            b.setProperty("result", of: o, to: a3)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    // Ensure we don't crash when a candidate function is also used as a
    // disposable variable.
    @Test func testInliningWithDisposableVariable() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            let a1 = b.loadBool(true)

            // The function to be inlined.
            let f = b.buildPlainFunction(with: .parameters(n: 0)) { args in
                b.doReturn(a1)
            }

            // The call and result.
            evaluator.nextInstructionIsImportant(in: b)
            let r = b.callFunction(f, withArgs: [])
            let o = b.createObject(with: [:])
            evaluator.nextInstructionIsImportant(in: b)
            b.setProperty("result", of: o, to: r)

            // Another function with a disposable variable refering
            // to the first function.
            evaluator.nextInstructionIsImportant(in: b)
            b.buildPlainFunction(with: .parameters(n: 0)) { args in
                evaluator.nextInstructionIsImportant(in: b)
                b.loadDisposableVariable(f)
                b.doReturn(a1)
            }

            let originalProgram = b.finalize()

            // Need to keep various things alive, see also the comment in testBasicInlining
            evaluator.operationIsImportant(LoadBoolean.self)
            evaluator.operationIsImportant(Reassign.self)
            evaluator.keepReturnsInFunctions = true

            // Perform minimization and check that the two programs are equal.
            // We expect the no changes as the inlining candidate was used as
            // a disposable variable.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(originalProgram == actualProgram)
        }
    }

    @Test func testInliningWithTopLevelAsyncDisposableVariable() {
        let evaluator = EvaluatorForMinimizationTests()
        let config = Configuration(logLevel: .error, generateBundle: true)
        let fuzzer = makeMockFuzzer(config: config, evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program with a bundle.
            b.buildBundleModuleEntryPoint {
                let a1 = b.loadBool(true)

                // We need some function to be an inlining candidate, but it doesn't have to be related to the disposable.
                let f = b.buildPlainFunction(with: .parameters(n: 0)) { args in
                    b.doReturn(a1)
                }

                let r = b.callFunction(f, withArgs: [])
                let o = b.createObject(with: [:])
                evaluator.nextInstructionIsImportant(in: b)
                b.setProperty("result", of: o, to: r)

                // This is allowed because we are in .async context (opened by buildBundleModuleEntryPoint)
                // but activeSubroutineDefinitions is empty.
                b.loadAsyncDisposableVariable(a1)
            }

            let originalProgram = b.finalize()

            // Build expected output program.
            b.buildBundleModuleEntryPoint {
                let a1 = b.loadBool(true)
                let o = b.createObject(with: [:])
                b.setProperty("result", of: o, to: a1)
                b.loadAsyncDisposableVariable(a1)
            }
            let expectedProgram = b.finalize()

            evaluator.operationIsImportant(LoadBoolean.self)
            evaluator.operationIsImportant(LoadAsyncDisposableVariable.self)
            evaluator.keepReturnsInFunctions = true

            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(FuzzILLifter().lift(expectedProgram) == FuzzILLifter().lift(actualProgram))
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testMultiInlining() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            var o = b.createObject(with: [:])
            let f1 = b.buildPlainFunction(with: .parameters(n: 1)) { args in
                b.loadString("unused1")
                evaluator.nextInstructionIsImportant(in: b)
                let r = b.unary(.PostInc, args[0])
                b.doReturn(r)
            }
            let f2 = b.buildPlainFunction(with: .parameters(n: 2)) { args in
                let f3 = b.buildPlainFunction(with: .parameters(n: 1)) { args in
                    b.loadString("unused2")
                    b.loadArguments()
                    evaluator.nextInstructionIsImportant(in: b)
                    let r = b.unary(.PostDec, args[0])
                    b.doReturn(r)
                }
                b.loadString("unused3")
                let a1 = b.callFunction(f1, withArgs: [args[0]])
                let a2 = b.callFunction(f3, withArgs: [args[1]])
                evaluator.nextInstructionIsImportant(in: b)
                let r = b.binary(a1, a2, with: .Add)
                b.doReturn(r)
            }
            var x = b.loadInt(1337)
            var y = b.loadInt(1338)
            var r = b.callFunction(f2, withArgs: [x, y])
            evaluator.nextInstructionIsImportant(in: b)
            b.setProperty("result", of: o, to: r)

            let originalProgram = b.finalize()

            // Need to keep various things alive, see also the comment in testBasicInlining
            evaluator.operationIsImportant(LoadInteger.self)
            evaluator.keepReturnsInFunctions = true

            // Build expected output program.
            o = b.createObject(with: [:])
            x = b.loadInt(1337)
            y = b.loadInt(1338)
            let t1 = b.unary(.PostInc, x)
            let t2 = b.unary(.PostDec, y)
            r = b.binary(t1, t2, with: .Add)
            b.setProperty("result", of: o, to: r)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testReassignmentReduction() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            var o = b.createObject(with: [:])
            var n1 = b.loadInt(42)
            var n2 = b.loadInt(43)
            var n3 = b.loadInt(44)
            b.reassign(variable: n3, value: n1)
            var n4 = b.loadInt(45)
            b.reassign(variable: n4, value: n3)
            b.setProperty("n4", of: o, to: n4)  // This will store n1, i.e. 42
            var c = b.loadBool(true)
            b.buildIfElse(
                c,
                ifBody: {
                    let n5 = b.loadInt(46)
                    b.reassign(variable: n1, value: n5)
                    b.setProperty("n1", of: o, to: n1)  // This will store n5, i.e. 46
                    b.setProperty("n1", of: o, to: n1)  // This will (again) store n5, i.e. 46
                    b.reassign(variable: n1, value: n2)
                    b.setProperty("n1", of: o, to: n1)  // This will store n2, i.e. 43
                },
                elseBody: {
                    let n6 = b.loadInt(47)
                    b.reassign(variable: n1, value: n6)
                    b.setProperty("n3", of: o, to: n3)  // This will still store n3, i.e. 42
                })
            b.setProperty("n1", of: o, to: n1)  // This will store n1, i.e. 42
            b.reassign(variable: n1, value: n2)
            b.setProperty("n3", of: o, to: n3)  // This will store n3, i.e. 42

            evaluator.operationIsImportant(Reassign.self)

            let originalProgram = b.finalize()

            // Keep all property stores and the if-else
            evaluator.operationIsImportant(SetProperty.self)
            evaluator.operationIsImportant(BeginIf.self)

            // Build expected output program.
            o = b.createObject(with: [:])
            n1 = b.loadInt(42)
            n2 = b.loadInt(43)
            n3 = b.loadInt(44)
            b.reassign(variable: n3, value: n1)
            n4 = b.loadInt(45)
            b.reassign(variable: n4, value: n3)
            b.setProperty("n4", of: o, to: n1)
            c = b.loadBool(true)
            b.buildIfElse(
                c,
                ifBody: {
                    let n5 = b.loadInt(46)
                    b.reassign(variable: n1, value: n5)
                    b.setProperty("n1", of: o, to: n5)
                    b.setProperty("n1", of: o, to: n5)
                    b.reassign(variable: n1, value: n2)
                    b.setProperty("n1", of: o, to: n2)
                },
                elseBody: {
                    let n6 = b.loadInt(47)
                    b.reassign(variable: n1, value: n6)
                    b.setProperty("n3", of: o, to: n3)
                })
            evaluator.nextInstructionIsImportant(in: b)
            b.setProperty("n1", of: o, to: n1)
            b.reassign(variable: n1, value: n2)
            evaluator.nextInstructionIsImportant(in: b)
            b.setProperty("n3", of: o, to: n3)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testNamedVariableRemoval() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            var print = b.createNamedVariable(forBuiltin: "print")
            var v1 = b.loadInt(42)
            let n1 = b.createNamedVariable("n1", declarationMode: .var, initialValue: v1)
            // These uses of n1 can be replaced with v1
            evaluator.nextInstructionIsImportant(in: b)
            var s1 = b.binary(n1, n1, with: .Add)
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(print, withArgs: [s1])

            // Similar situation, but now the original input is also reused.
            var v2 = b.loadInt(43)
            let n2 = b.createNamedVariable("n2", declarationMode: .var, initialValue: v2)
            evaluator.nextInstructionIsImportant(in: b)
            var s2 = b.binary(n2, v2, with: .Add)
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(print, withArgs: [s2])

            // Now the named variable itself is important and so shouldn't be removed.
            evaluator.nextInstructionIsImportant(in: b)
            var n3 = b.createNamedVariable("n3", declarationMode: .var, initialValue: n2)
            // ... but this instruction can be removed (and s4 replaced with n3)
            let s4 = b.binary(n3, n3, with: .Add)
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(print, withArgs: [n3, s4, n3])

            // This named variable can again be removed though.
            let n4 = b.createNamedVariable("n4", declarationMode: .var, initialValue: n3)
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(print, withArgs: [n1, n2, n3, n4])

            let originalProgram = b.finalize()

            // Build expected output program.
            print = b.createNamedVariable(forBuiltin: "print")
            v1 = b.loadInt(42)
            s1 = b.binary(v1, v1, with: .Add)
            b.callFunction(print, withArgs: [s1])
            v2 = b.loadInt(43)
            s2 = b.binary(v2, v2, with: .Add)
            b.callFunction(print, withArgs: [s2])
            n3 = b.createNamedVariable("n3", declarationMode: .var, initialValue: v2)
            b.callFunction(print, withArgs: [n3, n3, n3])
            b.callFunction(print, withArgs: [v1, v2, n3, n3])

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testSimpleLoopMinimization() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            let f = b.createNamedVariable(forBuiltin: "f")
            let maxIterations = b.loadInt(10)
            let loopVar = b.loadInt(0)
            b.buildWhileLoop({ b.callFunction(f) }) {
                b.unary(.PostInc, loopVar)
                let foo = b.createNamedVariable(forBuiltin: "foo")
                evaluator.nextInstructionIsImportant(in: b)
                b.callMethod("bar", on: foo)
                let cond = b.compare(loopVar, with: maxIterations, using: .lessThan)
                b.buildIf(cond) {
                    b.loopBreak()
                }
            }

            let originalProgram = b.finalize()

            // Build expected output program.
            let foo = b.createNamedVariable(forBuiltin: "foo")
            b.callMethod("bar", on: foo)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testNestedLoopMinimization() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            let numIterations = b.loadInt(10)
            let loopVar = b.loadInt(0)
            b.buildWhileLoop({ b.compare(loopVar, with: numIterations, using: .lessThan) }) {
                b.unary(.PostInc, loopVar)
                evaluator.nextInstructionIsImportant(in: b)  // Otherwise, the minimizer will attempt to simplify the while-loop into a repeat-loop
                b.buildWhileLoop({ b.loadBool(true) }) {
                    evaluator.nextInstructionIsImportant(in: b)
                    b.loopBreak()
                }
                let f = b.createNamedVariable(forBuiltin: "importantFunction")
                evaluator.nextInstructionIsImportant(in: b)
                b.callFunction(f)
                b.loopContinue()
            }

            let originalProgram = b.finalize()

            // Build expected output program.
            b.buildWhileLoop({ b.loadBool(true) }) {
                b.loopBreak()
            }
            let f = b.createNamedVariable(forBuiltin: "importantFunction")
            b.callFunction(f)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testForLoopSimplification1() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            var d = b.createNamedVariable(forBuiltin: "d")
            var e = b.createNamedVariable(forBuiltin: "e")
            var f = b.createNamedVariable(forBuiltin: "f")
            var g = b.createNamedVariable(forBuiltin: "g")
            var h = b.createNamedVariable(forBuiltin: "h")
            b.buildForLoop(
                i: {
                    evaluator.nextInstructionIsImportant(in: b)
                    return b.callFunction(d)
                },
                { i in
                    evaluator.nextInstructionIsImportant(in: b)
                    b.callFunction(e)
                    return b.compare(i, with: b.loadInt(100), using: .lessThan)
                },
                { i in
                    evaluator.nextInstructionIsImportant(in: b)
                    b.callFunction(f)
                    b.unary(.PostInc, i)
                }
            ) { i in
                evaluator.nextInstructionIsImportant(in: b)
                b.callFunction(g, withArgs: [i])
            }
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(h)

            let originalProgram = b.finalize()

            // Build expected output program.
            d = b.createNamedVariable(forBuiltin: "d")
            e = b.createNamedVariable(forBuiltin: "e")
            f = b.createNamedVariable(forBuiltin: "f")
            g = b.createNamedVariable(forBuiltin: "g")
            h = b.createNamedVariable(forBuiltin: "h")
            b.callFunction(d)
            b.buildRepeatLoop(n: 5) { i in
                b.callFunction(e)
                b.callFunction(g, withArgs: [i])
                b.callFunction(f)
            }
            b.callFunction(h)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testForLoopSimplification2() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            var d = b.createNamedVariable(forBuiltin: "d")
            let e = b.createNamedVariable(forBuiltin: "e")
            let f = b.createNamedVariable(forBuiltin: "f")
            var g = b.createNamedVariable(forBuiltin: "g")
            var h = b.createNamedVariable(forBuiltin: "h")
            var limit = b.loadInt(100)
            // In this case, the for-loop is actually important (we emulate that by marking the EndForLoopAfterthought instruction as important
            b.buildForLoop(
                i: {
                    evaluator.nextInstructionIsImportant(in: b)
                    return b.callFunction(d)
                },
                { i in
                    b.callFunction(e)
                    evaluator.nextInstructionIsImportant(in: b)
                    return b.compare(i, with: limit, using: .lessThan)
                },
                { i in
                    b.callFunction(f)
                    evaluator.nextInstructionIsImportant(in: b)
                    b.unary(.PostInc, i)
                    evaluator.nextInstructionIsImportant(in: b)
                }
            ) { i in
                evaluator.nextInstructionIsImportant(in: b)
                b.callFunction(g, withArgs: [i])
            }
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(h)

            let originalProgram = b.finalize()

            // Build expected output program.
            d = b.createNamedVariable(forBuiltin: "d")
            g = b.createNamedVariable(forBuiltin: "g")
            h = b.createNamedVariable(forBuiltin: "h")
            limit = b.loadInt(100)
            b.buildForLoop(
                i: { return b.callFunction(d) },
                { i in b.compare(i, with: limit, using: .lessThan) },
                { i in b.unary(.PostInc, i) }
            ) { i in
                b.callFunction(g, withArgs: [i])
            }
            b.callFunction(h)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testWhileLoopSimplification() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            var f = b.createNamedVariable(forBuiltin: "f")
            var g = b.createNamedVariable(forBuiltin: "g")
            var h = b.createNamedVariable(forBuiltin: "h")
            var loopVar = b.loadInt(10)
            b.buildWhileLoop({
                evaluator.nextInstructionIsImportant(in: b)
                b.callFunction(f)
                evaluator.nextInstructionIsImportant(in: b)
                return b.unary(.PostDec, loopVar)
            }) {
                evaluator.nextInstructionIsImportant(in: b)
                b.callFunction(g, withArgs: [loopVar])

                evaluator.nextInstructionIsImportant(in: b)
                // The Continue operation is necessary here so that the loop isn't simply deleted.
                b.loopContinue()
            }
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(h)

            let originalProgram = b.finalize()

            // Build expected output program.
            f = b.createNamedVariable(forBuiltin: "f")
            g = b.createNamedVariable(forBuiltin: "g")
            h = b.createNamedVariable(forBuiltin: "h")
            loopVar = b.loadInt(10)
            b.buildRepeatLoop(n: 5) {
                b.callFunction(f)
                b.unary(.PostDec, loopVar)
                b.callFunction(g, withArgs: [loopVar])
                b.loopContinue()
            }
            b.callFunction(h)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testDoWhileLoopSimplification() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            var f = b.createNamedVariable(forBuiltin: "f")
            var g = b.createNamedVariable(forBuiltin: "g")
            var h = b.createNamedVariable(forBuiltin: "h")
            var loopVar = b.loadInt(10)
            b.buildDoWhileLoop(
                do: {
                    evaluator.nextInstructionIsImportant(in: b)
                    b.callFunction(f, withArgs: [loopVar])

                    evaluator.nextInstructionIsImportant(in: b)
                    // The Continue operation is necessary here so that the loop isn't simply deleted.
                    b.loopContinue()
                },
                while: {
                    evaluator.nextInstructionIsImportant(in: b)
                    b.callFunction(g)
                    return b.unary(.PostDec, loopVar)
                })
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(h)

            let originalProgram = b.finalize()

            // Build expected output program.
            f = b.createNamedVariable(forBuiltin: "f")
            g = b.createNamedVariable(forBuiltin: "g")
            h = b.createNamedVariable(forBuiltin: "h")
            loopVar = b.loadInt(10)
            b.buildRepeatLoop(n: 5) {
                b.callFunction(f, withArgs: [loopVar])
                b.loopContinue()
                b.callFunction(g)
            }
            b.callFunction(h)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testRepeatLoopReduction() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            b.buildRepeatLoop(n: 100) { i in
                let foo = b.createNamedVariable(forBuiltin: "foo")
                evaluator.nextInstructionIsImportant(in: b)
                b.callFunction(foo, withArgs: [i])

                evaluator.nextInstructionIsImportant(in: b)
                // Due to the `continue` the loop must be kept, but the number of iterations can be decreased.
                b.loopContinue()
            }

            let originalProgram = b.finalize()

            // Build expected output program.
            // Five is currently the smallest iteration count tried by the LoopReducer.
            b.buildRepeatLoop(n: 5) { i in
                let foo = b.createNamedVariable(forBuiltin: "foo")
                b.callFunction(foo, withArgs: [i])
                b.loopContinue()
            }

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testLoopConversionStopsAtFirstTimeout() {
        class TimingOutScriptRunner: MockScriptRunner {
            override func run(_ script: String, withTimeout timeout: UInt32) -> Execution {
                return MockExecution(
                    outcome: .timedOut, stdout: "", stderr: "", fuzzout: "", execTime: 0.1)
            }
        }
        let fuzzer = makeMockFuzzer(runner: TimingOutScriptRunner())
        fuzzer.sync {
            let b = fuzzer.makeBuilder()
            b.buildWhileLoop({ b.loadBool(true) }) {}
            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: b.finalize().code, of: fuzzer,
                runningOnFuzzerQueue: true)

            LoopSimplifier().reduce(with: helper)

            // Only the first iteration count is tried.
            #expect(helper.totalReductions == 1)
        }
    }

    @Test func testForLoopConversionRedirectsWritesToInitialValues() {
        let updates: [(ProgramBuilder, [Variable]) -> Void] = [
            // i++
            { b, v in b.unary(.PostInc, v[0]) },
            // i++, j--
            { b, v in
                b.unary(.PostInc, v[0])
                b.unary(.PostDec, v[1])
            },
            // j--
            { b, v in b.unary(.PostDec, v[1]) },
            // j = 5
            { b, v in b.reassign(variable: v[1], value: b.loadInt(5)) },
            // j -= 1
            { b, v in b.reassign(variable: v[1], value: b.loadInt(1), with: .Sub) },
            // [j] = []
            { b, v in b.destruct(b.createArray(with: []), selecting: [0], into: [v[1]]) },
        ]
        for update in updates {
            let fuzzer = makeMockFuzzer(evaluator: EvaluatorForMinimizationTests())
            fuzzer.sync {
                let b = fuzzer.makeBuilder()
                // for (let i = 0, j = 10; i < j; update) { f(i, j); }
                var f = b.createNamedVariable(forBuiltin: "f")
                b.buildForLoop(
                    { [b.loadInt(0), b.loadInt(10)] },
                    { v in b.compare(v[0], with: v[1], using: .lessThan) },
                    { v in update(b, v) }
                ) { v in b.callFunction(f, withArgs: v) }
                let helper = MinimizationHelper(
                    for: ProgramAspects(outcome: .succeeded), forCode: b.finalize().code,
                    of: fuzzer, runningOnFuzzerQueue: true)

                LoopSimplifier().reduce(with: helper)
                helper.removeNops()

                // Reads of i and j use the counter k, writes use their initial values i0 and j0:
                // let i0 = 0, j0 = 10; for (let k = 0; k < 5; k++) { k < k; f(k, k); update }
                f = b.createNamedVariable(forBuiltin: "f")
                let initialValues = [b.loadInt(0), b.loadInt(10)]
                b.buildRepeatLoop(n: 5) { k in
                    b.compare(k, with: k, using: .lessThan)
                    b.callFunction(f, withArgs: [k, k])
                    update(b, initialValues)
                }
                #expect(Program(code: helper.code) == b.finalize())
            }
        }
    }

    @Test func testNestedLoopMerging1() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            b.buildRepeatLoop(n: 2) {
                b.buildRepeatLoop(n: 2) { i in
                    let foo = b.createNamedVariable(forBuiltin: "foo")
                    // The inner loop can't be deleted due to the data-flow dependency.
                    evaluator.nextInstructionIsImportant(in: b)
                    b.callFunction(foo, withArgs: [i])
                }

                // These instruction isn't needed and will be removed, allowing the loops to be merged.
                let unimportant = b.createNamedVariable(forBuiltin: "unimportant")
                b.callFunction(unimportant)

                // Small hack: we force the outer loop to be kept by keeping the EndRepeatLoop instruction (which the loop merging won't change).
                evaluator.nextInstructionIsImportant(in: b)
            }

            let originalProgram = b.finalize()

            // Build expected output program.
            b.buildRepeatLoop(n: 4) { i in
                let foo = b.createNamedVariable(forBuiltin: "foo")
                b.callFunction(foo, withArgs: [i])
            }

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testNestedLoopMerging2() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            b.buildRepeatLoop(n: 2) { i in
                // These instruction isn't needed and will be removed, allowing the loops to be merged.
                let unimportant = b.createNamedVariable(forBuiltin: "unimportant")
                b.callFunction(unimportant)

                b.buildRepeatLoop(n: 2) { j in
                    let foo = b.createNamedVariable(forBuiltin: "foo")
                    evaluator.nextInstructionIsImportant(in: b)
                    b.callFunction(foo, withArgs: [i, j])
                }

                // Small hack: we force the outer loop to be kept by keeping the EndRepeatLoop instruction (which the loop merging won't change).
                evaluator.nextInstructionIsImportant(in: b)
            }

            let originalProgram = b.finalize()

            // Build expected output program.
            b.buildRepeatLoop(n: 4) { i in
                let foo = b.createNamedVariable(forBuiltin: "foo")
                b.callFunction(foo, withArgs: [i, i])
            }

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testNestedLoopMerging3() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            b.buildRepeatLoop(n: 2) {
                // In this case, the loops cannot be merged since there is code in between them.
                let important = b.createNamedVariable(forBuiltin: "important")
                evaluator.nextInstructionIsImportant(in: b)
                b.callFunction(important)

                b.buildRepeatLoop(n: 2) { i in
                    let foo = b.createNamedVariable(forBuiltin: "foo")
                    evaluator.nextInstructionIsImportant(in: b)
                    b.callFunction(foo, withArgs: [i])
                }

                // Small hack: we force the outer loop to be kept by keeping the EndRepeatLoop instruction (which the loop merging won't change).
                evaluator.nextInstructionIsImportant(in: b)
            }

            let originalProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(originalProgram == actualProgram)
        }
    }

    @Test func testTryCatchRemoval() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            var i = b.loadInt(42)
            evaluator.nextInstructionIsImportant(in: b)
            var a = b.createArray(with: [i, i, i])
            var f = b.loadFloat(13.37)
            b.buildTryCatchFinally(
                tryBody: {
                    evaluator.nextInstructionIsImportant(in: b)
                    b.callMethod("fill", on: a, withArgs: [f])
                }, catchBody: { _ in })

            let originalProgram = b.finalize()

            // Build expected output program.
            i = b.loadInt(42)
            a = b.createArray(with: [i, i, i])
            f = b.loadFloat(13.37)
            b.callMethod("fill", on: a, withArgs: [f])

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testDestructuringSimplification1() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            var o = b.createNamedVariable(forBuiltin: "TheObject")
            let vars = b.destruct(o, selecting: ["foo", "bar", "baz"])
            var print = b.createNamedVariable(forBuiltin: "print")
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(print, withArgs: [vars[0], vars[1], vars[2]])

            let originalProgram = b.finalize()

            // Build expected output program.
            o = b.createNamedVariable(forBuiltin: "TheObject")
            let foo = b.getProperty("foo", of: o)
            let bar = b.getProperty("bar", of: o)
            let baz = b.getProperty("baz", of: o)
            print = b.createNamedVariable(forBuiltin: "print")
            b.callFunction(print, withArgs: [foo, bar, baz])

            let expectedProgram = b.finalize()

            // Here we rely on a quirk of the minimization evaluator: it only ensures that the sum
            // of all important operations doesn't decrease, and so this will allow the DestructObject
            // to be converted into GetProperty operations but prevent both the DestructObject and the
            // GetProperty from being removed entirely.
            evaluator.operationIsImportant(Destruct.self)
            evaluator.operationIsImportant(GetProperty.self)

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testDestructuringSimplification2() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized. The source has to be a real array as array
            // destructuring is only simplified into GetElement operations if the source is
            // statically known to be an array, see testDestructuringSimplificationOfUnknownIterable.
            var o = b.createArray(with: [])
            let vars = b.destruct(o, selecting: [0, 3, 4])
            var print = b.createNamedVariable(forBuiltin: "print")
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(print, withArgs: [vars[0], vars[1], vars[2]])

            let originalProgram = b.finalize()

            // Build expected output program.
            o = b.createArray(with: [])
            let val0 = b.getElement(0, of: o)
            let val3 = b.getElement(3, of: o)
            let val4 = b.getElement(4, of: o)
            print = b.createNamedVariable(forBuiltin: "print")
            b.callFunction(print, withArgs: [val0, val3, val4])

            let expectedProgram = b.finalize()

            // Here we rely on a quirk of the minimization evaluator: it only ensures that the sum
            // of all important operations doesn't decrease, and so this will allow the DestructArray
            // to be converted into GetElement operations but prevent both the DestructArray and the
            // GetElement from being removed entirely.
            evaluator.operationIsImportant(Destruct.self)
            evaluator.operationIsImportant(GetElement.self)

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testDestructuringSimplificationWithArrayRest() {
        // A rest element is not equivalent to element loads: Array.prototype.slice preserves holes
        // and respects Symbol.species:
        //   const a = [1, , 3];
        //   let [x, ...r] = a;  =/=  const x = a[0]; const r = a.slice(1);
        testMultiInstructionSimplification(of: { b in
            b.destruct(b.createArray(with: []), selecting: [0, 2], lastIsRest: true)
        })
    }

    @Test func testDestructuringSimplificationOfUnknownIterable() {
        // Array destructuring uses the iterator protocol while GetElement performs an indexed load:
        //   const theSet = new Set([42]);
        //   let [v] = theSet;  =/=  const v = theSet[0];
        testMultiInstructionSimplification(of: { b in
            b.destruct(b.createNamedVariable(forBuiltin: "TheIterable"), selecting: [0, 1])
        })
    }

    @Test func testDestructuringSimplificationWithObjectRest() {
        // A rest element copies every own enumerable property except the ones named by the pattern:
        //   let {"foo": v1, ...v2} = o;  =/=  const v1 = o.foo; let {...v2} = o;
        testMultiInstructionSimplification(of: { b in
            b.destruct(
                b.createNamedVariable(forBuiltin: "TheObject"), selecting: ["foo"],
                hasRestElement: true)
        })
    }

    @Test func testDestructuringSimplificationWithDefaultValue() {
        // let {"foo": v = 42} = o; The default value is only used if the loaded value is undefined,
        // which would require branching.
        let pattern = objectPattern([("foo", .flatBinding)], hasDefaultValue: true)
        testMultiInstructionSimplification(of: { b in
            let o = b.createNamedVariable(forBuiltin: "TheObject")
            b.destruct(o, using: pattern, defaultValues: [b.loadInt(42)])
        })
    }

    @Test func testDestructuringSimplificationOfNestedPattern() {
        // let {"foo": {"bar": v}} = o;
        let pattern = objectPattern([("foo", .pattern(objectPattern([("bar", .flatBinding)])))])
        testMultiInstructionSimplification(
            of: { b in
                b.destruct(b.createNamedVariable(forBuiltin: "TheObject"), using: pattern)
            },
            into: { b in
                let o = b.createNamedVariable(forBuiltin: "TheObject")
                b.getProperty("bar", of: b.getProperty("foo", of: o))
            })
    }

    @Test func testDestructSimplificationOfArray() {
        // The source has to be a real array, see testDestructuringSimplificationOfUnknownIterable.
        testMultiInstructionSimplification(
            of: { b in
                let a = b.createArray(with: [])
                b.destruct(a, selecting: [0, 1])
            },
            into: { b in
                let a = b.createArray(with: [])
                b.getElement(0, of: a)
                b.getElement(1, of: a)
            })
    }

    @Test func testDestructAndReassignSimplification() {
        testMultiInstructionSimplification(
            of: { b in
                let o = b.createNamedVariable(forBuiltin: "TheObject")
                b.destruct(o, selecting: ["foo", "bar"], into: [b.loadInt(42), b.loadInt(43)])
            },
            into: { b in
                let o = b.createNamedVariable(forBuiltin: "TheObject")
                let v1 = b.loadInt(42)
                let v2 = b.loadInt(43)
                b.reassign(variable: v1, value: b.getProperty("foo", of: o))
                b.reassign(variable: v2, value: b.getProperty("bar", of: o))
            })
    }

    @Test func testDestructAndReassignSimplificationWithObjectRest() {
        // See testDestructuringSimplificationWithObjectRest.
        testMultiInstructionSimplification(of: { b in
            let o = b.createNamedVariable(forBuiltin: "TheObject")
            b.destruct(
                o, selecting: ["foo"], into: [b.loadInt(42), b.loadInt(43)], hasRestElement: true)
        })
    }

    @Test func testDestructAndReassignSimplificationWithArrayRest() {
        // See testDestructuringSimplificationWithArrayRest.
        testMultiInstructionSimplification(of: { b in
            let a = b.createArray(with: [])
            b.destruct(
                a, selecting: [0, 2], into: [b.loadInt(42), b.loadInt(43)], lastIsRest: true)
        })
    }

    @Test func testDestructAndReassignSimplificationOfArray() {
        // The source has to be a real array, see testDestructuringSimplificationOfUnknownIterable.
        testMultiInstructionSimplification(
            of: { b in
                let a = b.createArray(with: [])
                b.destruct(a, selecting: [0, 1], into: [b.loadInt(42), b.loadInt(43)])
            },
            into: { b in
                let a = b.createArray(with: [])
                let v1 = b.loadInt(42)
                let v2 = b.loadInt(43)
                b.reassign(variable: v1, value: b.getElement(0, of: a))
                b.reassign(variable: v2, value: b.getElement(1, of: a))
            })
    }

    @Test func testDestructAndReassignSimplificationOfNestedPattern() {
        // ({"foo": {"bar": v}} = o);
        let pattern = objectPattern([("foo", .pattern(objectPattern([("bar", .flatBinding)])))])
        testMultiInstructionSimplification(
            of: { b in
                let o = b.createNamedVariable(forBuiltin: "TheObject")
                b.destruct(o, using: pattern, into: [b.loadInt(42)])
            },
            into: { b in
                let o = b.createNamedVariable(forBuiltin: "TheObject")
                let v = b.loadInt(42)
                b.reassign(
                    variable: v, value: b.getProperty("bar", of: b.getProperty("foo", of: o)))
            })
    }

    @Test func testDestructAndReassignSimplificationWithMemberTarget() {
        // ({"foo": obj.p, "bar": v} = o). `obj.p` is assigned before `o.bar` is loaded, which is
        // observable if `obj.p` is a setter or if `o` has getters.
        let pattern = objectPattern([("foo", .property("p")), ("bar", .flatBinding)])
        testMultiInstructionSimplification(
            of: { b in
                let o = b.createNamedVariable(forBuiltin: "TheObject")
                let obj = b.createNamedVariable(forBuiltin: "TheTarget")
                b.destruct(o, using: pattern, into: [obj, b.loadInt(42)])
            },
            into: { b in
                let o = b.createNamedVariable(forBuiltin: "TheObject")
                let obj = b.createNamedVariable(forBuiltin: "TheTarget")
                let v = b.loadInt(42)
                b.setProperty("p", of: obj, to: b.getProperty("foo", of: o))
                b.reassign(variable: v, value: b.getProperty("bar", of: o))
            })
    }

    @Test func testDestructAndReassignSimplificationWithComputedAndElementTargets() {
        // ({"foo": obj[k], "bar": arr[0]} = o);
        let pattern = objectPattern([("foo", .computedProperty), ("bar", .element(0))])
        testMultiInstructionSimplification(
            of: { b in
                let o = b.createNamedVariable(forBuiltin: "TheObject")
                let obj = b.createNamedVariable(forBuiltin: "TheTarget")
                let k = b.loadString("prop")
                let arr = b.createArray(with: [])
                b.destruct(o, using: pattern, into: [obj, k, arr])
            },
            into: { b in
                let o = b.createNamedVariable(forBuiltin: "TheObject")
                let obj = b.createNamedVariable(forBuiltin: "TheTarget")
                let k = b.loadString("prop")
                let arr = b.createArray(with: [])
                b.setComputedProperty(k, of: obj, to: b.getProperty("foo", of: o))
                b.setElement(0, of: arr, to: b.getProperty("bar", of: o))
            })
    }

    @Test func testDestructAndReassignSimplificationWithPrivateAndSuperTargets() {
        // ({"foo": this.#p, "bar": super.p, "baz": super[k]} = o);
        let pattern = objectPattern([
            ("foo", .privateProperty("p")),
            ("bar", .superProperty("p")),
            ("baz", .superComputedProperty),
        ])
        testMultiInstructionSimplification(
            of: { b in
                let o = b.createNamedVariable(forBuiltin: "TheObject")
                let k = b.loadString("prop")
                b.buildClassDefinition { cls in
                    cls.addPrivateInstanceProperty("p")
                    cls.addInstanceMethod("m", with: .parameters(n: 0)) { args in
                        b.destruct(o, using: pattern, into: [args[0], k])
                    }
                }
            },
            into: { b in
                let o = b.createNamedVariable(forBuiltin: "TheObject")
                let k = b.loadString("prop")
                b.buildClassDefinition { cls in
                    cls.addPrivateInstanceProperty("p")
                    cls.addInstanceMethod("m", with: .parameters(n: 0)) { args in
                        b.setPrivateProperty("p", of: args[0], to: b.getProperty("foo", of: o))
                        b.setSuperProperty("p", to: b.getProperty("bar", of: o))
                        b.setComputedSuperProperty(k, to: b.getProperty("baz", of: o))
                    }
                }
            })
    }

    @Test func testDestructAndReassignSimplificationOfSourceTarget() {
        // ({"foo": o, "bar": v, "baz": o} = o). The operation evaluates its source only once, so a
        // copy is needed: subsequent loads must read from the copy rather than the reassigned `o`,
        // while all reassignments still write to the original `o`.
        testMultiInstructionSimplification(
            of: { b in
                let o = b.createNamedVariable(forBuiltin: "TheObject")
                b.destruct(o, selecting: ["foo", "bar", "baz"], into: [o, b.loadInt(42), o])
            },
            into: { b in
                let o = b.createNamedVariable(forBuiltin: "TheObject")
                let v = b.loadInt(42)
                let source = b.dup(o)
                b.reassign(variable: o, value: b.getProperty("foo", of: source))
                b.reassign(variable: v, value: b.getProperty("bar", of: source))
                b.reassign(variable: o, value: b.getProperty("baz", of: source))
            })
    }

    @Test func testDestructAndReassignSimplificationOfArraySourceTarget() {
        testMultiInstructionSimplification(
            of: { b in
                let a = b.createArray(with: [b.loadInt(1), b.loadInt(2)])
                let v = b.loadInt(42)
                b.destruct(a, selecting: [0, 1], into: [a, v])
            },
            into: { b in
                let a = b.createArray(with: [b.loadInt(1), b.loadInt(2)])
                let v = b.loadInt(42)
                let source = b.dup(a)
                b.reassign(variable: a, value: b.getElement(0, of: source))
                b.reassign(variable: v, value: b.getElement(1, of: source))
            })
    }

    @Test func testVariableDeduplication() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            var foo = b.createNamedVariable(forBuiltin: "foo")
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(foo)
            let foo2 = b.createNamedVariable(forBuiltin: "foo")
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(foo2)
            var bar = b.createNamedVariable(forBuiltin: "bar")
            evaluator.nextInstructionIsImportant(in: b)
            var cond = b.callFunction(bar)
            evaluator.nextInstructionIsImportant(in: b)
            b.buildIf(cond) {
                let baz = b.createNamedVariable(forBuiltin: "baz")
                evaluator.nextInstructionIsImportant(in: b)
                b.callFunction(baz)
            }
            var baz = b.createNamedVariable(forBuiltin: "baz")
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(baz)

            let originalProgram = b.finalize()

            // Build expected output program.
            foo = b.createNamedVariable(forBuiltin: "foo")
            b.callFunction(foo)
            b.callFunction(foo)
            bar = b.createNamedVariable(forBuiltin: "bar")
            cond = b.callFunction(bar)
            b.buildIf(cond) {
                let baz = b.createNamedVariable(forBuiltin: "baz")
                b.callFunction(baz)
            }
            baz = b.createNamedVariable(forBuiltin: "baz")
            b.callFunction(baz)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testWorkerVariableDeduplication() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            var foo = b.createNamedVariable(forBuiltin: "foo")
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(foo)

            evaluator.nextInstructionIsImportant(in: b)
            b.buildWorkerFunction(with: .parameters(n: 0)) { _ in
                let workerFoo1 = b.createNamedVariable(forBuiltin: "foo")
                evaluator.nextInstructionIsImportant(in: b)
                let cond = b.callFunction(workerFoo1)
                let workerFoo2 = b.createNamedVariable(forBuiltin: "foo")
                evaluator.nextInstructionIsImportant(in: b)
                b.callFunction(workerFoo2)
                evaluator.nextInstructionIsImportant(in: b)
                b.buildIf(cond) {
                    let workerFoo3 = b.createNamedVariable(forBuiltin: "foo")
                    evaluator.nextInstructionIsImportant(in: b)
                    b.callFunction(workerFoo3)
                }
            }

            let outerFoo2 = b.createNamedVariable(forBuiltin: "foo")
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(outerFoo2)

            let originalProgram = b.finalize()

            // Build expected output program.
            foo = b.createNamedVariable(forBuiltin: "foo")
            b.callFunction(foo)

            b.buildWorkerFunction(with: .parameters(n: 0)) { _ in
                let workerFoo = b.createNamedVariable(forBuiltin: "foo")
                let cond = b.callFunction(workerFoo)
                b.callFunction(workerFoo)
                b.buildIf(cond) {
                    b.callFunction(workerFoo)
                }
            }

            b.callFunction(foo)

            let expectedProgram = b.finalize()

            let actualProgram = minimize(
                originalProgram, with: fuzzer, performPostprocessing: false)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testBundleMinimizing() {
        let config = Configuration(logLevel: .error, generateBundle: true)
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(config: config, evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.

            // Script with an important instruction.
            b.emit(BeginBundleScript())
            var foo = b.createNamedVariable(forBuiltin: "foo")
            evaluator.nextInstructionIsImportant(in: b)
            b.callFunction(foo)
            b.emit(EndBundleScript())

            // Script with an unimportant instruction.
            b.emit(BeginBundleScript())
            foo = b.createNamedVariable(forBuiltin: "foo")
            b.callFunction(foo)
            b.emit(EndBundleScript())

            let originalProgram = b.finalize()

            // Build expected output program.

            // Expect only the script with the important instruction to be preserved.
            b.emit(BeginBundleScript())
            foo = b.createNamedVariable(forBuiltin: "foo")
            b.callFunction(foo)
            b.emit(EndBundleScript())

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testPendingModuleMinimization() {
        let config = Configuration(logLevel: .error, generateBundle: true)
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(config: config, evaluator: evaluator)

        fuzzer.sync {
            // Build input program to be minimized.
            var originalProgram: Program
            do {
                let b = fuzzer.makeBuilder()

                let v0 = b.declarePendingBundleModule(name: "module.mjs", exportNames: ["test"])

                b.buildBundleModuleEntryPoint {
                    let i = b.loadInt(42)
                    evaluator.nextInstructionIsImportant(in: b)
                    b.unary(.BitwiseNot, i)
                }

                b.buildPendingBundleModule(moduleVariable: v0) {
                    let v1 = b.loadInt(1337)
                    b.exportVariables(variables: [v1], exportNames: ["test"])
                }

                originalProgram = b.finalize()
            }

            // Build expected output program.
            var expectedProgram: Program
            do {
                let b = fuzzer.makeBuilder()

                b.buildBundleModuleEntryPoint {
                    let i = b.loadInt(42)
                    b.unary(.BitwiseNot, i)
                }

                expectedProgram = b.finalize()
            }

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testGuardedOperationSimplification() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            let o = b.createNamedVariable(forBuiltin: "o")
            let f = b.createNamedVariable(forBuiltin: "f")
            let v = b.loadInt(42)
            b.setProperty("p1", of: o, to: v, guard: true)
            b.setElement(1, of: o, to: v, guard: true)
            b.setComputedProperty(b.loadString("p2"), of: o, to: v, guard: true)
            b.updateElement(2, of: o, with: v, using: .Add, guard: true)
            b.updateComputedProperty(b.loadString("p3"), of: o, with: v, using: .Add, guard: true)
            b.callFunction(f, guard: true)
            b.callMethod("m", on: o, guard: true)

            // Make sure that none of the operations are removed.
            evaluator.operationsAreImportant([
                SetProperty.self, SetElement.self, SetComputedProperty.self,
                UpdateElement.self, UpdateComputedProperty.self,
                CallFunction.self,
                CallMethod.self,
            ])

            let originalProgram = b.finalize()

            // Perform minimization.
            // We then expect to have the same types of operations, but no guarded ones.
            let minimizedProgram = minimize(originalProgram, with: fuzzer)
            #expect(originalProgram.size == minimizedProgram.size)

            let numGuardableOperationsBefore = originalProgram.code.filter({
                $0.op is GuardableOperation
            }).count
            let numGuardableOperationsAfter = minimizedProgram.code.filter({
                $0.op is GuardableOperation
            }).count
            #expect(numGuardableOperationsBefore == numGuardableOperationsAfter)

            let operationTypesBefore = originalProgram.code.map({ $0.op.name })
            let operationTypesAfter = minimizedProgram.code.map({ $0.op.name })
            #expect(operationTypesBefore == operationTypesAfter)

            let numGuardedOperationsBefore = originalProgram.code.filter({ $0.isGuarded }).count
            let numGuardedOperationsAfter = minimizedProgram.code.filter({ $0.isGuarded }).count
            #expect(numGuardedOperationsBefore == 7)
            #expect(numGuardedOperationsAfter == 0)
        }
    }

    @Test func testOptionalOperationSimplification() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            let o = b.createNamedVariable(forBuiltin: "o")
            let f = b.createNamedVariable(forBuiltin: "f")
            b.getProperty("p1", of: o, isReceiverOptional: true)
            b.getElement(2, of: o, isReceiverOptional: true)
            b.getComputedProperty(b.loadString("p3"), of: o, isReceiverOptional: true)
            b.deleteProperty("p4", of: o, isReceiverOptional: true)
            b.deleteElement(5, of: o, isReceiverOptional: true)
            b.deleteComputedProperty(b.loadString("p6"), of: o, isReceiverOptional: true)
            b.callFunction(f, isCallOptional: true)
            b.callMethod("m", on: o, isReceiverOptional: true)

            // Make sure that none of the operations are removed.
            evaluator.operationsAreImportant([
                GetProperty.self, GetElement.self, GetComputedProperty.self,
                DeleteProperty.self, DeleteElement.self, DeleteComputedProperty.self,
                CallFunction.self, CallMethod.self,
            ])

            let originalProgram = b.finalize()

            // Perform minimization.
            // We then expect to have the same types of operations, but no optional ones.
            let minimizedProgram = minimize(originalProgram, with: fuzzer)
            #expect(originalProgram.size == minimizedProgram.size)

            let numOptionalOperationsBefore = originalProgram.code.filter({
                ($0.op as? ReceiverOptionalOperation)?.isReceiverOptional == true
                    || ($0.op as? CallOptionalOperation)?.isCallOptional == true
            }).count
            let numOptionalOperationsAfter = minimizedProgram.code.filter({
                ($0.op as? ReceiverOptionalOperation)?.isReceiverOptional == true
                    || ($0.op as? CallOptionalOperation)?.isCallOptional == true
            }).count
            #expect(numOptionalOperationsBefore == 8)
            #expect(numOptionalOperationsAfter == 0)

            let operationTypesBefore = originalProgram.code.map({ $0.op.name })
            let operationTypesAfter = minimizedProgram.code.map({ $0.op.name })
            #expect(operationTypesBefore == operationTypesAfter)
        }
    }

    func runWasmMinimization(
        program: (MinimizerTests.EvaluatorForMinimizationTests, ProgramBuilder) ->
            ProgramBuilder.WasmModule, minified: (ProgramBuilder) -> ProgramBuilder.WasmModule
    ) throws {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            let originalModule = program(evaluator, b)
            evaluator.nextInstructionIsImportant(in: b)
            let exports = originalModule.loadExports()
            evaluator.nextInstructionIsImportant(in: b)
            b.callMethod(originalModule.getExportedMethod(at: 0), on: exports)
            let originalProgram = b.finalize()

            let minifiedModule = minified(b)
            let minifiedExports = minifiedModule.loadExports()
            b.callMethod(minifiedModule.getExportedMethod(at: 0), on: minifiedExports)

            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    // Test removing unneeded WasmBeginCatchAll blocks.
    @Test func testWasmCatchAllMinimization() throws {
        try runWasmMinimization { evaluator, b in
            return b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [] => [.wasmi64]) { function, _, _ in
                    // Mark the try instruction as important (the next instruction is the signature).
                    evaluator.instructionNIsImportant(in: b, n: 2)
                    function.wasmBuildLegacyTryVoid { label in
                        let val = function.consti64(42)
                        evaluator.nextInstructionIsImportant(in: b)
                        function.wasmReturn(val)
                    } catchAllBody: { label in
                        function.wasmReturn(function.consti64(-1))
                    }
                    return [function.consti64(-1)]
                }
            }

        } minified: { b in
            return b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [] => [.wasmi64]) { function, _, _ in
                    function.wasmBuildLegacyTryVoid { label in
                        function.wasmReturn(function.consti64(42))
                    }
                    return [function.consti64(-1)]
                }
            }
        }
    }

    // Test removing unneeded WasmBeginCatch blocks.
    @Test func testWasmCatchMinimization() throws {
        try runWasmMinimization { evaluator, b in
            return b.buildWasmModule { wasmModule in
                let tag = wasmModule.addTag(parameterTypes: [])
                let irrelevantTag = wasmModule.addTag(parameterTypes: [])
                wasmModule.addWasmFunction(with: [] => [.wasmi64]) { function, _, _ in
                    evaluator.nextInstructionIsImportant(in: b)
                    function.wasmBuildLegacyTryVoid(
                        body: { label in
                            evaluator.nextInstructionIsImportant(in: b)
                            function.WasmBuildThrow(tag: tag, inputs: [])
                            // Mark teh first catch as important.
                            evaluator.nextInstructionIsImportant(in: b)
                        },
                        catchClauses: [
                            (
                                tag: tag,
                                body: { _, _, _ in
                                    let val = function.consti64(42)
                                    evaluator.nextInstructionIsImportant(in: b)
                                    function.wasmReturn(val)
                                }
                            ),
                            (tag: irrelevantTag, body: { _, _, _ in }),
                        ])
                    return [function.consti64(-1)]
                }
            }

        } minified: { b in
            return b.buildWasmModule { wasmModule in
                let tag = wasmModule.addTag(parameterTypes: [])
                wasmModule.addWasmFunction(with: [] => [.wasmi64]) { function, _, _ in
                    function.wasmBuildLegacyTryVoid(
                        body: { label in
                            function.WasmBuildThrow(tag: tag, inputs: [])
                        },
                        catchClauses: [
                            (
                                tag: tag,
                                body: { _, _, _ in
                                    function.wasmReturn(function.consti64(42))
                                }
                            )
                        ])
                    return [function.consti64(-1)]
                }
            }
        }
    }

    // Test removing the try block but keeping its inner instructions (the return statement here).
    @Test func testWasmTryMinimizationKeepBody() throws {
        try runWasmMinimization { evaluator, b in
            return b.buildWasmModule { wasmModule in
                let tag = wasmModule.addTag(parameterTypes: [])
                wasmModule.addWasmFunction(with: [] => [.wasmi64]) { function, _, _ in
                    function.wasmBuildLegacyTryVoid(
                        body: { label in
                            let val = function.consti64(42)
                            evaluator.nextInstructionIsImportant(in: b)
                            function.wasmReturn(val)
                        },
                        catchClauses: [(tag: tag, body: { _, _, _ in function.wasmUnreachable() })])
                    return [function.consti64(-1)]
                }
            }

        } minified: { b in
            return b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [] => [.wasmi64]) { function, _, _ in
                    function.wasmReturn(function.consti64(42))
                    return [function.consti64(-1)]
                }
            }
        }
    }

    // Test removing the whole try-catch block including all statements.
    @Test func testWasmTryMinimizationAll() throws {
        try runWasmMinimization { evaluator, b in
            return b.buildWasmModule { wasmModule in
                let tag = wasmModule.addTag(parameterTypes: [])
                wasmModule.addWasmFunction(with: [] => [.wasmi64]) { function, _, _ in
                    function.wasmBuildLegacyTryVoid(
                        body: { _ in function.wasmReturn(function.consti64(123)) },
                        catchClauses: [(tag: tag, body: { _, _, _ in function.wasmUnreachable() })])
                    evaluator.nextInstructionIsImportant(in: b)
                    return [function.consti64(42)]
                }
            }

        } minified: { b in
            return b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [] => [.wasmi64]) { function, _, _ in
                    return [function.consti64(42)]
                }
            }
        }
    }

    @Test func testWasmIfElseMinimizationVoidRemoveIfElseKeepContents() throws {
        try runWasmMinimization { evaluator, b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => []) { function, label, args in
                    function.wasmBuildIfElse(args[0], signature: [] => []) { _, _ in
                        evaluator.nextInstructionIsImportant(in: b)
                        function.consti64(43)
                    } elseBody: { _, _ in
                        evaluator.nextInstructionIsImportant(in: b)
                        function.consti64(42)
                    }
                    return []
                }
            }

        } minified: { b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => []) { function, label, args in
                    function.consti64(43)
                    function.consti64(42)
                    return []
                }
            }
        }
    }

    @Test func testWasmIfElseMinimizationVoidRemoveElse() throws {
        try runWasmMinimization { evaluator, b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    evaluator.nextInstructionIsImportant(in: b)
                    function.wasmBuildIfElse(
                        args[0], signature: [.wasmi32] => [], args: args, inverted: false
                    ) { label, ifArgs in
                        evaluator.nextInstructionIsImportant(in: b)
                        let sum = function.wasmi32BinOp(args[0], ifArgs[0], binOpKind: .Add)
                        evaluator.nextInstructionIsImportant(in: b)
                        function.wasmReturn(sum)
                    } elseBody: { label, elseArgs in
                        function.wasmUnreachable()
                    }
                    return [function.consti32(-1)]
                }
            }

        } minified: { b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    function.wasmBuildIfElse(
                        args[0], signature: [.wasmi32] => [], args: args, inverted: false
                    ) { label, ifArgs in
                        let sum = function.wasmi32BinOp(args[0], ifArgs[0], binOpKind: .Add)
                        function.wasmReturn(sum)
                    }
                    return [function.consti32(-1)]
                }
            }
        }
    }

    @Test func testWasmIfElseMinimizationVoidRemoveIfKeepElse() throws {
        try runWasmMinimization { evaluator, b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    evaluator.operationIsImportant(WasmBeginIf.self)
                    function.wasmBuildIfElse(
                        args[0], signature: [.wasmi32] => [], args: args, inverted: false
                    ) { _, _ in
                        function.wasmUnreachable()
                    } elseBody: { label, elseArgs in
                        evaluator.nextInstructionIsImportant(in: b)
                        let sum = function.wasmi32BinOp(args[0], elseArgs[0], binOpKind: .Add)
                        evaluator.nextInstructionIsImportant(in: b)
                        function.wasmReturn(sum)
                    }
                    return [function.consti32(-1)]
                }
            }

        } minified: { b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    function.wasmBuildIfElse(
                        args[0], signature: [.wasmi32] => [], args: args, inverted: true
                    ) { label, ifArgs in
                        let sum = function.wasmi32BinOp(args[0], ifArgs[0], binOpKind: .Add)
                        function.wasmReturn(sum)
                    }
                    return [function.consti32(-1)]
                }
            }
        }
    }

    @Test func testWasmIfElseMinimizationWithResult() throws {
        try runWasmMinimization { evaluator, b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let results = function.wasmBuildIfElseWithResult(
                        args[0], signature: [.wasmi32] => [.wasmi32], args: [function.consti32(10)]
                    ) { label, args in
                        evaluator.nextInstructionIsImportant(in: b)
                        let a = function.consti32(42)
                        evaluator.nextInstructionIsImportant(in: b)
                        return [function.wasmi32BinOp(a, args[0], binOpKind: .Add)]
                    } elseBody: { label, args in
                        return [function.consti32(123)]
                    }
                    return results
                }
            }

        } minified: { b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let b = function.consti32(10)
                    let a = function.consti32(42)
                    return [function.wasmi32BinOp(a, b, binOpKind: .Add)]
                }
            }
        }
    }

    @Test func testWasmIfElseMinimizationWithResultKeepElse() throws {
        try runWasmMinimization { evaluator, b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let results = function.wasmBuildIfElseWithResult(
                        args[0], signature: [.wasmi32] => [.wasmi32], args: [function.consti32(10)]
                    ) { label, args in
                        return [function.consti32(123)]
                    } elseBody: { label, args in
                        evaluator.nextInstructionIsImportant(in: b)
                        let a = function.consti32(42)
                        evaluator.nextInstructionIsImportant(in: b)
                        return [function.wasmi32BinOp(a, args[0], binOpKind: .Add)]
                    }
                    return results
                }
            }

        } minified: { b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let b = function.consti32(10)
                    let a = function.consti32(42)
                    return [function.wasmi32BinOp(a, b, binOpKind: .Add)]
                }
            }
        }
    }

    // Test that we don't remove an if-else if the label is used.
    @Test func testWasmIfElseMinimizationWithResultButLabelUsedInIf() throws {
        try runWasmMinimization { evaluator, b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let results = function.wasmBuildIfElseWithResult(
                        args[0], signature: [.wasmi32] => [.wasmi32], args: [function.consti32(10)]
                    ) { label, args in
                        evaluator.nextInstructionIsImportant(in: b)
                        function.wasmBranch(to: label, args: args)
                        return [args[0]]
                    } elseBody: { label, args in
                        return [function.consti32(123)]
                    }
                    return results
                }
            }

        } minified: { b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let results = function.wasmBuildIfElseWithResult(
                        args[0], signature: [.wasmi32] => [.wasmi32], args: [function.consti32(10)]
                    ) { label, args in
                        function.wasmBranch(to: label, args: args)
                        return [args[0]]
                    } elseBody: { label, args in
                        return [function.consti32(123)]
                    }
                    return results
                }
            }
        }
    }

    // Test that we don't remove an if-else if the label is used.
    @Test func testWasmIfElseMinimizationWithResultButLabelUsedInElse() throws {
        try runWasmMinimization { evaluator, b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let results = function.wasmBuildIfElseWithResult(
                        args[0], signature: [.wasmi32] => [.wasmi32], args: [function.consti32(10)]
                    ) { label, args in
                        return [function.consti32(123)]
                    } elseBody: { label, args in
                        evaluator.nextInstructionIsImportant(in: b)
                        function.wasmBranch(to: label, args: args)
                        return [args[0]]
                    }
                    return results
                }
            }

        } minified: { b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let results = function.wasmBuildIfElseWithResult(
                        args[0], signature: [.wasmi32] => [.wasmi32], args: [function.consti32(10)]
                    ) { label, args in
                        return [function.consti32(123)]
                    } elseBody: { label, args in
                        function.wasmBranch(to: label, args: args)
                        return [args[0]]
                    }
                    return results
                }
            }
        }
    }

    @Test func testWasmIfElseMinimizationWithResultPassingThroughInputInIf() throws {
        try runWasmMinimization { evaluator, b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let results = function.wasmBuildIfElseWithResult(
                        args[0], signature: [.wasmi32] => [.wasmi32, .wasmi32],
                        args: [function.consti32(10)]
                    ) { label, args in
                        evaluator.nextInstructionIsImportant(in: b)
                        return [args[0], function.consti32(123)]
                    } elseBody: { label, args in
                        return [args[0], args[0]]
                    }
                    evaluator.nextInstructionIsImportant(in: b)
                    return [function.wasmi32BinOp(results[0], results[1], binOpKind: .Add)]
                }
            }

        } minified: { b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let a = function.consti32(10)
                    let b = function.consti32(123)
                    return [function.wasmi32BinOp(a, b, binOpKind: .Add)]
                }
            }
        }
    }

    @Test func testWasmIfElseMinimizationWithResultPassingThroughInputInElse() throws {
        try runWasmMinimization { evaluator, b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let results = function.wasmBuildIfElseWithResult(
                        args[0], signature: [.wasmi32] => [.wasmi32, .wasmi32],
                        args: [function.consti32(10)]
                    ) { label, args in
                        return [args[0], args[0]]
                    } elseBody: { label, args in
                        evaluator.nextInstructionIsImportant(in: b)
                        return [args[0], function.consti32(123)]
                    }
                    evaluator.nextInstructionIsImportant(in: b)
                    return [function.wasmi32BinOp(results[0], results[1], binOpKind: .Add)]
                }
            }

        } minified: { b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let a = function.consti32(10)
                    let b = function.consti32(123)
                    return [function.wasmi32BinOp(a, b, binOpKind: .Add)]
                }
            }
        }
    }

    @Test func testWasmBlockMinimization() throws {
        try runWasmMinimization { evaluator, b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let results = function.wasmBuildBlockWithResults(
                        with: [.wasmi32, .wasmi32] => [.wasmi32, .wasmi32],
                        args: [args[0], function.consti32(10)]
                    ) { label, blockArgs in
                        evaluator.nextInstructionIsImportant(in: b)
                        let sum = function.wasmi32BinOp(blockArgs[0], blockArgs[1], binOpKind: .Add)
                        return [sum, blockArgs[1]]
                    }
                    evaluator.nextInstructionIsImportant(in: b)
                    return [function.wasmi32BinOp(results[0], results[1], binOpKind: .Mul)]
                }
            }

        } minified: { b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let const10 = function.consti32(10)
                    let sum = function.wasmi32BinOp(args[0], const10, binOpKind: .Add)
                    return [function.wasmi32BinOp(sum, const10, binOpKind: .Mul)]
                }
            }
        }
    }

    // Don't minimize the block if the label is used by an important instruction.
    @Test func testWasmBlockMinimizationLabelUsed() throws {
        try runWasmMinimization { evaluator, b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let results = function.wasmBuildBlockWithResults(
                        with: [.wasmi32, .wasmi32] => [.wasmi32, .wasmi32],
                        args: [args[0], function.consti32(10)]
                    ) { label, blockArgs in
                        evaluator.nextInstructionIsImportant(in: b)
                        function.wasmBranch(to: label, args: blockArgs)
                        return blockArgs
                    }
                    evaluator.nextInstructionIsImportant(in: b)
                    return [function.wasmi32BinOp(results[0], results[1], binOpKind: .Mul)]
                }
            }

        } minified: { b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let results = function.wasmBuildBlockWithResults(
                        with: [.wasmi32, .wasmi32] => [.wasmi32, .wasmi32],
                        args: [args[0], function.consti32(10)]
                    ) { label, blockArgs in
                        function.wasmBranch(to: label, args: blockArgs)
                        return blockArgs
                    }
                    return [function.wasmi32BinOp(results[0], results[1], binOpKind: .Mul)]
                }
            }
        }
    }

    @Test func testWasmLoopMinimization() throws {
        try runWasmMinimization { evaluator, b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let results = function.wasmBuildLoop(
                        with: [.wasmi32, .wasmi32] => [.wasmi32, .wasmi32],
                        args: [args[0], function.consti32(10)]
                    ) { label, blockArgs in
                        evaluator.nextInstructionIsImportant(in: b)
                        let sum = function.wasmi32BinOp(blockArgs[0], blockArgs[1], binOpKind: .Add)
                        return [sum, blockArgs[1]]
                    }
                    evaluator.nextInstructionIsImportant(in: b)
                    return [function.wasmi32BinOp(results[0], results[1], binOpKind: .Mul)]
                }
            }

        } minified: { b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let const10 = function.consti32(10)
                    let sum = function.wasmi32BinOp(args[0], const10, binOpKind: .Add)
                    return [function.wasmi32BinOp(sum, const10, binOpKind: .Mul)]
                }
            }
        }
    }

    @Test func testWasmTryTableMinimization() throws {
        try runWasmMinimization { evaluator, b in
            b.buildWasmModule { wasmModule in
                let tag = wasmModule.addTag(parameterTypes: [.wasmi32])
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let results = function.wasmBuildTryTable(
                        with: [.wasmi32, .wasmi32] => [.wasmi32, .wasmi32],
                        args: [args[0], function.consti32(10), tag, label],
                        catches: [.NoRef]
                    ) { _, blockArgs in
                        evaluator.nextInstructionIsImportant(in: b)
                        let sum = function.wasmi32BinOp(blockArgs[0], blockArgs[1], binOpKind: .Add)
                        return [sum, blockArgs[1]]
                    }
                    evaluator.nextInstructionIsImportant(in: b)
                    return [function.wasmi32BinOp(results[0], results[1], binOpKind: .Mul)]
                }
            }

        } minified: { b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let const10 = function.consti32(10)
                    let sum = function.wasmi32BinOp(args[0], const10, binOpKind: .Add)
                    return [function.wasmi32BinOp(sum, const10, binOpKind: .Mul)]
                }
            }
        }
    }

    @Test func testWasmTryDelegateMinimization() throws {
        try runWasmMinimization { evaluator, b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let results = function.wasmBuildLegacyTryDelegateWithResult(
                        with: [.wasmi32, .wasmi32] => [.wasmi32, .wasmi32],
                        args: [args[0], function.consti32(10)],
                        body: { _, blockArgs in
                            evaluator.nextInstructionIsImportant(in: b)
                            let sum = function.wasmi32BinOp(
                                blockArgs[0], blockArgs[1], binOpKind: .Add)
                            return [sum, blockArgs[1]]
                        },
                        delegate: label)
                    evaluator.nextInstructionIsImportant(in: b)
                    return [function.wasmi32BinOp(results[0], results[1], binOpKind: .Mul)]
                }
            }

        } minified: { b in
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, label, args in
                    let const10 = function.consti32(10)
                    let sum = function.wasmi32BinOp(args[0], const10, binOpKind: .Add)
                    return [function.wasmi32BinOp(sum, const10, binOpKind: .Mul)]
                }
            }
        }
    }

    @Test func testWasmDataflowMinimization() throws {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            do {
                let module = b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmi64]) { function, label, args in
                        evaluator.nextInstructionIsImportant(in: b)
                        let val = function.consti64(42)
                        // We would expect this to be removed by the DataflowSimplifier
                        let absVal = function.wasmi64UnOp(val, unOpKind: .Clz)
                        evaluator.nextInstructionIsImportant(in: b)
                        return [absVal]
                    }
                    wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, label, args in
                        evaluator.nextInstructionIsImportant(in: b)
                        let valA = function.consti64(42)
                        let valB = function.consti64(43)
                        // We cannot remove this with the DataflowSimplifier as the input types don't match the output type.
                        let testVal = function.wasmi64CompareOp(valA, valB, using: .Eq)
                        evaluator.nextInstructionIsImportant(in: b)
                        return [testVal]
                    }
                }

                evaluator.nextInstructionIsImportant(in: b)
                let exports = module.loadExports()
                evaluator.nextInstructionIsImportant(in: b)
                b.callMethod(module.getExportedMethod(at: 0), on: exports)
            }
            let originalProgram = b.finalize()

            // Build expected output program.
            do {
                let module = b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmi64]) { function, label, args in
                        return [function.consti64(42)]
                    }
                    wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, label, args in
                        let valA = function.consti64(42)
                        let valB = function.consti64(43)
                        let testVal = function.wasmi64CompareOp(valA, valB, using: .Eq)
                        return [testVal]
                    }
                }

                let exports = module.loadExports()
                b.callMethod(module.getExportedMethod(at: 0), on: exports)
            }
            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testWasmStartFunctionMinimization() throws {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            do {
                b.emit(BeginWasmModule())
                let module = b.currentWasmModule
                let startFunc = module.addWasmFunction(with: [] => []) { function, label, args in
                    return []
                }
                b.emit(EndWasmModule(hasStartFunction: true), withInputs: [startFunc])
                evaluator.nextInstructionIsImportant(in: b)
                module.loadExports()
            }
            let originalProgram = b.finalize()

            do {
                b.emit(BeginWasmModule())
                let module = b.currentWasmModule
                b.emit(EndWasmModule(hasStartFunction: false))
                module.loadExports()
            }
            let expectedProgram = b.finalize()

            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testWasmTypeGroupUnusedType() throws {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            do {
                let typeGroup = b.wasmDefineTypeGroup {
                    return [
                        b.wasmDefineArrayType(elementType: .wasmi32, mutability: true),
                        b.wasmDefineArrayType(elementType: .wasmi64, mutability: true),
                    ]
                }

                // This unused type group should also get removed.
                b.wasmDefineTypeGroup {
                    return [
                        b.wasmDefineArrayType(elementType: .wasmi32, mutability: true)
                    ]
                }

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, label, args in
                        let constOne = function.consti32(1)
                        let constZero = function.consti32(0)
                        evaluator.nextInstructionIsImportant(in: b)
                        let array = function.wasmArrayNewDefault(
                            arrayType: typeGroup[0], size: constOne)
                        // Not important array, this should make the second type unused and then being
                        // removed from the type group.
                        let _ = function.wasmArrayNewDefault(
                            arrayType: typeGroup[1], size: constOne)
                        evaluator.nextInstructionIsImportant(in: b)
                        let element = function.wasmArrayGet(array: array, index: constZero)
                        evaluator.nextInstructionIsImportant(in: b)
                        return [element]
                    }
                }
            }
            let originalProgram = b.finalize()

            // Build expected output program.
            do {
                let typeGroup = b.wasmDefineTypeGroup {
                    return [b.wasmDefineArrayType(elementType: .wasmi32, mutability: true)]
                }

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, label, args in
                        let constOne = function.consti32(1)
                        let constZero = function.consti32(0)
                        let array = function.wasmArrayNewDefault(
                            arrayType: typeGroup[0], size: constOne)
                        let element = function.wasmArrayGet(array: array, index: constZero)
                        return [element]
                    }
                }
            }
            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testWasmTypeGroupUnusedSubType() throws {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            do {
                let typeGroup = b.wasmDefineTypeGroup {
                    let v0 = b.wasmDefineArrayType(elementType: .wasmi32, mutability: true)
                    let v1 = b.wasmDefineArrayType(
                        elementType: .wasmi32, mutability: true, superTypeDef: v0)
                    return [v0, v1]
                }

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, label, args in
                        let constOne = function.consti32(1)
                        let constZero = function.consti32(0)
                        evaluator.nextInstructionIsImportant(in: b)
                        let array = function.wasmArrayNewDefault(
                            arrayType: typeGroup[0], size: constOne)
                        // Not important array, this should make the sub type unused and then being
                        // removed from the type group.
                        let _ = function.wasmArrayNewDefault(
                            arrayType: typeGroup[1], size: constOne)
                        evaluator.nextInstructionIsImportant(in: b)
                        let element = function.wasmArrayGet(array: array, index: constZero)
                        evaluator.nextInstructionIsImportant(in: b)
                        return [element]
                    }
                }
            }
            let originalProgram = b.finalize()

            // Build expected output program.
            do {
                let typeGroup = b.wasmDefineTypeGroup {
                    return [b.wasmDefineArrayType(elementType: .wasmi32, mutability: true)]
                }

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, label, args in
                        let constOne = function.consti32(1)
                        let constZero = function.consti32(0)
                        let array = function.wasmArrayNewDefault(
                            arrayType: typeGroup[0], size: constOne)
                        let element = function.wasmArrayGet(array: array, index: constZero)
                        return [element]
                    }
                }
            }
            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testWasmTypeGroupUnusedSuperType() throws {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            do {
                let typeGroup = b.wasmDefineTypeGroup {
                    let v0 = b.wasmDefineArrayType(elementType: .wasmi32, mutability: true)
                    let v1 = b.wasmDefineArrayType(
                        elementType: .wasmi32, mutability: true, superTypeDef: v0)
                    return [v0, v1]
                }

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, label, args in
                        let constOne = function.consti32(1)
                        let constZero = function.consti32(0)
                        // Not important array, this should make the super type unused and then being
                        // removed from the type group, because the sub type is the only user of the
                        // super type.
                        let _ = function.wasmArrayNewDefault(
                            arrayType: typeGroup[0], size: constOne)
                        evaluator.nextInstructionIsImportant(in: b)
                        let array = function.wasmArrayNewDefault(
                            arrayType: typeGroup[1], size: constOne)
                        evaluator.nextInstructionIsImportant(in: b)
                        let element = function.wasmArrayGet(array: array, index: constZero)
                        evaluator.nextInstructionIsImportant(in: b)
                        return [element]
                    }
                }
            }
            let originalProgram = b.finalize()

            // Build expected output program.
            do {
                let typeGroup = b.wasmDefineTypeGroup {
                    return [b.wasmDefineArrayType(elementType: .wasmi32, mutability: true)]
                }

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, label, args in
                        let constOne = function.consti32(1)
                        let constZero = function.consti32(0)
                        let array = function.wasmArrayNewDefault(
                            arrayType: typeGroup[0], size: constOne)
                        let element = function.wasmArrayGet(array: array, index: constZero)
                        return [element]
                    }
                }
            }
            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testWasmTypeGroupTypeOnlyUsedInDependency() throws {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            do {
                let typeGroup = b.wasmDefineTypeGroup {
                    // This signature is only used by the structType which is exposed from this type
                    // group and then used in the struct.new_default inside the wasm function. Still,
                    // due to this indirect usage it must still be kept alive.
                    let signature = b.wasmDefineSignatureType(
                        signature: [.wasmi32] => [.wasmi32], indexTypes: [])
                    let structType = b.wasmDefineStructType(
                        fields: [
                            .init(type: .anyIndexRef, mutability: true)
                        ],
                        indexTypes: [signature])
                    return [signature, structType]
                }

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmAnyRef()]) {
                        function, label, args in
                        evaluator.nextInstructionIsImportant(in: b)
                        return [function.wasmStructNewDefault(structType: typeGroup[1])]
                    }
                }
            }
            let originalProgram = b.finalize()

            // Build expected output program.
            do {
                let typeGroup = b.wasmDefineTypeGroup {
                    let signature = b.wasmDefineSignatureType(
                        signature: [.wasmi32] => [.wasmi32], indexTypes: [])
                    let structType = b.wasmDefineStructType(
                        fields: [
                            .init(type: .anyIndexRef, mutability: true)
                        ],
                        indexTypes: [signature])
                    return [signature, structType]
                }

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmAnyRef()]) {
                        function, label, args in
                        return [function.wasmStructNewDefault(structType: typeGroup[1])]
                    }
                }
            }
            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testWasmTypeGroupNestedTypesAndTypeGroupDependencies() throws {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            do {
                let typeGroupA = b.wasmDefineTypeGroup {
                    return [
                        // Not used at all.
                        b.wasmDefineArrayType(elementType: .wasmf64, mutability: true),
                        // Used by typeGroupB in type that is used in important instruction.
                        b.wasmDefineArrayType(elementType: .wasmi32, mutability: true),
                        // Used by typeGroupB for a type that is not used in an important instruction.
                        b.wasmDefineArrayType(elementType: .wasmi64, mutability: true),
                    ]
                }
                let typeGroupB = b.wasmDefineTypeGroup {
                    return [
                        // Only used by an unimportant instruction.
                        b.wasmDefineArrayType(
                            elementType: .anyNonNullableIndexRef, mutability: false,
                            indexType: typeGroupA[2]),
                        // Needed for an important instruction, shall not be removed.
                        b.wasmDefineArrayType(
                            elementType: .anyIndexRef, mutability: true,
                            indexType: typeGroupA[1]),
                    ]
                }

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => []) { function, _, _ in
                        let constOne = function.consti32(1)
                        evaluator.nextInstructionIsImportant(in: b)
                        function.wasmArrayNewDefault(arrayType: typeGroupB[1], size: constOne)
                        function.wasmArrayNewDefault(arrayType: typeGroupB[0], size: constOne)
                        return []
                    }
                }
            }
            let originalProgram = b.finalize()

            // Build expected output program.
            do {
                let typeGroupA = b.wasmDefineTypeGroup {
                    return [b.wasmDefineArrayType(elementType: .wasmi32, mutability: true)]
                }
                let typeGroupB = b.wasmDefineTypeGroup {
                    return [
                        b.wasmDefineArrayType(
                            elementType: .anyIndexRef, mutability: true,
                            indexType: typeGroupA[0])
                    ]
                }

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => []) { function, _, _ in
                        let constOne = function.consti32(1)
                        function.wasmArrayNewDefault(arrayType: typeGroupB[0], size: constOne)
                        return []
                    }
                }
            }
            let expectedProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    // A mock evaluator that can be configured to treat selected instructions as important, causing them to not be minimized away.
    class EvaluatorForMinimizationTests: ProgramEvaluator {
        /// An abstract instruction used to identify the instructions that are important and should be kept.
        /// An abstract instruction contains the FuzzIL operation together with the number of inputs and outputs, but not the concrete variables as those will change during minimization.
        /// The operations of an AbstractInstruction are compared using their identity. This prevents any modifications to those operations by the minimizer.
        struct AbstractInstruction: Hashable {
            let op: Fuzzilli.Operation
            let numInouts: Int

            init(from concreteInstruction: Fuzzilli.Instruction) {
                self.op = concreteInstruction.op
                self.numInouts = concreteInstruction.numInouts
            }

            func hash(into hasher: inout Hasher) {
                hasher.combine(ObjectIdentifier(op))
                hasher.combine(numInouts)
            }

            static func == (lhs: AbstractInstruction, rhs: AbstractInstruction) -> Bool {
                return lhs.op === rhs.op && lhs.numInouts == rhs.numInouts
            }
        }

        /// The (abstract) instructions that are important and must not be removed.
        var importantInstructions = Set<AbstractInstruction>()

        /// The initial indices of the important instructions. Set through nextInstructionIsImportant during program building.
        var initialIndicesOfTheImportantInstructions = [Int]()

        /// In addition to the important instructions, we can also mark certain types of operations as important, preventing them from being modified.
        /// The evaluator only verifies that the sum of all important operations does not decrease. Otherwise, any form of instruction reordering, in particular inlining, would be prevented.
        var importantOperations = Set<String>()

        /// For testing inlining, it may be necessary to force return instructions to be kept as long as the surrounding function still exists. Setting this flag achieves this.
        var keepReturnsInFunctions = false

        /// The program currently being evaluated.
        var currentProgram = Program(isBundle: false)

        /// The reference program against which reductions are performed.
        /// At the start, this is the original program. After a successful reduction, it is replaced by the current program.
        var referenceProgram = Program(isBundle: false)

        func nextInstructionIsImportant(in b: ProgramBuilder) {
            initialIndicesOfTheImportantInstructions.append(b.indexOfNextInstruction())
        }

        func instructionNIsImportant(in b: ProgramBuilder, n: Int) {
            initialIndicesOfTheImportantInstructions.append(b.indexOfNextInstruction() + n - 1)
        }

        func operationIsImportant(_ op: Fuzzilli.Operation.Type) {
            importantOperations.insert(op.name)
        }

        func operationsAreImportant(_ ops: [Fuzzilli.Operation.Type]) {
            for op in ops {
                operationIsImportant(op)
            }
        }

        func setOriginalProgram(_ program: Program) {
            referenceProgram = program

            // Extract the important instructions from the original program.
            for idx in initialIndicesOfTheImportantInstructions {
                let concreteInstr = program.code[idx]
                let abstractInstr = AbstractInstruction(from: concreteInstr)
                assert(!importantInstructions.contains(abstractInstr))
                importantInstructions.insert(abstractInstr)
            }
        }

        func evaluate(_ execution: Execution) -> ProgramAspects? {
            return nil
        }

        func evaluateCrash(_ execution: Execution) -> ProgramAspects? {
            return nil
        }

        func hasAspects(_ execution: Execution, _ aspects: ProgramAspects) -> Bool {
            // Check if any important instructions were removed, and if yes return false.

            var numImportantOperationsBefore = 0
            var numImportantOperationsAfter = 0
            var numReturnsBefore = 0
            var numReturnsAfter = 0
            var numFunctionsBefore = 0
            var numFunctionsAfter = 0
            let numImportantInstructionsBefore = importantInstructions.count
            var numImportantInstructionsAfter = 0

            for instr in referenceProgram.code {
                if instr.op is BeginAnyFunction {
                    numFunctionsBefore += 1
                } else if instr.op is Return {
                    numReturnsBefore += 1
                }

                if importantOperations.contains(instr.op.name) {
                    numImportantOperationsBefore += 1
                }
            }

            for instr in currentProgram.code {
                let abstractInstr = AbstractInstruction(from: instr)
                if importantInstructions.contains(abstractInstr) {
                    numImportantInstructionsAfter += 1
                }

                if instr.op is BeginAnyFunction {
                    numFunctionsAfter += 1
                } else if instr.op is Return {
                    numReturnsAfter += 1
                }

                if importantOperations.contains(instr.op.name) {
                    numImportantOperationsAfter += 1
                }
            }

            if numImportantInstructionsBefore != numImportantInstructionsAfter {
                return false
            }

            if numImportantOperationsBefore > numImportantOperationsAfter {
                return false
            }

            // When keepReturnsInFunctions is set, returns may only be removed if at least one function is also removed (e.g. by inlining)
            if keepReturnsInFunctions && numReturnsBefore > numReturnsAfter
                && numFunctionsBefore == numFunctionsAfter
            {
                return false
            }

            // The reduction was valid, so the current program now becomes the reference program.
            referenceProgram = currentProgram
            return true
        }

        var currentScore: Double {
            return 13.37
        }

        func initialize(with fuzzer: Fuzzer) {
            fuzzer.events.PreExecute.addListener { (program, _) in
                self.currentProgram = program
            }
        }

        var isInitialized: Bool {
            return true
        }

        func exportState() -> Data {
            return Data()
        }

        func importState(_ state: Data) {}

        func computeAspectIntersection(of program: Program, with aspects: ProgramAspects)
            -> ProgramAspects?
        {
            return nil
        }

        func resetState() {}
    }

    // Helper function to perform the minimization.
    func minimize(
        _ program: Program, with fuzzer: Fuzzer,
        performPostprocessing: Bool = true
    ) -> Program {
        guard let evaluator = fuzzer.evaluator as? EvaluatorForMinimizationTests else {
            fatalError("Invalid Evaluator used for minimization tests: \(fuzzer.evaluator)")
        }
        evaluator.setOriginalProgram(program)
        let dummyAspects = ProgramAspects(outcome: .succeeded)
        return fuzzer.minimizer.minimize(
            program, withAspects: dummyAspects,
            performPostprocessing: performPostprocessing)
    }

    @Test func testWasmTypeGroupMinimization() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            evaluator.nextInstructionIsImportant(in: b)
            b.wasmDefineTypeGroup {
                let v0 = b.wasmDefineArrayType(elementType: .wasmi32, mutability: true)
                return [v0]
            }
            let originalProgram = b.finalize()

            // Build expected output program: an empty type group.
            b.reset()
            b.wasmDefineTypeGroup { [] }
            let expectedProgram = b.finalize()

            // Perform minimization with only the WasmTypeGroupReducer.
            let reducer = WasmTypeGroupReducer()
            evaluator.setOriginalProgram(originalProgram)
            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: originalProgram.code, of: fuzzer,
                runningOnFuzzerQueue: true)
            reducer.reduce(with: helper)

            let actualProgram = Program(code: helper.code)

            #expect(expectedProgram == actualProgram)
        }
    }

    // Removing WasmResolveForwardReference is done by another reducer. The WasmTypeGroupReducer
    // should not change the semantics when reducing the types exposed by the WasmEndTypeGroup.
    @Test func testWasmTypeGroupReducerDoesntRemoveForwardReferenceResolving() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            // Build input program to be minimized.
            b.wasmDefineTypeGroup {
                let fwd = b.wasmDefineForwardOrSelfReference()
                evaluator.nextInstructionIsImportant(in: b)
                let arrayType = b.wasmDefineArrayType(
                    elementType: .anyIndexRef, mutability: true,
                    indexType: fwd
                )
                let structType = b.wasmDefineStructType(
                    fields: [.init(type: .wasmi32, mutability: true)])
                b.wasmResolveForwardReference(fwd, to: structType)
                return [structType, arrayType]
            }
            let originalProgram = b.finalize()

            // Perform minimization and check that the two programs are equal.
            let reducer = WasmTypeGroupReducer()
            evaluator.setOriginalProgram(originalProgram)
            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: originalProgram.code, of: fuzzer,
                runningOnFuzzerQueue: true)
            reducer.reduce(with: helper)
            let actualProgram = Program(code: helper.code)

            #expect(originalProgram == actualProgram)
        }
    }

    // With custom descriptors, where B <: A, DB <: DA and DX describes X:
    //   A <- DA
    //   ^     ^
    //   B <- DB
    // The test arguments (L1, L2) mean:
    // If the struct types in L1 are used (=marked as important), the result should be L2.
    @Test(
        arguments: [
            (["A"], ["A"]),
            (["B"], ["A", "B"]),
            (["DA"], ["A", "DA"]),
            (["DB"], ["A", "DA", "B", "DB"]),
            (["A", "B"], ["A", "B"]),
            (["A", "DA"], ["A", "DA"]),
            (["A", "DB"], ["A", "DA", "B", "DB"]),
            (["B", "DA"], ["A", "DA", "B", "DB"]),  // DB is unused but has to be kept.
            (["B", "DB"], ["A", "DA", "B", "DB"]),
        ] as [([String], [String])])
    func testWasmTypeGroupReducerCustomDescriptors(usedTypes: [String], keptTypes: [String]) {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()
            let fields = [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)]
            let typeNames = ["A", "DA", "B", "DB"]
            let types = b.wasmDefineTypeGroup {
                let superStruct = b.wasmDefineStructType(fields: fields)
                let superDescriptor = b.wasmDefineStructType(fields: fields, describes: superStruct)
                let subStruct = b.wasmDefineStructType(fields: fields, superTypeDef: superStruct)
                let subDescriptor = b.wasmDefineStructType(
                    fields: fields, superTypeDef: superDescriptor, describes: subStruct)
                return [superStruct, superDescriptor, subStruct, subDescriptor]
            }
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [] => []) { function, _, _ in
                    for (name, type) in zip(typeNames, types) {
                        if usedTypes.contains(name) {
                            evaluator.nextInstructionIsImportant(in: b)
                        }
                        function.wasmRefNull(typeDef: type)
                    }
                    return []
                }
            }
            let originalProgram = b.finalize()

            // Remove the ref.nulls not marked as important, then the unused types.
            evaluator.setOriginalProgram(originalProgram)
            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: originalProgram.code, of: fuzzer,
                runningOnFuzzerQueue: true)
            GenericInstructionReducer().reduce(with: helper)
            WasmTypeGroupReducer().reduce(with: helper)

            let typeDefinitions = originalProgram.code.filter { $0.op is WasmDefineStructType }
            let remainingTypes = helper.code.compactMap { instr in
                typeDefinitions.firstIndex { $0.op === instr.op }.map { typeNames[$0] }
            }
            #expect(remainingTypes == keptTypes)
        }
    }

    @Test func testInstructionSimplifierDropsStructSupertypes() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()
            let fields = [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)]

            // Build input program to be minimized.
            b.wasmDefineTypeGroup {
                let plainSuper = b.wasmDefineStructType(fields: fields)
                let plainSub = b.wasmDefineStructType(fields: fields, superTypeDef: plainSuper)
                let superStruct = b.wasmDefineStructType(fields: fields)
                let superDescriptor = b.wasmDefineStructType(fields: fields, describes: superStruct)
                let subStruct = b.wasmDefineStructType(fields: fields, superTypeDef: superStruct)
                let subDescriptor = b.wasmDefineStructType(
                    fields: fields, superTypeDef: superDescriptor, describes: subStruct)
                return [
                    plainSuper, plainSub, superStruct, superDescriptor, subStruct, subDescriptor,
                ]
            }
            let originalProgram = b.finalize()

            // Build expected output program: all supertypes are dropped.
            b.wasmDefineTypeGroup {
                let plainSuper = b.wasmDefineStructType(fields: fields)
                let plainSub = b.wasmDefineStructType(fields: fields)
                let superStruct = b.wasmDefineStructType(fields: fields)
                let superDescriptor = b.wasmDefineStructType(fields: fields, describes: superStruct)
                let subStruct = b.wasmDefineStructType(fields: fields)
                let subDescriptor = b.wasmDefineStructType(fields: fields, describes: subStruct)
                return [
                    plainSuper, plainSub, superStruct, superDescriptor, subStruct, subDescriptor,
                ]
            }
            let expectedProgram = b.finalize()

            evaluator.setOriginalProgram(originalProgram)
            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: originalProgram.code, of: fuzzer,
                runningOnFuzzerQueue: true)
            InstructionSimplifier().reduce(with: helper)

            #expect(expectedProgram == Program(code: helper.code))
        }
    }

    // A struct type and its descriptor need matching supertypes, so the InstructionSimplifier must
    // never drop only one of them. Otherwise, it produces an invalid type hierarchy if V8 doesn't
    // validate the type group, e.g. because it isn't used by any Wasm module.
    @Test(arguments: [false, true])
    func testInstructionSimplifierKeepsCustomDescriptorSupertypesInSync(
        descriptorIsImportant: Bool
    ) {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()
            let fields = [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)]

            b.wasmDefineTypeGroup {
                let superStruct = b.wasmDefineStructType(fields: fields)
                let superDescriptor = b.wasmDefineStructType(fields: fields, describes: superStruct)
                // The evaluator rejects every reduction that modifies an important instruction.
                // This simulates a reduction that (e.g. due to flakiness) loses the interesting
                // coverage.
                if !descriptorIsImportant { evaluator.nextInstructionIsImportant(in: b) }
                let subStruct = b.wasmDefineStructType(fields: fields, superTypeDef: superStruct)
                if descriptorIsImportant { evaluator.nextInstructionIsImportant(in: b) }
                let subDescriptor = b.wasmDefineStructType(
                    fields: fields, superTypeDef: superDescriptor, describes: subStruct)
                return [superStruct, superDescriptor, subStruct, subDescriptor]
            }
            let originalProgram = b.finalize()

            evaluator.setOriginalProgram(originalProgram)
            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: originalProgram.code, of: fuzzer,
                runningOnFuzzerQueue: true)
            InstructionSimplifier().reduce(with: helper)

            // Dropping only one of the two supertypes would produce an invalid type hierarchy.
            #expect(!helper.didReduce)
            #expect(originalProgram == Program(code: helper.code))
        }
    }

    @Test func testWasmArrayNewFixedReduction() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            evaluator.operationIsImportant(WasmArrayGet.self)

            let arrayDef = b.wasmDefineTypeGroup {
                return [b.wasmDefineArrayType(elementType: ILType.wasmi32, mutability: true)]
            }[0]
            b.buildWasmModule { module in
                module.addWasmFunction(with: [] => [.wasmi32]) { fn, label, params in
                    let i1 = fn.consti32(1)
                    let i2 = fn.consti32(2)
                    let i3 = fn.consti32(3)

                    let array = fn.wasmArrayNewFixed(arrayType: arrayDef, elements: [i1, i2, i3])
                    return [fn.wasmArrayGet(array: array, index: fn.consti32(0))]
                }
            }

            let originalProgram = b.finalize()

            let expectedArrayDef = b.wasmDefineTypeGroup {
                return [b.wasmDefineArrayType(elementType: ILType.wasmi32, mutability: true)]
            }[0]
            b.buildWasmModule { module in
                module.addWasmFunction(with: [] => [.wasmi32]) { fn, label, params in
                    let array = fn.wasmArrayNewFixed(arrayType: expectedArrayDef, elements: [])
                    return [fn.wasmArrayGet(array: array, index: fn.consti32(0))]
                }
            }
            let expectedProgram = b.finalize()

            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testPrivateGetterSetterInlining() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            let f = b.buildPlainFunction(with: .parameters(n: 0)) { args in
                let s = b.loadString("foo")
                let _ = b.buildClassDefinition { cls in
                    let _ = b.emit(BeginClassPrivateGetter(propertyName: "name", isStatic: false))
                    b.doReturn(s)
                    b.emit(EndClassPrivateGetter())
                }
                b.doReturn(b.loadInt(42))
            }
            let r = b.callFunction(f)
            let o = b.createObject(with: [:])
            evaluator.nextInstructionIsImportant(in: b)
            b.setProperty("result", of: o, to: r)

            evaluator.keepReturnsInFunctions = true

            let originalProgram = b.finalize()

            // Build expected output program.
            let r2 = b.loadInt(42)
            let o2 = b.createObject(with: [:])
            b.setProperty("result", of: o2, to: r2)

            let expectedProgram = b.finalize()

            let actualProgram = minimize(originalProgram, with: fuzzer)
            #expect(FuzzILLifter().lift(expectedProgram) == FuzzILLifter().lift(actualProgram))
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testCallPrivateMethodWithSpreadSimplification() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            let cls = b.buildClassDefinition { cls in
                cls.addPrivateInstanceMethod("foo", with: .parameters(n: 0)) { _ in }
                cls.addInstanceMethod("m", with: .parameters(n: 0)) { args in
                    let this = args[0]
                    let v = b.loadInt(42)
                    b.emit(
                        CallPrivateMethodWithSpread(
                            methodName: "foo", numArguments: 1, spreads: [false], isGuarded: false),
                        withInputs: [this, v])
                }
            }
            evaluator.nextInstructionIsImportant(in: b)
            b.construct(cls)
            let originalProgram = b.finalize()

            evaluator.setOriginalProgram(originalProgram)
            evaluator.operationsAreImportant([
                CallPrivateMethodWithSpread.self, CallPrivateMethod.self,
            ])

            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: originalProgram.code, of: fuzzer,
                runningOnFuzzerQueue: true)

            // Specifically test InstructionSimplifier to ensure it handles the new operation
            // without relying on VariadicInputReducer's overlapping behavior.
            InstructionSimplifier().reduce(with: helper)

            #expect(helper.didReduce)

            let b2 = fuzzer.makeBuilder()
            let expectedCls = b2.buildClassDefinition { cls in
                cls.addPrivateInstanceMethod("foo", with: .parameters(n: 0)) { _ in }
                cls.addInstanceMethod("m", with: .parameters(n: 0)) { args in
                    let this = args[0]
                    let v = b2.loadInt(42)
                    b2.emit(
                        CallPrivateMethod(
                            methodName: "foo", numArguments: 1, isGuarded: false),
                        withInputs: [this, v])
                }
            }
            b2.construct(expectedCls)
            let expectedProgram = b2.finalize()

            let actualProgram = Program(with: helper.code)
            #expect(FuzzILLifter().lift(expectedProgram) == FuzzILLifter().lift(actualProgram))
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testVariadicInputReducerPreservesOptionalityAndGuards() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)
        fuzzer.sync {
            let b = fuzzer.makeBuilder()
            let o = b.createNamedVariable(forBuiltin: "obj")
            let f = b.createNamedVariable(forBuiltin: "fn")
            let a1 = b.loadInt(1)
            let a2 = b.loadInt(2)

            b.callMethod(
                "m", on: o, withArgs: [a1, a2], guard: true, isReceiverOptional: true,
                isCallOptional: true)
            b.callFunction(f, withArgs: [a1, a2], guard: true, isCallOptional: true)

            let originalProgram = b.finalize()
            evaluator.setOriginalProgram(originalProgram)
            evaluator.operationsAreImportant([CallMethod.self, CallFunction.self])

            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: originalProgram.code, of: fuzzer,
                runningOnFuzzerQueue: true)

            VariadicInputReducer().reduce(with: helper)

            let reducedProgram = Program(with: helper.code)
            for instr in reducedProgram.code {
                if let op = instr.op as? CallMethod {
                    #expect(op.isGuarded == true)
                    #expect(op.isReceiverOptional == true)
                    #expect(op.isCallOptional == true)
                    #expect(op.numArguments == 0)
                }
                if let op = instr.op as? CallFunction {
                    #expect(op.isGuarded == true)
                    #expect(op.isCallOptional == true)
                    #expect(op.numArguments == 0)
                }
            }
        }
    }

    @Test func testWasmIndexRefGlobalMinimizationCrash() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)

        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            let structType = b.wasmDefineTypeGroup {
                [
                    b.wasmDefineStructType(
                        fields: [WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)],
                        isFinal: true
                    )
                ]
            }[0]

            let module1 = b.buildWasmModule { wasmModule in
                // Add a global, but do not use it in this module. This allows the minimizer to nop this instruction.
                _ = wasmModule.addGlobal(
                    wasmGlobal: .indexRef, isMutable: true, typeDef: structType)
            }

            let exports1 = module1.loadExports()
            let importedGlobal = b.getProperty("wg0", of: exports1)

            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, _, _ in
                    let loadedStruct = function.wasmLoadGlobal(globalVariable: importedGlobal)
                    let loadedI32 = function.wasmStructGet(theStruct: loadedStruct, fieldIndex: 0)
                    return [loadedI32]
                }
            }

            let originalProgram = b.finalize()

            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: originalProgram.code, of: fuzzer,
                runningOnFuzzerQueue: true)
            let reducer = GenericInstructionReducer()
            reducer.reduce(with: helper)
        }
    }

    struct WasmCrossModuleGlobalMinimizationTestCase: Sendable, CustomStringConvertible {
        let name: String
        let build: @Sendable (ProgramBuilder) -> Void
        var description: String {
            return name
        }
    }

    private static func buildExportingModule(
        with b: ProgramBuilder,
        unusedGlobal: WasmGlobal = .externref,
        unusedGlobalTypeDef: Variable? = nil,
        usedGlobal: WasmGlobal = .wasmi32(0),
        usedGlobalTypeDef: Variable? = nil
    ) -> Variable {
        let module1 = b.buildWasmModule { wasmModule in
            _ = wasmModule.addGlobal(
                wasmGlobal: unusedGlobal, isMutable: true, typeDef: unusedGlobalTypeDef)
            let g2 = wasmModule.addGlobal(
                wasmGlobal: usedGlobal, isMutable: true, typeDef: usedGlobalTypeDef)

            wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, _, _ in
                let loaded = function.wasmLoadGlobal(globalVariable: g2)
                let result =
                    usedGlobal.toType().isWasmReferenceType
                    ? function.wasmRefIsNull(loaded) : loaded
                return [result]
            }
        }
        let exports1 = module1.loadExports()
        return b.getProperty("wg0", of: exports1)
    }

    static let wasmCrossModuleGlobalMinimizationTestCases = [
        WasmCrossModuleGlobalMinimizationTestCase(
            name: "wasmCallRef",
            build: { b in
                let typeGroup = b.wasmDefineTypeGroup {
                    [
                        b.wasmDefineArrayType(
                            elementType: .wasmi32,
                            mutability: true,
                            isFinal: true
                        ),
                        b.wasmDefineSignatureType(
                            signature: [] => [.wasmi32], indexTypes: [], isFinal: true),
                    ]
                }
                let arrayType = typeGroup[0]
                let sigType = typeGroup[1]

                let wg0 = buildExportingModule(
                    with: b,
                    unusedGlobal: .indexRef,
                    unusedGlobalTypeDef: sigType,
                    usedGlobal: .indexRef,
                    usedGlobalTypeDef: arrayType
                )

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, _, _ in
                        let loadedFunc = function.wasmLoadGlobal(globalVariable: wg0)
                        let callOutputs = b.emit(
                            WasmCallRef(parameterCount: 0, outputCount: 1),
                            withInputs: [loadedFunc]
                        ).outputs
                        return Array(callOutputs)
                    }
                }
            }
        ),
        WasmCrossModuleGlobalMinimizationTestCase(
            name: "wasmStructGet",
            build: { b in
                let typeGroup = b.wasmDefineTypeGroup {
                    [
                        b.wasmDefineStructType(
                            fields: [
                                WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)
                            ],
                            indexTypes: [],
                            isFinal: true
                        ),
                        b.wasmDefineStructType(
                            fields: [
                                WasmStructTypeDescription.Field(type: .wasmi32, mutability: true),
                                WasmStructTypeDescription.Field(type: .wasmi64, mutability: true),
                            ],
                            indexTypes: [],
                            isFinal: true
                        ),
                    ]
                }
                let struct1Field = typeGroup[0]
                let struct2Fields = typeGroup[1]

                let wg0 = buildExportingModule(
                    with: b,
                    unusedGlobal: .indexRef,
                    unusedGlobalTypeDef: struct2Fields,
                    usedGlobal: .indexRef,
                    usedGlobalTypeDef: struct1Field
                )

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmi64]) { function, _, _ in
                        let loadedStruct = function.wasmLoadGlobal(globalVariable: wg0)
                        let field = function.wasmStructGet(theStruct: loadedStruct, fieldIndex: 1)
                        return [field]
                    }
                }
            }
        ),
        WasmCrossModuleGlobalMinimizationTestCase(
            name: "wasmArrayGet",
            build: { b in
                let typeGroup = b.wasmDefineTypeGroup {
                    [
                        b.wasmDefineArrayType(
                            elementType: .wasmi32,
                            mutability: true,
                            isFinal: true
                        ),
                        b.wasmDefineStructType(
                            fields: [
                                WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)
                            ],
                            indexTypes: [],
                            isFinal: true
                        ),
                    ]
                }
                let arrayType = typeGroup[0]
                let structType = typeGroup[1]

                let wg0 = buildExportingModule(
                    with: b,
                    unusedGlobal: .indexRef,
                    unusedGlobalTypeDef: arrayType,
                    usedGlobal: .indexRef,
                    usedGlobalTypeDef: structType
                )

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                        function, _, params in
                        let loadedArray = function.wasmLoadGlobal(globalVariable: wg0)
                        let elem = function.wasmArrayGet(array: loadedArray, index: params[0])
                        return [elem]
                    }
                }
            }
        ),
        WasmCrossModuleGlobalMinimizationTestCase(
            name: "wasmPrimitiveGlobal",
            build: { b in
                let typeGroup = b.wasmDefineTypeGroup {
                    [
                        b.wasmDefineStructType(
                            fields: [
                                WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)
                            ],
                            indexTypes: [],
                            isFinal: true
                        )
                    ]
                }
                let structType = typeGroup[0]

                let wg0 = buildExportingModule(
                    with: b,
                    unusedGlobal: .indexRef,
                    unusedGlobalTypeDef: structType,
                    usedGlobal: .i31ref
                )

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, _, _ in
                        let loadedStruct = function.wasmLoadGlobal(globalVariable: wg0)
                        let field = function.wasmStructGet(theStruct: loadedStruct, fieldIndex: 0)
                        return [field]
                    }
                }
            }
        ),
        WasmCrossModuleGlobalMinimizationTestCase(
            name: "wasmRefAsNonNull",
            build: { b in
                let wg0 = buildExportingModule(with: b)

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, _, _ in
                        let loaded = function.wasmLoadGlobal(globalVariable: wg0)
                        let nonNull = function.wasmRefAsNonNull(loaded)
                        let isNull = function.wasmRefIsNull(nonNull)
                        return [isNull]
                    }
                }
            }
        ),
        WasmCrossModuleGlobalMinimizationTestCase(
            name: "wasmAnyConvertExtern",
            build: { b in
                let wg0 = buildExportingModule(with: b)

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, _, _ in
                        let loadedExtern = function.wasmLoadGlobal(globalVariable: wg0)
                        let anyRef = function.wasmAnyConvertExtern(loadedExtern)
                        let isNull = function.wasmRefIsNull(anyRef)
                        return [isNull]
                    }
                }
            }
        ),
        WasmCrossModuleGlobalMinimizationTestCase(
            name: "wasmExternConvertAny",
            build: { b in
                let wg0 = buildExportingModule(with: b)

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, _, _ in
                        let loadedAny = function.wasmLoadGlobal(globalVariable: wg0)
                        let externRef = function.wasmExternConvertAny(loadedAny)
                        let isNull = function.wasmRefIsNull(externRef)
                        return [isNull]
                    }
                }
            }
        ),
        WasmCrossModuleGlobalMinimizationTestCase(
            name: "wasmBranchOnNull",
            build: { b in
                let wg0 = buildExportingModule(with: b)

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmi32]) {
                        function, functionLabel, _ in
                        let loadedExtern = function.wasmLoadGlobal(globalVariable: wg0)
                        let nonNullRef = function.wasmBranchOnNull(
                            loadedExtern, to: functionLabel, args: [function.consti32(0)])[1]
                        let isNull = function.wasmRefIsNull(nonNullRef)
                        return [isNull]
                    }
                }
            }
        ),
        WasmCrossModuleGlobalMinimizationTestCase(
            name: "wasmBranchOnCast",
            build: { b in
                let structType = b.wasmDefineTypeGroup {
                    [
                        b.wasmDefineStructType(
                            fields: [
                                WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)
                            ],
                            indexTypes: [],
                            isFinal: true
                        )
                    ]
                }[0]

                let wg0 = buildExportingModule(with: b)

                b.buildWasmModule { wasmModule in
                    let unresolvedType = ILType.anyIndexRef
                    wasmModule.addWasmFunction(
                        with: [] => [.wasmi32, unresolvedType], indexTypes: [structType]
                    ) { function, functionLabel, _ in
                        let loadedExtern = function.wasmLoadGlobal(globalVariable: wg0)
                        let results = function.wasmBranchOnCast(
                            loadedExtern, targetRefType: unresolvedType, to: functionLabel,
                            args: [function.consti32(0)], typeDef: structType
                        )

                        let originalRef = results[1]
                        let isNull = function.wasmRefIsNull(originalRef)
                        let s = function.wasmStructNew(
                            structType: structType, fields: [function.consti32(0)])
                        return [isNull, s]
                    }
                }
            }
        ),
        WasmCrossModuleGlobalMinimizationTestCase(
            name: "wasmBranchOnCastFail",
            build: { b in
                let structType = b.wasmDefineTypeGroup {
                    [
                        b.wasmDefineStructType(
                            fields: [
                                WasmStructTypeDescription.Field(type: .wasmi32, mutability: true)
                            ],
                            indexTypes: [],
                            isFinal: true
                        )
                    ]
                }[0]

                let wg0 = buildExportingModule(with: b)

                b.buildWasmModule { wasmModule in
                    let unresolvedType = ILType.anyIndexRef
                    wasmModule.addWasmFunction(
                        with: [] => [.wasmi32, unresolvedType], indexTypes: [structType]
                    ) { function, functionLabel, _ in
                        let loadedExtern = function.wasmLoadGlobal(globalVariable: wg0)
                        let results = function.wasmBranchOnCastFail(
                            loadedExtern, targetRefType: unresolvedType, to: functionLabel,
                            args: [function.consti32(0)], typeDef: structType
                        )

                        let castedRef = results[1]
                        let isNull = function.wasmRefIsNull(castedRef)
                        let s = function.wasmStructNew(
                            structType: structType, fields: [function.consti32(0)])
                        return [isNull, s]
                    }
                }
            }
        ),
        WasmCrossModuleGlobalMinimizationTestCase(
            name: "wasmSelect",
            build: { b in
                let wg0 = buildExportingModule(
                    with: b,
                    unusedGlobal: .wasmi64(0),
                    usedGlobal: .wasmi32(0)
                )

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmi64]) { function, _, _ in
                        let loaded = function.wasmLoadGlobal(globalVariable: wg0)
                        let selected = function.wasmSelect(
                            on: function.consti32(1),
                            trueValue: loaded,
                            falseValue: function.consti64(0)
                        )
                        return [selected]
                    }
                }
            }
        ),
        WasmCrossModuleGlobalMinimizationTestCase(
            name: "wasmJSStringFromCharCodeArray",
            build: { b in
                let arrayType = b.wasmDefineTypeGroup {
                    [
                        b.wasmDefineArrayType(
                            elementType: .wasmPackedI16,
                            mutability: true,
                            isFinal: true
                        )
                    ]
                }[0]

                let wg0 = buildExportingModule(
                    with: b,
                    unusedGlobal: .indexRef,
                    unusedGlobalTypeDef: arrayType,
                    usedGlobal: .wasmi32(0)
                )

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmRefJSString()]) {
                        function, _, _ in
                        let loadedArray = function.wasmLoadGlobal(globalVariable: wg0)
                        let str = function.wasmJSStringFromCharCodeArray(
                            loadedArray, function.consti32(0), function.consti32(0))
                        return [str]
                    }
                }
            }
        ),
        WasmCrossModuleGlobalMinimizationTestCase(
            name: "wasmJSStringIntoCharCodeArray",
            build: { b in
                let arrayType = b.wasmDefineTypeGroup {
                    [
                        b.wasmDefineArrayType(
                            elementType: .wasmPackedI16,
                            mutability: true,
                            isFinal: true
                        )
                    ]
                }[0]

                let wg0 = buildExportingModule(
                    with: b,
                    unusedGlobal: .indexRef,
                    unusedGlobalTypeDef: arrayType,
                    usedGlobal: .wasmi32(0)
                )

                b.buildWasmModule { wasmModule in
                    wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, _, _ in
                        let loadedArray = function.wasmLoadGlobal(globalVariable: wg0)
                        let str = function.wasmStringConstant("a")
                        let written = function.wasmJSStringIntoCharCodeArray(
                            str, loadedArray, function.consti32(0))
                        return [written]
                    }
                }
            }
        ),
    ]

    @Test(arguments: wasmCrossModuleGlobalMinimizationTestCases)
    func testWasmCrossModuleGlobalMinimization(testCase: WasmCrossModuleGlobalMinimizationTestCase)
    {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)

        fuzzer.sync {
            let b = fuzzer.makeBuilder()
            testCase.build(b)
            let originalProgram = b.finalize()

            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: originalProgram.code, of: fuzzer,
                runningOnFuzzerQueue: true)

            let reducer = GenericInstructionReducer()
            reducer.reduce(with: helper)
        }
    }

    /// Returns `outcome` with the run times in `execTimes` (10 ms when empty) and records the timeouts.
    class RecordingScriptRunner: MockScriptRunner {
        var outcome = ExecutionOutcome.succeeded
        var execTimes = [TimeInterval]()
        var timeouts = [UInt32]()

        override func run(_ script: String, withTimeout timeout: UInt32) -> Execution {
            timeouts.append(timeout)
            let execTime = execTimes.isEmpty ? 0.01 : execTimes.removeFirst()
            return MockExecution(
                outcome: outcome, stdout: "", stderr: "", fuzzout: "", execTime: execTime)
        }
    }

    /// Like ProgramCoverageEvaluator, but only compares the outcome.
    class OutcomeEvaluator: MockEvaluator {
        weak var fuzzer: Fuzzer?

        override func initialize(with fuzzer: Fuzzer) {
            self.fuzzer = fuzzer
        }

        override func hasAspects(_ execution: Execution, _ aspects: ProgramAspects) -> Bool {
            return execution.outcome == aspects.outcome
        }

        override func computeAspectIntersection(
            of program: Program, with aspects: ProgramAspects
        ) -> ProgramAspects? {
            let execution = fuzzer!.execute(program, purpose: .checkForDeterministicBehavior)
            return execution.outcome == aspects.outcome ? aspects : nil
        }
    }

    @Test func testCandidateTimeoutFollowsTheParentRunTime() {
        let runner = RecordingScriptRunner()
        let fuzzer = makeMockFuzzer(runner: runner, evaluator: OutcomeEvaluator())
        let maxTimeout = fuzzer.config.timeout * 2
        fuzzer.sync {
            let code = fuzzer.makeBuilder().finalize().code
            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: code, of: fuzzer,
                runningOnFuzzerQueue: true)

            // 2 × the slowest run of the last commit + 50 ms.
            runner.execTimes = [0.02, 0.03, 0.01, 0.1, 0.24]
            helper.testAndCommit(code, numExecutions: 3)
            helper.testAndCommit(code)
            helper.testAndCommit(code)
            helper.testAndCommit(code)
            #expect(runner.timeouts == [maxTimeout, maxTimeout, maxTimeout, 110, 250, maxTimeout])

            // Crash minimization keeps the fixed timeout.
            let crashHelper = MinimizationHelper(
                for: ProgramAspects(outcome: .crashed(11)), forCode: code, of: fuzzer,
                runningOnFuzzerQueue: true)
            runner.outcome = .crashed(11)
            runner.timeouts = []
            crashHelper.testAndCommit(code)
            crashHelper.testAndCommit(code)
            #expect(runner.timeouts == [maxTimeout, maxTimeout])
        }
    }

    @Test func testDifferentialFuzzingKeepsTheFixedTimeout() {
        let runner = RecordingScriptRunner()
        runner.outcome = .failed(1)  // Skips the reference run.
        let fuzzer = makeMockFuzzer(runner: runner, referenceRunner: MockScriptRunner())
        fuzzer.sync {
            let code = fuzzer.makeBuilder().finalize().code
            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: code, of: fuzzer,
                runningOnFuzzerQueue: true, parentExecTime: 0.01)

            helper.testAndCommit(code)

            #expect(runner.timeouts == [fuzzer.config.timeout * 2])
        }
    }

    @Test func testFirstParentRunTimeIsTheSlowestKnownRun() {
        let runner = RecordingScriptRunner()
        let fuzzer = makeMockFuzzer(runner: runner, evaluator: OutcomeEvaluator())
        let minimized = DispatchSemaphore(value: 0)
        fuzzer.sync {
            fuzzer.registerEventListener(for: fuzzer.events.InterestingProgramFound) { _ in
                minimized.signal()
            }
        }

        // The slowest of the original run and the 5 determinism runs sets the first timeout,
        // and doesn't carry over to the next sample.
        for (originalRun, firstTimeout) in [(0.03, 110), (0.005, 90)] as [(TimeInterval, UInt32)] {
            fuzzer.sync {
                runner.timeouts = []
                runner.execTimes = [0.01, 0.02, 0.01, 0.01, 0.01]
                let b = fuzzer.makeBuilder()
                b.loadInt(42)
                fuzzer.processMaybeInteresting(
                    b.finalize(), havingAspects: ProgramAspects(outcome: .succeeded),
                    origin: .local, withExectime: originalRun)
            }
            #expect(minimized.wait(timeout: .now() + 5) == .success)
            #expect(runner.timeouts.dropFirst(5).first == firstTimeout)
        }
    }

    /// An `.object` pattern with one property per (key, target) pair.
    private func objectPattern(
        _ properties: [(String, DestructuringPattern.Target)], hasDefaultValue: Bool = false
    ) -> DestructuringPattern {
        return .object(
            .init(
                properties: properties.map {
                    .init(key: .string($0.0), target: $0.1, hasDefaultValue: hasDefaultValue)
                }, hasRestElement: false))
    }

    /// Runs `simplifyMultiInstructions` on the program built by `build` and compares the result
    /// against the program built by `expected`. A nil `expected` means the program must not change.
    private func testMultiInstructionSimplification(
        of build: (ProgramBuilder) -> Void, into expected: ((ProgramBuilder) -> Void)? = nil
    ) {
        let fuzzer = makeMockFuzzer(evaluator: AlwaysAcceptingEvaluator())
        fuzzer.sync {
            let b = fuzzer.makeBuilder()
            build(b)
            let originalProgram = b.finalize()

            var expectedProgram = originalProgram
            if let expected {
                expected(b)
                expectedProgram = b.finalize()
            }

            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: originalProgram.code, of: fuzzer,
                runningOnFuzzerQueue: true)
            InstructionSimplifier().simplifyMultiInstructions(with: helper)
            let actualProgram = Program(with: helper.finalize())

            #expect(helper.didReduce == (expected != nil))
            #expect(
                expectedProgram == actualProgram,
                "Expected:\n\(FuzzILLifter().lift(expectedProgram))Actual:\n\(FuzzILLifter().lift(actualProgram))"
            )
        }
    }

    @Test func testMinimizationPostProcessorExecutions() {
        let fuzzer = makeMockFuzzer()

        fuzzer.sync {
            let b = fuzzer.makeBuilder()
            b.loadInt(42)
            let noChangeHelper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: b.finalize().code, of: fuzzer,
                runningOnFuzzerQueue: true)
            #expect(!MinimizationPostProcessor().process(with: noChangeHelper))
            #expect(noChangeHelper.totalReductions == 0)

            b.loadInt(42)
            b.buildPlainFunction(with: .parameters(n: 0)) { _ in }
            b.createArray(with: [])
            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: b.finalize().code, of: fuzzer,
                runningOnFuzzerQueue: true)
            #expect(MinimizationPostProcessor().process(with: helper))
            // Expect one execution per candidate change (adding a return statement and populating
            // the empty array), without an extra execution for inserting placeholder Nops.
            #expect(helper.totalReductions == 2)
        }
    }

    @Test func testDefUseClosedReducerSingleRootChain() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)

        fuzzer.sync {
            var execs = 0
            fuzzer.events.PreExecute.addListener { (_, purpose) in
                if purpose == .minimization {
                    execs += 1
                }
            }

            // Single-root chain: `0` feeds `1` (where `1` is required). When `[1, 0]` fails,
            // `reduceBatch` tests the root `[1]` first; once `[1]` fails, `0` is still used and
            // must be dropped via `onCandidateDropped` without executing on the target.
            let b = fuzzer.makeBuilder()
            let v0 = b.loadInt(1)
            evaluator.nextInstructionIsImportant(in: b)
            b.unary(.Minus, v0)
            let program = b.finalize()
            evaluator.setOriginalProgram(program)

            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: program.code, of: fuzzer,
                runningOnFuzzerQueue: true)
            var ddmin = DefUseClosedReducer(helper: helper)

            // `0` cannot be selected while its consumer `1` is still outside the batch.
            let selected0Before1 = ddmin.trySelectCandidate(0...0)
            let selected1 = ddmin.trySelectCandidate(1...1)
            let selected0After1 = ddmin.trySelectCandidate(0...0)
            #expect(!selected0Before1)
            #expect(selected1)
            #expect(selected0After1)

            var succeeded = [[Int]]()
            var failed = [Int]()
            var dropped = [Int]()
            execs = 0
            ddmin.reduceBatch(
                [1, 0],
                rangeOf: { $0...$0 },
                onBatchSuccess: { succeeded.append($0) },
                onSingleFailure: { _, c in failed.append(c) },
                onCandidateDropped: { _, c in dropped.append(c) })

            #expect(execs == 2)
            #expect(succeeded.isEmpty)
            #expect(failed == [1])
            #expect(dropped == [0])
        }
    }

    @Test func testDefUseClosedReducerMultiRootSkipTest() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)

        fuzzer.sync {
            var execs = 0
            fuzzer.events.PreExecute.addListener { (_, purpose) in
                if purpose == .minimization {
                    execs += 1
                }
            }

            // Multi-root split + `skipWholeBatchTest`: `0` is required and `1` is removable. When
            // `[1, 0]` fails and the later half `[1]` succeeds, the earlier half `[0]` is already
            // known to fail, so `onSingleFailure(0)` runs without a 3rd execution.
            let b = fuzzer.makeBuilder()
            evaluator.nextInstructionIsImportant(in: b)
            b.loadInt(1)
            b.loadInt(2)
            let program = b.finalize()
            evaluator.setOriginalProgram(program)

            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: program.code, of: fuzzer,
                runningOnFuzzerQueue: true)
            var ddmin = DefUseClosedReducer(helper: helper)

            let selected1 = ddmin.trySelectCandidate(1...1)
            let selected0 = ddmin.trySelectCandidate(0...0)
            #expect(selected1)
            #expect(selected0)

            var succeeded = [[Int]]()
            var failed = [Int]()
            var dropped = [Int]()
            execs = 0
            ddmin.reduceBatch(
                [1, 0],
                rangeOf: { $0...$0 },
                onBatchSuccess: { succeeded.append($0) },
                onSingleFailure: { _, c in failed.append(c) },
                onCandidateDropped: { _, c in dropped.append(c) })

            #expect(execs == 2)
            #expect(succeeded == [[1]])
            #expect(failed == [0])
            #expect(dropped.isEmpty)
        }
    }

    @Test func testDefUseClosedReducerMultiInstructionRollback() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)

        fuzzer.sync {
            let b = fuzzer.makeBuilder()
            let v0 = b.loadInt(1)  // 0
            let v1 = b.loadInt(2)  // 1
            b.unary(.Minus, v0)  // 2 (consumes v0)
            let v2 = b.unary(.Minus, v1)  // 3 (external consumer of v1)
            b.unary(.Minus, v2)  // 4 (external consumer of v2)
            let program = b.finalize()
            evaluator.setOriginalProgram(program)

            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: program.code, of: fuzzer,
                runningOnFuzzerQueue: true)
            var ddmin = DefUseClosedReducer(helper: helper)

            // Rejecting `1...2` at index `1` (because `v1` is used at `3`) must roll back the
            // `batchUseCount[v0]` increment from index `2`, so `0...0` remains unselectable.
            let selected1To2 = ddmin.trySelectCandidate(1...2)
            let selected0 = ddmin.trySelectCandidate(0...0)
            #expect(!selected1To2)
            #expect(!selected0)

            // Rejecting `2...3` at its upper bound `3` (because `v2` is used at `4`) exercises the
            // empty rollback range `(i + 1)..<(range.upperBound + 1)` without trapping.
            let selected2To3 = ddmin.trySelectCandidate(2...3)
            #expect(!selected2To3)
        }
    }

    @Test func testDefUseClosedReducerGallopingAndReset() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)

        fuzzer.sync {
            var execs = 0
            fuzzer.events.PreExecute.addListener { (_, purpose) in
                if purpose == .minimization {
                    execs += 1
                }
            }

            // Galloping chunk sizes and fallback to 1 on failure across 9 instructions (0...8):
            // - Batch 1 (size 1): `[8]` succeeds (1 exec) -> gallops 1 -> 4.
            // - Batch 2 (size 4): `[7, 6, 5, 4]` fails (1 exec), removes `[7]` (1 exec) and `[6]`
            //   (1 exec), fails on required `[5]` (1 exec) -> resets chunk size to 1 and drops its
            //   input `[4]` without execution.
            // - Batch 3 (size 1): `[3]` succeeds (1 exec) -> gallops 1 -> 4.
            // - Batch 4 (size 4): `[2, 1, 0]` succeeds (1 exec).
            let b = fuzzer.makeBuilder()
            for i in 0..<4 {
                b.loadInt(Int64(i))
            }
            let v4 = b.loadInt(100)
            evaluator.nextInstructionIsImportant(in: b)
            b.unary(.Minus, v4)
            for i in 6..<9 {
                b.loadInt(Int64(i))
            }
            let program = b.finalize()
            evaluator.setOriginalProgram(program)

            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: program.code, of: fuzzer,
                runningOnFuzzerQueue: true)
            var ddmin = DefUseClosedReducer(helper: helper)
            var currentChunkSize = 1
            var batches = [[Int]]()
            var dropped = [Int]()

            execs = 0
            var cursor = helper.code.count - 1
            while cursor >= 0 {
                var batch = [Int]()
                var idx = cursor
                while idx >= 0 && batch.count < currentChunkSize {
                    if ddmin.trySelectCandidate(idx...idx) {
                        batch.append(idx)
                    }
                    idx -= 1
                }
                guard let lastIdx = batch.last else { break }
                batches.append(batch)
                ddmin.reduceBatch(
                    batch,
                    rangeOf: { $0...$0 },
                    onBatchSuccess: { nopped in
                        let nextSize = nopped.count == 1 ? 4 : nopped.count * 2
                        currentChunkSize = min(DefUseClosedReducer.maxChunkSize, nextSize)
                    },
                    onSingleFailure: { _, _ in
                        currentChunkSize = 1
                    },
                    onCandidateDropped: { _, c in
                        dropped.append(c)
                    })
                cursor = lastIdx - 1
            }

            #expect(batches == [[8], [7, 6, 5, 4], [3], [2, 1, 0]])
            #expect(dropped == [4])
            #expect(execs == 7)
            helper.removeNops()
            #expect(helper.code.count == 2)
        }
    }

    @Test func testGenericInstructionBatchReduction() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)

        fuzzer.sync {
            var execs = 0
            fuzzer.events.PreExecute.addListener { (_, purpose) in
                if purpose == .minimization {
                    execs += 1
                }
            }

            let b = fuzzer.makeBuilder()
            // 1. Build a linear chain of 31 dead instructions
            var prev = b.loadInt(0)
            for i in 1...15 {
                let c = b.loadInt(Int64(i))
                prev = b.binary(prev, c, with: .Add)
            }
            // 2. Build a required dependency chain in the middle
            evaluator.nextInstructionIsImportant(in: b)
            let reqA = b.loadInt(100)
            let deadBetween = b.loadString("unused")
            _ = b.unary(.LogicalNot, deadBetween)
            evaluator.nextInstructionIsImportant(in: b)
            b.binary(reqA, reqA, with: .Mul)
            // 3. Build another 15 dead instructions after the required ones
            var tail = b.loadInt(200)
            for i in 1...7 {
                let step = b.loadInt(Int64(i))
                tail = b.binary(tail, step, with: .Sub)
            }

            let program = b.finalize()
            evaluator.setOriginalProgram(program)

            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: program.code, of: fuzzer,
                runningOnFuzzerQueue: true)
            let reducer = GenericInstructionReducer()
            execs = 0
            reducer.reduce(with: helper)
            helper.removeNops()

            // Only the 2 required instructions should remain.
            #expect(helper.code.count == 2)
            // 50 instructions reduced to 2 in 9 executions via galloping ddmin.
            #expect(execs == 9)
        }
    }

    @Test func testBlockReducerBatchReduction() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)

        fuzzer.sync {
            var blockReducerExecs = 0
            var countingBlockReducer = false
            fuzzer.events.PreExecute.addListener { (_, purpose) in
                if countingBlockReducer && purpose == .minimization {
                    blockReducerExecs += 1
                }
            }

            let b = fuzzer.makeBuilder()
            let cond = b.loadBool(true)

            // 8 unused functions before the required functions (GenericInstructionReducer will
            // nop their bodies first, testing that nops do not suppress batch block removal).
            for i in 0..<8 {
                b.buildPlainFunction(with: .parameters(n: 0)) { _ in
                    let s = b.loadString("unused_\(i)")
                    b.doReturn(s)
                }
            }

            // Required outer function #1: contains a kept 0-use simple instruction (`loadInt(42)`),
            // so `isKeptZeroUseSimple` skips batch-removing the outer function and the scan walks
            // directly into its body to batch-remove the 4 inner `if` blocks.
            evaluator.nextInstructionIsImportant(in: b)
            b.buildPlainFunction(with: .parameters(n: 0)) { _ in
                for _ in 0..<2 {
                    b.buildIf(cond) {
                    }
                }
                evaluator.nextInstructionIsImportant(in: b)
                b.loadInt(42)
                for _ in 0..<2 {
                    b.buildIf(cond) {
                    }
                }
            }

            // Required outer function #2: contains no kept 0-use simple instructions, so the outer
            // function is selected into a batch, fails to be removed, and exercises
            // `onSingleFailure` recursion to batch-remove its 4 inner `if` blocks.
            evaluator.nextInstructionIsImportant(in: b)
            b.buildPlainFunction(with: .parameters(n: 0)) { _ in
                for _ in 0..<4 {
                    b.buildIf(cond) {
                    }
                }
            }

            // 8 more unused functions after the required functions.
            for i in 8..<16 {
                b.buildPlainFunction(with: .parameters(n: 0)) { _ in
                    let s = b.loadString("unused_\(i)")
                    b.doReturn(s)
                }
            }

            let originalProgram = b.finalize()
            evaluator.setOriginalProgram(originalProgram)

            b.loadBool(true)
            b.buildPlainFunction(with: .parameters(n: 0)) { _ in
                b.loadInt(42)
            }
            b.buildPlainFunction(with: .parameters(n: 0)) { _ in
            }
            let expectedProgram = b.finalize()

            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: originalProgram.code, of: fuzzer,
                runningOnFuzzerQueue: true)
            GenericInstructionReducer().reduce(with: helper)

            countingBlockReducer = true
            BlockReducer().reduce(with: helper)
            countingBlockReducer = false
            helper.removeNops()

            let actualProgram = Program(with: helper.code)
            #expect(expectedProgram == actualProgram)
            // 16 unused outer functions + 8 inner `if` blocks + 2 required functions reduced in
            // 13 BlockReducer executions (vs. 28 without batch reduction).
            #expect(blockReducerExecs == 13)
        }
    }

    @Test func testBlockReducerRecursesIntoDroppedOuterBlockGroup() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)

        fuzzer.sync {
            let b = fuzzer.makeBuilder()
            let cond = b.loadBool(true)

            // `earlyFn` is only used inside `f`'s removable `innerIf`. When the outer `if`, `f`,
            // and `earlyFn` are batched together and the outer `if` fails to be removed, `f` is
            // dropped from `leftCandidates`; `onCandidateDropped` must immediately recurse into
            // `f`'s body so `innerIf` and `innerFn` are removed and `earlyFn` is unlocked and
            // removed in the same `leftCandidates` pass.
            let earlyFn = b.buildPlainFunction(with: .parameters(n: 0)) { _ in
            }
            let f = b.buildPlainFunction(with: .parameters(n: 0)) { _ in
                let innerFn = b.buildPlainFunction(with: .parameters(n: 0)) { _ in
                }
                b.buildIf(cond) {
                    let earlyRes = b.callFunction(earlyFn)
                    b.buildIf(earlyRes) {
                    }
                    let innerRes = b.callFunction(innerFn)
                    b.buildIf(innerRes) {
                    }
                }
            }

            evaluator.nextInstructionIsImportant(in: b)
            b.buildIf(cond) {
                evaluator.nextInstructionIsImportant(in: b)
                let res = b.callFunction(f)
                evaluator.nextInstructionIsImportant(in: b)
                b.buildIf(res) {
                }
            }

            let originalProgram = b.finalize()
            evaluator.setOriginalProgram(originalProgram)

            let expectedCond = b.loadBool(true)
            let expectedF = b.buildPlainFunction(with: .parameters(n: 0)) { _ in
            }
            b.buildIf(expectedCond) {
                let res = b.callFunction(expectedF)
                b.buildIf(res) {
                }
            }
            let expectedProgram = b.finalize()

            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: originalProgram.code, of: fuzzer,
                runningOnFuzzerQueue: true)
            BlockReducer().reduce(with: helper)
            helper.removeNops()

            let actualProgram = Program(with: helper.code)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testWasmFunctionAndTypeGroupBatchReduction() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)

        fuzzer.sync {
            var blockReducerExecs = 0
            var countingBlockReducer = false
            fuzzer.events.PreExecute.addListener { (_, purpose) in
                if countingBlockReducer && purpose == .minimization {
                    blockReducerExecs += 1
                }
            }

            let b = fuzzer.makeBuilder()

            // 1. Build 8 unused Wasm type groups (including forward references).
            for i in 0..<8 {
                b.wasmDefineTypeGroup {
                    if i % 2 == 0 {
                        let fwd = b.wasmDefineForwardOrSelfReference()
                        let arr = b.wasmDefineArrayType(
                            elementType: .anyIndexRef, mutability: true, indexType: fwd)
                        let str = b.wasmDefineStructType(
                            fields: [.init(type: .wasmi32, mutability: true)])
                        b.wasmResolveForwardReference(fwd, to: str)
                        return [str, arr]
                    } else {
                        return [b.wasmDefineArrayType(elementType: .wasmi32, mutability: true)]
                    }
                }
            }

            // 2. Build an entire unused Wasm module with multiple functions.
            b.buildWasmModule { wasmModule in
                for i in 0..<4 {
                    wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, _, _ in
                        return [function.consti32(Int32(i))]
                    }
                }
            }

            // 3. Build a required Wasm module with 24 unused functions (including a call chain)
            // and 1 required function in the middle.
            let module = b.buildWasmModule { wasmModule in
                var prevFunc: Variable? = nil
                for i in 0..<12 {
                    let callee = prevFunc
                    prevFunc = wasmModule.addWasmFunction(with: [] => [.wasmi32]) {
                        function, _, _ in
                        let c = function.consti32(Int32(i + 1))
                        if let callee {
                            let callRes = function.wasmCallDirect(
                                function: callee, functionArgs: [])[0]
                            return [function.wasmi32BinOp(c, callRes, binOpKind: .Add)]
                        }
                        return [c]
                    }
                }

                wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, _, _ in
                    evaluator.nextInstructionIsImportant(in: b)
                    let importantVal = function.consti32(1337)
                    return [importantVal]
                }

                for i in 0..<12 {
                    wasmModule.addWasmFunction(with: [] => [.wasmi64]) { function, _, _ in
                        let a = function.consti64(Int64(i))
                        let bVal = function.consti64(100)
                        return [function.wasmi64BinOp(a, bVal, binOpKind: .Add)]
                    }
                }
            }

            evaluator.nextInstructionIsImportant(in: b)
            let exports = module.loadExports()
            evaluator.nextInstructionIsImportant(in: b)
            // The mock evaluator only tracks the instructions marked as important, so it doesn't
            // matter that export 0 refers to a function that gets removed.
            b.callMethod(module.getExportedMethod(at: 0), on: exports)

            let originalProgram = b.finalize()
            evaluator.setOriginalProgram(originalProgram)

            // Build expected program after GenericInstructionReducer + BlockReducer.
            let expectedModule = b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [] => [.wasmi32]) { function, _, _ in
                    return [function.consti32(1337)]
                }
            }
            let expectedExports = expectedModule.loadExports()
            b.callMethod(expectedModule.getExportedMethod(at: 0), on: expectedExports)
            let expectedProgram = b.finalize()

            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: originalProgram.code, of: fuzzer,
                runningOnFuzzerQueue: true)
            GenericInstructionReducer().reduce(with: helper)

            countingBlockReducer = true
            BlockReducer().reduce(with: helper)
            countingBlockReducer = false
            helper.removeNops()

            let actualProgram = Program(with: helper.code)
            #expect(expectedProgram == actualProgram)
            // 39 Wasm block groups (8 type groups, 1 unused module with 4 functions, and 1
            // required module with 25 functions) reduced to 1 module + 1 function in 9
            // BlockReducer executions via ddmin.
            #expect(blockReducerExecs == 9)
        }
    }

    @Test func testWasmInnerBlockBatchReductionAndUnwrapping() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)

        fuzzer.sync {
            var blockReducerExecs = 0
            var countingBlockReducer = false
            fuzzer.events.PreExecute.addListener { (_, purpose) in
                if countingBlockReducer && purpose == .minimization {
                    blockReducerExecs += 1
                }
            }

            let b = fuzzer.makeBuilder()
            let module = b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, _, args in
                    // 8 unused Wasm blocks before the required block (including blocks with
                    // results and nested blocks).
                    for i in 0..<8 {
                        _ = function.wasmBuildBlockWithResults(
                            with: [] => [.wasmi32], args: []
                        ) { _, _ in
                            _ = function.wasmBuildLoop(with: [] => [], args: []) { _, _ in
                                return []
                            }
                            return [function.consti32(Int32(i))]
                        }
                    }

                    // A block whose result is returned (so whole-block batch removal skips it via
                    // def-use checks) and whose body computation is required, exercising the
                    // unwrap/shortcut path in reduceGenericWasmBlockGroup.
                    let results = function.wasmBuildBlockWithResults(
                        with: [.wasmi32] => [.wasmi32], args: [args[0]]
                    ) { _, blockArgs in
                        evaluator.nextInstructionIsImportant(in: b)
                        let c = function.consti32(42)
                        evaluator.nextInstructionIsImportant(in: b)
                        return [function.wasmi32BinOp(blockArgs[0], c, binOpKind: .Add)]
                    }

                    // 8 more unused Wasm blocks/loops/ifs after the required block.
                    for i in 0..<8 {
                        function.wasmBuildIfElse(
                            args[0], signature: [] => []
                        ) { _, _ in
                            _ = function.wasmBuildBlockWithResults(
                                with: [] => [.wasmi32], args: []
                            ) { _, _ in
                                return [function.consti32(Int32(i + 100))]
                            }
                        } elseBody: { _, _ in
                        }
                    }

                    return results
                }
            }

            evaluator.nextInstructionIsImportant(in: b)
            let exports = module.loadExports()
            evaluator.nextInstructionIsImportant(in: b)
            b.callMethod(module.getExportedMethod(at: 0), on: exports)

            let originalProgram = b.finalize()
            evaluator.setOriginalProgram(originalProgram)

            let expectedModule = b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, _, args in
                    let c = function.consti32(42)
                    return [function.wasmi32BinOp(args[0], c, binOpKind: .Add)]
                }
            }
            let expectedExports = expectedModule.loadExports()
            b.callMethod(expectedModule.getExportedMethod(at: 0), on: expectedExports)
            let expectedProgram = b.finalize()

            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: originalProgram.code, of: fuzzer,
                runningOnFuzzerQueue: true)
            GenericInstructionReducer().reduce(with: helper)

            countingBlockReducer = true
            BlockReducer().reduce(with: helper)
            countingBlockReducer = false

            // All 16 unused outer Wasm blocks, 16 nested blocks, and all 32 of their ad-hoc
            // signatures were batch-removed by BlockReducer, and the 1 required block was
            // unwrapped (leaving only its 1 ad-hoc signature for GenericInstructionReducer).
            #expect(helper.code.filter { $0.op is WasmDefineAdHocSignatureType }.count == 1)
            #expect(blockReducerExecs == 5)

            GenericInstructionReducer().reduce(with: helper)
            helper.removeNops()

            let actualProgram = Program(with: helper.code)
            #expect(expectedProgram == actualProgram)
        }
    }

    @Test func testWasmBlockSignatureFoldingAndVoidShortcutGuard() {
        let evaluator = EvaluatorForMinimizationTests()
        let fuzzer = makeMockFuzzer(evaluator: evaluator)

        fuzzer.sync {
            var blockReducerExecs = 0
            var countingBlockReducer = false
            fuzzer.events.PreExecute.addListener { (_, purpose) in
                if countingBlockReducer && purpose == .minimization {
                    blockReducerExecs += 1
                }
            }

            let b = fuzzer.makeBuilder()
            let module = b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [] => []) { function, _, _ in
                    // 1. Unused block separated from its ad-hoc signature by a dead instruction
                    //    (nopped by GenericInstructionReducer): `candidateRange` must skip the
                    //    intermediate Nop and fold `sigWithNopGap`.
                    let sigWithNopGap = b.wasmDefineAdHocSignatureType(
                        signature: [] => [.wasmi32])
                    _ = function.consti32(999)
                    _ = function.wasmBuildBlockWithResults(with: sigWithNopGap, args: []) { _, _ in
                        return [function.consti32(1)]
                    }

                    // 2. Signature shared between an unused block and a required `[] => []` block:
                    //    `candidateRange` must NOT fold `sharedSig` into the unused block, and
                    //    `reduceGenericWasmBlockGroup` must early-return on the surviving `[] => []`
                    //    block instead of running a duplicate shortcut rewrite.
                    let sharedSig = b.wasmDefineAdHocSignatureType(signature: [] => [])
                    _ = function.wasmBuildBlockWithResults(with: sharedSig, args: []) { _, _ in
                        return []
                    }
                    evaluator.nextInstructionIsImportant(in: b)
                    _ = function.wasmBuildBlockWithResults(with: sharedSig, args: []) { _, _ in
                        return []
                    }
                    return []
                }
            }

            evaluator.nextInstructionIsImportant(in: b)
            _ = module.loadExports()

            let originalProgram = b.finalize()
            evaluator.setOriginalProgram(originalProgram)

            let expectedModule = b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [] => []) { function, _, _ in
                    let sharedSig = b.wasmDefineAdHocSignatureType(signature: [] => [])
                    _ = function.wasmBuildBlockWithResults(with: sharedSig, args: []) { _, _ in
                        return []
                    }
                    return []
                }
            }
            _ = expectedModule.loadExports()
            let expectedProgram = b.finalize()

            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: originalProgram.code, of: fuzzer,
                runningOnFuzzerQueue: true)
            GenericInstructionReducer().reduce(with: helper)

            countingBlockReducer = true
            BlockReducer().reduce(with: helper)
            countingBlockReducer = false
            helper.removeNops()

            let actualProgram = Program(with: helper.code)
            #expect(expectedProgram == actualProgram)
            // 4 batch executions + 2 per-block executions (1 on the function, 1 on the surviving
            // `[] => []` block; the shortcut guard saves a 7th duplicate rewrite execution).
            #expect(blockReducerExecs == 6)
        }
    }

    @Test func testWasmTypeGroupReducerPreservesConfigureAllArrayTypes() {
        let config = Configuration(logLevel: .error, enableCustomDescriptors: true)
        let fuzzer = makeMockFuzzer(config: config, evaluator: AlwaysAcceptingEvaluator())
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            let protosType = b.wasmDefineTypeGroup {
                [
                    b.wasmDefineArrayType(
                        elementType: .wasmExternRef(), mutability: true, isFinal: true)
                ]
            }[0]
            let funcsType = b.wasmDefineTypeGroup {
                [
                    b.wasmDefineArrayType(
                        elementType: .wasmFuncRef(), mutability: true, isFinal: true)
                ]
            }[0]
            let dataType = b.wasmDefineTypeGroup {
                [b.wasmDefineArrayType(elementType: .wasmPackedI8, mutability: true, isFinal: true)]
            }[0]
            b.buildWasmModule { module in
                module.addWasmFunction(with: [] => []) { fn, _, _ in
                    let p = fn.wasmArrayNewFixed(arrayType: protosType, elements: [])
                    let f = fn.wasmArrayNewFixed(arrayType: funcsType, elements: [])
                    let d = fn.wasmArrayNewFixed(
                        arrayType: dataType, elements: [fn.consti32(0)])
                    let c = fn.wasmRefNull(type: .wasmExternRef())
                    fn.wasmJSPrototypesConfigureAll(
                        prototypes: p, functions: f, data: d, constructors: c)
                    return []
                }
            }
            let program = b.finalize()
            let helper = MinimizationHelper(
                for: ProgramAspects(outcome: .succeeded), forCode: program.code, of: fuzzer,
                runningOnFuzzerQueue: true)
            WasmTypeGroupReducer().reduce(with: helper)
            helper.removeNops()

            #expect(Program(with: helper.code) == program)
        }
    }
}
