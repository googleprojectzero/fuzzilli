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

/// Corpus that schedules programs for mutation based on how rarely their coverage edges
/// have been seen, decaying with age (mutation rounds and splicing uses) and program size.
/// Seeds whose energy dropped to 0.0 (all their tracked rare edges saturated) are evicted.
/// The scheduling logic lives in `RarityCorpusState`.
public class RarityCorpus: ComponentBase, Collection, Corpus {
    let covEvaluator: ProgramCoverageEvaluator

    private let state: RarityCorpusState

    /// Exponents controlling how seed energy scales with age, program size, and edge rarity:
    /// energy = rarity / ((age + 1)^ageExponent * (1 + ln(size)^sizeExponent))
    /// where rarity = sum(1 / edgeSeenCount[e]^rarityExponent) over tracked rare edges.
    /// `rareEdgeLimit` is the number of times an edge can be seen across corpus seeds before its rarity
    /// weight drops to 0. `maxSeeds`, if set, is the size of the seed table, allocated at startup. When
    /// the table is full, adding a seed first evicts the zero-energy seeds, then the seed with the
    /// lowest energy, which can be the new seed. Seeds containing a Wasm module are scheduled
    /// separately from JS-only seeds, with at least `minWasmPickProbability` of the picks going to
    /// Wasm seeds as long as there are any with positive energy (see `RarityCorpusState`).
    public init(
        ageExponent: Double = 1.5,
        sizeExponent: Double = 2.0,
        rarityExponent: Double = 3.0,
        rareEdgeLimit: Int = 8,
        splicingPoolSize: Int = 3,
        splicingAgeIncrement: Double = 0.2,
        minWasmPickProbability: Double = 0.3,
        covEvaluator: ProgramCoverageEvaluator,
        maxSeeds: Int? = nil
    ) {
        self.state = RarityCorpusState(
            ageExponent: ageExponent, sizeExponent: sizeExponent, rarityExponent: rarityExponent,
            rareEdgeLimit: rareEdgeLimit, splicingPoolSize: splicingPoolSize,
            splicingAgeIncrement: splicingAgeIncrement, maxSeeds: maxSeeds,
            minWasmPickProbability: minWasmPickProbability)
        self.covEvaluator = covEvaluator

        super.init(name: "RarityCorpus")
    }

    override func initialize() {
        // When a program crashes, the few last edges leading to the crash need to be recorded
        // this lowers (we measured it) the amount of duplicates of the same bug in a session
        fuzzer.registerEventListener(for: fuzzer.events.CrashFound) { ev in
            if ev.behaviour == .deterministic {
                // TODO(rherouart): b/564888741 - use/extend normal convergence algorithm to only get deterministic edges
                self.recordCrashEdges(self.covEvaluator.getAllEdges())
            }
        }
    }

    public var size: Int {
        return state.size
    }

    public var isEmpty: Bool {
        return state.size == 0
    }

    public var supportsFastStateSynchronization: Bool {
        return true
    }

    public func startCollectingFullCoverage() {
        covEvaluator.startCollectingDeterministicCoverage()
    }

    public func stopCollectingFullCoverage() -> CoverageBitmap? {
        return covEvaluator.stopCollectingDeterministicCoverage()
    }

    public func add(_ program: Program, _ aspects: ProgramAspects) {
        addInternal(program, allDeterministicEdges: covEvaluator.getAllEdges())
    }

    @discardableResult
    public func add(
        _ program: Program,
        deterministicCoverage: CoverageBitmap, minimizedCoverage: CoverageBitmap? = nil
    ) -> Bool {
        let allDeterministicEdges = covEvaluator.getAllDeterministicEdges(
            in: deterministicCoverage, intersectedWith: minimizedCoverage)
        return addInternal(program, allDeterministicEdges: allDeterministicEdges)
    }

    /// `allDeterministicEdges` are all edges the program hit in every execution of the
    /// determinism check and in the last minimization run.
    /// Returns whether the program was added. It is not if `maxSeeds` evicts it right away.
    @discardableResult
    public func addInternal(
        _ program: Program,
        allDeterministicEdges: [UInt32] = []
    ) -> Bool {
        guard program.size > 0 else { return false }
        let (seed, evicted) = state.add(
            program, deterministicEdges: allDeterministicEdges,
            prepare: { self.prepareProgramForInclusion($0, index: $1) })
        return !evicted.contains { $0 === seed }
    }

    func recordCrashEdges(_ edges: [UInt32]) {
        guard !edges.isEmpty else { return }
        state.recordEdgesSeen(edges)
    }

    func seedEnergy(at index: Int) -> Double {
        return state.computeEnergy(for: state.allSeeds[index])
    }

    func seedRarity(at index: Int) -> Double {
        return state.computeRarity(for: state.allSeeds[index].rareEdges)
    }

    func seedAge(at index: Int) -> Double {
        return state.allSeeds[index].age
    }

    func edgeCount(for edge: UInt32) -> Int {
        return state.edgeCount(for: edge)
    }

    /// Probability with which the next pick is taken from the Wasm seeds.
    var wasmPickProbability: Double {
        return state.wasmPickProbability
    }

    /// For tests: describes the first difference between the incremental state and a full
    /// recomputation, or returns nil.
    func checkConsistency() -> String? {
        return state.checkConsistency()
    }

    public func randomElementForSplicing() -> Program {
        return state.pickForSplicing().program
    }

    public func randomElementForMutating() -> Program {
        let program = state.pickForMutating().program
        ExecutionPurposeStatistics.instance(for: fuzzer)?.recordMutationPick(
            of: program, by: fuzzer.id)
        return program
    }

    public func allPrograms() -> [Program] {
        return state.allSeeds.map { $0.program }
    }

    private struct SerializedState: Codable {
        let programs: Data
        let seedEdges: [[UInt32]]
        let seedAges: [Double]
        let edgeSeenCount: [UInt8]
    }

    public func exportState() throws -> Data {
        let seeds = state.allSeeds
        let programs = seeds.map { $0.program }
        let serialized = SerializedState(
            programs: try encodeProtobufCorpus(programs),
            seedEdges: seeds.map { $0.rareEdges },
            seedAges: seeds.map { $0.age },
            edgeSeenCount: state.edgeSeenCount
        )
        let res = try PropertyListEncoder().encode(serialized)
        logger.info("Successfully serialized \(programs.count) programs")
        return res
    }

    public func importState(_ buffer: Data) throws {
        let serialized = try PropertyListDecoder().decode(SerializedState.self, from: buffer)
        let newPrograms = try decodeProtobufCorpus(serialized.programs)
        guard newPrograms.count == serialized.seedEdges.count,
            newPrograms.count == serialized.seedAges.count,
            serialized.seedAges.allSatisfy({ $0.isFinite && $0 >= 0 })
        else {
            throw FuzzilliError.corpusImportError("Mismatched program and rarity metadata counts")
        }
        if let maxSeeds = state.maxSeeds, newPrograms.count > maxSeeds {
            throw FuzzilliError.corpusImportError(
                "\(newPrograms.count) seeds do not fit in a table of \(maxSeeds) seeds")
        }
        state.load(
            programs: newPrograms, seedEdges: serialized.seedEdges, seedAges: serialized.seedAges,
            edgeSeenCount: serialized.edgeSeenCount,
            prepare: { self.prepareProgramForInclusion($0, index: $1) })
    }

    public var startIndex: Int {
        return 0
    }

    public var endIndex: Int {
        return state.size
    }

    public subscript(index: Int) -> Program {
        return state.seed(at: index).program
    }

    public func index(after i: Int) -> Int {
        return i + 1
    }
}
