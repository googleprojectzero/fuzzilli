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

/// Helper for removing batches of instructions (or block groups) from back to front using delta
/// debugging (ddmin) while preserving def-use validity.
///
/// Core concepts:
/// 1. Def-use-closed batches and roots:
///    Scanning backwards, a candidate (an instruction or block group) can join the current batch
///    only if all remaining uses of its outputs are already in the batch. A candidate with 0 uses
///    starts a new dependency chain (a root) and unlocks the instructions that compute its inputs:
///
///        0: v0 <- LoadInt 1          // input to 1
///        1: CallFunction f, [v0]     // root (0 uses) -> Chain A: [1, 0]
///        2: v1 <- LoadInt 2          // input to 3
///        3: CallFunction g, [v1]     // root (0 uses) -> Chain B: [3, 2]
///
/// 2. Galloping batch sizes (outer loop):
///    Classic ddmin splits the whole program in half upfront, which works poorly when earlier
///    instructions (2) depend on whether their consumers (3) are kept or removed. Scanning
///    backwards lets `trySelectCandidate` skip inputs (2) as soon as a consumer (3) fails to be
///    removed. Callers start with a small batch (e.g. 1 at the end of the program), gallop up
///    (1 -> 4 -> 8 -> 16) while batches succeed, and reset to 1 on failure as a locality heuristic
///    since instructions near a required one are often required too.
///
/// 3. ddmin binary splitting at root boundaries (`reduceBatch`):
///    When a batch fails, `reduceBatch` splits it at the median root boundary so contiguous
///    independent chains stay intact (e.g. testing Chain B [3, 2] then Chain A [1, 0]; any
///    interleaved dependents in the earlier half are re-filtered afterwards). If a batch has only
///    a single root ([3, 2]), it tests the root (3) alone first; if 3 is required, its inputs (2)
///    are still used and are dropped without further target executions.
struct DefUseClosedReducer {
    static let maxChunkSize = 16

    private let helper: MinimizationHelper
    /// Number of remaining non-nop instructions that use each variable as an input.
    private(set) var useCount: [Int]
    /// Number of uses of each variable accounted for by the batch currently being built.
    private var batchUseCount: [Int]
    /// Number of candidates selected into the batch currently being built.
    private var batchCandidateCount = 0
    /// Positions in the current batch that start a new independent dependency chain.
    private var batchRoots = [Int]()

    init(helper: MinimizationHelper) {
        self.helper = helper
        let numVars = helper.code.nextFreeVariable().number
        var counts = [Int](repeating: 0, count: numVars)
        for instr in helper.code where !instr.isNop {
            for input in instr.inputs {
                counts[input.number] += 1
            }
        }
        self.useCount = counts
        self.batchUseCount = [Int](repeating: 0, count: numVars)
    }

    /// Checks whether `range` can be added to the current batch without leaving any dangling
    /// variable uses. If so, updates `batchUseCount` and root tracking for the current batch and
    /// returns `true`.
    mutating func trySelectCandidate(_ range: ClosedRange<Int>) -> Bool {
        let isRoot = range.allSatisfy { i in
            helper.code[i].allOutputs.allSatisfy { batchUseCount[$0.number] == 0 }
        }
        for i in range.reversed() {
            let instr = helper.code[i]
            // If any output still has uses outside the current batch, this candidate cannot be
            // removed yet; roll back any `batchUseCount` updates from later indices in `range`.
            for out in instr.allOutputs where useCount[out.number] != batchUseCount[out.number] {
                // Half-open range avoids trapping when `i == range.upperBound`.
                for j in (i + 1)..<(range.upperBound + 1) {
                    for input in helper.code[j].inputs {
                        batchUseCount[input.number] -= 1
                    }
                }
                return false
            }
            for input in instr.inputs {
                batchUseCount[input.number] += 1
            }
        }
        if isRoot {
            batchRoots.append(batchCandidateCount)
        }
        batchCandidateCount += 1
        return true
    }

    private mutating func takeBatchRootsAndReset() -> [Int] {
        let roots = batchRoots
        batchUseCount = [Int](repeating: 0, count: batchUseCount.count)
        batchCandidateCount = 0
        batchRoots.removeAll(keepingCapacity: true)
        return roots
    }

    /// Tries to nop `indices` on the target, committing the `useCount` updates only on success.
    private mutating func tryNop(_ indices: [Int]) -> Bool {
        for i in indices {
            for input in helper.code[i].inputs {
                useCount[input.number] -= 1
            }
        }
        // `trySelectCandidate` ensures that no instruction outside `indices` uses any output
        // defined in `indices`, so nopping `indices` always produces valid code.
        if helper.tryNopping(indices, expectCodeToBeValid: true) {
            return true
        }
        for i in indices {
            for input in helper.code[i].inputs {
                useCount[input.number] += 1
            }
        }
        return false
    }

    /// Tries to nop all `candidates` at once. If that fails and there are multiple candidates,
    /// splits the batch into a later half and an earlier half and reduces each recursively,
    /// invoking `onBatchSuccess` or `onSingleFailure` for each leaf sub-batch from back to front.
    ///
    /// Preconditions:
    /// - `candidates` must be the exact sequence of candidates accepted by `trySelectCandidate`
    ///   since the last `reduceBatch` call, in reverse instruction order (back to front).
    /// - `onSingleFailure` and `onCandidateDropped` must leave the pending batch state clean
    ///   (any `trySelectCandidate` calls inside them must be paired with `reduceBatch`).
    @discardableResult
    mutating func reduceBatch<Candidate>(
        _ candidates: [Candidate],
        rangeOf: (Candidate) -> ClosedRange<Int>,
        onBatchSuccess: ([Candidate]) -> Void,
        onSingleFailure: (inout DefUseClosedReducer, Candidate) -> Void,
        onCandidateDropped: ((inout DefUseClosedReducer, Candidate) -> Void)? = nil
    ) -> Bool {
        assert(candidates.count == batchCandidateCount)
        let rootPositions = takeBatchRootsAndReset()
        return reduceSubBatch(
            candidates,
            rootPositions: rootPositions,
            skipWholeBatchTest: false,
            rangeOf: rangeOf,
            onBatchSuccess: onBatchSuccess,
            onSingleFailure: onSingleFailure,
            onCandidateDropped: onCandidateDropped)
    }

    @discardableResult
    private mutating func reduceSubBatch<Candidate>(
        _ candidates: [Candidate],
        rootPositions: [Int],
        skipWholeBatchTest: Bool,
        rangeOf: (Candidate) -> ClosedRange<Int>,
        onBatchSuccess: ([Candidate]) -> Void,
        onSingleFailure: (inout DefUseClosedReducer, Candidate) -> Void,
        onCandidateDropped: ((inout DefUseClosedReducer, Candidate) -> Void)? = nil
    ) -> Bool {
        guard !candidates.isEmpty else { return true }
        assert(rootPositions.first == 0)
        if !skipWholeBatchTest && tryNop(candidates.flatMap(rangeOf)) {
            onBatchSuccess(candidates)
            return true
        }
        if candidates.count == 1 {
            // Either the 1-element `tryNop` above just failed, or `skipWholeBatchTest` is true
            // (meaning the later half succeeded after the combined batch failed, so this single
            // remaining candidate is already known to fail).
            onSingleFailure(&self, candidates[0])
            assert(batchCandidateCount == 0)
            return false
        }

        // Split at a root boundary to keep independent dependency chains together. The later
        // half (`0...splitPos`) is always def-use closed on its own because earlier instructions
        // (`(splitPos + 1)...`) cannot use outputs defined later in the program.
        let mid = rootPositions.count > 1 ? (rootPositions.count / 2 - 1) : 0
        let splitPos = rootPositions.count > 1 ? rootPositions[mid + 1] - 1 : 0

        let rightNoppedAll = reduceSubBatch(
            Array(candidates[0...splitPos]),
            rootPositions: Array(rootPositions[0...mid]),
            skipWholeBatchTest: false,
            rangeOf: rangeOf,
            onBatchSuccess: onBatchSuccess,
            onSingleFailure: onSingleFailure,
            onCandidateDropped: onCandidateDropped)

        // Re-filter the earlier half: drop any candidate whose output is still used by a candidate
        // in the later half that could not be removed.
        assert(batchCandidateCount == 0)
        var leftCandidates = [Candidate]()
        for candidate in candidates[(splitPos + 1)...] {
            if trySelectCandidate(rangeOf(candidate)) {
                leftCandidates.append(candidate)
            } else if let onCandidateDropped {
                let savedUseCount = batchUseCount
                let savedCount = batchCandidateCount
                let savedRoots = batchRoots
                _ = takeBatchRootsAndReset()
                onCandidateDropped(&self, candidate)
                assert(batchCandidateCount == 0)
                batchUseCount = savedUseCount
                batchCandidateCount = savedCount
                batchRoots = savedRoots
            }
        }
        let leftRoots = takeBatchRootsAndReset()
        guard !leftCandidates.isEmpty else { return false }

        // If the later half was completely removed (`rightNoppedAll`), we already know `candidates`
        // as a whole failed, so `leftCandidates` alone must fail too and we can skip its
        // whole-batch test.
        reduceSubBatch(
            leftCandidates,
            rootPositions: leftRoots,
            skipWholeBatchTest: rightNoppedAll,
            rangeOf: rangeOf,
            onBatchSuccess: onBatchSuccess,
            onSingleFailure: onSingleFailure,
            onCandidateDropped: onCandidateDropped)
        return false
    }
}
