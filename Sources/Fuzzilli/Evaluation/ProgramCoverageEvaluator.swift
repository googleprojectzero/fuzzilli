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
import Synchronization
import libcoverage

/// Represents a set of newly discovered CFG edges in the target program.
public class CovEdgeSet: ProgramAspects {
    private var numEdges: UInt32
    fileprivate var edges: UnsafeMutablePointer<UInt32>?

    init(edges: UnsafeMutablePointer<UInt32>?, numEdges: UInt32) {
        self.numEdges = numEdges
        self.edges = edges
        super.init(outcome: .succeeded)
    }

    deinit {
        free(edges)
    }

    /// The number of aspects is simply the number of newly discovered coverage edges.
    public override var count: UInt32 {
        return numEdges
    }

    public override var description: String {
        return
            "new coverage: \(count) newly discovered edge\(count > 1 ? "s" : "") in the CFG of the target"
    }

    /// Returns an array of all the newly discovered edges of this CovEdgeSet.
    ///
    /// This adds additional copies, but is only hit when new programs are added to the corpus
    /// It is used by corpus schedulers such as MarkovCorpus that require knowledge of which samples trigger which edges
    public func getNewEdges() -> [UInt32] {
        return Array(UnsafeBufferPointer(start: edges, count: Int(count)))
    }

    public static func == (lhsEdges: CovEdgeSet, rhsEdges: CovEdgeSet) -> Bool {
        if lhsEdges.outcome != rhsEdges.outcome { return false }
        if lhsEdges.count != rhsEdges.count { return false }
        for i in 0..<Int(lhsEdges.count) {
            if lhsEdges.edges![i] != rhsEdges.edges![i] {
                return false
            }
        }
        return true
    }

    /// Drops all but the first `count` edges.
    fileprivate func keepFirst(_ count: UInt32) {
        precondition(count <= self.numEdges)
        self.numEdges = count
    }

    // Updates the internal state to match the provided collection
    fileprivate func setEdges<T: Collection>(_ collection: T) where T.Element == UInt32 {
        precondition(collection.count <= self.count)
        self.numEdges = UInt32(collection.count)
        for (i, edge) in collection.enumerated() {
            self.edges![i] = edge
        }
    }
}

/// A copy of (or an intersection of several) coverage bitmaps of past executions.
public final class CoverageBitmap {
    fileprivate let bits: UnsafeMutablePointer<UInt8>
    fileprivate let size: Int

    fileprivate init(size: Int) {
        self.size = size
        // At least 8 bytes, so that `bits` is always valid, and 8-byte aligned, because libcoverage
        // reads it as 64-bit words.
        let byteCount = Swift.max(size, 8)
        self.bits = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 8)
            .initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
    }

    deinit {
        bits.deallocate()
    }
}

/// A bitmap of the edges found by a group of evaluators, which can belong to fuzzer instances on
/// different threads.
///
/// Evaluators sharing such a bitmap only consider an edge as new if no other evaluator of the group
/// has found it yet, see `ProgramCoverageEvaluator.sharedCoverage`. All accesses to the bitmap are
/// atomic (in libcoverage), so it can be used concurrently without further synchronization.
public final class SharedCoverageBitmap: @unchecked Sendable {
    fileprivate let bits: UnsafeMutablePointer<UInt8>

    public init() {
        // The number of edges of the target is only known once an evaluator is initialized, so the
        // bitmap has the maximum size. Its unused part is never touched.
        guard let rawBits = calloc(1, Int(SHM_SIZE)) else {
            fatalError("Failed to allocate the shared coverage bitmap")
        }
        bits = rawBits.assumingMemoryBound(to: UInt8.self)
    }

    deinit {
        free(bits)
    }
}

public class ProgramCoverageEvaluator: ComponentBase, ProgramEvaluator {
    /// Counts the number of instances. Used to create unique shared memory regions in every instance.
    private static let instances = Atomic<Int>(0)

    /// Whether per-edge hit counts should be tracked as well.
    /// These are expensive to compute, so this need to be enabled explicitly.
    private var shouldTrackEdgeCounts: Bool

    /// Keep track of how often an edge has been reset. Frequently set/cleared edges will be ignored
    private var resetCounts: [UInt32: UInt64] = [:]

    /// How often an edge may be reset at most before it is considered non-deterministic.
    /// In that case, the edge is marked as found, but will not be considered an aspect of any program.
    private let maxResetCount: UInt64 = 1000

    /// The current edge coverage percentage.
    public var currentScore: Double {
        return Double(context.found_edges) / Double(context.num_edges)
    }

    /// Context for the C library.
    private var context = libcoverage.cov_context()
    private var isShutDown = false

    /// If set, this evaluator shares the edges it found with all other evaluators using the same bitmap:
    /// - `evaluate` doesn't report edges that another evaluator has already found. These are still
    ///   marked as found in this evaluator, so they are reported at most once.
    /// - `finalizeAspects` marks edges as found in the shared bitmap. If several evaluators find the
    ///   same edge at the same time, only the first one to finalize it keeps it.
    /// This is used by the import workers of a parallel corpus import, so that a program whose edges
    /// were already found by another import worker is rejected, like in a sequential import.
    ///
    /// The bitmap must be set before this evaluator evaluates its first execution, or while its
    /// fuzzer is idle on its queue, i.e. not in between the evaluation of an execution and the
    /// finalization of its aspects. The evaluator only shares the edges that it finalizes from then
    /// on, not the ones it found before.
    ///
    /// The bitmap is independent of the state of this evaluator: `resetState()` and
    /// `importState(_:)` neither clear nor populate it, and the edges that other evaluators found
    /// aren't part of `exportState()`, unless this evaluator has also observed them. Likewise, the
    /// number of found edges, and with it `currentScore`, counts the edges that this evaluator has
    /// observed itself, which includes edges that were claimed by other evaluators.
    public var sharedCoverage: SharedCoverageBitmap? = nil

    public init(runner: ScriptRunner) {
        // In order to keep clean abstractions, any corpus scheduler requiring edge counting
        // needs to call EnableEdgeTracking(), via downcasting of ProgramEvaluator
        self.shouldTrackEdgeCounts = false

        super.init(name: "Coverage")

        let id = Self.instances.wrappingAdd(1, ordering: .relaxed).oldValue

        context.id = Int32(id)
        guard libcoverage.cov_initialize(&context) == 0 else {
            fatalError("Could not initialize libcoverage")
        }
        #if os(Windows)
            runner.setEnvironmentVariable("SHM_ID", to: "shm_id_\(GetCurrentProcessId())_\(id)")
        #else
            runner.setEnvironmentVariable("SHM_ID", to: "shm_id_\(getpid())_\(id)")
        #endif

    }

    override public func shutdown() {
        guard !isShutDown else { return }
        libcoverage.cov_shutdown(&context)
        isShutDown = true
    }

    deinit {
        shutdown()
    }

    /// The coverage shared memory, for tests that write coverage like an instrumented engine.
    var sharedMemory: UnsafeMutableRawPointer {
        return UnsafeMutableRawPointer(context.shmem)
    }

    public func enableEdgeTracking() {
        assert(!isInitialized)  // This should only be called prior to initialization
        shouldTrackEdgeCounts = true
    }

    public func getEdgeHitCounts() -> [UInt32] {
        var edgeCounts = libcoverage.edge_counts()
        let result = libcoverage.cov_get_edge_counts(&context, &edgeCounts)
        if result == -1 {
            logger.error("Error retrieving smallest hit count edges")
            return []
        }
        var edgeArray = Array(
            UnsafeBufferPointer(start: edgeCounts.edge_hit_count, count: Int(edgeCounts.count)))

        // Clear all edges that have hit their reset limits
        for (edge, count) in resetCounts {
            if count >= maxResetCount {
                edgeArray[Int(edge)] = 0
            }
        }

        return edgeArray
    }

    public func getAllEdges() -> [UInt32] {
        var edgeSet = libcoverage.edge_set()
        let result = libcoverage.cov_get_current_edges(&context, &edgeSet)
        return takeEdges(edgeSet, result: result)
    }

    /// Frees `edgeSet` and returns its edges, without those reset `maxResetCount` times.
    private func takeEdges(_ edgeSet: libcoverage.edge_set, result: Int32) -> [UInt32] {
        if result == -1 {
            logger.error("Error retrieving edges")
            return []
        }
        defer { free(edgeSet.edge_indices) }
        let buffer = UnsafeBufferPointer(start: edgeSet.edge_indices, count: Int(edgeSet.count))
        if resetCounts.isEmpty {
            return Array(buffer)
        }
        return buffer.filter { (resetCounts[$0] ?? 0) < maxResetCount }
    }

    /// Returns a new, empty bitmap that can hold the coverage of one execution.
    public func makeCoverageBitmap() -> CoverageBitmap {
        return CoverageBitmap(size: Int(context.bitmap_size))
    }

    /// Copies the coverage bitmap of the last execution into `bitmap`.
    public func copyCurrentCoverage(into bitmap: CoverageBitmap) {
        precondition(bitmap.size == Int(context.bitmap_size))
        libcoverage.cov_copy_current_bitmap(&context, bitmap.bits)
    }

    /// Returns the edges set in `bitmap` (and in `mask`, if given). Like `getAllEdges`, skips edges
    /// reset `maxResetCount` times.
    public func getAllDeterministicEdges(
        in bitmap: CoverageBitmap, intersectedWith mask: CoverageBitmap? = nil
    )
        -> [UInt32]
    {
        precondition(bitmap.size == Int(context.bitmap_size))
        precondition(mask == nil || mask!.size == Int(context.bitmap_size))
        var edgeSet = libcoverage.edge_set()
        let result = libcoverage.cov_get_edges_in_bitmap(
            &context, bitmap.bits, mask?.bits, &edgeSet)
        return takeEdges(edgeSet, result: result)
    }

    /// Intersection of the coverage of all `computeAspectIntersection` runs since
    /// `startCollectingDeterministicCoverage`. Nil when not collecting.
    private var deterministicCoverage: CoverageBitmap? = nil
    private var deterministicCoverageRuns = 0

    /// Starts intersecting the full coverage of every `computeAspectIntersection` run.
    public func startCollectingDeterministicCoverage() {
        deterministicCoverage = makeCoverageBitmap()
        deterministicCoverageRuns = 0
    }

    /// Stops collecting and returns the intersection, or nil if there was no run.
    public func stopCollectingDeterministicCoverage() -> CoverageBitmap? {
        let result = deterministicCoverageRuns > 0 ? deterministicCoverage : nil
        deterministicCoverage = nil
        deterministicCoverageRuns = 0
        return result
    }

    /// Reads `context.shmem->edges`, which `PreExecute` clears before every execution.
    private func collectDeterministicCoverage() {
        guard let bitmap = deterministicCoverage else { return }
        if deterministicCoverageRuns == 0 {
            libcoverage.cov_copy_current_bitmap(&context, bitmap.bits)
        } else {
            libcoverage.cov_intersect_current_bitmap(&context, bitmap.bits)
        }
        deterministicCoverageRuns += 1
    }

    override func initialize() {
        // Must clear the shared memory bitmap before every execution
        fuzzer.registerEventListener(for: fuzzer.events.PreExecute) { [weak self] execution in
            guard let self = self else { return }
            libcoverage.cov_clear_bitmap(&self.context)
        }

        let _ = fuzzer.execute(
            Program(isBundle: fuzzer.config.generateBundle), purpose: .startup)
        libcoverage.cov_finish_initialization(&context, shouldTrackEdgeCounts ? 1 : 0)
        logger.info("Initialized, \(context.num_edges) edges")
    }

    public func evaluate(_ execution: Execution) -> ProgramAspects? {
        assert(execution.outcome == .succeeded)
        var newEdgeSet = libcoverage.edge_set()
        let result = libcoverage.cov_evaluate(&context, &newEdgeSet)
        guard result != -1 else {
            logger.error("Could not evaluate sample")
            return nil
        }

        if result == 1 {
            if let sharedCoverage {
                // Edges that were already found by another evaluator aren't new.
                newEdgeSet.count = libcoverage.cov_filter_shared_edges(
                    sharedCoverage.bits, newEdgeSet.edge_indices, newEdgeSet.count)
                if newEdgeSet.count == 0 {
                    free(newEdgeSet.edge_indices)
                    return nil
                }
            }
            return CovEdgeSet(edges: newEdgeSet.edge_indices, numEdges: newEdgeSet.count)
        } else {
            assert(newEdgeSet.edge_indices == nil && newEdgeSet.count == 0)
            return nil
        }
    }

    public func evaluateCrash(_ execution: Execution) -> ProgramAspects? {
        assert(execution.outcome.isCrash())
        let result = libcoverage.cov_evaluate_crash(&context)
        guard result != -1 else {
            logger.error("Could not evaluate crash")
            return nil
        }

        if result == 1 {
            // For minimization of crashes we only care about the outcome, not the edges covered.
            return ProgramAspects(outcome: execution.outcome)
        } else {
            return nil
        }
    }

    public func hasAspects(_ execution: Execution, _ aspects: ProgramAspects) -> Bool {
        guard execution.outcome == aspects.outcome else {
            return false
        }

        if execution.outcome.isCrash() || execution.outcome.isDifferential() {
            // For crashes and differentials, we don't care about the edges that were triggered, just about the outcome itself.
            return true
        }

        guard let edgeSet = aspects as? CovEdgeSet else {
            fatalError("Invalid aspects passed to hasAspects")
        }

        let result = libcoverage.cov_compare_equal(&context, edgeSet.edges, edgeSet.count)
        if result == -1 {
            logger.error("Could not compare progam executions")
        }
        return result == 1
    }

    public func computeAspectIntersection(of program: Program, with aspects: ProgramAspects)
        -> ProgramAspects?
    {
        guard let firstCovEdgeSet = aspects as? CovEdgeSet else {
            logger.fatal("Coverage Evaluator received non coverage aspects")
        }

        // Mark all edges in the provided aspects as undiscovered so they can be retriggered during the next execution.
        resetAspects(firstCovEdgeSet)

        // Execute the program and collect coverage information.
        let execution = fuzzer.execute(program, purpose: .checkForDeterministicBehavior)
        guard execution.outcome == .succeeded else { return nil }
        collectDeterministicCoverage()
        guard let secondCovEdgeSet = evaluate(execution) as? CovEdgeSet else { return nil }

        let firstEdgeSet = Set(
            UnsafeBufferPointer(start: firstCovEdgeSet.edges, count: Int(firstCovEdgeSet.count)))
        let secondEdgeSet = Set(
            UnsafeBufferPointer(start: secondCovEdgeSet.edges, count: Int(secondCovEdgeSet.count)))

        // Reset all edges that were only triggered by the 2nd execution (those only triggered by the 1st execution were already reset earlier).
        for edge in secondEdgeSet.subtracting(firstEdgeSet) {
            resetEdge(edge)
        }

        // Compute the intersection of the edges.
        let intersectedEdgeSet = secondEdgeSet.intersection(firstEdgeSet)
        guard intersectedEdgeSet.count != 0 else { return nil }

        // Here we reuse one of the existing CovEdgeSets instead of creating a new one to avoid a malloc() and free() of the backing buffer.
        let intersectedCovEdgeSet = secondCovEdgeSet
        intersectedCovEdgeSet.setEdges(intersectedEdgeSet)

        return intersectedCovEdgeSet
    }

    public func finalizeAspects(_ aspects: ProgramAspects) -> ProgramAspects? {
        guard let sharedCoverage, let edgeSet = aspects as? CovEdgeSet else { return aspects }

        // Claim the edges in the shared bitmap. Edges are only claimed here, once they are known to be
        // triggered deterministically, as they could otherwise get lost: another evaluator would skip
        // an edge that was claimed but then discarded again by this one.
        let numClaimedEdges = libcoverage.cov_claim_shared_edges(
            sharedCoverage.bits, edgeSet.edges, edgeSet.count)
        guard numClaimedEdges > 0 else { return nil }
        edgeSet.keepFirst(numClaimedEdges)
        return edgeSet
    }

    /// The header of a coverage state as serialized by exportState().
    ///
    /// The serialized state consists of this header followed by the virgin bits and the crash bits,
    /// both of which are `bitmapSize` bytes long.
    struct SerializedStateHeader: Equatable {
        /// The size of the serialized header: num_edges, bitmap_size and found_edges, 4 bytes each.
        static let size = 12

        var numEdges: UInt32
        var bitmapSize: UInt32
        var foundEdges: UInt32

        /// The total size of a serialized state with this header.
        var stateSize: Int {
            return Self.size + 2 * Int(bitmapSize)
        }

        init(numEdges: UInt32, bitmapSize: UInt32, foundEdges: UInt32) {
            self.numEdges = numEdges
            self.bitmapSize = bitmapSize
            self.foundEdges = foundEdges
        }

        /// Parses the header of the given serialized state, or returns nil if the state is too small.
        init?(of state: Data) {
            guard state.count >= Self.size else { return nil }
            func field(at index: Int) -> UInt32 {
                return state.withUnsafeBytes {
                    $0.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)
                }
            }
            self.init(numEdges: field(at: 0), bitmapSize: field(at: 1), foundEdges: field(at: 2))
        }

        func serialized() -> Data {
            var data = Data(capacity: Self.size)
            for var field in [numEdges, bitmapSize, foundEdges] {
                withUnsafeBytes(of: &field) { data.append(contentsOf: $0) }
            }
            return data
        }
    }

    /// Merges multiple exported coverage states into a single unified coverage state (taking the union of covered edges).
    ///
    /// All states must have been exported by instances using the same build of the target, i.e. they must have
    /// the same number of edges and bitmap size. Otherwise, this is a fatal error.
    public static func mergeCoverageStates(_ states: [Data]) -> Data {
        guard let first = states.first else { return Data() }
        guard let firstHeader = SerializedStateHeader(of: first) else {
            fatalError("Invalid coverage state size: \(first.count) bytes")
        }

        for state in states {
            guard let header = SerializedStateHeader(of: state),
                header.numEdges == firstHeader.numEdges,
                header.bitmapSize == firstHeader.bitmapSize,
                state.count == firstHeader.stateSize
            else {
                fatalError(
                    "Mismatched coverage state of \(state.count) bytes (expected \(firstHeader.stateSize) bytes with \(firstHeader.numEdges) edges)"
                )
            }
        }

        let headerSize = SerializedStateHeader.size
        let bitmapByteCount = Int(firstHeader.bitmapSize)
        var mergedVirginBits = [UInt8](repeating: 0xFF, count: bitmapByteCount)
        var mergedCrashBits = [UInt8](repeating: 0xFF, count: bitmapByteCount)
        for state in states {
            state.withUnsafeBytes { (rawPtr: UnsafeRawBufferPointer) in
                for i in 0..<bitmapByteCount {
                    mergedVirginBits[i] &= rawPtr[headerSize + i]
                    mergedCrashBits[i] &= rawPtr[headerSize + bitmapByteCount + i]
                }
            }
        }

        var foundEdges: UInt32 = 0
        for byte in mergedVirginBits {
            foundEdges += UInt32(8 - byte.nonzeroBitCount)
        }
        // In libcoverage, edges are 1-indexed and the 0th dummy edge is permanently cleared
        // (set to 0 in virgin_bits). Exclude it here so foundEdges reflects valid edges.
        if foundEdges > 0 {
            foundEdges -= 1
        }

        var result = SerializedStateHeader(
            numEdges: firstHeader.numEdges, bitmapSize: firstHeader.bitmapSize,
            foundEdges: foundEdges
        ).serialized()
        result.append(contentsOf: mergedVirginBits)
        result.append(contentsOf: mergedCrashBits)
        return result
    }

    public func exportState() -> Data {
        precondition(isInitialized && !isShutDown)
        var state = SerializedStateHeader(
            numEdges: context.num_edges, bitmapSize: context.bitmap_size,
            foundEdges: context.found_edges
        ).serialized()
        state.append(context.virgin_bits, count: Int(context.bitmap_size))
        state.append(context.crash_bits, count: Int(context.bitmap_size))
        return state
    }

    public func importState(_ state: Data) throws {
        assert(isInitialized)

        guard state.count == SerializedStateHeader.size + Int(context.bitmap_size) * 2,
            let header = SerializedStateHeader(of: state)
        else {
            throw FuzzilliError.evaluatorStateImportError(
                "Cannot import coverage state as it has an unexpected size. Ensure all instances use the same build of the target"
            )
        }

        guard header.bitmapSize == context.bitmap_size, header.numEdges == context.num_edges
        else {
            throw FuzzilliError.evaluatorStateImportError(
                "Cannot import coverage state due to different bitmap sizes. Ensure all instances use the same build of the target"
            )
        }

        context.found_edges = header.foundEdges

        let bitmapSize = Int(header.bitmapSize)
        var start = state.startIndex + SerializedStateHeader.size
        state.copyBytes(to: context.virgin_bits, from: start..<start + bitmapSize)
        start += bitmapSize
        state.copyBytes(to: context.crash_bits, from: start..<start + bitmapSize)

        logger.info(
            "Imported existing coverage state with \(header.foundEdges) edges already discovered"
        )
    }

    public func resetState() {
        resetCounts = [:]
        libcoverage.cov_reset_state(&context)
    }

    // TODO See if we want to count the number of non-deterministic edges and expose them through the fuzzer statistics (if deterministic mode is enabled)
    private func resetEdge(_ edge: UInt32) {
        resetCounts[edge] = (resetCounts[edge] ?? 0) + 1
        if resetCounts[edge]! <= maxResetCount {
            libcoverage.cov_clear_edge_data(&context, edge)
        }
    }

    private func resetAspects(_ aspects: CovEdgeSet) {
        for i in 0..<Int(aspects.count) {
            resetEdge(aspects.edges![i])
        }
    }
}
