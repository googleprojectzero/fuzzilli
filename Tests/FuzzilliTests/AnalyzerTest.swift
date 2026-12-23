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

import Testing

@testable import Fuzzilli

struct AnalyzerTests {

    @Test
    func testContextAnalyzer() {
        let fuzzer = makeMockFuzzer()
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            for _ in 0..<10 {
                b.buildPrefix()
                b.build(n: 100, by: .generating)
                let program = b.finalize()

                var contextAnalyzer = ContextAnalyzer()

                for instr in program.code {
                    contextAnalyzer.analyze(instr)
                }

                #expect(contextAnalyzer.context == .javascript)
            }
        }
    }

    @Test
    func testObjectLiterals() {
        let fuzzer = makeMockFuzzer()
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            #expect(b.context == .javascript)
            let v = b.loadInt(42)
            b.buildObjectLiteral { obj in
                #expect(b.context == .objectLiteral)
                obj.addProperty("foo", as: v)
                #expect(b.context == .objectLiteral)
                obj.addMethod("bar", with: .parameters(n: 0)) { args in
                    #expect(b.context == [.javascript, .subroutine, .method])
                }
                #expect(b.context == .objectLiteral)
                obj.addGetter(for: "baz") { this in
                    #expect(b.context == [.javascript, .subroutine, .method])
                }
                #expect(b.context == .objectLiteral)
                obj.addSetter(for: "baz") { this, v in
                    #expect(b.context == [.javascript, .subroutine, .method])
                }
                #expect(b.context == .objectLiteral)
            }
            #expect(b.context == .javascript)
        }
    }

    @Test
    func testNestedLoops() {
        let fuzzer = makeMockFuzzer()
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            #expect(b.context == .javascript)

            let _ = b.buildPlainFunction(with: .parameters(n: 3)) { args in
                #expect(b.context == [.javascript, .subroutine])
                let loopVar = b.loadInt(0)
                b.buildWhileLoop({
                    #expect(b.context == [.javascript, .subroutine])
                    return b.compare(loopVar, with: b.loadInt(10), using: .lessThan)

                }) {
                    #expect(b.context == [.javascript, .subroutine, .loop])
                    b.buildPlainFunction(with: .parameters(n: 2)) { args in
                        #expect(b.context == [.javascript, .subroutine])
                        b.buildRepeatLoop(n: 10) { _ in
                            #expect(b.context == [.javascript, .subroutine, .loop])
                        }
                    }
                    #expect(b.context == [.javascript, .subroutine, .loop])
                    b.unary(.PostInc, loopVar)
                }
            }

            let _ = b.finalize()
        }
    }

    @Test
    func testNestedFunctions() {
        let fuzzer = makeMockFuzzer()
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            #expect(b.context == .javascript)
            b.buildAsyncFunction(with: .parameters(n: 2)) { _ in
                #expect(b.context == [.javascript, .subroutine, .async])
                let v3 = b.loadInt(0)
                b.buildPlainFunction(with: .parameters(n: 3)) { _ in
                    #expect(b.context == [.javascript, .subroutine])
                }
                #expect(b.context == [.javascript, .subroutine, .async])
                b.await(v3)
                b.buildAsyncGeneratorFunction(with: .parameters(n: 2)) { _ in
                    #expect(
                        b.context == [.javascript, .subroutine, .async, .generatorFunction])
                }
                #expect(b.context == [.javascript, .subroutine, .async])
            }

            let _ = b.finalize()
        }
    }

    @Test
    func testNestedWithStatements() {
        let fuzzer = makeMockFuzzer()
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            #expect(b.context == .javascript)
            let obj = b.loadString("HelloWorld")
            b.buildWith(obj) {
                #expect(b.context == [.javascript])
                b.buildPlainFunction(with: .parameters(n: 3)) { _ in
                    #expect(b.context == [.javascript, .subroutine])
                    b.buildWith(obj) {
                        #expect(b.context == [.javascript, .subroutine])
                    }
                }
                #expect(b.context == [.javascript])
                b.createNamedVariable(b.randomIdentifierName(), declarationMode: .none)
            }

            let _ = b.finalize()
        }
    }

    @Test
    func testClassDefinitions() {
        let fuzzer = makeMockFuzzer()
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            #expect(b.context == .javascript)
            let superclass = b.buildClassDefinition { cls in
                cls.addConstructor(with: .parameters(n: 1)) { params in
                    #expect(b.context == [.javascript, .subroutine, .method, .classMethod])
                    b.buildDoWhileLoop(
                        do: {
                            #expect(
                                b.context == [
                                    .javascript, .subroutine, .method, .classMethod, .loop,
                                ])
                        }, while: { b.loadBool(false) })
                    #expect(b.context == [.javascript, .subroutine, .method, .classMethod])
                }
            }
            #expect(b.context == .javascript)

            b.buildClassDefinition(withSuperclass: superclass) { cls in
                cls.addConstructor(with: .parameters(n: 1)) { _ in
                    #expect(b.context == [.javascript, .subroutine, .method, .classMethod])
                    let v0 = b.loadInt(42)
                    let v1 = b.createObject(with: ["foo": v0])
                    b.callSuperConstructor(withArgs: [v1])
                }
                cls.addInstanceMethod("m", with: .parameters(n: 2)) { _ in
                    #expect(b.context == [.javascript, .subroutine, .method, .classMethod])
                    b.buildAsyncFunction(with: .parameters(n: 2)) { _ in
                        #expect(b.context == [.javascript, .subroutine, .async, .classMethod])
                    }
                    #expect(b.context == [.javascript, .subroutine, .method, .classMethod])
                }
                cls.addStaticMethod("m", with: .parameters(n: 2)) { _ in
                    #expect(b.context == [.javascript, .subroutine, .method, .classMethod])
                }

                cls.addInstanceGetter(for: "foo") { this in
                    #expect(b.context == [.javascript, .subroutine, .method, .classMethod])
                }
                cls.addInstanceSetter(for: "foo") { this, v in
                    #expect(b.context == [.javascript, .subroutine, .method, .classMethod])
                }
                cls.addStaticGetter(for: "foo") { this in
                    #expect(b.context == [.javascript, .subroutine, .method, .classMethod])
                }
                cls.addStaticSetter(for: "foo") { this, v in
                    #expect(b.context == [.javascript, .subroutine, .method, .classMethod])
                }
                cls.addStaticInitializer { this in
                    #expect(b.context == [.javascript, .method, .classMethod])
                }

                cls.addPrivateInstanceMethod("m", with: .parameters(n: 2)) { _ in
                    #expect(b.context == [.javascript, .subroutine, .method, .classMethod])
                }
                cls.addPrivateStaticMethod("m", with: .parameters(n: 2)) { _ in
                    #expect(b.context == [.javascript, .subroutine, .method, .classMethod])
                }
            }
            #expect(b.context == .javascript)

            let _ = b.finalize()
        }
    }

    @Test
    func testCodeStrings() {
        let fuzzer = makeMockFuzzer()
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            #expect(b.context == .javascript)
            let _ = b.buildCodeString {
                #expect(b.context == .javascript)
                b.buildRepeatLoop(n: 10) { _ in
                    b.loadInt(1337)
                    #expect(b.context == [.javascript, .loop])
                    let _ = b.buildCodeString {
                        b.loadString("hello world")
                        #expect(b.context == [.javascript])
                    }
                }
            }
            #expect(b.context == .javascript)

            let _ = b.finalize()
        }
    }

    @Test
    func testContextPropagation() {
        let fuzzer = makeMockFuzzer()
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            #expect(b.context == .javascript)

            let _ = b.buildPlainFunction(with: .parameters(n: 5)) { args in
                #expect(b.context == [.javascript, .subroutine])

                b.buildIfElse(
                    args[0],
                    ifBody: {
                        #expect(b.context == [.javascript, .subroutine])
                    },
                    elseBody: {
                        #expect(b.context == [.javascript, .subroutine])
                    })

                b.buildWhileLoop({
                    #expect(b.context == [.javascript, .subroutine])
                    return b.loadBool(false)
                }) {
                    #expect(b.context == [.javascript, .subroutine, .loop])
                }

                b.buildDoWhileLoop(
                    do: {
                        #expect(b.context == [.javascript, .subroutine, .loop])
                    },
                    while: {
                        #expect(b.context == [.javascript, .subroutine])
                        return b.loadBool(false)
                    })

                b.buildForLoop(
                    {
                        #expect(b.context == [.javascript, .subroutine])
                    },
                    {
                        #expect(b.context == [.javascript, .subroutine])
                        return b.loadBool(false)
                    },
                    {
                        #expect(b.context == [.javascript, .subroutine])
                    }
                ) {
                    #expect(b.context == [.javascript, .subroutine, .loop])
                }

                b.buildForInOfLoop(args[1], type: .forIn, isAsync: false, header: .simple) { _, _ in
                    #expect(b.context == [.javascript, .subroutine, .loop])
                }

                b.buildForInOfLoop(args[2], type: .forOf, isAsync: false, header: .simple) { _, _ in
                    #expect(b.context == [.javascript, .subroutine, .loop])
                }

                b.buildForInOfLoop(
                    args[3], type: .forOf, isAsync: false,
                    header: .arrayDestruct(indices: [0, 1, 3], hasRestElement: false)
                ) { _, _ in
                    #expect(b.context == [.javascript, .subroutine, .loop])
                }

                b.buildRepeatLoop(n: 100) { _ in
                    #expect(b.context == [.javascript, .subroutine, .loop])
                }

                let case1 = b.loadInt(1337)
                let case2 = b.loadInt(1338)
                b.buildSwitch(on: args[4]) { swtch in
                    #expect(b.context == .switchBlock)
                    swtch.addCase(case1) {
                        #expect(b.context == [.javascript, .subroutine, .switchCase])
                    }
                    swtch.addCase(case2) {
                        #expect(b.context == [.javascript, .subroutine, .switchCase])
                    }
                    swtch.addDefaultCase {
                        #expect(b.context == [.javascript, .subroutine, .switchCase])
                    }
                }

                b.buildTryCatchFinally(
                    tryBody: {
                        #expect(b.context == [.javascript, .subroutine])
                    },
                    catchBody: { _ in
                        #expect(b.context == [.javascript, .subroutine])
                    },
                    finallyBody: {
                        #expect(b.context == [.javascript, .subroutine])
                    })

                b.buildBlockStatement {
                    #expect(b.context == [.javascript, .subroutine])
                }
            }
            #expect(b.context == .javascript)

            let _ = b.finalize()
        }
    }

    // Tests if the context is correctly identified in nested loops and switches.
    // Needs to work to distinguish when to emit LoopBreak and SwitchBreak.
    @Test
    func testBreakContext() {
        let fuzzer = makeMockFuzzer()
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            let case1 = b.loadInt(1337)
            let case2 = b.loadInt(9001)

            // Test case 1: switch -> loop -> switch
            b.buildSwitch(on: case1) { outer_switch in
                #expect(b.context == .switchBlock)
                outer_switch.addCase(case1) {
                    #expect(b.context == [.javascript, .switchCase])
                    b.buildWhileLoop({ b.loadBool(true) }) {
                        #expect(b.context == [.javascript, .loop])
                        b.buildSwitch(on: case2) { inner_switch in
                            #expect(b.context == .switchBlock)
                            inner_switch.addCase(case2) {
                                #expect(b.context == [.javascript, .switchCase])
                            }
                        }
                    }
                }
            }
            #expect(b.context == .javascript)

            // Test case 2: loop -> switch -> loop
            b.buildWhileLoop({ b.loadBool(true) }) {
                #expect(b.context == [.javascript, .loop])
                b.buildSwitch(on: case1) { swtch in
                    #expect(b.context == .switchBlock)
                    swtch.addCase(case1) {
                        #expect(b.context == [.javascript, .switchCase])
                        b.buildWhileLoop({ b.loadBool(true) }) {
                            #expect(b.context == [.javascript, .loop])
                        }
                    }
                }
            }
            #expect(b.context == .javascript)

            let _ = b.finalize()
        }
    }

    @Test
    func testDefUseAnalyzerWasmReassign() {
        let fuzzer = makeMockFuzzer()
        fuzzer.sync {
            let b = fuzzer.makeBuilder()

            var paramVar: Variable?
            var localVar: Variable?
            b.buildWasmModule { wasmModule in
                wasmModule.addWasmFunction(with: [.wasmi32] => [.wasmi32]) {
                    function, _, params in
                    paramVar = params[0]
                    let v = function.consti32(42)
                    localVar = v
                    function.wasmReassign(variable: params[0], to: v)
                    return params
                }
            }

            let program = b.finalize()
            var analyzer = DefUseAnalyzer(for: program)
            analyzer.analyze()

            #expect(analyzer.numAssignments(of: paramVar!) == 2)
            #expect(analyzer.numAssignments(of: localVar!) == 1)

            let wasmReassignInstr = program.code.first(where: { $0.op is WasmReassign })!
            #expect(wasmReassignInstr.reassigns(paramVar!))
            #expect(!wasmReassignInstr.reassigns(localVar!))
            #expect(wasmReassignInstr.mayMutate(paramVar!))
            #expect(!wasmReassignInstr.mayMutate(localVar!))
        }
    }
}
