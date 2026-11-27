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
/// programs from the parent's shared import queue in the regular `.corpusImport` state. Once all of
/// them are done, their states are merged, the parent adopts the merged state (which completes its
/// corpus import) as well as their execution statistics, and the import workers are shut down.
///
/// The parent itself doesn't import any programs: it must be initialized, but must not be started
/// before the parallel import is complete.
///
/// Only corpora whose exported state is a plain list of programs (i.e. `BasicCorpus`) are supported.
public class ParallelCorpusImporter {
    /// Creates the (uninitialized) import worker with the given instance id. The importer adds the
    /// `Statistics` module to it.
    public typealias WorkerFactory = (_ instanceId: Int) -> Fuzzer

    /// Interval in which the progress of the import is logged.
    private static let progressLogInterval = 1 * Minutes

    private let parent: Fuzzer
    private let importQueue: ThreadSafeImportQueue
    private let importMode: CorpusImportMode
    private let numWorkers: Int
    private let makeWorker: WorkerFactory
    private let logger = Logger(withLabel: "ParallelCorpusImporter")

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
    /// Must not be called on the queue of a fuzzer instance. Once all import workers are done, the
    /// parent adopts their merged state, completing its corpus import, and `completion` is invoked on
    /// the parent's queue.
    public func start(completion: @escaping () -> Void) {
        assert(
            parent.sync { parent.currentImportQueue } === importQueue,
            "The import queue must be the one of the corpus import scheduled on the parent")

        let workers = (1...numWorkers).map(makeWorker)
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
        }

        let group = DispatchGroup()
        for worker in workers {
            group.enter()
            let hasJoined = worker.sync {
                setUp(worker, onCompletion: { group.leave() })
            }
            if hasJoined {
                worker.async { worker.start() }
            } else {
                group.leave()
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

    /// Sets up the given import worker to import from the import queue. Must be called on the worker's
    /// queue.
    ///
    /// Returns false if the worker can't join the import because the queue was already depleted by the
    /// other import workers. In that case, the worker is shut down right away.
    private func setUp(_ worker: Fuzzer, onCompletion: @escaping () -> Void) -> Bool {
        // Collect the execution statistics of the import, which the parent adopts once the worker is
        // done. The worker doesn't fuzz, so the periodic mutator statistics would be meaningless.
        worker.addModule(Statistics(printsPeriodicStatistics: false))

        // The import workers have neither a Storage nor a ThreadChild module, so forward crashes and log
        // messages to the parent, like regular workers do. Unlike regular workers, they also forward
        // differentials: in a sequential import, the main instance would find them itself, so they
        // shouldn't get lost in a parallel one. The worker has already determined their behaviour, so
        // the event is dispatched on the parent as is.
        let parent = self.parent
        let workerId = worker.id
        worker.registerEventListener(for: worker.events.CrashFound) { ev in
            parent.async { parent.importCrash(ev.program, origin: .child(id: workerId)) }
        }
        worker.registerEventListener(for: worker.events.DifferentialFound) { ev in
            parent.async { parent.dispatchEvent(parent.events.DifferentialFound, data: ev) }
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
            // The statistics are handed to the parent before the completion is signaled, so that the
            // parent has adopted them (on its serial queue) before it completes its corpus import.
            let statistics = Statistics.instance(for: worker)!.compute()
            parent.async { self.adoptStatistics(statistics, of: workerId) }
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
        worker.initialize()
        return true
    }

    /// Lets the parent adopt the final statistics of an import worker, like those of a child node that
    /// has disconnected: its cumulative values (e.g. the total number of executions) are added to the
    /// parent's global statistics, while its averages aren't. Must be called on the parent's queue.
    private func adoptStatistics(_ statistics: Fuzzilli_Protobuf_Statistics, of workerId: UUID) {
        guard let parentStatistics = Statistics.instance(for: parent) else { return }
        parent.dispatchEvent(parent.events.ChildNodeConnected, data: workerId)
        parentStatistics.importData(statistics, from: workerId)
        parent.dispatchEvent(parent.events.ChildNodeDisconnected, data: workerId)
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
