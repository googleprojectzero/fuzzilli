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

/// A script runner that produces the given outcome for all scripts containing the given marker and
/// succeeds otherwise.
private class MarkerScriptRunner: ScriptRunner {
    var processArguments: [String] = []
    var env: [(String, String)] = []
    let marker: String
    let outcome: ExecutionOutcome

    init(marker: String, outcome: ExecutionOutcome) {
        self.marker = marker
        self.outcome = outcome
    }

    func run(_ script: String, withTimeout timeout: UInt32) -> Execution {
        return MockExecution(
            outcome: script.contains(marker) ? outcome : .succeeded,
            stdout: "", stderr: "", fuzzout: "", execTime: TimeInterval(0.1))
    }

    func setEnvironmentVariable(_ key: String, to value: String) {}

    func initialize(with fuzzer: Fuzzer) {}

    var isInitialized: Bool {
        return true
    }
}

/// A script runner that succeeds after the given delay, simulating slow executions.
private class SlowScriptRunner: ScriptRunner {
    var processArguments: [String] = []
    var env: [(String, String)] = []
    let delay: TimeInterval

    init(delay: TimeInterval) {
        self.delay = delay
    }

    func run(_ script: String, withTimeout timeout: UInt32) -> Execution {
        Thread.sleep(forTimeInterval: delay)
        return MockExecution(
            outcome: .succeeded, stdout: "", stderr: "", fuzzout: "", execTime: delay)
    }

    func setEnvironmentVariable(_ key: String, to value: String) {}

    func initialize(with fuzzer: Fuzzer) {}

    var isInitialized: Bool {
        return true
    }
}

/// A script runner that blocks in `initialize(with:)` until it is allowed to finish, which pauses
/// the set-up of its import worker. Otherwise, it behaves like the wrapped runner, after an
/// optional delay per execution.
private class BlockingInitScriptRunner: ScriptRunner {
    var processArguments: [String] = []
    var env: [(String, String)] = []
    private let base: ScriptRunner
    private let delay: TimeInterval
    private let onInitEntered: () -> Void
    private let allowInitToFinish: DispatchSemaphore

    init(
        wrapping base: ScriptRunner = MockScriptRunner(), delay: TimeInterval = 0,
        onInitEntered: @escaping () -> Void, allowInitToFinish: DispatchSemaphore
    ) {
        self.base = base
        self.delay = delay
        self.onInitEntered = onInitEntered
        self.allowInitToFinish = allowInitToFinish
    }

    func run(_ script: String, withTimeout timeout: UInt32) -> Execution {
        if delay > 0 {
            Thread.sleep(forTimeInterval: delay)
        }
        return base.run(script, withTimeout: timeout)
    }

    func setEnvironmentVariable(_ key: String, to value: String) {}

    func initialize(with fuzzer: Fuzzer) {
        onInitEntered()
        allowInitToFinish.wait()
    }

    var isInitialized: Bool {
        return true
    }
}

@Suite struct ParallelCorpusImporterTests {
    private static let baseFuzzer = makeMockFuzzer()

    private func makePrograms(_ count: Int, firstValue: Int = 0, marker: String? = nil)
        -> [Program]
    {
        return Self.baseFuzzer.sync {
            (0..<count).map { i in
                let b = Self.baseFuzzer.makeBuilder()
                b.loadInt(Int64(firstValue + i))
                if let marker {
                    // Call a function named like the marker, so that it's part of the lifted script.
                    b.callFunction(b.createNamedVariable(forBuiltin: marker))
                }
                return b.finalize()
            }
        }
    }

    /// Counts the events dispatched on a fuzzer. Only accessed on that fuzzer's queue.
    private class EventCounts {
        var interestingPrograms = 0
        var completedImports = 0
        var crashes = 0
        var differentials = 0
        var connectedNodes = 0
        var disconnectedNodes = 0
    }

    /// Creates an initialized parent with a corpus import of the given programs scheduled on it. By
    /// default, the parent is a mock fuzzer, which must not be initialized if given.
    private func makeParent(
        importing programs: [Program], importMode: CorpusImportMode = .full, fuzzer: Fuzzer? = nil
    ) -> (
        Fuzzer, ThreadSafeImportQueue, EventCounts
    ) {
        let parent =
            fuzzer ?? makeMockFuzzer(config: Configuration(logLevel: .error), initialize: false)
        let queue = ThreadSafeImportQueue(programs)
        let counts = EventCounts()
        parent.sync {
            parent.addModule(Statistics())
            parent.registerEventListener(for: parent.events.InterestingProgramFound) { _ in
                counts.interestingPrograms += 1
            }
            parent.registerEventListener(for: parent.events.CorpusImportComplete) {
                counts.completedImports += 1
            }
            parent.registerEventListener(for: parent.events.CrashFound) { _ in
                counts.crashes += 1
            }
            parent.registerEventListener(for: parent.events.DifferentialFound) { _ in
                counts.differentials += 1
            }
            parent.registerEventListener(for: parent.events.ChildNodeConnected) { _ in
                counts.connectedNodes += 1
            }
            parent.registerEventListener(for: parent.events.ChildNodeDisconnected) { _ in
                counts.disconnectedNodes += 1
            }
            parent.scheduleCorpusImport(queue, importMode: importMode)
            parent.initialize()
        }
        return (parent, queue, counts)
    }

    /// Runs a parallel import of the given queue on the given parent and returns the import workers.
    /// By default, these are mock fuzzers with the given runners.
    private func runParallelImport(
        on parent: Fuzzer, importing queue: ThreadSafeImportQueue, numWorkers: Int,
        importMode: CorpusImportMode = .full, runner: ScriptRunner? = nil,
        referenceRunner: ScriptRunner? = nil, makeWorker: ((Configuration) -> Fuzzer)? = nil
    ) -> [Fuzzer] {
        // The import workers are created concurrently.
        let workersLock = NSLock()
        var workers = [Fuzzer]()
        let importer = ParallelCorpusImporter(
            parent: parent, importQueue: queue, importMode: importMode, numWorkers: numWorkers
        ) { instanceId in
            let config = Configuration(logLevel: .error, instanceId: instanceId)
            let worker =
                makeWorker?(config)
                ?? makeMockFuzzer(
                    config: config, runner: runner, referenceRunner: referenceRunner,
                    initialize: false)
            workersLock.withLock { workers.append(worker) }
            return worker
        }

        let done = DispatchSemaphore(value: 0)
        importer.start { done.signal() }
        #expect(done.wait(timeout: .now() + 60) == .success)
        return workers
    }

    @Test func testParallelImport() {
        let programs = makePrograms(50)
        let (parent, queue, counts) = makeParent(importing: programs)

        let workers = runParallelImport(on: parent, importing: queue, numWorkers: 4)

        #expect(workers.count == 4)
        #expect(workers.allSatisfy { worker in worker.sync { worker.isStopped } })
        #expect(queue.isEmpty)
        #expect(queue.statistics.numberOfProgramsProcessedSoFar == programs.count)
        parent.sync {
            // The parent adopted the merged corpus, completed its import and stored all programs.
            #expect(parent.state == .fuzzing)
            #expect(Set(parent.corpus.allPrograms().map { $0.id }) == Set(programs.map { $0.id }))
            #expect(counts.interestingPrograms == programs.count)
            #expect(counts.completedImports == 1)
        }
    }

    @Test func testExecutionStatisticsOfImportWorkersAreAdopted() {
        let programs = makePrograms(20)

        // Import the same programs sequentially on a single instance as a reference.
        let reference = makeMockFuzzer(config: Configuration(logLevel: .error), initialize: false)
        let referenceDone = DispatchSemaphore(value: 0)
        var referenceStatistics = Fuzzilli_Protobuf_Statistics()
        reference.sync {
            reference.addModule(Statistics())
            reference.registerEventListener(for: reference.events.CorpusImportComplete) {
                referenceStatistics = Statistics.instance(for: reference)!.compute()
                reference.shutdown(reason: .finished)
                referenceDone.signal()
            }
            reference.scheduleCorpusImport(ThreadSafeImportQueue(programs), importMode: .full)
            reference.initialize()
            reference.start()
        }
        #expect(referenceDone.wait(timeout: .now() + 60) == .success)
        #expect(referenceStatistics.totalExecs == UInt64(programs.count))

        let (parent, queue, counts) = makeParent(importing: programs)
        _ = runParallelImport(on: parent, importing: queue, numWorkers: 4)

        parent.sync {
            // The parent didn't execute anything itself, but adopted the executions of the import
            // workers, which were connected as child nodes during the import and are no longer
            // counted as such.
            let statistics = Statistics.instance(for: parent)!.compute()
            #expect(statistics.totalExecs == referenceStatistics.totalExecs)
            #expect(statistics.numChildNodes == 0)
            #expect(counts.connectedNodes > 0)
            #expect(counts.connectedNodes == counts.disconnectedNodes)
        }
    }

    @Test func testLiveStatisticsDuringImport() {
        let programs = makePrograms(100)
        let (parent, queue, counts) = makeParent(importing: programs)
        // With two import workers, the import takes at least a second.
        let importer = ParallelCorpusImporter(
            parent: parent, importQueue: queue, importMode: .full, numWorkers: 2
        ) { instanceId in
            makeMockFuzzer(
                config: Configuration(logLevel: .error, instanceId: instanceId),
                runner: SlowScriptRunner(delay: 0.02), initialize: false)
        }
        let done = DispatchSemaphore(value: 0)
        importer.start { done.signal() }

        // Let the import workers execute some programs, then hand their statistics to the parent,
        // which happens through the workers' and then the parent's queue.
        Thread.sleep(forTimeInterval: 0.3)
        importer.updateStatistics()
        Thread.sleep(forTimeInterval: 0.2)
        let liveStatistics = parent.sync { Statistics.instance(for: parent)!.compute() }
        #expect(liveStatistics.numChildNodes == 2)
        #expect(liveStatistics.totalExecs > 0)
        #expect(liveStatistics.totalExecs < UInt64(programs.count))

        #expect(done.wait(timeout: .now() + 60) == .success)
        parent.sync {
            let statistics = Statistics.instance(for: parent)!.compute()
            #expect(statistics.numChildNodes == 0)
            #expect(statistics.totalExecs == UInt64(programs.count))
            #expect(counts.connectedNodes == 2)
            #expect(counts.disconnectedNodes == 2)
        }
    }

    @Test func testImportWorkersThatCannotJoin() {
        // With a single program, the queue is likely depleted before all import workers joined.
        let programs = makePrograms(1)
        let (parent, queue, counts) = makeParent(importing: programs)

        let workers = runParallelImport(on: parent, importing: queue, numWorkers: 4)

        #expect(workers.allSatisfy { worker in worker.sync { worker.isStopped } })
        parent.sync {
            #expect(parent.state == .fuzzing)
            #expect(parent.corpus.size == 1)
            #expect(counts.completedImports == 1)
        }
    }

    @Test func testCrashesAreForwardedToParent() {
        let marker = "CRASH_MARKER"
        let programs = makePrograms(3) + makePrograms(1, firstValue: 3, marker: marker)
        let (parent, queue, counts) = makeParent(importing: programs)

        _ = runParallelImport(
            on: parent, importing: queue, numWorkers: 2,
            runner: MarkerScriptRunner(marker: marker, outcome: .crashed(9)))

        parent.sync {
            // The crashing program isn't imported, but the crash is forwarded to the parent.
            #expect(parent.corpus.size == 3)
            #expect(counts.crashes == 1)
        }
    }

    @Test func testDifferentialsAreForwardedToParent() {
        // Differentials are only processed by instances that perform differential fuzzing, i.e. that
        // have a reference runner. On those, every successful execution is followed by a reference run
        // that requires the dump files of the engine, which can't be mocked here. So all programs are
        // differentials, for which there is no reference run.
        let marker = "DIFFERENTIAL_MARKER"
        let programs = makePrograms(2, marker: marker)
        let (parent, queue, counts) = makeParent(importing: programs)

        _ = runParallelImport(
            on: parent, importing: queue, numWorkers: 2,
            runner: MarkerScriptRunner(marker: marker, outcome: .differential),
            referenceRunner: MockScriptRunner())

        parent.sync {
            // The differential programs aren't imported, but the differentials are forwarded.
            #expect(parent.corpus.size == 0)
            #expect(counts.differentials == programs.count)
        }
    }

    @Test func testExcludedWasmProgramsAreStoredByParent() throws {
        let storageDir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "fuzzilli_parallel_import_test_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storageDir) }

        let wasmProgram = Self.baseFuzzer.sync {
            let b = Self.baseFuzzer.makeBuilder()
            b.buildWasmModule { m in
                m.addWasmFunction(with: [] => [.wasmi32]) { f, _, _ in
                    [f.consti32(42)]
                }
            }
            return b.finalize()
        }
        let programs = makePrograms(3) + [wasmProgram]

        // As configured by the CLI: Wasm is disabled and the parent and the import workers know the
        // storage path, but only the parent has a Storage module.
        let runner = MockScriptRunner()
        // The Storage module writes the arguments that follow the binary to settings.json.
        runner.processArguments = ["d8"]
        let parent = makeMockFuzzer(
            config: Configuration(
                logLevel: .error, isWasmEnabled: false, storagePath: storageDir.path),
            runner: runner, initialize: false)
        let queue = ThreadSafeImportQueue(programs)
        parent.sync {
            parent.addModule(Statistics())
            parent.addModule(Storage(for: parent, storageDir: storageDir.path))
            parent.scheduleCorpusImport(queue, importMode: .full)
            parent.initialize()
        }

        let importer = ParallelCorpusImporter(
            parent: parent, importQueue: queue, importMode: .full, numWorkers: 2
        ) { instanceId in
            makeMockFuzzer(
                config: Configuration(
                    logLevel: .error, isWasmEnabled: false, storagePath: storageDir.path,
                    instanceId: instanceId),
                initialize: false)
        }
        let done = DispatchSemaphore(value: 0)
        importer.start { done.signal() }
        #expect(done.wait(timeout: .now() + 60) == .success)

        // The Wasm program isn't imported, but the parent stores it.
        #expect(queue.statistics.numberOfProgramsRequiringWasmButDisabled == 1)
        parent.sync {
            #expect(parent.corpus.size == 3)
        }
        let excludedDir = storageDir.appendingPathComponent(Configuration.excludedWasmDirectory)
        let files = try FileManager.default.contentsOfDirectory(atPath: excludedDir.path)
        #expect(
            files.sorted() == ["program_\(wasmProgram.id).fzil", "program_\(wasmProgram.id).js"])
    }

    @Test func testStatisticsUpdateDuringWorkerSetUp() {
        let programs = makePrograms(10)
        let (parent, queue, counts) = makeParent(importing: programs)
        let isInInit = DispatchSemaphore(value: 0)
        let allowInitToFinish = DispatchSemaphore(value: 0)

        // The first import worker blocks while it is initialized, the second one doesn't.
        let workersLock = NSLock()
        var secondWorker: Fuzzer? = nil
        let importer = ParallelCorpusImporter(
            parent: parent, importQueue: queue, importMode: .full, numWorkers: 2
        ) { instanceId in
            let config = Configuration(logLevel: .error, instanceId: instanceId)
            if instanceId == 1 {
                let runner = BlockingInitScriptRunner(
                    onInitEntered: { isInInit.signal() }, allowInitToFinish: allowInitToFinish)
                return makeMockFuzzer(config: config, runner: runner, initialize: false)
            }
            let worker = makeMockFuzzer(config: config, initialize: false)
            workersLock.withLock { secondWorker = worker }
            return worker
        }
        let done = DispatchSemaphore(value: 0)
        importer.start { done.signal() }
        #expect(isInInit.wait(timeout: .now() + 10) == .success)

        // Hand the statistics to the parent while the first import worker is still being set up.
        importer.updateStatistics()
        workersLock.withLock { secondWorker }?.sync {}
        parent.sync {}

        allowInitToFinish.signal()
        #expect(done.wait(timeout: .now() + 60) == .success)
        parent.sync {
            #expect(parent.corpus.size == programs.count)
            #expect(counts.completedImports == 1)
            #expect(counts.connectedNodes == counts.disconnectedNodes)
        }
    }

    @Test func testParentShutdownDuringWorkerSetUp() {
        typealias CoverageWritingRunner = DeterministicCoverageTests.CoverageWritingRunner

        let programs = makePrograms(20)
        let (parent, queue, counts) = makeParent(importing: programs)
        let numWorkers = 2
        let isInInit = DispatchSemaphore(value: 0)
        let allowInitToFinish = DispatchSemaphore(value: 0)
        let isShutDown = DispatchSemaphore(value: 0)
        let reasonsLock = NSLock()
        var shutdownReasons = [ShutdownReason]()

        // All import workers block while they are initialized. They use a real coverage evaluator,
        // which must not be initialized after it was shut down, and slow executions, so that they
        // can't complete the import before the shutdown of the parent reaches them.
        let importer = ParallelCorpusImporter(
            parent: parent, importQueue: queue, importMode: .full, numWorkers: numWorkers
        ) { instanceId in
            let coverageRunner = CoverageWritingRunner()
            let evaluator = ProgramCoverageEvaluator(runner: coverageRunner)
            coverageRunner.sharedMemory = evaluator.sharedMemory
            let runner = BlockingInitScriptRunner(
                wrapping: coverageRunner, delay: 0.1, onInitEntered: { isInInit.signal() },
                allowInitToFinish: allowInitToFinish)
            let worker = makeMockFuzzer(
                config: Configuration(logLevel: .error, instanceId: instanceId), runner: runner,
                evaluator: evaluator, initialize: false)
            worker.sync {
                worker.registerEventListener(for: worker.events.ShutdownComplete) { reason in
                    reasonsLock.withLock { shutdownReasons.append(reason) }
                    isShutDown.signal()
                }
            }
            return worker
        }
        importer.start {}
        for _ in 0..<numWorkers {
            #expect(isInInit.wait(timeout: .now() + 10) == .success)
        }

        // The parent shuts down while the import workers are still being set up.
        parent.sync { parent.shutdown(reason: .userInitiated) }
        for _ in 0..<numWorkers {
            allowInitToFinish.signal()
        }

        // The import workers complete their set-up and are then shut down as well. The import is
        // aborted.
        for _ in 0..<numWorkers {
            #expect(isShutDown.wait(timeout: .now() + 10) == .success)
        }
        #expect(reasonsLock.withLock { shutdownReasons } == [.parentShutdown, .parentShutdown])
        #expect(!queue.isEmpty)
        #expect(parent.sync { counts.completedImports } == 0)
    }

    @Test func testStoppedWorkerIsNotSetUp() {
        let programs = makePrograms(10)
        let (parent, queue, _) = makeParent(importing: programs)
        let isFinished = DispatchSemaphore(value: 0)

        // The second import worker is stopped before the importer sets it up, as if the parent had
        // shut down at that point.
        let workersLock = NSLock()
        var stoppedWorker: Fuzzer? = nil
        let importer = ParallelCorpusImporter(
            parent: parent, importQueue: queue, importMode: .full, numWorkers: 2
        ) { instanceId in
            let worker = makeMockFuzzer(
                config: Configuration(logLevel: .error, instanceId: instanceId), initialize: false)
            worker.sync {
                if instanceId == 1 {
                    worker.registerEventListener(for: worker.events.ShutdownComplete) { _ in
                        isFinished.signal()
                    }
                } else {
                    worker.shutdown(reason: .parentShutdown)
                }
            }
            if instanceId != 1 {
                workersLock.withLock { stoppedWorker = worker }
            }
            return worker
        }
        importer.start {}

        // The other import worker isn't affected.
        #expect(isFinished.wait(timeout: .now() + 10) == .success)
        #expect(queue.isEmpty)

        // The stopped import worker wasn't initialized, which could crash (e.g. its coverage
        // evaluator has released its shared memory). This runs after its skipped set-up.
        if let worker = workersLock.withLock({ stoppedWorker }) {
            #expect(!worker.sync { worker.isInitialized })
        } else {
            Issue.record("The second import worker wasn't created")
        }
    }

    @Test func testImportWorkersShareFoundEdges() {
        typealias CoverageWritingRunner = DeterministicCoverageTests.CoverageWritingRunner

        // All programs of a group hit the same edge, which the programs of the other groups don't
        // hit. The programs of a group are next to each other in the import queue, so that
        // different import workers import them at the same time.
        let numGroups = 10
        let programsPerGroup = 4
        var edgesOfMarker = [String: [UInt32]]()
        var programs = [Program]()
        var groupOfProgram = [UUID: Int]()
        for group in 0..<numGroups {
            let marker = "group\(group)_"
            edgesOfMarker[marker] = [UInt32(100 + group)]
            let programsOfGroup = makePrograms(
                programsPerGroup, firstValue: group * programsPerGroup, marker: marker)
            programsOfGroup.forEach { groupOfProgram[$0.id] = group }
            programs += programsOfGroup
        }
        // An edge that no imported program hits.
        edgesOfMarker["unseen_"] = [500]

        // The parent and the import workers evaluate the real coverage, which the runner writes
        // like an instrumented engine. Executions take a moment, so that all import workers take
        // part in the import.
        func makeInstance(_ config: Configuration) -> Fuzzer {
            let runner = CoverageWritingRunner()
            runner.edgesOfMarker = edgesOfMarker
            runner.delay = 0.005
            let evaluator = ProgramCoverageEvaluator(runner: runner)
            runner.sharedMemory = evaluator.sharedMemory
            return makeMockFuzzer(
                config: config, runner: runner, evaluator: evaluator, initialize: false)
        }

        let importMode = CorpusImportMode.interestingOnly(shouldMinimize: false)
        let (parent, queue, counts) = makeParent(
            importing: programs, importMode: importMode,
            fuzzer: makeInstance(Configuration(logLevel: .error)))
        let workers = runParallelImport(
            on: parent, importing: queue, numWorkers: 4, importMode: importMode,
            makeWorker: makeInstance)
        #expect(workers.count == 4)

        // The first import worker to find the edge of a group imports its program. The others
        // reject their programs of that group, even if they have found the edge at the same time.
        // Without sharing the found edges, every import worker would import a program of every
        // group that it comes across.
        let statistics = queue.statistics
        #expect(statistics.numberOfProgramsProcessedSoFar == programs.count)
        #expect(statistics.numberOfProgramsThatWereImport == numGroups)
        #expect(
            statistics.numberOfProgramsNotImportedBecauseUninteresting
                == programs.count - numGroups)

        parent.sync {
            // The merged corpus has one program per group.
            let importedGroups = parent.corpus.allPrograms().map { groupOfProgram[$0.id] }
            #expect(importedGroups.count == numGroups)
            #expect(Set(importedGroups) == Set((0..<numGroups).map { $0 }))
            #expect(counts.interestingPrograms == numGroups)
            #expect(counts.completedImports == 1)

            // The parent adopted the merged coverage: the edges of all groups are found, others
            // not.
            for program in programs {
                let execution = parent.execute(program, purpose: .fuzzing)
                #expect(parent.evaluator.evaluate(execution) == nil)
            }
            let unseenProgram = makePrograms(1, firstValue: programs.count, marker: "unseen_")[0]
            let aspects = parent.evaluator.evaluate(
                parent.execute(unseenProgram, purpose: .fuzzing))
            #expect((aspects as? CovEdgeSet)?.getNewEdges() == [500])
        }
    }

    @Test func testMergeStatesDeduplicatesPrograms() throws {
        let shared = makePrograms(2)
        let onlyFirst = makePrograms(1, firstValue: 2)
        let onlySecond = makePrograms(1, firstValue: 3)

        func exportedState(of programs: [Program]) throws -> Data {
            let fuzzer = makeMockFuzzer()
            return try fuzzer.sync {
                for program in programs {
                    fuzzer.corpus.add(program, ProgramAspects(outcome: .succeeded))
                }
                return try fuzzer.exportState()
            }
        }
        let states = [
            try exportedState(of: shared + onlyFirst), try exportedState(of: shared + onlySecond),
        ]

        let parent = makeMockFuzzer()
        let importer = ParallelCorpusImporter(
            parent: parent, importQueue: ThreadSafeImportQueue([]), importMode: .full,
            numWorkers: 1
        ) { _ in
            makeMockFuzzer()
        }
        try parent.sync {
            try parent.importState(importer.mergeStates(states))
            let expectedIds = (shared + onlyFirst + onlySecond).map { $0.id }
            #expect(parent.corpus.size == expectedIds.count)
            #expect(Set(parent.corpus.allPrograms().map { $0.id }) == Set(expectedIds))
        }
    }
}
