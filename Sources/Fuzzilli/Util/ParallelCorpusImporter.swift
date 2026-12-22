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

/// Imports the corpus scheduled on a fuzzer instance (the "parent") in parallel, using temporary,
/// symmetric import workers.
///
/// The import workers are regular fuzzer instances with only a `Statistics` module. They import
/// programs from the parent's shared import queue in the regular `.corpusImport` state. During the
/// import, they are child nodes of the parent's `Statistics` module, which periodically receives their
/// statistics. Once all of them are done, their states are merged, the parent adopts the merged state
/// (which completes its corpus import) as well as their final statistics, and the import workers are
/// shut down.
///
/// The import workers share the edges they found (see `SharedCoverageBitmap`), so that a program is
/// only imported if it triggers edges that no other import worker has found yet, like in a sequential
/// import.
///
/// The parent itself doesn't import any programs: it must be initialized, but must not be started
/// before the parallel import is complete.
///
/// Only corpora whose exported state is a plain list of programs (i.e. `BasicCorpus`) are supported.
public class ParallelCorpusImporter {
    /// Creates the (uninitialized) import worker with the given instance id. The importer adds the
    /// `Statistics` module to it.
    ///
    /// The import workers are created concurrently, so the factory must be safe to call from multiple
    /// threads at the same time.
    public typealias WorkerFactory = (_ instanceId: Int) -> Fuzzer

    /// Interval in which the progress of the import is logged.
    private static let progressLogInterval = 1 * Minutes

    /// Interval in which the statistics of the import workers are handed to the parent. This is a
    /// fraction of the interval in which the workers' Statistics modules update their executions per
    /// second (30s) and in which the statistics are typically printed (1 minute), so that the printed
    /// statistics are reasonably up to date.
    private static let statisticsUpdateInterval = 15 * Seconds

    private let parent: Fuzzer
    private let importQueue: ThreadSafeImportQueue
    private let importMode: CorpusImportMode
    private let numWorkers: Int
    private let makeWorker: WorkerFactory
    private let logger = Logger(withLabel: "ParallelCorpusImporter")

    /// The edges found by all import workers.
    private let sharedCoverage = SharedCoverageBitmap()

    /// Serializes the access to `workers` and `exportedStates`.
    private let lock = DispatchQueue(label: "fuzzilli.parallel-corpus-importer")

    /// The import workers while the import is running. Only accessed on `lock`.
    private var workers = [Fuzzer]()

    /// The exported states of the import workers that completed their import. Only accessed on `lock`.
    private var exportedStates = [Data]()

    /// Whether the parallel import is complete. Only accessed on the parent's queue.
    private var isComplete = false

    /// Creates an importer for the given corpus import, which must be the one scheduled on the parent
    /// with the given mode. An importer performs a single import.
    public init(
        parent: Fuzzer, importQueue: ThreadSafeImportQueue, importMode: CorpusImportMode,
        numWorkers: Int, makeWorker: @escaping WorkerFactory
    ) {
        precondition(numWorkers > 0)
        self.parent = parent
        self.importQueue = importQueue
        self.importMode = importMode
        self.numWorkers = numWorkers
        self.makeWorker = makeWorker
    }

    /// Runs the parallel import of the corpus scheduled on the parent.
    ///
    /// Must not be called on the queue of a fuzzer instance. Returns once the import workers are
    /// created, while they are still being initialized. Once all import workers are done, the parent
    /// adopts their merged state, completing its corpus import, and `completion` is invoked on the
    /// parent's queue.
    public func start(completion: @escaping () -> Void) {
        assert(
            parent.sync { parent.currentImportQueue } === importQueue,
            "The import queue must be the one of the corpus import scheduled on the parent")

        // Creating an import worker and especially initializing it (which spawns its engine process)
        // takes a while, so both happen concurrently for all import workers. Otherwise, the first
        // import workers would already import for seconds before the last ones have even started.
        let startTime = Date()
        let workers = makeWorkersConcurrently()
        lock.sync { self.workers = workers }

        parent.sync {
            logger.info(
                "Importing \(importQueue.count) programs in parallel with \(numWorkers) import workers"
            )
            // Stop the import workers when the parent shuts down, e.g. if the import is aborted.
            parent.registerEventListener(for: parent.events.Shutdown) { _ in
                self.lock.async {
                    for worker in self.workers {
                        worker.async { worker.shutdown(reason: .parentShutdown) }
                    }
                }
            }
            scheduleProgressLog()
            scheduleStatisticsUpdates()
        }

        // Each import worker is set up (and thereby initialized) and started on its own queue, so that
        // all engine processes are spawned at the same time.
        //
        // If the parent shuts down while the import workers are being set up, the listener above
        // enqueues their shutdown behind their set-up, so they are first set up and then shut down.
        // Should an import worker be stopped before its set-up, the set-up is skipped, as
        // `Fuzzer.async` doesn't run anything on a stopped instance: a stopped worker must not be
        // initialized anymore. Either way, the import is aborted and never completes.
        let group = DispatchGroup()
        let setUpGroup = DispatchGroup()
        for worker in workers {
            group.enter()
            setUpGroup.enter()
            worker.async {
                let hasJoined = self.setUp(worker, onCompletion: { group.leave() })
                // The worker is set up at this point. Starting it already imports its first program,
                // which must not count as set-up time. Leaving this group first also means that the
                // set-up of all import workers is reported before the import can complete.
                setUpGroup.leave()
                if hasJoined {
                    worker.start()
                } else {
                    group.leave()
                }
            }
        }

        setUpGroup.notify(queue: lock) {
            let duration = Date().timeIntervalSince(startTime)
            self.parent.async {
                self.logger.info(
                    "Creating and initializing \(self.numWorkers) import workers took \(String(format: "%.2f", duration))s"
                )
            }
        }

        group.notify(queue: lock) {
            let states = self.exportedStates
            self.exportedStates.removeAll()
            self.workers.removeAll()
            self.parent.async {
                self.isComplete = true
                self.adoptMergedState(of: states)
                completion()
            }
        }
    }

    /// Creates all import workers concurrently with the factory. Blocks until all of them are created.
    private func makeWorkersConcurrently() -> [Fuzzer] {
        var workers = [Fuzzer?](repeating: nil, count: numWorkers)
        workers.withUnsafeMutableBufferPointer { buffer in
            // Every iteration only writes its own element, so no synchronization is needed.
            DispatchQueue.concurrentPerform(iterations: numWorkers) { index in
                buffer[index] = makeWorker(index + 1)
            }
        }
        return workers.map { $0! }
    }

    /// Sets up the given import worker to import from the import queue. Must be called on the worker's
    /// queue. This happens concurrently for all import workers.
    ///
    /// Returns false if the worker can't join the import because the queue was already depleted by the
    /// other import workers. In that case, the worker is shut down right away.
    private func setUp(_ worker: Fuzzer, onCompletion: @escaping () -> Void) -> Bool {
        // Collect the execution statistics of the import, which are handed to the parent periodically
        // and once the worker is done. The worker doesn't fuzz, so the periodic mutator statistics
        // would be meaningless.
        worker.addModule(Statistics(printsPeriodicStatistics: false))

        // The import workers have neither a Storage nor a ThreadChild module, so forward crashes,
        // differentials and log messages to the parent, like regular workers do. Unlike regular
        // workers, they also forward the programs that are excluded as Wasm is disabled: in a
        // sequential import, the main instance would find them itself, so they shouldn't get lost in
        // a parallel one. The worker has already determined the behaviour of a differential, so the
        // event is dispatched on the parent as is (the parent of a regular worker runs them again,
        // see importDifferential).
        let parent = self.parent
        let workerId = worker.id
        worker.registerEventListener(for: worker.events.CrashFound) { ev in
            parent.async { parent.importCrash(ev.program, origin: .child(id: workerId)) }
        }
        worker.registerEventListener(for: worker.events.DifferentialFound) { ev in
            parent.async { parent.dispatchEvent(parent.events.DifferentialFound, data: ev) }
        }
        worker.registerEventListener(for: worker.events.ExcludedWasmProgramFound) { program in
            parent.async {
                parent.dispatchEvent(parent.events.ExcludedWasmProgramFound, data: program)
            }
        }
        worker.registerEventListener(for: worker.events.Log) { ev in
            parent.async { parent.dispatchEvent(parent.events.Log, data: ev) }
        }

        worker.registerEventListener(for: worker.events.CorpusImportComplete) { [unowned worker] in
            // Export the state and shut the worker down right away, so that it doesn't start fuzzing.
            let state: Data
            do {
                state = try worker.exportState()
            } catch {
                self.logger.fatal("Failed to export the state of an import worker: \(error)")
            }
            // The final statistics are handed to the parent before the completion is signaled, so that
            // the parent has adopted them (on its serial queue) before it completes its corpus import.
            let statistics = Statistics.instance(for: worker)!.compute()
            parent.async { self.adoptFinalStatistics(statistics, of: workerId) }
            self.lock.async {
                self.exportedStates.append(state)
                onCompletion()
            }
            worker.shutdown(reason: .finished)
        }

        worker.scheduleCorpusImport(importQueue, importMode: importMode, reportsStatistics: false)
        guard worker.state == .corpusImport else {
            worker.shutdown(reason: .finished)
            return false
        }
        // Without sharing the found edges, every import worker would import (and check for determinism)
        // the first program that triggers an edge, even if other import workers have already found it.
        (worker.evaluator as? ProgramCoverageEvaluator)?.sharedCoverage = sharedCoverage
        // The worker is a child node of the parent's Statistics module for the duration of the import.
        // This is enqueued on the parent's queue before any of the worker's statistics.
        parent.async { parent.dispatchEvent(parent.events.ChildNodeConnected, data: workerId) }
        worker.initialize()
        return true
    }

    /// Hands the current statistics of all running import workers to the parent, so that its global
    /// statistics reflect the import (e.g. the executions per second of all import workers).
    func updateStatistics() {
        let parent = self.parent
        let workers = lock.sync { self.workers }
        for worker in workers {
            let workerId = worker.id
            // Skipped if the worker has already shut down. If it shuts down afterwards, its final
            // statistics follow on the parent's queue. A worker also has no statistics yet if it
            // isn't set up, which only happens if this runs before its set-up was enqueued.
            worker.async {
                guard let statistics = Statistics.instance(for: worker)?.compute() else { return }
                parent.async {
                    Statistics.instance(for: parent)?.importData(statistics, from: workerId)
                }
            }
        }
    }

    /// Lets the parent adopt the final statistics of an import worker and disconnects it from the
    /// parent's Statistics module. The cumulative values of a disconnected node (e.g. the total number
    /// of executions) remain part of the parent's global statistics, while its averages don't. Must be
    /// called on the parent's queue.
    private func adoptFinalStatistics(_ statistics: Fuzzilli_Protobuf_Statistics, of workerId: UUID)
    {
        Statistics.instance(for: parent)?.importData(statistics, from: workerId)
        parent.dispatchEvent(parent.events.ChildNodeDisconnected, data: workerId)
    }

    /// Periodically hands the statistics of the import workers to the parent. Must be called on the
    /// parent's queue.
    private func scheduleStatisticsUpdates() {
        parent.timers.runAfter(Self.statisticsUpdateInterval) { [weak self] in
            guard let self, !self.isComplete else { return }
            self.updateStatistics()
            self.scheduleStatisticsUpdates()
        }
    }

    /// Periodically logs the progress of the import. Must be called on the parent's queue.
    private func scheduleProgressLog() {
        parent.timers.runAfter(Self.progressLogInterval) { [weak self] in
            guard let self, !self.isComplete else { return }
            let processed = self.importQueue.statistics.numberOfProgramsProcessedSoFar
            self.logger.info(
                "Parallel corpus import progress: processed \(processed) of \(self.importQueue.initialCount) programs"
            )
            self.scheduleProgressLog()
        }
    }

    /// Merges the given states and lets the parent adopt them. Must be called on the parent's queue.
    private func adoptMergedState(of states: [Data]) {
        let mergedState: Data?
        if states.isEmpty {
            mergedState = nil
        } else {
            let (state, duration) = measureTime { mergeStates(states) }
            logger.info(
                "Merging the states of \(states.count) import workers took \(String(format: "%.2f", duration))s"
            )
            mergedState = state
        }

        do {
            try parent.finishCorpusImport(adopting: mergedState)
        } catch {
            logger.fatal("Failed to adopt the merged state of the parallel corpus import: \(error)")
        }
    }

    /// Merges the given exported states of the import workers into a single state (the union of their
    /// corpora and coverage). Any failure to decode or encode a state is fatal, as silently dropping a
    /// state would lose imported programs.
    func mergeStates(_ states: [Data]) -> Data {
        var coverageStates = [Data]()
        var programs = [Program]()
        var seenProgramIds = Set<UUID>()
        for data in states {
            let state: Fuzzilli_Protobuf_FuzzerState
            let statePrograms: [Program]
            do {
                state = try Fuzzilli_Protobuf_FuzzerState(serializedBytes: data)
                statePrograms = try decodeProtobufCorpus(state.corpus)
            } catch {
                logger.fatal("Failed to decode the state of an import worker: \(error)")
            }
            if !state.evaluatorState.isEmpty {
                coverageStates.append(state.evaluatorState)
            }
            for program in statePrograms where seenProgramIds.insert(program.id).inserted {
                programs.append(program)
            }
        }

        var mergedState = Fuzzilli_Protobuf_FuzzerState()
        mergedState.evaluatorState = ProgramCoverageEvaluator.mergeCoverageStates(coverageStates)
        mergedState.isWasmEnabled = parent.config.isWasmEnabled
        mergedState.areBundlesEnabled = parent.config.generateBundle
        do {
            mergedState.corpus = try encodeProtobufCorpus(programs)
            return try mergedState.serializedData()
        } catch {
            logger.fatal(
                "Failed to encode the merged state of the parallel corpus import: \(error)")
        }
    }
}
