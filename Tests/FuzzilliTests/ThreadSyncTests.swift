// Copyright 2026 Google LLC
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

/// Tests the synchronization of in-process (ThreadSync) workers with their parent.
@Suite struct ThreadSyncTests {
    private static let baseFuzzer = makeMockFuzzer()

    private func makeTestProgram(intVal: Int64) -> Program {
        return Self.baseFuzzer.sync {
            let b = Self.baseFuzzer.makeBuilder()
            b.loadInt(intVal)
            return b.finalize()
        }
    }

    @Test func testChildIsSynchronizedWhileParentImportsCorpus() {
        // A child connecting while the parent is still importing a corpus must immediately receive
        // the parent's current state.
        let parentFuzzer = makeThreadParent()
        let queue = ThreadSafeImportQueue([
            makeTestProgram(intVal: 10), makeTestProgram(intVal: 20),
        ])
        parentFuzzer.sync {
            parentFuzzer.scheduleCorpusImport(queue, importMode: .full)
            parentFuzzer.initialize()
            // Don't call fuzzOne() here: it reschedules itself and would finish the import
            // asynchronously, making the parent's state at child registration time racy.
            #expect(parentFuzzer.state == .corpusImport)
        }

        let childFuzzer = makeThreadChild(of: parentFuzzer)
        childFuzzer.sync {
            childFuzzer.initialize()
            #expect(childFuzzer.state == .waiting)
        }
        flushThreadSyncMessages(parentFuzzer, childFuzzer)

        #expect(parentFuzzer.sync { parentFuzzer.state } == .corpusImport)
        // The child received the (still empty) corpus via the sync message and left .waiting.
        #expect(childFuzzer.sync { childFuzzer.state } == .corpusGeneration)
    }

    @Test func testChildIsSynchronizedWhileParentGeneratesCorpus() {
        let parentFuzzer = makeThreadParent()
        parentFuzzer.sync {
            parentFuzzer.initialize()
            #expect(parentFuzzer.state == .corpusGeneration)
        }

        let childFuzzer = makeThreadChild(of: parentFuzzer)
        childFuzzer.sync {
            childFuzzer.initialize()
            #expect(childFuzzer.state == .waiting)
        }
        flushThreadSyncMessages(parentFuzzer, childFuzzer)

        #expect(childFuzzer.sync { childFuzzer.state } == .corpusGeneration)
    }

    @Test func testChildForwardsDifferentialsToParent() {
        class OutcomeRunner: MockScriptRunner {
            var outcome: ExecutionOutcome = .succeeded
            var timeouts = [UInt32]()

            override func run(_ script: String, withTimeout timeout: UInt32) -> Execution {
                timeouts.append(timeout)
                return MockExecution(
                    outcome: outcome, stdout: "", stderr: "", fuzzout: "", execTime: 0.1)
            }
        }
        let parentRunner = OutcomeRunner()
        let parentFuzzer = makeMockFuzzer(
            config: Configuration(logLevel: .error), runner: parentRunner, initialize: false)
        let parentStats = Statistics()
        let childFuzzer = makeMockFuzzer(
            config: Configuration(logLevel: .error, instanceId: 1), initialize: false)
        defer {
            childFuzzer.sync { childFuzzer.timers.stop() }
            parentFuzzer.sync { parentFuzzer.timers.stop() }
        }

        var received = [(behaviour: CrashBehaviour, origin: ProgramOrigin)]()
        var crashes = 0
        parentFuzzer.sync {
            parentFuzzer.addModule(parentStats)
            parentFuzzer.addModule(ThreadParent(for: parentFuzzer))
            parentFuzzer.initialize()
            parentFuzzer.registerEventListener(for: parentFuzzer.events.DifferentialFound) { ev in
                received.append((ev.behaviour, ev.origin))
            }
            parentFuzzer.registerEventListener(for: parentFuzzer.events.CrashFound) { _ in
                crashes += 1
            }
        }
        childFuzzer.sync {
            childFuzzer.addModule(Statistics())
            childFuzzer.addModule(ThreadChild(for: childFuzzer, parent: parentFuzzer))
            childFuzzer.initialize()
        }
        flushThreadSyncMessages(parentFuzzer, childFuzzer)

        // A differential that the child found, with the footer that processDifferential adds.
        let program = makeTestProgram(intVal: 42)
        program.comments.add("DIFFERENTIAL INFO", at: .footer)
        let reportDifferential = {
            childFuzzer.sync {
                childFuzzer.dispatchEvent(
                    childFuzzer.events.DifferentialFound,
                    data: (program, .deterministic, true, .local))
            }
            flushThreadSyncMessages(parentFuzzer, childFuzzer)
        }

        // The differential reproduces on the parent.
        parentRunner.outcome = .differential
        reportDifferential()
        // The differential does not reproduce on the parent, which still reports it, as flaky.
        parentRunner.outcome = .succeeded
        reportDifferential()
        // The program times out on the parent, which still reports it as flaky.
        parentRunner.outcome = .timedOut
        reportDifferential()
        // The program crashes on the parent, which reports the crash and a flaky differential.
        parentRunner.outcome = .crashed(11)
        reportDifferential()

        parentFuzzer.sync {
            #expect(received.map { $0.behaviour } == [.deterministic, .flaky, .flaky, .flaky])
            #expect(received.allSatisfy { $0.origin == .child(id: childFuzzer.id) })
            #expect(parentRunner.timeouts.allSatisfy { $0 == parentFuzzer.config.timeout * 2 })
            #expect(crashes == 1)
            let stats = parentStats.compute()
            #expect(stats.differentialSamples == 4)
            #expect(stats.crashingSamples == 1)
        }
    }

    @Test func testChildReceivesParentCorpus() {
        let parentFuzzer = makeThreadParent()
        parentFuzzer.sync {
            parentFuzzer.initialize()
            parentFuzzer.corpus.add(
                makeTestProgram(intVal: 10), ProgramAspects(outcome: .succeeded))
            parentFuzzer.corpus.add(
                makeTestProgram(intVal: 20), ProgramAspects(outcome: .succeeded))
        }

        let childFuzzer = makeThreadChild(of: parentFuzzer)
        childFuzzer.sync {
            childFuzzer.initialize()
        }
        flushThreadSyncMessages(parentFuzzer, childFuzzer)

        #expect(childFuzzer.sync { childFuzzer.state } == .fuzzing)
        #expect(childFuzzer.sync { childFuzzer.corpus.size } == 2)
    }
}
