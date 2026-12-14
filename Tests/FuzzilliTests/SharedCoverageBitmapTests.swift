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

/// An evaluator that runs a hook right before it finalizes the aspects of a program, i.e. after the
/// determinism check of that program. This simulates races with other instances at that point.
private final class HookedEvaluator: ProgramCoverageEvaluator {
    var beforeFinalize: (() -> Void)? = nil

    override func finalizeAspects(_ aspects: ProgramAspects) -> ProgramAspects? {
        beforeFinalize?()
        return super.finalizeAspects(aspects)
    }
}

/// Tests for evaluators that share the edges they found, using the real ProgramCoverageEvaluator
/// and libcoverage.
@Suite struct SharedCoverageBitmapTests {
    typealias CoverageWritingRunner = DeterministicCoverageTests.CoverageWritingRunner

    /// A fuzzer instance whose evaluator shares its found edges through the given bitmap.
    ///
    /// Unless stated otherwise, its members must only be used on the queue of its fuzzer.
    private final class Instance {
        let runner = CoverageWritingRunner()
        let evaluator: HookedEvaluator
        let fuzzer: Fuzzer
        /// The number of executions so far.
        private(set) var executions = 0
        /// The number of programs that were discarded as none of their aspects were deterministic.
        private(set) var nilIntersections = 0
        /// Called after each execution, before it is evaluated, with the number of executions so
        /// far.
        var afterExecution: ((Int) -> Void)? = nil

        init(sharing sharedCoverage: SharedCoverageBitmap?, label: String, numEdges: UInt32 = 1000)
        {
            runner.numEdges = numEdges
            evaluator = HookedEvaluator(runner: runner)
            runner.sharedMemory = evaluator.sharedMemory
            evaluator.sharedCoverage = sharedCoverage
            fuzzer = makeMockFuzzer(
                runner: runner, evaluator: evaluator, queue: DispatchQueue(label: label))
            fuzzer.sync {
                fuzzer.registerEventListener(for: fuzzer.events.PostExecute) { [unowned self] _ in
                    self.executions += 1
                    self.afterExecution?(self.executions)
                }
                fuzzer.registerEventListener(for: fuzzer.events.AspectIntersectionNil) {
                    [unowned self] in
                    self.nilIntersections += 1
                }
            }
        }

        /// Executes a program that hits the given edges and returns the new edges, if any.
        func newEdges(hitting edges: [UInt32]) -> CovEdgeSet? {
            runner.edgeRuns = [edges]
            let program = fuzzer.makeBuilder().finalize()
            return evaluator.evaluate(fuzzer.execute(program, purpose: .fuzzing)) as? CovEdgeSet
        }

        func finalize(_ aspects: CovEdgeSet?) -> [UInt32]? {
            guard let aspects else { return nil }
            return (evaluator.finalizeAspects(aspects) as? CovEdgeSet)?.getNewEdges()
        }

        /// Imports a program that hits the given edges, and the edges of the given markers, on
        /// every run. Returns the result and the number of executions that the import took.
        ///
        /// Runs on the queue of the fuzzer, so this can be called from any other queue.
        func importProgram(
            hitting edges: [UInt32], calling markers: [String] = [], shouldMinimize: Bool = false
        ) -> (result: Fuzzer.ImportResult, executions: Int) {
            return fuzzer.sync {
                runner.defaultEdges = edges
                let b = fuzzer.makeBuilder()
                // The corpus doesn't accept empty programs.
                b.loadInt(42)
                for marker in markers {
                    // Call a function named like the marker, so that it's part of the lifted
                    // script.
                    b.callFunction(b.createNamedVariable(forBuiltin: marker))
                }
                let origin = ProgramOrigin.corpusImport(
                    mode: .interestingOnly(shouldMinimize: shouldMinimize))
                let previousExecutions = executions
                let result = fuzzer.importProgram(b.finalize(), origin: origin)
                return (result, executions - previousExecutions)
            }
        }

        /// The size of the corpus. Can be called from any other queue.
        var corpusSize: Int {
            return fuzzer.sync { fuzzer.corpus.size }
        }
    }

    @Test func testEdgesFoundByOtherEvaluatorAreNotNew() {
        let sharedCoverage = SharedCoverageBitmap()
        let a = Instance(sharing: sharedCoverage, label: "a")
        let b = Instance(sharing: sharedCoverage, label: "b")
        defer {
            a.evaluator.shutdown()
            b.evaluator.shutdown()
        }

        a.fuzzer.sync {
            let aspects = a.newEdges(hitting: [1, 2])
            #expect(aspects?.getNewEdges() == [1, 2])
            #expect(a.finalize(aspects) == [1, 2])
        }
        b.fuzzer.sync {
            // All edges were already found by the other evaluator.
            #expect(b.newEdges(hitting: [1, 2]) == nil)
            // Only the edges that the other evaluator hasn't found are new.
            let aspects = b.newEdges(hitting: [2, 3, 70])
            #expect(aspects?.getNewEdges() == [3, 70])
            #expect(b.finalize(aspects) == [3, 70])
        }
        a.fuzzer.sync {
            #expect(a.newEdges(hitting: [1, 2, 3, 70]) == nil)
        }
    }

    @Test func testOnlyFirstEvaluatorClaimsConcurrentlyFoundEdges() {
        let sharedCoverage = SharedCoverageBitmap()
        let a = Instance(sharing: sharedCoverage, label: "a")
        let b = Instance(sharing: sharedCoverage, label: "b")
        defer {
            a.evaluator.shutdown()
            b.evaluator.shutdown()
        }

        // Both evaluators find the same edges before either of them has finalized them.
        let aspectsOfA = a.fuzzer.sync { a.newEdges(hitting: [5, 6]) }
        let aspectsOfB = b.fuzzer.sync { b.newEdges(hitting: [5, 6, 7]) }
        #expect(aspectsOfA?.getNewEdges() == [5, 6])
        #expect(aspectsOfB?.getNewEdges() == [5, 6, 7])

        // The first one keeps its edges, the second one only those that the first one didn't find.
        #expect(a.fuzzer.sync { a.finalize(aspectsOfA) } == [5, 6])
        #expect(b.fuzzer.sync { b.finalize(aspectsOfB) } == [7])

        // Without any edge left, the aspects are gone.
        let moreAspectsOfA = a.fuzzer.sync { a.newEdges(hitting: [9]) }
        let moreAspectsOfB = b.fuzzer.sync { b.newEdges(hitting: [9]) }
        #expect(b.fuzzer.sync { b.finalize(moreAspectsOfB) } == [9])
        #expect(a.fuzzer.sync { a.finalize(moreAspectsOfA) } == nil)
    }

    @Test func testWithoutSharedCoverageEvaluatorsAreIndependent() {
        let a = Instance(sharing: nil, label: "a")
        let b = Instance(sharing: nil, label: "b")
        defer {
            a.evaluator.shutdown()
            b.evaluator.shutdown()
        }

        #expect(a.fuzzer.sync { a.finalize(a.newEdges(hitting: [1, 2])) } == [1, 2])
        #expect(b.fuzzer.sync { b.finalize(b.newEdges(hitting: [1, 2])) } == [1, 2])
    }

    @Test func testProgramWithEdgesOfOtherInstanceIsRejectedAfterOneExecution() {
        let sharedCoverage = SharedCoverageBitmap()
        let a = Instance(sharing: sharedCoverage, label: "a")
        let b = Instance(sharing: sharedCoverage, label: "b")
        defer {
            a.evaluator.shutdown()
            b.evaluator.shutdown()
        }

        // The first instance imports the program after checking it for determinism.
        let importByA = a.importProgram(hitting: [10, 11])
        #expect(importByA.result == .imported)
        #expect(importByA.executions > 1)
        #expect(a.corpusSize == 1)

        // The second instance rejects it without a determinism check, like in a sequential import.
        let importByB = b.importProgram(hitting: [10, 11])
        #expect(importByB.result == .failed(.succeeded))
        #expect(importByB.executions == 1)
        #expect(b.corpusSize == 0)

        // A program with an additional edge is imported for that edge.
        #expect(b.importProgram(hitting: [10, 11, 12]).result == .imported)
        #expect(b.corpusSize == 1)
    }

    @Test func testFlakyProgramDoesNotClaimItsEdges() {
        let sharedCoverage = SharedCoverageBitmap()
        let a = Instance(sharing: sharedCoverage, label: "a")
        let b = Instance(sharing: sharedCoverage, label: "b")
        defer {
            a.evaluator.shutdown()
            b.evaluator.shutdown()
        }

        // The program of the first instance only hits the edge in its first execution, so it fails
        // the determinism check and isn't imported.
        a.fuzzer.sync { a.runner.edgeRuns = [[20]] }
        let importByA = a.importProgram(hitting: [])
        #expect(importByA.result == .failed(.succeeded))
        #expect(importByA.executions == 2)
        #expect(a.fuzzer.sync { a.nilIntersections } == 1)
        #expect(a.corpusSize == 0)

        // The edge wasn't claimed, so the second instance imports a program that hits it
        // deterministically.
        #expect(b.importProgram(hitting: [20]).result == .imported)
        #expect(b.corpusSize == 1)

        // Only now, the edge is no longer new for the first instance.
        #expect(a.importProgram(hitting: [20]).result == .failed(.succeeded))
        #expect(a.corpusSize == 0)
    }

    @Test func testEdgesClaimedDuringDeterminismCheck() {
        let sharedCoverage = SharedCoverageBitmap()
        let a = Instance(sharing: sharedCoverage, label: "a")
        let b = Instance(sharing: sharedCoverage, label: "b")
        defer {
            a.evaluator.shutdown()
            b.evaluator.shutdown()
        }

        // While the first instance checks its program for determinism, the second instance imports
        // a program with the same edges.
        a.fuzzer.sync {
            a.afterExecution = { executions in
                if executions == 3 {
                    #expect(b.importProgram(hitting: [30, 31]).result == .imported)
                }
            }
        }
        let importByA = a.importProgram(hitting: [30, 31])

        // The third execution of the first instance no longer finds a new edge, which ends the
        // determinism check. Only one of the two programs is imported.
        #expect(importByA.result == .failed(.succeeded))
        #expect(importByA.executions == 3)
        #expect(a.corpusSize == 0)
        #expect(b.corpusSize == 1)
        // This is indistinguishable from a program without deterministic edges and reported as
        // such.
        #expect(a.fuzzer.sync { a.nilIntersections } == 1)
    }

    @Test func testEdgesClaimedBetweenDeterminismCheckAndFinalization() {
        let sharedCoverage = SharedCoverageBitmap()
        let a = Instance(sharing: sharedCoverage, label: "a")
        let b = Instance(sharing: sharedCoverage, label: "b")
        defer {
            a.evaluator.shutdown()
            b.evaluator.shutdown()
        }

        // After the first instance has checked its program for determinism, but before it finalizes
        // its edges, the second instance imports a program with the same edges.
        a.fuzzer.sync {
            a.evaluator.beforeFinalize = {
                #expect(b.importProgram(hitting: [40, 41]).result == .imported)
            }
        }
        let importByA = a.importProgram(hitting: [40, 41])

        // The first instance rejects its program after the determinism check, so that only one of
        // the two programs is imported.
        #expect(importByA.result == .failed(.succeeded))
        #expect(importByA.executions > 3)
        #expect(a.corpusSize == 0)
        #expect(b.corpusSize == 1)
        // Unlike above, the program isn't reported as one without deterministic edges.
        #expect(a.fuzzer.sync { a.nilIntersections } == 0)
    }

    @Test(arguments: [false, true])
    func testMinimizationOnlyPreservesClaimedEdges(otherInstanceClaimsEdge: Bool) {
        let sharedCoverage = SharedCoverageBitmap()
        let a = Instance(sharing: sharedCoverage, label: "a")
        let b = Instance(sharing: sharedCoverage, label: "b")
        defer {
            a.evaluator.shutdown()
            b.evaluator.shutdown()
        }

        // The program of the first instance hits the edges of two markers. Optionally, the second
        // instance claims the edge of one of the markers before the first instance finalizes it.
        a.fuzzer.sync {
            a.runner.edgesOfMarker = ["keepMe": [50, 52], "dropMe": [51]]
            if otherInstanceClaimsEdge {
                a.evaluator.beforeFinalize = {
                    #expect(b.importProgram(hitting: [51]).result == .imported)
                }
            }
        }
        let importByA = a.importProgram(
            hitting: [], calling: ["keepMe", "dropMe"], shouldMinimize: true)
        #expect(importByA.result == .imported)

        // Minimization runs in the background; wait until the program is added.
        let deadline = Date() + 10
        while a.corpusSize == 0 && Date() < deadline {
            usleep(10_000)
        }
        #expect(a.corpusSize == 1)

        // The first instance is left with the edges it claimed, so the minimized program only has
        // to preserve these: without the edge of a marker, the call of that marker is removed.
        let minimizedScript = a.fuzzer.sync {
            a.fuzzer.corpus.allPrograms().map { a.fuzzer.lifter.lift($0) }.joined()
        }
        #expect(minimizedScript.contains("keepMe"))
        #expect(minimizedScript.contains("dropMe") == !otherInstanceClaimsEdge)
    }

    /// Lets every instance find its edge sets and then finalizes them on all instances at the same
    /// time. Returns the edges that each instance claimed.
    private func claimConcurrently(_ instances: [Instance], _ edgeSets: [[[UInt32]]])
        -> [[UInt32]]
    {
        // No edge is finalized yet, so all edges are new for all instances.
        let aspects = zip(instances, edgeSets).map { (instance, edgeSets) in
            instance.fuzzer.sync { edgeSets.map { instance.newEdges(hitting: $0) } }
        }

        // Only written on the queue of the respective instance.
        final class ClaimedEdges {
            var edges = [UInt32]()
        }
        let claimed = instances.map { _ in ClaimedEdges() }

        // All instances wait for the start signal, so that they claim their edges at the same time.
        let ready = DispatchSemaphore(value: 0)
        let start = DispatchSemaphore(value: 0)
        let done = DispatchGroup()
        for (i, instance) in instances.enumerated() {
            done.enter()
            instance.fuzzer.async {
                ready.signal()
                start.wait()
                for edgeSet in aspects[i] {
                    claimed[i].edges += instance.finalize(edgeSet) ?? []
                }
                done.leave()
            }
        }
        for _ in instances { ready.wait() }
        for _ in instances { start.signal() }
        done.wait()
        return claimed.map { $0.edges }
    }

    /// The concurrency tests use many edges in large sets, so that the instances really access the
    /// same bytes of the shared bitmap at the same time: 100 sets that cover 80 bytes each.
    private static let numEdgesForConcurrency: UInt32 = 64_000
    private static let bytesOfEdgeSets = (0..<100).map { set in (0..<80).map { 80 * set + $0 } }

    private func makeInstances(_ count: Int, sharing sharedCoverage: SharedCoverageBitmap)
        -> [Instance]
    {
        return (0..<count).map {
            Instance(
                sharing: sharedCoverage, label: "instance \($0)",
                numEdges: Self.numEdgesForConcurrency)
        }
    }

    /// Returns whether none of the given edges is new for an evaluator that joins the group.
    private func areAllClaimed(_ edges: [UInt32], in sharedCoverage: SharedCoverageBitmap) -> Bool {
        let observer = Instance(
            sharing: sharedCoverage, label: "observer", numEdges: Self.numEdgesForConcurrency)
        defer { observer.evaluator.shutdown() }
        return observer.fuzzer.sync { observer.newEdges(hitting: edges) == nil }
    }

    @Test func testEdgesClaimedConcurrentlyAreClaimedOnce() {
        let sharedCoverage = SharedCoverageBitmap()
        let instances = makeInstances(4, sharing: sharedCoverage)
        defer { instances.forEach { $0.evaluator.shutdown() } }

        // All instances find the same edges: bits 1 to 7 of each byte.
        let edgeSets: [[UInt32]] = Self.bytesOfEdgeSets.map { bytes in
            bytes.flatMap { byte in (1...7).map { UInt32(8 * byte + $0) } }
        }
        let allEdges = edgeSets.flatMap { $0 }
        let claimed = claimConcurrently(
            instances, Array(repeating: edgeSets, count: instances.count))

        // Every edge is claimed by exactly one of the instances.
        #expect(claimed.flatMap { $0 }.sorted() == allEdges)
        #expect(areAllClaimed(allEdges, in: sharedCoverage))
    }

    @Test func testDifferentBitsOfSameByteAreClaimedConcurrently() {
        let sharedCoverage = SharedCoverageBitmap()
        let instances = makeInstances(7, sharing: sharedCoverage)
        defer { instances.forEach { $0.evaluator.shutdown() } }

        // Every instance finds a different bit of each byte.
        let edgeSets: [[[UInt32]]] = (0..<instances.count).map { instance in
            Self.bytesOfEdgeSets.map { bytes in bytes.map { UInt32(8 * $0 + instance + 1) } }
        }
        let claimed = claimConcurrently(instances, edgeSets)

        // The instances don't interfere: each one claims all of its edges and no claim is lost.
        #expect(claimed == edgeSets.map { $0.flatMap { $0 } })
        #expect(areAllClaimed(edgeSets.flatMap { $0.flatMap { $0 } }, in: sharedCoverage))
    }
}
