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

/// Timeouts are configured either by a single value, then this value will be
/// used, or by an interval, in which case a value will be determined on
/// start-up. Timeouts are in milliseconds.
public enum Timeout {
    case value(UInt32)
    case interval(UInt32, UInt32)

    public func maxTimeout() -> UInt32 {
        switch self {
        case .value(let value):
            return value
        case .interval(_, let max):
            return max
        }
    }
}

public class Fuzzer {
    /// Id of this fuzzer.
    public let id: UUID

    /// Has this fuzzer been initialized?
    public private(set) var isInitialized = false

    /// Has this fuzzer been stopped?
    public private(set) var isStopped = false

    /// The configuration used by this fuzzer.
    public var config: Configuration

    /// The list of events that can be dispatched on this fuzzer instance.
    public let events: Events

    /// Timer API for this fuzzer.
    public let timers: Timers

    /// The script runner used to execute generated scripts.
    public let runner: ScriptRunner

    /// The script runners used to compare against in differential executions.
    public let referenceRunner: ScriptRunner?

    /// The fuzzer engine producing new programs from existing ones and executing them.
    public let engine: FuzzEngine

    /// The active code generators. It is possible to change these (temporarily) at runtime. This is e.g. done by some ProgramTemplates.
    public private(set) var codeGenerators: WeightedList<CodeGenerator>

    // This needs to stay in sync with the provided codeGenerators.
    public private(set) var contextGraph: ContextGraph

    /// The active program templates. These are only used if the HybridEngine is enabled.
    public let programTemplates: WeightedList<ProgramTemplate>

    /// The mutators used by the engine.
    public let mutators: WeightedList<Mutator>

    /// The evaluator to score generated programs.
    public let evaluator: ProgramEvaluator

    /// The model of the target environment.
    public let environment: JavaScriptEnvironment

    /// The lifter to translate FuzzIL programs to the target language.
    public let lifter: Lifter

    /// The corpus of "interesting" programs found so far.
    public let corpus: Corpus

    /// The minimizer to shrink programs that cause crashes or trigger new interesting behaviour.
    public let minimizer: Minimizer

    /// The engine used for initial corpus generation (if performed).
    public let corpusGenerationEngine: GenerativeEngine

    /// The possible states of a fuzzer.
    public enum State {
        // Initial state of the fuzzer. Will be changed to one of the below states during
        // initialization.
        case uninitialized

        // When running as a child node for distributed fuzzing, indicates that we're waiting
        // for our parent node to send as our initial corpus.
        // Child nodes remain in this state (and do effectively nothing) until they have
        // received a corpus (containing at least one program) from their parent node.
        case waiting

        // Importing and potentially minimizing an existing corpus.
        case corpusImport

        // Generating an initial corpus. Used when no existing corpus is imported and when
        // this instance isn't configured to receive a corpus from its parent node.
        case corpusGeneration

        // Fuzzing with the configured engine.
        case fuzzing
    }

    /// The current state of this fuzzer.
    public private(set) var state: State = .uninitialized

    private func changeState(to newState: State) {
        logger.info("Changing state from \(state) to \(newState)")

        // Some state transitions are forbidden, check for those here.
        assert(newState != .uninitialized)  // We never transition into .uninitialized
        assert(newState != .waiting || state == .uninitialized)  // We're only transitioning into .waiting during initialization
        assert(state != .fuzzing)  // Currently we never transition out of .fuzzing (although we could allow scheduling a corpus import while already fuzzing)

        state = newState
    }

    func setCorpusImportJobForTesting(_ job: CorpusImportJob) {
        self.currentCorpusImportJob = job
        self.state = .corpusImport
    }

    func getConvergencePatternsForTesting() -> [String: Int] {
        return self.currentCorpusImportJob.statistics.convergencePatterns
    }

    /// Start time of this fuzzing session
    private let startTime = Date()

    public var isDifferentialFuzzing: Bool {
        return referenceRunner != nil
    }

    /// Whether we are currently tracking convergence patterns.
    var isTrackingConvergencePatterns: Bool {
        return config.trackConvergencePatterns && state == .corpusImport
    }

    /// Returns the uptime of this fuzzer as TimeInterval.
    public func uptime() -> TimeInterval {
        return -startTime.timeIntervalSinceNow
    }

    /// The modules active on this fuzzer.
    var modules = [String: Module]()

    /// The DispatchQueue  this fuzzer operates on.
    /// This could in theory be publicly exposed, but then the stopping logic wouldn't work correctly anymore and would probably need to be implemented differently.
    private let queue: DispatchQueue

    /// DispatchGroup to group all tasks related to a fuzzing iteration together and thus be able to determine when they have all finished.
    /// The next fuzzing iteration will only be performed once all tasks in this group have finished. As such, this group can generally be used
    /// for all (long running) tasks during which it doesn't make sense to perform fuzzing.
    private let fuzzGroup = DispatchGroup()

    /// The logger instance for the main fuzzer.
    private var logger: Logger

    public enum ExitCondition {
        // Fuzz indefinitely.
        case none
        // Fuzz until a specified number of iterations have been performed.
        case iterationsPerformed(Int)
        // Fuzz for a specified amount of time.
        case timeFuzzed(TimeInterval)
    }

    /// How long to fuzz?
    private var exitCondition = ExitCondition.none

    /// State management.
    private var iterations = 0
    private var iterationOfLastInterestingSample = 0

    /// The slowest run of the program in the current determinism check, including its original run.
    private var slowestDeterminismRun: TimeInterval = 0

    /// Currently active corpus import job, if any.
    private var currentCorpusImportJob = CorpusImportJob(corpus: [], mode: .full)

    private var iterationsSinceLastInterestingProgram: Int {
        assert(iterations >= iterationOfLastInterestingSample)
        return iterations - iterationOfLastInterestingSample
    }

    private final class WeakFuzzerRef {
        weak var value: Fuzzer?
        init(_ value: Fuzzer) {
            self.value = value
        }
    }

    /// Fuzzer instances can be looked up from a dispatch queue through this key. See below.
    private static let dispatchQueueKey = DispatchSpecificKey<WeakFuzzerRef>()

    /// Constructs a new fuzzer instance with the provided components.
    public init(
        configuration: Configuration, scriptRunner: ScriptRunner,
        referenceScriptRunner: ScriptRunner?, engine: FuzzEngine, mutators: WeightedList<Mutator>,
        codeGenerators: WeightedList<CodeGenerator>,
        programTemplates: WeightedList<ProgramTemplate>, evaluator: ProgramEvaluator,
        environment: JavaScriptEnvironment, lifter: Lifter, corpus: Corpus, minimizer: Minimizer,
        queue: DispatchQueue? = nil
    ) {
        let uniqueId = UUID()
        self.id = uniqueId
        self.queue =
            queue ?? DispatchQueue(label: "Fuzzer \(uniqueId)", target: DispatchQueue.global())

        self.config = configuration
        self.events = Events()
        self.timers = Timers(queue: self.queue)
        self.engine = engine
        self.mutators = mutators
        self.codeGenerators = codeGenerators.mapElements { $0.clone() }
        self.programTemplates = programTemplates.mapElements { $0.clone() }
        self.evaluator = evaluator
        self.environment = environment
        self.lifter = lifter
        self.corpus = corpus
        self.runner = scriptRunner
        self.referenceRunner = referenceScriptRunner
        self.minimizer = minimizer
        self.logger = Logger(withLabel: "Fuzzer")
        self.contextGraph = ContextGraph(
            for: self.codeGenerators, isBundle: configuration.generateBundle,
            withLogger: self.logger)

        self.corpusGenerationEngine = GenerativeEngine(generateBundle: configuration.generateBundle)
        // Pass-through any postprocessor to the generative engine.
        if let postProcessor = engine.postProcessor {
            corpusGenerationEngine.registerPostProcessor(postProcessor)
        }

        // Register this fuzzer instance with its queue so that it is possible to
        // obtain a reference to the Fuzzer instance when running on its queue.
        // A weak reference is used to avoid a retain cycle with the dispatch queue.
        self.queue.setSpecific(key: Fuzzer.dispatchQueueKey, value: WeakFuzzerRef(self))

        #if DEBUG
            do {
                let allNames =
                    self.codeGenerators.map { $0.name }
                    + self.mutators.map { $0.name }
                    + self.programTemplates.map { $0.name }
                var seen = Set<String>()
                let duplicateNames = allNames.filter { !seen.insert($0).inserted }
                assert(
                    duplicateNames.isEmpty,
                    "Contributor names must be unique, found duplicates: \(duplicateNames)")

                // Similarly check that all code generator stubs are unique. As the stub stores the
                // contributor statistics, if a stub is reused across multiple code generators, it
                // should be recreated each time.
                let allStubs = self.codeGenerators.flatMap { $0.parts }
                var seenStubs = Set<ObjectIdentifier>()
                let duplicateStubs = allStubs.filter {
                    !seenStubs.insert(ObjectIdentifier($0)).inserted
                }
                assert(
                    duplicateStubs.isEmpty,
                    "CodeGenerator stubs must be unique, found duplicate: \(duplicateStubs)")

            }
        #endif
    }

    /// Returns the fuzzer for the active DispatchQueue.
    public static var current: Fuzzer? {
        return DispatchQueue.getSpecific(key: Fuzzer.dispatchQueueKey)?.value
    }

    /// Schedule work on this fuzzer's dispatch queue.
    public func async(do block: @escaping () -> Void) {
        queue.async {
            guard !self.isStopped else { return }
            block()
        }
    }

    /// Schedule work on this fuzzer's dispatch queue and wait for its completion.
    public func sync(do block: () -> Void) {
        guard !self.isStopped else { return }
        if Fuzzer.current === self {
            block()
        } else {
            queue.sync {
                guard !self.isStopped else { return }
                block()
            }
        }
    }

    /// Schedule work on this fuzzer's dispatch queue and wait for its completion.
    public func sync<T>(do block: () throws -> T) rethrows -> T {
        if Fuzzer.current === self {
            try block()
        } else {
            try queue.sync(execute: block)
        }
    }

    /// Set the CodeGenerators (and their respecitve weight) to use when generating new code.
    public func setCodeGenerators(_ generators: WeightedList<CodeGenerator>) {
        guard generators.contains(where: { $0.useInPrefix }) else {
            fatalError(
                "Code generators must contain at least one generator to be used in the prefix")
        }
        // This builds a graph that we need later for scheduling generators.
        self.contextGraph = ContextGraph(
            for: generators, isBundle: self.config.generateBundle, withLogger: self.logger)
        self.codeGenerators = generators
    }

    /// Adds a module to this fuzzer. Can only be called before the fuzzer is initialized.
    public func addModule(_ module: Module) {
        assert(!isInitialized)
        assert(modules[module.name] == nil)

        modules[module.name] = module

        // We only allow one instance of certain modules.
        assert(modules.values.filter({ $0 is DistributedFuzzingChildNode }).count <= 1)
    }

    /// Initializes this fuzzer.
    ///
    /// This will initialize all components and modules, causing event listeners to be registerd,
    /// timers to be scheduled, communication channels to be established, etc. After initialization,
    /// task may already be scheduled on this fuzzer's dispatch queue.
    public func initialize() {
        dispatchPrecondition(condition: .onQueue(queue))
        assert(!isInitialized)

        // Initialize the script runner first so we are able to execute programs.
        runner.initialize(with: self)
        if let referenceRunner {
            referenceRunner.initialize(with: self)
        }

        // Then initialize all components.
        engine.initialize(with: self)
        evaluator.initialize(with: self)
        environment.initialize(with: self)
        corpus.initialize(with: self)
        minimizer.initialize(with: self)
        corpusGenerationEngine.initialize(with: self)

        // Finally initialize all modules.
        for module in modules.values {
            module.initialize(with: self)
        }

        // Install a watchdog to monitor the utilization of this instance.
        var lastCheck = Date()
        timers.scheduleTask(every: 1 * Minutes) { [weak self] in
            guard let self = self else { return }
            // Monitor responsiveness
            let now = Date()
            let interval = now.timeIntervalSince(lastCheck)
            lastCheck = now
            if interval > 180 {
                self.logger.warning(
                    "Fuzzer appears unresponsive (watchdog only triggered after \(Int(interval))s instead of 60s)."
                )
            }
        }

        // Determine our initial state if necessary.
        assert(state == .uninitialized || state == .corpusImport)
        if state == .uninitialized {
            let isChildNode = modules.values.contains(where: { $0 is DistributedFuzzingChildNode })
            if isChildNode {
                // We're a child node, so wait until we've received some kind of corpus from our parent node.
                // We'll change our state when we're synchronized with our parent, see updateStateAfterSynchronizingWithParentNode() below.
                changeState(to: .waiting)
            } else {
                // Start with corpus generation.
                assert(corpus.isEmpty)
                changeState(to: .corpusGeneration)
            }
        }

        dispatchEvent(events.Initialized)
        logger.info("Initialized")
        isInitialized = true
    }

    /// Determine the new state of this fuzzer after synchronizing with its parent node during distributed fuzzing.
    ///
    /// This method is expected to be called by child node modules during distributed fuzzing when they have connected
    /// to their parent node and synchronized this fuzzer's state with that of the parent node. This method will then
    /// determine the appropriate new state (typically .fuzzing) and dispatch the Synchronized event.
    public func updateStateAfterSynchronizingWithParentNode() {
        if state != .waiting {
            // Nothing to do
            return
        }

        if corpus.isEmpty && config.staticCorpus {
            // This is a bit unfortunate: we are synchronized with our parent, which is presumably
            // doing a corpus import, but haven't received any samples yet, so can't start fuzzing.
            // Since we'll receive corpus samples as they are imported by our parent, we simply
            // stay in the .waiting mode for some more time...
            logger.info("Waiting some more time to receive corpus samples from parent instance...")
            return timers.runAfter(15 * Seconds, updateStateAfterSynchronizingWithParentNode)
        } else if corpus.isEmpty {
            // Even after synchronizing with our parent node, we may still be left with an empty corpus.
            // This can for example happen if the parent is configured to not share its corpus with its children,
            // or because it itself still has an empty corpus. In that case, we simply do corpus generation.
            changeState(to: .corpusGeneration)
        } else {
            changeState(to: .fuzzing)
        }

        // We only dispatch the Synchronized event once, when we do the .waiting -> someOtherState transition.
        assert(state != .waiting)
        dispatchEvent(events.Synchronized)
    }

    /// Starts the fuzzer and runs for the specified number of iterations.
    ///
    /// This must be called after initializing the fuzzer.
    /// Use -1 for maxIterations to run indefinitely.
    public func start(runUntil exitCondition: ExitCondition = .none) {
        dispatchPrecondition(condition: .onQueue(queue))
        assert(isInitialized)

        self.exitCondition = exitCondition

        logger.info("Let's go!")

        fuzzOne()
    }

    /// Shuts down this fuzzer.
    public func shutdown(reason: ShutdownReason) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !isStopped else { return }

        // No more scheduled tasks will execute after this point.
        isStopped = true
        timers.stop()

        logger.info("Shutting down due to \(reason)")
        dispatchEvent(events.Shutdown, data: reason)

        corpusGenerationEngine.shutdown()
        minimizer.shutdown()
        corpus.shutdown()
        environment.shutdown()
        evaluator.shutdown()
        engine.shutdown()
        referenceRunner?.shutdown()
        runner.shutdown()

        dispatchEvent(events.ShutdownComplete, data: reason)
    }

    /// Registers a new listener for the given event.
    public func registerEventListener<T>(
        for event: Event<T>, listener: @escaping Event<T>.EventListener
    ) {
        dispatchPrecondition(condition: .onQueue(queue))
        event.addListener(listener)
    }

    /// Dispatches an event, potentially with some data attached to the event.
    public func dispatchEvent<T>(_ event: Event<T>, data: T) {
        dispatchPrecondition(condition: .onQueue(queue))
        for listener in event.listeners {
            listener(data)
        }
    }
    private func dispatchEvent(_ event: Event<Void>) {
        dispatchEvent(event, data: ())
    }

    /// Tuple containing the result of importing a program.
    public enum ImportResult: Equatable {
        case imported
        case dropped
        case needsWasm
        case needsBundles
        case failed(ExecutionOutcome)

        public var wasImported: Bool {
            return self == .imported
        }
    }

    private func containsWasm(_ program: Program) -> Bool {
        program.code.contains {
            $0.op.requiredContext.contains(.wasm) || $0.op.requiredContext.contains(.wasmTypeGroup)
        }
    }

    /// Imports a potentially interesting program into this fuzzer.
    ///
    /// When importing, the program will be treated like one that was generated by this fuzzer. As such it will
    /// be executed and evaluated to determine whether it results in previously unseen, interesting behaviour.
    /// When dropout is enabled, a configurable percentage of programs will be ignored during importing. This
    /// mechanism can help reduce the similarity of different fuzzer instances.
    @discardableResult
    public func importProgram(
        _ program: Program, origin: ProgramOrigin, enableDropout: Bool = false
    ) -> ImportResult {
        dispatchPrecondition(condition: .onQueue(queue))

        func finish(_ result: ImportResult) -> ImportResult {
            dispatchEvent(
                events.ProgramImported, data: (program, origin, result.wasImported))
            return result
        }

        if enableDropout && probability(config.dropoutRate) {
            return finish(.dropped)
        }

        if !program.code.isWithinLimits {
            return finish(.dropped)
        }

        if !config.isWasmEnabled && containsWasm(program) {
            // The Storage module stores the excluded program. Instances without it, like the
            // workers of a parallel import, forward the event to an instance that has it.
            dispatchEvent(events.ExcludedWasmProgramFound, data: program)
            return finish(.needsWasm)
        }

        if !config.generateBundle && program.code.isBundle {
            return finish(.needsBundles)
        }

        let execution = execute(program, purpose: .programImport)

        var wasImported = false
        switch execution.outcome {
        case .crashed(let termsig):
            // Here we explicitly deal with the possibility that an interesting sample
            // from another instance triggers a crash in this instance.
            processCrash(
                program, withSignal: termsig, withStderr: execution.stderr,
                withStdout: execution.stdout, origin: origin, withExectime: execution.execTime)

        case .differential:
            processDifferential(
                program, withStderr: execution.stderr, origin: origin)

        case .succeeded:
            if let aspects = evaluator.evaluate(execution) {
                wasImported = processMaybeInteresting(
                    program, havingAspects: aspects, origin: origin,
                    withExectime: execution.execTime)
            }

            if case .corpusImport(let mode) = origin, mode == .full, !wasImported {
                // We're performing a full corpus import, so the sample still needs to be added to our corpus even though it doesn't trigger any new behaviour.
                corpus.add(program, ProgramAspects(outcome: .succeeded))
                // We also dispatch the InterestingProgramFound event here since we technically found an interesting program, but also so that the program is forwarded to child nodes.
                dispatchEvent(events.InterestingProgramFound, data: (program, origin))
                wasImported = true
            }

        default:
            break
        }

        return finish(wasImported ? .imported : .failed(execution.outcome))
    }

    /// Imports a crashing program into this fuzzer.
    ///
    /// Similar to importProgram, but will make sure to generate a CrashFound event even if the crash does not reproduce.
    public func importCrash(_ program: Program, origin: ProgramOrigin) {
        dispatchPrecondition(condition: .onQueue(queue))

        let execution = execute(program, purpose: .programImport)
        if case .crashed(let termsig) = execution.outcome {
            processCrash(
                program, withSignal: termsig, withStderr: execution.stderr,
                withStdout: execution.stdout, origin: origin, withExectime: execution.execTime)
        } else {
            // Non-deterministic crash
            dispatchEvent(
                events.CrashFound,
                data: (program, behaviour: .flaky, isUnique: true, origin: origin))
        }
    }

    /// Imports a program that caused a differential into this fuzzer.
    ///
    /// Similar to importCrash: this will make sure to generate a DifferentialFound event even if the differential does not reproduce.
    public func importDifferential(_ program: Program, origin: ProgramOrigin) {
        dispatchPrecondition(condition: .onQueue(queue))

        let execution = execute(program, withTimeout: config.timeout * 2, purpose: .programImport)
        switch execution.outcome {
        case .differential:
            return processDifferential(program, withStderr: execution.stderr, origin: origin)
        case .crashed(let termsig):
            // The program crashes in this instance. Also report the crash, so that it is not lost.
            processCrash(
                program, withSignal: termsig, withStderr: execution.stderr,
                withStdout: execution.stdout, origin: origin, withExectime: execution.execTime)
        case .succeeded, .failed, .timedOut:
            break
        }
        // The differential did not reproduce (e.g. non-deterministic, timed out, or crashed).
        // Still report it as flaky so that it is not lost.
        dispatchEvent(
            events.DifferentialFound,
            data: (program, behaviour: .flaky, isUnique: true, origin: origin))
    }

    /// Helper function for removing calls to certain functions from a Program.
    ///
    /// This is useful for example for importing programs that contain function calls to functions that are
    /// not available in the fuzzing enviroment.
    /// Internally, this function simply replace all uses of the specified functions with calls to a dummy function.
    /// We then rely on minimization to remove the actual call instructions (or any other uses).
    ///
    /// The function names may contain the wildcard character `*`, but _only_ as last character, in which case
    /// a prefix match will be performed instead of a string comparison.
    ///
    /// TODO We could consider moving this function into a "ProgramTransformations" or similar static class if we
    /// have other program transformations that could go there as well.
    private func removeCallsTo(_ filteredFunctions: [String], from program: Program) -> Program {
        func shouldRemoveUsesOf(_ name: String) -> Bool {
            for filteredFunction in filteredFunctions {
                if filteredFunction.last == "*" {
                    if name.starts(with: filteredFunction.dropLast()) {
                        return true
                    }
                } else {
                    assert(!filteredFunction.contains("*"))
                    if name == filteredFunction {
                        return true
                    }
                }
            }
            return false
        }

        let b = makeBuilder()

        let dummy = b.buildPlainFunction(with: .parameters(n: 0)) { _ in }
        var variablesToReplaceWithDummy = VariableSet()
        b.adopting {
            for instr in program.code {
                var removeInstruction = false
                switch instr.op.opcode {
                case .createNamedVariable(let op):
                    if op.declarationMode == .none && shouldRemoveUsesOf(op.variableName) {
                        removeInstruction = true
                        variablesToReplaceWithDummy.insert(instr.output)
                    }
                default:
                    break
                }

                if !removeInstruction {
                    let inouts = instr.inouts.map({
                        variablesToReplaceWithDummy.contains($0) ? dummy : b.adopt($0)
                    })
                    let newInstr = Instruction(instr.op, inouts: inouts)
                    b.append(newInstr)
                }
            }
        }

        let foundAnyFunctionsToRemove = !variablesToReplaceWithDummy.isEmpty
        if foundAnyFunctionsToRemove {
            let modified = b.finalize()
            if modified.code.isWithinLimits {
                return modified
            }
        }
        // Just return the original program to avoid adding a dummy function when it isn't needed
        // or when doing so would exceed the program limits.
        return program
    }

    /// Imports and potentially modifies a  program into this fuzzer
    ///
    /// For the most part, this is similar to `importProgram`. However, if the imported program fails to execute
    /// (e.g. because it throws a runtime exception), then this function will try to "fix" the program so that it
    /// executes successfully and can be imported.
    private static let maxProgramImportFixupAttempts = 3
    public func importProgramWithFixup(_ originalProgram: Program, origin: ProgramOrigin) -> (
        result: ImportResult, fixupAttempts: Int
    ) {
        var program = originalProgram
        var result = importProgram(program, origin: origin)

        // Only attempt fixup if the program failed to execute successfully. In particular, ignore timeouts and
        // crashes here, but also take into account that not all successfully executing programs will be imported.
        switch result {
        case .dropped, .needsWasm, .needsBundles, .imported:
            return (result, 0)
        case .failed(let outcome):
            if !outcome.isFailure() {
                return (result, 0)
            }
        }

        let b = makeBuilder()

        // First attempt at fixing the program: remove known test functions from the program which are
        // available in the unit test environment but not in the default environment.
        let filteredFunctions = [
            // Functions used in V8's test suite
            "assert*",
            "print*",
            // Functions used in Mozilla's test suite
            "startTest",
            "enterFunc",
            "exitFunc",
            "report*",
            "options*",
        ]
        program = removeCallsTo(filteredFunctions, from: program)
        result = importProgram(program, origin: origin)
        switch result {
        case .dropped, .needsWasm, .needsBundles, .imported:
            return (result, 1)
        case .failed(let outcome):
            if !outcome.isFailure() {
                return (result, 1)
            }
        }

        // Second attempt at fixing the program: enable guards (try-catch) for all guardable operations
        for instr in program.code {
            var newOp = instr.op
            if let op = instr.op as? GuardableOperation {
                if !op.isGuarded {
                    newOp = op.withGuardedState(true)
                }
            } else {
                if let op = newOp as? ReceiverOptionalOperation, !op.isReceiverOptional {
                    newOp = op.withReceiverOptionalState(true)
                }
                if let op = newOp as? CallOptionalOperation, !op.isCallOptional {
                    newOp = op.withCallOptionalState(true)
                }
            }
            b.append(Instruction(newOp, inouts: instr.inouts))
        }
        program = b.finalize()
        if let result = currentCorpusImportJob.fixupMutator.mutate(program, for: self) {
            program = result
        }
        result = importProgram(program, origin: origin)
        switch result {
        case .dropped, .needsWasm, .needsBundles, .imported:
            return (result, 2)
        case .failed(let outcome):
            if !outcome.isFailure() {
                return (result, 2)
            }
        }

        // Third and final attempt at fixing up the program: simply wrap the entire program in a try-catch block.
        // We cannot wrap a bundle in a try-catch block, so skip this step for bundles.
        // TODO(marja): Find a solution that works for bundles.
        if !program.code.isBundle {
            b.buildTryCatchFinally(
                tryBody: {
                    b.adopting {
                        for instr in program.code {
                            b.adopt(instr)
                        }
                    }
                }, catchBody: { _ in })
            let wrapped = b.finalize()
            if wrapped.code.isWithinLimits {
                program = wrapped
                result = importProgram(program, origin: origin)
            }
        }

        assert(Fuzzer.maxProgramImportFixupAttempts == 3)
        return (result, 3)
    }

    /// Schedules the given corpus of programs to be imported into this fuzzer.
    ///
    /// Corpus import happens asynchronously as it may take a considerable amount of time (each program
    /// needs to be executed and possibly minimized). During corpus import, the current progress can be
    /// obtained from corpusImportProgress().
    public func scheduleCorpusImport(
        _ corpus: [Program], importMode: CorpusImportMode
    ) {
        // In the default corpus import mode (where we only keep interesting samples), the order
        // of imported programs matters as earlier samples may cause later samples to not be
        // added to the corpus (because they no longer add any new coverage). To not create an
        // artifical bias due to the order/filenames, we shuffle the corpus here.
        let shuffledCorpus = corpus.shuffled()
        let importQueue = ThreadSafeImportQueue(shuffledCorpus)
        scheduleCorpusImport(importQueue, importMode: importMode)
    }

    /// Schedules an existing import queue of programs to be imported into this fuzzer.
    ///
    /// If `reportsStatistics` is false, the final import statistics aren't printed once the queue is
    /// depleted. This is used by instances that import (part of) a shared queue on behalf of another
    /// instance, which reports the statistics of the whole import instead.
    public func scheduleCorpusImport(
        _ importQueue: ThreadSafeImportQueue, importMode: CorpusImportMode,
        reportsStatistics: Bool = true
    ) {
        dispatchPrecondition(condition: .onQueue(queue))
        // Currently we only allow corpus import when the fuzzer is still uninitialized.
        // If necessary, this can be changed, but we'd need to be able to correctly handle the .waiting -> .corpusImport state transition.
        assert(state == .uninitialized)

        guard state != .corpusImport && currentCorpusImportJob.isFinished else {
            // TODO support this
            return logger.error("Cannot currently schedule multiple corpus imports")
        }

        guard !importQueue.isEmpty else {
            // Nothing to do.
            return
        }

        currentCorpusImportJob = CorpusImportJob(
            queue: importQueue, mode: importMode, reportsStatistics: reportsStatistics)
        changeState(to: .corpusImport)
    }

    /// Returns the current corpus import job if a corpus import is in progress.
    public var currentImportJob: CorpusImportJob? {
        guard state == .corpusImport else { return nil }
        return currentCorpusImportJob
    }

    /// Returns the currently active import queue if a corpus import is in progress.
    public var currentImportQueue: ThreadSafeImportQueue? {
        return currentImportJob?.queue
    }

    /// Computes and returns the corpus import progress as percentage.
    public func corpusImportProgress() -> Double {
        assert(state == .corpusImport)
        return currentCorpusImportJob.progress()
    }

    /// Whether the internal state of this fuzzer can be exported and restored elsewhere (e.g. on
    /// another instance) without having to re-execute the programs in its corpus.
    public var supportsFastStateSynchronization: Bool {
        // We might eventually need to check that the other relevant components
        // (in particular the evaluator) support this as well, but currenty all
        // of them do.
        return corpus.supportsFastStateSynchronization
    }

    /// Exports the internal state of this fuzzer.
    ///
    /// The state returned by this function can be passed to the importState method to restore
    /// the state. This can be used to synchronize different fuzzer instances and makes it
    /// possible to resume a previous fuzzing run at a later time.
    /// Note that for this to work, the instances need to be configured identically, i.e. use
    /// the same components (in particular, corpus) and the same build of the target engine.
    public func exportState() throws -> Data {
        dispatchPrecondition(condition: .onQueue(queue))
        assert(state != .waiting)

        if supportsFastStateSynchronization {
            let state = try Fuzzilli_Protobuf_FuzzerState.with {
                $0.corpus = try corpus.exportState()
                $0.evaluatorState = evaluator.exportState()
                $0.isWasmEnabled = config.isWasmEnabled
                $0.areBundlesEnabled = config.generateBundle
            }
            return try state.serializedData()
        } else {
            // Just export all samples in the current corpus
            return try encodeProtobufCorpus(corpus.allPrograms())
        }
    }

    /// Set the state of this fuzzer instance to the given state.
    ///
    /// The given state must've previously been exported by exportState() above. Further, the exporting
    /// and importing instances need to be configured identically, see above.
    public func importState(_ data: Data) throws {
        dispatchPrecondition(condition: .onQueue(queue))

        if supportsFastStateSynchronization {
            let state = try Fuzzilli_Protobuf_FuzzerState(serializedBytes: data)

            if state.isWasmEnabled != config.isWasmEnabled {
                // If the wasm enablement is different, we can't safely import the corpus.
                let parentState = config.isWasmEnabled ? "enabled" : "disabled"
                let selfState = state.isWasmEnabled ? "enabled" : "disabled"
                throw FuzzilliError.corpusImportError(
                    "Inconsistent state between distributed nodes: The parent has wasm \(parentState) while the current fuzzer has wasm \(selfState)!"
                )
            }

            if state.areBundlesEnabled != config.generateBundle {
                // Ditto for bundles.
                let parentState = config.generateBundle ? "enabled" : "disabled"
                let selfState = state.areBundlesEnabled ? "enabled" : "disabled"
                throw FuzzilliError.corpusImportError(
                    "Inconsistent state between distributed nodes: The parent has bundles \(parentState) while the current fuzzer has wasm \(selfState)!"
                )
            }

            try corpus.importState(state.corpus)
            try evaluator.importState(state.evaluatorState)
        } else {
            let corpus = try decodeProtobufCorpus(data)
            scheduleCorpusImport(corpus, importMode: .interestingOnly(shouldMinimize: false))
        }
    }

    /// Executes a program.
    ///
    /// This will first lift the given FuzzIL program to the target language, then use the configured script runner to execute it.
    ///
    /// - Parameters:
    ///   - program: The FuzzIL program to execute.
    ///   - timeout: The timeout after which to abort execution. If nil, the default timeout of this fuzzer will be used.
    ///   - purpose: The purpose of this program execution.
    /// - Returns: An Execution structure representing the execution outcome.
    public func execute(
        _ program: Program, withTimeout timeout: UInt32? = nil, purpose: ExecutionPurpose
    ) -> Execution {
        dispatchPrecondition(condition: .onQueue(queue))
        assert(runner.isInitialized)

        let script = lifter.lift(program)

        dispatchEvent(events.PreExecute, data: (program, purpose))
        let execution = runner.run(script, withTimeout: timeout ?? config.timeout)
        dispatchEvent(events.PostExecute, data: execution)
        if purpose == .checkForDeterministicBehavior {
            slowestDeterminismRun = max(slowestDeterminismRun, execution.execTime)
        }

        if isDifferentialFuzzing && purpose.supportsDifferentialRun
            && execution.outcome == .succeeded
        {
            return executeDifferentialIfNeeded(
                execution, script, withTimeout: timeout ?? config.timeout)
        }

        return execution
    }

    /// Process a program that appears to have interesting aspects.
    /// This function will first determine which (if any) of the interesting aspects are triggered reliably, then schedule the program for minimization and inclusion in the corpus.
    /// Returns true if this program was interesting (i.e. had at least some interesting aspects that are triggered reliably), false if not.
    @discardableResult
    func processMaybeInteresting(
        _ program: Program, havingAspects aspects: ProgramAspects, origin: ProgramOrigin,
        withExectime exectime: TimeInterval
    ) -> Bool {
        dispatchEvent(events.MaybeInterestingProgramFound)
        var aspects = aspects
        var pattern = ""
        slowestDeterminismRun = exectime

        // If the corpus is a RarityCorpus, intersect the full coverage of the determinism check runs below
        // and, later, of the minimized program.
        let rarityCorpus = corpus as? RarityCorpus
        rarityCorpus?.startCollectingFullCoverage()
        defer { _ = rarityCorpus?.stopCollectingFullCoverage() }

        // Determine which (if any) aspects of the program are triggered deterministically.
        // For that, the sample is executed a few more times and the intersection of the interesting aspects of each execution is computed.
        // Once that intersection is stable, the remaining aspects are considered to be triggered deterministically.
        // Programs imported from another fuzzer instance have already been checked for determinism and minimized by the
        // sender, so a single intersection run suffices once their newly triggered local aspects converge.
        let minAttempts = origin.isFromOtherInstance() ? 1 : 5
        let maxAttempts = 50
        var didConverge = false
        var attempt = 0
        repeat {
            attempt += 1
            if attempt > maxAttempts {
                logger.warning(
                    "Sample did not converge after \(maxAttempts) attempts. Discarding it")
                // This case is rare, and we do not track convergence patterns here as extremely long patterns are not expected to be interesting.
                return false
            }

            guard let intersection = evaluator.computeAspectIntersection(of: program, with: aspects)
            else {
                // This likely means that no aspects are triggered deterministically, so discard this sample.
                dispatchEvent(events.AspectIntersectionNil)
                if isTrackingConvergencePatterns {
                    pattern += "0"
                    currentCorpusImportJob.recordConvergencePattern(pattern)
                }
                return false
            }

            // Since evaluateAndIntersect will only ever return aspects that are equivalent to, or a subset of,
            // the provided aspects, we can check if they are identical by comparing their sizes
            didConverge = aspects.count == intersection.count
            pattern += didConverge ? "1" : "0"
            aspects = intersection
        } while !didConverge || attempt < minAttempts

        let deterministicCoverage = rarityCorpus?.stopCollectingFullCoverage()

        if isTrackingConvergencePatterns {
            currentCorpusImportJob.recordConvergencePattern(pattern)
        }

        // The deterministic aspects may no longer be new, if the evaluator shares its state with other
        // instances that found them in the meantime. In that case, the program isn't interesting.
        //
        // Note that losing such a race skews the telemetry slightly, depending on when it is lost.
        // If the other instance finalizes all remaining aspects during the determinism check above,
        // the intersection is nil, which is indistinguishable from a non-deterministic program: the
        // AspectIntersectionNil event is dispatched and the convergence pattern (if tracked) ends
        // with "0". If the race is only lost here, the event isn't dispatched and the pattern of a
        // converged program is already recorded. Both cases are rare, only occur with shared
        // evaluator state (i.e. on the import workers of a parallel corpus import) and the program
        // is correctly counted as not interesting either way, so this is accepted.
        guard let finalAspects = evaluator.finalizeAspects(aspects) else {
            return false
        }
        aspects = finalAspects

        if origin == .local {
            iterationOfLastInterestingSample = iterations
        }

        // Determine whether the program needs to be minimized, then, using this helper function, dispatch the appropriate
        // event and insert the sample into the corpus.
        // `minimizedCoverage` is the coverage of the minimized program, or nil if minimization did not change it.
        func finishProcessing(_ program: Program, minimizedCoverage: CoverageBitmap? = nil) {
            if config.enableInspection {
                if origin == .local {
                    program.comments.add("Program is interesting due to \(aspects)", at: .footer)
                } else {
                    program.comments.add(
                        "Imported program is interesting due to \(aspects)", at: .footer)
                }
            }
            assert(!program.code.contains(where: { $0.op is JsInternalOperation }))
            dispatchEvent(events.InterestingProgramFound, data: (program, origin))

            // If we're running in static corpus mode, we only add programs to our corpus during corpus import.
            if !config.staticCorpus || origin.isFromCorpusImport() {
                if let rarityCorpus, let deterministicCoverage {
                    rarityCorpus.add(
                        program, deterministicCoverage: deterministicCoverage,
                        minimizedCoverage: minimizedCoverage)
                } else {
                    corpus.add(program, aspects)
                }
            }
        }

        if !origin.requiresMinimization() {
            finishProcessing(program)
        } else {
            // Minimization should be performed as part of the fuzzing dispatch group. This way, the next fuzzing iteration
            // will only start once the curent sample has been fully processed and inserted into the corpus.
            fuzzGroup.enter()
            minimizer.withMinimizedCopy(
                program, withAspects: aspects, parentExecTime: slowestDeterminismRun,
                collectingCoverageOf: rarityCorpus?.covEvaluator
            ) { minimizedProgram, minimizedCoverage in
                self.fuzzGroup.leave()
                finishProcessing(minimizedProgram, minimizedCoverage: minimizedCoverage)
            }
        }
        return true
    }

    /// Collect information about a crash.
    func collectCrashInfo(
        for program: Program, withSignal termsig: Int, withStderr stderr: String,
        withStdout stdout: String, withExectime exectime: TimeInterval
    ) -> [String] {
        var info = [String]()
        info.append("CRASH INFO")
        info.append("==========")
        if let tag = config.tag {
            info.append("INSTANCE TAG: \(tag)")
        }
        info.append("TERMSIG: \(termsig)")
        info.append("STDERR:")
        info.append(stderr.trimmingCharacters(in: .newlines))
        info.append("STDOUT:")
        info.append(stdout.trimmingCharacters(in: .newlines))
        info.append("FUZZER ARGS: \(config.arguments.joined(separator: " "))")
        info.append("TARGET ARGS: \(runner.processArguments.joined(separator: " "))")
        info.append(
            "CONTRIBUTORS: \(program.contributors.map({ $0.name }).joined(separator: ", "))")
        info.append("EXECUTION TIME: \(Int(exectime * 1000))ms")
        return info
    }

    /// Process a program that causes a crash.
    func processCrash(
        _ program: Program, withSignal termsig: Int, withStderr stderr: String,
        withStdout stdout: String, origin: ProgramOrigin, withExectime exectime: TimeInterval
    ) {
        func processCommon(_ program: Program) {
            let hasCrashInfo = program.comments.at(.footer)?.contains("CRASH INFO") ?? false
            if !hasCrashInfo {
                for line in collectCrashInfo(
                    for: program, withSignal: termsig, withStderr: stderr, withStdout: stdout,
                    withExectime: exectime)
                {
                    program.comments.add(line, at: .footer)
                }
            }
            assert(program.comments.at(.footer)?.contains("CRASH INFO") ?? false)

            // Check for uniqueness only after minimization
            let execution = execute(
                program, withTimeout: self.config.timeout * 2,
                purpose: .checkForDeterministicBehavior)
            if case .crashed = execution.outcome {
                let isUnique = evaluator.evaluateCrash(execution) != nil
                dispatchEvent(events.CrashFound, data: (program, .deterministic, isUnique, origin))
            } else {
                dispatchEvent(events.CrashFound, data: (program, .flaky, true, origin))
            }
        }

        if !origin.requiresMinimization() {
            return processCommon(program)
        }

        fuzzGroup.enter()
        minimizer.withMinimizedCopy(
            program, withAspects: ProgramAspects(outcome: .crashed(termsig))
        ) { minimizedProgram, _ in
            self.fuzzGroup.leave()
            processCommon(minimizedProgram)
        }
    }

    /// Process a program that causes difference between optimized and unoptimized executions
    func processDifferential(
        _ program: Program, withStderr stderr: String,
        origin: ProgramOrigin
    ) {
        func processCommon(_ program: Program) {
            let hasDiffInfo = program.comments.at(.footer)?.contains("DIFFERENTIAL INFO") ?? false
            if !hasDiffInfo {
                let footerMessage = """
                    DIFFERENTIAL INFO
                    ==========
                    STDERR:
                    \(stderr)
                    ARGS: \(runner.processArguments.joined(separator: " "))
                    REFERENCE ARGS: \(referenceRunner!.processArguments.joined(separator: " "))
                    """

                program.comments.add(footerMessage, at: .footer)
            }

            let execution = execute(
                program, withTimeout: self.config.timeout * 2,
                purpose: .checkForDeterministicBehavior)
            if case .differential = execution.outcome {
                dispatchEvent(
                    events.DifferentialFound, data: (program, .deterministic, true, origin))
            } else {
                dispatchEvent(events.DifferentialFound, data: (program, .flaky, true, origin))
            }
        }

        if !origin.requiresMinimization() {
            return processCommon(program)
        }

        fuzzGroup.enter()
        minimizer.withMinimizedCopy(program, withAspects: ProgramAspects(outcome: .differential)) {
            minimizedProgram, _ in
            self.fuzzGroup.leave()
            processCommon(minimizedProgram)
        }
    }

    /// Constructs a new ProgramBuilder using this fuzzing context.
    public func makeBuilder(forMutating parent: Program? = nil) -> ProgramBuilder {
        dispatchPrecondition(condition: .onQueue(queue))
        let isBundle = parent?.code.isBundle ?? config.generateBundle
        // Program ancestor chains are only constructed if inspection mode is enabled
        let parent = config.enableInspection ? parent : nil
        return ProgramBuilder(for: self, parent: parent, isBundle: isBundle)
    }

    /// Performs one round of fuzzing.
    private func fuzzOne() {
        dispatchPrecondition(condition: .onQueue(queue))
        assert(currentCorpusImportJob.isFinished || state == .corpusImport)

        guard !self.isStopped else { return }

        // Check if we are done fuzzing.
        switch exitCondition {
        case .none:
            break
        case .iterationsPerformed(let maxIterations):
            if iterations >= maxIterations {
                return shutdown(reason: .finished)
            }
        case .timeFuzzed(let maxRuntime):
            if uptime() > maxRuntime {
                return shutdown(reason: .finished)
            }
        }

        switch state {
        case .uninitialized:
            fatalError("This state should never be observed here")

        case .waiting:
            // Nothing to do, we're waiting for our parent node to send us a corpus.
            // To avoid idle spinning, just sleep for a short while
            Thread.sleep(forTimeInterval: 5 * Seconds)

            if uptime() > 15 * Minutes {
                logger.fatal("Did not receive a corpus from our parent node within 15 minutes")
            }

        case .corpusImport:
            guard let (program, totalProcessed) = currentCorpusImportJob.nextProgram() else {
                finishCorpusImport()
                break
            }

            if totalProcessed % 500 == 0 {
                logger.info(
                    "Corpus import progress: processed \(totalProcessed) of \(currentCorpusImportJob.totalNumberOfProgramsToImport) programs"
                )
            }

            let (result, fixupAttempts) = importProgramWithFixup(
                program, origin: .corpusImport(mode: currentCorpusImportJob.importMode))
            currentCorpusImportJob.notifyImportOutcome(result, fixupAttempts: fixupAttempts)

        case .corpusGeneration:
            // We should never perform corpus generation if we're using a static corpus.
            assert(!config.staticCorpus)

            iterations += 1
            corpusGenerationEngine.fuzzOne()

            // Perform initial corpus generation until we haven't found a new interesting sample in the last N
            // iterations. The rough order of magnitude of N has been determined experimentally: run two instances with
            // different values (e.g. 10 and 100) for roughly the same number of iterations (approximately until both
            // have finished the initial corpus generation), then compare the corpus size and coverage.
            if iterationsSinceLastInterestingProgram > config.corpusGenerationIterations {
                guard !corpus.isEmpty else {
                    logger.fatal(
                        "Initial corpus generation failed, corpus is still empty. Is the evaluator working correctly?"
                    )
                }
                logger.info(
                    "Initial corpus generation finished. Corpus now contains \(corpus.size) elements"
                )
                changeState(to: .fuzzing)
            }

        case .fuzzing:
            iterations += 1
            engine.fuzzOne()
        }

        // Perform the next iteration as soon as all tasks related to the current iteration are finished.
        fuzzGroup.notify(queue: queue) {
            self.fuzzOne()
        }
    }

    /// Completes the current corpus import: prints the final import statistics, dispatches the
    /// CorpusImportComplete event and transitions to the .fuzzing state.
    private func finishCorpusImport() {
        dispatchPrecondition(condition: .onQueue(queue))
        assert(state == .corpusImport)
        if currentCorpusImportJob.reportsStatistics {
            printFinalCorpusImportStats()
        }
        dispatchEvent(events.CorpusImportComplete)
        changeState(to: .fuzzing)
    }

    /// Completes the current corpus import, which was performed by other instances on behalf of this
    /// fuzzer (e.g. during a parallel corpus import), by adopting their (merged) state.
    ///
    /// This imports the given state (if any), dispatches the InterestingProgramFound event for all
    /// programs of the resulting corpus (so that, for example, they are stored on disk), and then
    /// completes the corpus import like a regular one, see finishCorpusImport().
    public func finishCorpusImport(adopting importedState: Data?) throws {
        dispatchPrecondition(condition: .onQueue(queue))
        assert(state == .corpusImport)
        assert(corpus.isEmpty)

        if let importedState {
            try importState(importedState)
        }
        let origin = ProgramOrigin.corpusImport(mode: currentCorpusImportJob.importMode)
        for program in corpus.allPrograms() {
            dispatchEvent(events.InterestingProgramFound, data: (program, origin))
        }
        finishCorpusImport()
    }

    private func printFinalCorpusImportStats() {
        let stats = currentCorpusImportJob.statistics
        let processed = stats.numberOfProgramsProcessedSoFar
        guard processed > 0 else { return }

        logger.info("Corpus import finished:")
        logger.info(
            "\(stats.numberOfProgramsThatExecutedSuccessfullyDuringImport)/\(processed) programs executed successfully"
        )
        logger.info(
            "    Of which \(stats.numberOfProgramsThatWereImport) programs were added to the corpus"
        )
        logger.info(
            "    Of which \(stats.numberOfProgramsNotImportedBecauseUninteresting) programs were not interesting (e.g. lack of coverage)"
        )
        logger.info(
            "\(stats.numberOfProgramsThatNeededFixup)/\(processed) programs needed fixup during import"
        )
        logger.info(
            "    \(stats.numberOfProgramsThatNeededOneFixupAttempt) succeeded after attempt 1"
        )
        logger.info(
            "    \(stats.numberOfProgramsThatNeededTwoFixupAttempts) succeeded after attempt 2"
        )
        logger.info(
            "    \(stats.numberOfProgramsThatNeededThreeFixupAttempts) succeeded after attempt 3"
        )
        logger.info(
            "\(stats.numberOfProgramsThatFailedDuringImport)/\(processed) programs failed to execute (even after fixup) and weren't imported"
        )
        logger.info(
            "\(stats.numberOfProgramsThatTimedOutDuringImport)/\(processed) programs timed out and weren't imported"
        )
        if !config.isWasmEnabled {
            logger.info(
                "\(stats.numberOfProgramsRequiringWasmButDisabled)/\(processed) programs require Wasm which is disabled"
            )
            if stats.numberOfProgramsRequiringWasmButDisabled > 0
                && config.storagePath != nil
            {
                logger.info(
                    "  These programs have been stored at \(config.storagePath!)/\(Configuration.excludedWasmDirectory)/"
                )
            }
        }
        if !config.generateBundle {
            logger.info(
                "\(stats.numberOfProgramsRequiringBundlesButDisabled)/\(processed) programs require bundles which are disabled"
            )
        }

        let successRatio =
            Double(
                stats.numberOfProgramsThatExecutedSuccessfullyDuringImport)
            / Double(processed)
        let failureRatio = 1.0 - successRatio
        if failureRatio >= 0.25 {
            let reason =
                config.isWasmEnabled
                ? "execute successfully"
                : "execute successfully or require currently disabled wasm or bundles"
            logger.warning(
                "\(String(format: "%.2f", failureRatio * 100))% of imported programs failed to \(reason) and therefore couldn't be imported."
            )
        }

        if config.trackConvergencePatterns {
            logger.info("Convergence patterns report:")
            let sortedPatterns = stats.convergencePatterns.sorted {
                $0.value > $1.value
            }
            for (pattern, count) in sortedPatterns {
                logger.info("    \(pattern): \(count)")
            }
        }
    }

    /// Constructs a non-trivial program. Useful to measure program execution speed.
    private func makeComplexProgram(builder b: ProgramBuilder) {
        let f = b.buildPlainFunction(with: .parameters(n: 2)) { params in
            let x = b.getProperty("x", of: params[0])
            let y = b.getProperty("y", of: params[0])
            let s = b.binary(x, y, with: .Add)
            let p = b.binary(s, params[1], with: .Mul)
            b.doReturn(p)
        }

        b.buildRepeatLoop(n: 1000) { i in
            let x = b.loadInt(42)
            let y = b.loadInt(43)
            let arg1 = b.createObject(with: ["x": x, "y": y])
            let arg2 = i
            b.callFunction(f, withArgs: [arg1, arg2])
        }
    }

    /// Runs a number of startup tests to check whether everything is configured correctly.
    /// Returns a recommended timeout.
    public func runStartupTests(with timeout: Timeout) -> Timeout {
        assert(isInitialized)

        // Check if we can execute programs
        var execution = execute(Program(isBundle: config.generateBundle), purpose: .startup)
        guard case .succeeded = execution.outcome else {
            logger.fatal(
                "Cannot execute programs (exit code must be zero when no exception was thrown, but execution outcome was \(execution.outcome)). Are the command line flags valid?"
            )
        }

        // Check if we can detect failed executions (i.e. an exception was thrown)
        var b = makeBuilder()
        b.maybeWrapInsideBundleScript {
            let exception = b.loadInt(42)
            b.throwException(exception)
        }
        execution = execute(b.finalize(), purpose: .startup)
        guard case .failed = execution.outcome else {
            logger.fatal(
                "Cannot detect failed executions (exit code must be nonzero when an uncaught exception was thrown, but execution outcome was \(execution.outcome))"
            )
        }

        var maxExecutionTime: TimeInterval = 0
        // Dispatch a non-trivial program and measure its execution time
        b.maybeWrapInsideBundleScript {
            makeComplexProgram(builder: b)
        }
        let complexProgram = b.finalize()
        for _ in 0..<5 {
            let execution = execute(complexProgram, purpose: .startup)
            maxExecutionTime = max(maxExecutionTime, execution.execTime)
        }

        // Check if the profile's startup tests pass.
        var hasAnyCrashTests = false
        for (test, expectedResult) in config.startupTests {
            b = makeBuilder()
            b.maybeWrapInsideBundleScript {
                b.eval(test)
            }
            execution = execute(b.finalize(), purpose: .startup)

            if execution.outcome == .timedOut {
                logger.fatal(
                    "Testcase \"\(test)\" timed out, the configured timeout threshold "
                        + "(\(config.timeout)ms) might be too low")
            }

            switch expectedResult {
            case .shouldSucceed where execution.outcome != .succeeded:
                logger.fatal(
                    "Testcase \"\(test)\" did not execute successfully"
                        + "\nstdout:\n\(execution.stdout)\nstderr:\n\(execution.stderr)")
            case .shouldCrash where !execution.outcome.isCrash():
                logger.fatal("Testcase \"\(test)\" did not crash")
            case .shouldNotCrash where execution.outcome.isCrash():
                logger.fatal(
                    "Testcase \"\(test)\" unexpectedly crashed"
                        + "\nstdout:\n\(execution.stdout)\nstderr:\n\(execution.stderr)")
            default:
                // Test passed
                break
            }

            if expectedResult == .shouldCrash {
                // In this case, also measure the execution time here to make sure that
                // we don't set our timeout too low to detect crashes.
                maxExecutionTime = max(maxExecutionTime, execution.execTime)
                hasAnyCrashTests = true
            }
        }

        // Check if we can execute bundles with modules correctly if we are generating bundles.
        if config.generateBundle {
            b = makeBuilder()
            let moduleVariable = b.buildBundleModule(name: "module.mjs") {
                let v = b.loadInt(42)
                b.exportVariables(variables: [v], exportNames: ["foo"])
            }

            b.buildBundleModuleEntryPoint {
                let importInstruction = b.importVariables(
                    module: moduleVariable, importNames: ["foo"])
                let imported = importInstruction.output
                let v2 = b.loadInt(43)
                b.binary(imported, v2, with: .Add)
            }

            execution = execute(b.finalize(), purpose: .startup)
            guard case .succeeded = execution.outcome else {
                logger.fatal(
                    "Bundle test did not execute successfully"
                        + "\nstdout:\n\(execution.stdout)\nstderr:\n\(execution.stderr)")
            }
        }

        if !hasAnyCrashTests {
            logger.warning(
                "Cannot check if crashes are detected as there are no startup tests that should cause a crash"
            )
        }

        // Determine recommended timeout value (rounded up to nearest multiple of 10ms)
        let maxExecutionTimeMs = (Int(maxExecutionTime * 1000 + 9) / 10) * 10
        let recommendedTimeout = 2 * maxExecutionTimeMs

        // Specify the actual timeout based on an interval if configured.
        let actualTimeout: Timeout
        if case .interval(let lowerLimit, let upperLimit) = timeout {
            let timeout = max(min(UInt32(recommendedTimeout), upperLimit), lowerLimit)
            logger.info(
                "Determined a timeout of \(timeout)ms based on the interval [\(lowerLimit), \(upperLimit)]"
            )
            actualTimeout = Timeout.value(timeout)

            // Update the configuration used by the main thread. Worker threads
            // will be configured based on the timeout we return here.
            config.timeout = timeout
        } else {
            actualTimeout = timeout
        }

        logger.info(
            "Recommended timeout: at least \(recommendedTimeout)ms. Current timeout: \(config.timeout)ms"
        )

        // Check if we can receive program output
        b = makeBuilder()
        b.maybeWrapInsideBundleScript {
            let str = b.loadString("Hello World!")
            b.doPrint(str)
        }
        let output = execute(b.finalize(), purpose: .startup).fuzzout.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if output != "Hello World!" {
            logger.warning(
                "Cannot receive FuzzIL output (got \"\(output)\" instead of \"Hello World!\")")
        }

        // Wrap the executor in a JavaScriptTestRunner
        // If we can execute it standalone, it could inform us if any flags that were passed are incorrect, stale or conflicting.
        let executor = JavaScriptExecutor(
            withExecutablePath: runner.processArguments[0],
            arguments: Array(runner.processArguments[1...]), env: runner.env)
        do {
            let output = try executor.executeScript("", withTimeout: 300).output
            if output.lengthOfBytes(using: .utf8) > 0 {
                logger.warning(
                    "Runner has non-empty output for empty program! This might indicate that some flags are wrong."
                )
                logger.warning("Output:\n\(output)")
            }
        } catch {
            logger.warning("Could not run shell in standalone mode to check flags.")
        }

        logger.info("Startup tests finished successfully")
        return actualTimeout
    }

    private func executeDifferentialIfNeeded(
        _ execution: Execution, _ script: String, withTimeout timeout: UInt32
    ) -> Execution {
        do {
            let optPath = config.diffConfig!.getDumpFilename(isOptimized: true)
            let unoptPath = config.diffConfig!.getDumpFilename(isOptimized: false)

            let optimizedDump = try String(contentsOfFile: optPath, encoding: .utf8)

            if optimizedDump.isEmpty {
                return execution
            }

            // If we dumped at least one optimized frame, there is a point in unoptimized run.
            let unoptExecution = referenceRunner!.run(script, withTimeout: timeout)

            // If unoptExecution didn't succeed just return the outcome, so that we can debug it.
            // Comparison with relate tool is meaningless in such a case.
            if unoptExecution.outcome != .succeeded {
                return unoptExecution
            }

            let unoptimizedDump = try String(contentsOfFile: unoptPath, encoding: .utf8)

            // While Dumpling is not super-stable we print out the program here to not miss anything.
            let result = DiffExecution.diff(
                optExec: execution, unoptExec: unoptExecution, optDumpOut: optimizedDump,
                unoptDumpOut: unoptimizedDump)

            if result.outcome == .differential {
                logger.error(
                    """
                    ================================================================
                    [DUMPLING]  POTENTIAL DIFFERENTIAL DETECTED
                    ================================================================
                    """)

                logger.error(script)
            }

            return result

        } catch {
            fatalError("Critical failure: Unable to read dump files. Error: \(error)")
        }
    }

    /// A pending corpus import job together with some statistics.
    public struct CorpusImportJob {
        private let importQueue: ThreadSafeImportQueue

        public let importMode: CorpusImportMode
        let totalNumberOfProgramsToImport: Int

        /// Whether the final import statistics are printed once the import is complete.
        let reportsStatistics: Bool

        // We use a fixup mutator for fixing imported programs that throw an exception.
        let fixupMutator = FixupMutator(name: "CorpusImportFixupMutator")

        /// A snapshot of the import statistics. These are tracked by the (thread-safe) import queue,
        /// so that they are shared by all import jobs consuming programs from the same queue.
        var statistics: ThreadSafeImportQueue.Statistics {
            return importQueue.statistics
        }

        init(corpus: [Program], mode: CorpusImportMode) {
            self.init(queue: ThreadSafeImportQueue(corpus), mode: mode)
        }

        init(queue: ThreadSafeImportQueue, mode: CorpusImportMode, reportsStatistics: Bool = true) {
            self.importQueue = queue
            self.importMode = mode
            self.reportsStatistics = reportsStatistics
            self.totalNumberOfProgramsToImport = queue.initialCount
        }

        var isFinished: Bool {
            return importQueue.isEmpty
        }

        public var queue: ThreadSafeImportQueue {
            return importQueue
        }

        /// Dequeues the next program together with the total number of programs dequeued so far by
        /// all jobs sharing the same import queue, or returns nil if the queue is depleted.
        func nextProgram() -> (program: Program, totalProcessed: Int)? {
            return importQueue.nextWithProcessedCount()
        }

        func recordConvergencePattern(_ pattern: String) {
            importQueue.recordConvergencePattern(pattern)
        }

        func notifyImportOutcome(_ result: ImportResult, fixupAttempts: Int) {
            // The import statistics track the number of programs per fixup attempt, up to three attempts.
            assert(Fuzzer.maxProgramImportFixupAttempts == 3)
            importQueue.recordOutcome(result, fixupAttempts: fixupAttempts)
        }

        func progress() -> Double {
            return importQueue.progress
        }
    }
}
