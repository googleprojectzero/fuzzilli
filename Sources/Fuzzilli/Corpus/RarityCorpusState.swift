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

import Algorithms
import Foundation

/// Scheduling state of the RarityCorpus: seeds, per-edge seen counts and energy heaps.
///
/// Seeds are stored in a dense array (`seeds`) with O(1) swap-remove. With `maxSeeds`, storage is
/// reserved once at startup.
///
/// Energies are kept up to date incrementally in real time:
/// - Each rare edge (seen fewer than `rareEdgeLimit` times) maps to the few seeds that track it, so a
///   count change only updates those seeds. An edge that reaches the limit has weight 0 for good and
///   is removed from the index.
/// - Seeds with positive energy are maintained in indexed max-heaps (and a mirrored indexed
///   min-heap when `maxSeeds` is set), so peeking min/max is O(1) and inserting, updating, or
///   removing any seed is O(log n).
/// - Seeds containing a FuzzIL Wasm module (a `BeginWasmModule` instruction) are kept in their own
///   max-heap: each pick first chooses the Wasm heap with probability
///   `max(wasmShareOfActiveSeeds, minWasmPickProbability)` and then selects by energy within that
///   heap. Wasm programs are inherently much larger in FuzzIL (type groups, signatures, typed
///   constants, ...), so comparing their energy directly with JS programs would systematically
///   starve Wasm due to the size penalty. Within a heap, the size penalty still compares like with
///   like. Programs that only embed a raw Wasm binary (`RawWasmModule`, e.g. from
///   `--wasm-opt-path`) or only use the JS Wasm API count as JS seeds: they are small in FuzzIL, so
///   the size penalty does not affect them.
/// - Seeds whose energy drops to 0.0 move into `zeroEnergySeeds` and are evicted in O(k) (O(1)
///   amortized per seed) at the next pick or when `maxSeeds` needs room.
///
/// Not thread-safe. `RarityCorpus` serializes all accesses.
final class RarityCorpusState {
    final class Seed: Comparable {
        let program: Program
        let rareEdges: [UInt32]
        let id: Int
        /// Whether the program contains a FuzzIL Wasm module (`BeginWasmModule`), see the class comment.
        /// Decides which max-heap the seed is in.
        let isWasm: Bool
        /// 1.0 per mutation round plus `splicingAgeIncrement` per selection as a splicing donor.
        fileprivate(set) var age: Double
        /// Up to date while the seed is in the heap. 0.0 if and only if it is not in the heap.
        fileprivate(set) var energy: Double = 0.0
        /// Cached `1.0 + ln(size)^sizeExponent`, constant for the seed's lifetime.
        fileprivate let sizeWeight: Double
        /// Cached `(age + 1.0)^ageExponent`, updated whenever `age` changes.
        fileprivate var ageWeight: Double
        /// Position in its max-heap (`wasmMaxHeap` or `jsMaxHeap`), or -1 if the seed is not in it.
        fileprivate var maxHeapIndex: Int32 = -1
        /// Position in `minHeap` (only when `maxSeeds != nil`), or -1 if the seed is not in it.
        fileprivate var minHeapIndex: Int32 = -1
        /// Index in `seeds`, or -1 if the seed is not in the corpus.
        fileprivate var corpusIndex: Int32 = -1
        /// Index in `zeroEnergySeeds`, or -1 if the seed is not in it.
        fileprivate var zeroEnergyIndex: Int32 = -1
        /// Deduplication stamp used by `recordRareEdgesSeen`.
        fileprivate var affectedStamp: UInt64 = 0

        fileprivate init(
            program: Program, rareEdges: [UInt32], id: Int, age: Double, sizeWeight: Double,
            ageWeight: Double
        ) {
            self.program = program
            self.rareEdges = rareEdges
            self.id = id
            self.isWasm = program.code.contains { $0.op is BeginWasmModule }
            self.age = age
            self.sizeWeight = sizeWeight
            self.ageWeight = ageWeight
        }

        static func == (lhs: Seed, rhs: Seed) -> Bool {
            return lhs.id == rhs.id
        }

        static func < (lhs: Seed, rhs: Seed) -> Bool {
            if lhs.energy != rhs.energy {
                return lhs.energy < rhs.energy
            }
            if lhs.age != rhs.age {
                return lhs.age > rhs.age
            }
            if lhs.program.size != rhs.program.size {
                return lhs.program.size > rhs.program.size
            }
            return lhs.id < rhs.id
        }
    }

    /// energy = rarity / ((age + 1)^ageExponent * (1 + ln(size)^sizeExponent))
    /// where rarity = sum(1 / edgeSeenCount[e]^rarityExponent) over tracked rare edges.
    let ageExponent: Double
    let sizeExponent: Double
    let rarityExponent: Double
    /// Maximum number of times an edge can be seen across corpus seeds before its rarity weight
    /// drops to 0 (so thousands of common edges do not outweigh a few genuinely rare ones).
    let rareEdgeLimit: UInt8
    let splicingPoolSize: Int
    let splicingAgeIncrement: Double
    let maxTrackedEdgesPerSeed: Int = 128
    /// If set, maximum number of seeds kept in the corpus, with storage reserved at init. When
    /// full, `add` first evicts zero-energy seeds, then the seed with the lowest energy in O(log n)
    /// (or rejects the new seed without mutating corpus state if it has lower energy).
    let maxSeeds: Int?
    /// Minimum probability with which a mutation or splicing pick is taken from the Wasm seeds
    /// (as long as there are active Wasm seeds). If the share of Wasm seeds among active seeds is
    /// larger, that share is used instead.
    let minWasmPickProbability: Double

    /// Precomputed `1.0 / max(1, seen)^rarityExponent` for `seen < rareEdgeLimit`.
    private let rarityWeights: [Double]
    /// Dense storage of all seeds currently in the corpus (including zero-energy seeds until evicted).
    private var seeds: [Seed] = []
    /// Total number of seeds ever added, used to give each seed a unique `id`.
    private var totalEntryCounter = 0
    private(set) var edgeSeenCount: [UInt8] = []
    /// Seeds with positive energy, split by whether they contain a Wasm module, each ordered for
    /// O(1) max peek and O(k) splicing sampling.
    private var jsMaxHeap = IndexedSeedHeap(isMax: true)
    private var wasmMaxHeap = IndexedSeedHeap(isMax: true)
    /// Mirror of both max-heaps ordered for O(1) min peek, allocated only when `maxSeeds != nil`.
    private var minHeap: IndexedSeedHeap?
    /// Seeds in the corpus with 0.0 energy waiting for eviction.
    private var zeroEnergySeeds: [Seed] = []
    /// For every edge seen fewer than `rareEdgeLimit` times: the seeds that track it in `rareEdges`.
    private var trackers: [UInt32: [Seed]] = [:]
    /// Monotonic stamp for O(1) deduplication of affected seeds during `recordRareEdgesSeen`.
    private var affectedStamp: UInt64 = 0

    init(
        ageExponent: Double, sizeExponent: Double, rarityExponent: Double, rareEdgeLimit: Int,
        splicingPoolSize: Int, splicingAgeIncrement: Double, maxSeeds: Int?,
        minWasmPickProbability: Double
    ) {
        if rareEdgeLimit < 1 || rareEdgeLimit >= Int(UInt8.max) {
            fatalError("rareEdgeLimit must be between 1 and \(UInt8.max - 1)")
        }
        if !ageExponent.isFinite || ageExponent < 0.0 {
            fatalError("ageExponent must be a non-negative finite number")
        }
        if !sizeExponent.isFinite || sizeExponent < 0.0 {
            fatalError("sizeExponent must be a non-negative finite number")
        }
        if !rarityExponent.isFinite || rarityExponent < 0.0 {
            fatalError("rarityExponent must be a non-negative finite number")
        }
        if splicingPoolSize < 1 {
            fatalError("splicingPoolSize must be at least 1")
        }
        if !splicingAgeIncrement.isFinite || splicingAgeIncrement < 0.0 {
            fatalError("splicingAgeIncrement must be a non-negative finite number")
        }
        if let maxSeeds, maxSeeds < 1 {
            fatalError("maxSeeds must be at least 1")
        }
        if !(0.0...1.0).contains(minWasmPickProbability) {
            fatalError("minWasmPickProbability must be between 0.0 and 1.0")
        }
        self.ageExponent = ageExponent
        self.sizeExponent = sizeExponent
        self.rarityExponent = rarityExponent
        self.rareEdgeLimit = UInt8(rareEdgeLimit)
        self.splicingPoolSize = splicingPoolSize
        self.splicingAgeIncrement = splicingAgeIncrement
        self.maxSeeds = maxSeeds
        self.minWasmPickProbability = minWasmPickProbability
        self.rarityWeights = (0..<rareEdgeLimit).map { seen in
            1.0 / Foundation.pow(Double(Swift.max(1, seen)), rarityExponent)
        }
        if let maxSeeds {
            seeds.reserveCapacity(maxSeeds)
            jsMaxHeap.reserveCapacity(maxSeeds)
            wasmMaxHeap.reserveCapacity(maxSeeds)
            var minH = IndexedSeedHeap(isMax: false)
            minH.reserveCapacity(maxSeeds)
            self.minHeap = minH
        } else {
            self.minHeap = nil
        }
    }

    /// Number of seeds in the corpus.
    var size: Int {
        return seeds.count
    }

    /// All seeds, in insertion order. O(n log n).
    var allSeeds: [Seed] {
        return seeds.sorted { $0.id < $1.id }
    }

    func seed(at index: Int) -> Seed {
        return seeds[index]
    }

    /// Whether any seed has positive energy.
    private var hasActiveSeeds: Bool {
        return !jsMaxHeap.isEmpty || !wasmMaxHeap.isEmpty
    }

    /// Probability with which the next pick is taken from the Wasm seeds.
    var wasmPickProbability: Double {
        if wasmMaxHeap.isEmpty { return 0.0 }
        if jsMaxHeap.isEmpty { return 1.0 }
        let activeShare = Double(wasmMaxHeap.count) / Double(wasmMaxHeap.count + jsMaxHeap.count)
        return Swift.max(activeShare, minWasmPickProbability)
    }

    /// Whether the next pick is taken from the Wasm seeds. The chosen max-heap is never empty if any
    /// seed has positive energy.
    private func pickWasm() -> Bool {
        let p = wasmPickProbability
        return p >= 1.0 || (p > 0.0 && probability(p))
    }

    /// Adds a program hitting `deterministicEdges` (and optionally `additionalEdges`).
    /// `prepare` is called with the program and its corpus index if the program is accepted.
    /// Returns the new seed and the seeds evicted because the table was full, which is `[seed]` if
    /// the new seed itself was rejected. Zero-energy seeds evicted to make room are not returned.
    @discardableResult
    func add<C1: Collection, C2: Collection>(
        _ program: Program, deterministicEdges: C1,
        additionalEdges: C2 = EmptyCollection<UInt32>(),
        prepare: (Program, Int) -> Void
    ) -> (seed: Seed, evicted: [Seed]) where C1.Element == UInt32, C2.Element == UInt32 {
        let rareEdges = collectUniqueRareEdges(deterministicEdges, additionalEdges)

        // Keep only edges that remain rare (< rareEdgeLimit) after this seed increments their count.
        // Sorting by current count ascending prioritizes unseen edges (count == 0 -> post-add 1)
        // first when capping at `maxTrackedEdgesPerSeed`.
        let trackedEdges = Array(
            rareEdges
                .filter { Int(currentEdgeCount($0)) + 1 < Int(rareEdgeLimit) }
                .sorted { currentEdgeCount($0) < currentEdgeCount($1) }
                .prefix(maxTrackedEdgesPerSeed)
        )

        let sizeWeight = computeSizeWeight(forSize: program.size)
        let id = totalEntryCounter
        let seed = Seed(
            program: program, rareEdges: trackedEdges, id: id, age: 0.0, sizeWeight: sizeWeight,
            ageWeight: 1.0)

        if let maxSeeds, size >= maxSeeds {
            var provisionalRarity = 0.0
            for edge in trackedEdges {
                provisionalRarity += rarityWeights[Int(currentEdgeCount(edge)) + 1]
            }
            seed.energy = provisionalRarity / sizeWeight

            if !zeroEnergySeeds.isEmpty {
                if hasActiveSeeds || seed.energy > 0.0 {
                    removeAllZeroEnergySeeds()
                } else {
                    // Corpus consists solely of zero-energy seeds and the new seed also has 0.0
                    // energy: evict a single dead seed rather than collapsing the corpus to 1 seed.
                    remove(zeroEnergySeeds.last!)
                }
            }

            if size >= maxSeeds {
                // Table is full of positive-energy seeds. Compare against the lowest-energy seed in
                // O(1) before committing any edge count mutations.
                // Note: eviction compares energies across the Wasm and JS classes, so the minimum Wasm
                // share only applies to picks, not to which seeds are kept when the table is full.
                guard let victim = minHeap!.top, victim < seed else {
                    seed.energy = 0.0
                    return (seed, [seed])
                }
                recordRareEdgesSeen(rareEdges)
                if !zeroEnergySeeds.isEmpty {
                    removeAllZeroEnergySeeds()
                }
                var evicted: [Seed] = []
                if size >= maxSeeds {
                    // Re-read minHeap.top because `recordRareEdgesSeen` may have lowered another
                    // seed below `victim` (or dropped `victim` to 0.0 energy).
                    guard let actualVictim = minHeap!.top else {
                        seed.energy = 0.0
                        return (seed, [seed])
                    }
                    remove(actualVictim)
                    evicted = [actualVictim]
                }
                totalEntryCounter += 1
                prepare(program, id)
                insert(seed)
                return (seed, evicted)
            }
        }

        recordRareEdgesSeen(rareEdges)
        totalEntryCounter += 1
        prepare(program, id)
        insert(seed)
        return (seed, [])
    }

    /// Increments the seen count of the given edges (up to `rareEdgeLimit`) and updates the energy
    /// of the seeds tracking them.
    func recordEdgesSeen<C: Collection>(_ edges: C) where C.Element == UInt32 {
        let rareEdges = collectUniqueRareEdges(edges, EmptyCollection<UInt32>())
        recordRareEdgesSeen(rareEdges)
    }

    /// Returns the seed with the highest energy (or a random one if no seed has positive energy)
    /// and ages it by one mutation round.
    func pickForMutating() -> Seed {
        assert(!seeds.isEmpty)
        evictZeroEnergySeeds()
        guard let seed = pickWasm() ? wasmMaxHeap.top : jsMaxHeap.top else {
            let seed = seeds.randomElement()!
            incrementAge(of: seed, by: 1.0)
            return seed
        }
        incrementAge(of: seed, by: 1.0)
        refreshEnergy(of: seed)
        return seed
    }

    /// Tournament selection: samples `splicingPoolSize` positive-energy seeds without replacement
    /// and returns the one with the highest energy, ageing it by `splicingAgeIncrement`.
    func pickForSplicing() -> Seed {
        assert(!seeds.isEmpty)
        evictZeroEnergySeeds()
        // Computed in a closure so that the pool array is released before the heap is modified.
        let donor: Seed = {
            let pool =
                hasActiveSeeds ? (pickWasm() ? wasmMaxHeap.elements : jsMaxHeap.elements) : seeds
            return pool.randomSample(count: splicingPoolSize).max()!
        }()
        // Splicing and mutation share `age` as a unified usage counter so seeds heavily used
        // as splicing donors also decay in energy.
        incrementAge(of: donor, by: splicingAgeIncrement)
        refreshEnergy(of: donor)
        return donor
    }

    /// Removes a seed from the corpus.
    func remove(_ seed: Seed) {
        assert(seed.corpusIndex >= 0 && seeds[Int(seed.corpusIndex)] === seed)
        if seed.maxHeapIndex >= 0 {
            removeFromHeaps(seed)
        } else {
            removeFromZeroEnergy(seed)
        }
        seed.energy = 0.0
        removeFromTrackers(seed)
        removeFromSeeds(seed)
    }

    /// Replaces the whole state. There must be at most `maxSeeds` programs.
    func load(
        programs: [Program], seedEdges: [[UInt32]], seedAges: [Double], edgeSeenCount: [UInt8],
        prepare: (Program, Int) -> Void
    ) {
        assert(programs.count == seedEdges.count && programs.count == seedAges.count)
        assert(maxSeeds == nil || programs.count <= maxSeeds!)
        for seed in seeds {
            seed.corpusIndex = -1
            seed.zeroEnergyIndex = -1
        }
        jsMaxHeap.removeAll()
        wasmMaxHeap.removeAll()
        minHeap?.removeAll()
        zeroEnergySeeds.removeAll(keepingCapacity: true)
        trackers.removeAll()
        seeds.removeAll(keepingCapacity: true)
        seeds.reserveCapacity(programs.count)

        self.edgeSeenCount = edgeSeenCount
        if let maxEdge = seedEdges.joined().max() {
            growEdgeSeenCount(toInclude: maxEdge, slack: 1)
        }
        for i in 0..<programs.count {
            prepare(programs[i], i)
            let sizeWeight = computeSizeWeight(forSize: programs[i].size)
            let ageWeight = computeAgeWeight(forAge: seedAges[i])
            insert(
                Seed(
                    program: programs[i], rareEdges: seedEdges[i], id: i, age: seedAges[i],
                    sizeWeight: sizeWeight, ageWeight: ageWeight))
        }
        totalEntryCounter = programs.count
    }

    func computeRarity(for edges: [UInt32]) -> Double {
        var sum = 0.0
        for edge in edges {
            let seen = Int(edgeSeenCount[Int(edge)])
            if seen < rarityWeights.count {
                sum += rarityWeights[seen]
            }
        }
        return sum
    }

    /// Computes the scheduling energy for a seed based on edge rarity, age, and program size.
    /// - Size corresponds to the number of FuzzIL instructions (`seed.program.size`).
    /// - `sizeWeight = 1.0 + ln(size)^sizeExponent` ensures that single-instruction programs have weight 1.0
    func computeEnergy(for seed: Seed) -> Double {
        let rarity = computeRarity(for: seed.rareEdges)
        guard rarity > 0.0 else { return 0.0 }
        return rarity / (seed.ageWeight * seed.sizeWeight)
    }

    func edgeCount(for edge: UInt32) -> Int {
        return Int(currentEdgeCount(edge))
    }

    /// Checks that the incrementally maintained state equals a full recomputation.
    /// Returns a description of the first inconsistency, or nil. For tests.
    func checkConsistency() -> String? {
        var inHeap = 0
        var inZeroEnergy = 0
        var expectedTrackers = [UInt32: Set<Int>]()
        for (i, seed) in seeds.enumerated() {
            if Int(seed.corpusIndex) != i {
                return
                    "seed \(seed.id) is at corpus index \(i) but has corpusIndex \(seed.corpusIndex)"
            }
            let expectedSizeWeight = computeSizeWeight(forSize: seed.program.size)
            if seed.sizeWeight != expectedSizeWeight {
                return
                    "seed \(seed.id): cached sizeWeight \(seed.sizeWeight) != \(expectedSizeWeight)"
            }
            let expectedAgeWeight = computeAgeWeight(forAge: seed.age)
            if seed.ageWeight != expectedAgeWeight {
                return "seed \(seed.id): cached ageWeight \(seed.ageWeight) != \(expectedAgeWeight)"
            }
            var rawRarity = 0.0
            for edge in seed.rareEdges {
                let seen = edgeSeenCount[Int(edge)]
                if seen < rareEdgeLimit {
                    rawRarity += 1.0 / Foundation.pow(Double(Swift.max(1, seen)), rarityExponent)
                }
            }
            let energy = rawRarity / (expectedAgeWeight * expectedSizeWeight)
            if seed.maxHeapIndex >= 0 {
                inHeap += 1
                let maxIdx = Int(seed.maxHeapIndex)
                let classHeap = seed.isWasm ? wasmMaxHeap : jsMaxHeap
                if maxIdx >= classHeap.count || classHeap.elements[maxIdx] !== seed {
                    return "seed \(seed.id) has a wrong maxHeapIndex"
                }
                if let minHeap {
                    let minIdx = Int(seed.minHeapIndex)
                    if minIdx < 0 || minIdx >= minHeap.count || minHeap.elements[minIdx] !== seed {
                        return "seed \(seed.id) has a wrong minHeapIndex"
                    }
                }
                if seed.zeroEnergyIndex != -1 {
                    return
                        "seed \(seed.id) is in the heap but has zeroEnergyIndex \(seed.zeroEnergyIndex)"
                }
                if energy != seed.energy {
                    return "seed \(seed.id): cached energy \(seed.energy) != recomputed \(energy)"
                }
                if energy <= 0.0 {
                    return "seed \(seed.id) has energy 0.0 but is in the heap"
                }
            } else {
                inZeroEnergy += 1
                if seed.minHeapIndex != -1 {
                    return
                        "seed \(seed.id) is not in a max-heap but has minHeapIndex \(seed.minHeapIndex)"
                }
                let zeroIdx = Int(seed.zeroEnergyIndex)
                if zeroIdx < 0 || zeroIdx >= zeroEnergySeeds.count
                    || zeroEnergySeeds[zeroIdx] !== seed
                {
                    return "seed \(seed.id) has a wrong zeroEnergyIndex"
                }
                if energy > 0.0 {
                    return "seed \(seed.id) has energy \(energy) but is not in the heap"
                }
                if seed.energy != 0.0 {
                    return "seed \(seed.id) is not in the heap but has cached energy \(seed.energy)"
                }
            }
            for edge in seed.rareEdges where edgeSeenCount[Int(edge)] < rareEdgeLimit {
                expectedTrackers[edge, default: []].insert(seed.id)
            }
        }
        if let maxSeeds, seeds.count > maxSeeds {
            return "\(seeds.count) seeds, more than maxSeeds (\(maxSeeds))"
        }
        let maxHeapCount = jsMaxHeap.count + wasmMaxHeap.count
        if inHeap != maxHeapCount {
            return "\(maxHeapCount) seeds in the max-heaps, \(inHeap) seeds marked as in a max-heap"
        }
        if jsMaxHeap.elements.contains(where: { $0.isWasm })
            || wasmMaxHeap.elements.contains(where: { !$0.isWasm })
        {
            return "a seed is in the max-heap of the wrong class"
        }
        if let minHeap, inHeap != minHeap.count {
            return "\(minHeap.count) seeds in minHeap, \(inHeap) seeds marked as in minHeap"
        }
        if inZeroEnergy != zeroEnergySeeds.count {
            return
                "zeroEnergySeeds has \(zeroEnergySeeds.count) seeds, expected \(inZeroEnergy)"
        }
        if let error = jsMaxHeap.checkHeapProperty() {
            return "jsMaxHeap: \(error)"
        }
        if let error = wasmMaxHeap.checkHeapProperty() {
            return "wasmMaxHeap: \(error)"
        }
        if let error = minHeap?.checkHeapProperty() {
            return "minHeap: \(error)"
        }
        let actualTrackers = trackers.mapValues { Set($0.map { $0.id }) }
        if actualTrackers != expectedTrackers {
            return "rare edge index does not match the seeds' rare edges"
        }
        return nil
    }

    @inline(__always)
    private func currentEdgeCount(_ edge: UInt32) -> UInt8 {
        let idx = Int(edge)
        return idx < edgeSeenCount.count ? edgeSeenCount[idx] : 0
    }

    private func computeSizeWeight(forSize size: Int) -> Double {
        let lnSize = Foundation.log(Double(Swift.max(1, size)))
        return 1.0 + Foundation.pow(lnSize, sizeExponent)
    }

    private func computeAgeWeight(forAge age: Double) -> Double {
        return Foundation.pow(age + 1.0, ageExponent)
    }

    private func incrementAge(of seed: Seed, by delta: Double) {
        seed.age += delta
        seed.ageWeight = computeAgeWeight(forAge: seed.age)
    }

    /// Scans `edges1` and `edges2` against `edgeSeenCount`, returning only the unique edges whose
    /// current count is still `< rareEdgeLimit`. Avoids hashing thousands of already-saturated edges.
    private func collectUniqueRareEdges<C1: Collection, C2: Collection>(
        _ edges1: C1, _ edges2: C2
    ) -> [UInt32] where C1.Element == UInt32, C2.Element == UInt32 {
        var result: [UInt32] = []
        var seen = Set<UInt32>()
        let limit = rareEdgeLimit
        edgeSeenCount.withUnsafeBufferPointer { counts in
            let countLen = counts.count
            for edge in edges1 {
                let idx = Int(edge)
                if idx < countLen && counts[idx] >= limit { continue }
                if seen.insert(edge).inserted {
                    result.append(edge)
                }
            }
            for edge in edges2 {
                let idx = Int(edge)
                if idx < countLen && counts[idx] >= limit { continue }
                if seen.insert(edge).inserted {
                    result.append(edge)
                }
            }
        }
        return result
    }

    private func recordRareEdgesSeen(_ rareEdges: [UInt32]) {
        guard let maxEdge = rareEdges.max() else { return }
        growEdgeSeenCount(toInclude: maxEdge, slack: 1024)

        affectedStamp &+= 1
        let stamp = affectedStamp
        var affected: [Seed] = []
        for edge in rareEdges {
            let idx = Int(edge)
            assert(edgeSeenCount[idx] < rareEdgeLimit)
            edgeSeenCount[idx] += 1
            guard let tracking = trackers[edge] else { continue }
            for seed in tracking where seed.affectedStamp != stamp {
                seed.affectedStamp = stamp
                affected.append(seed)
            }
            if edgeSeenCount[idx] >= rareEdgeLimit {
                trackers[edge] = nil
            }
        }
        for seed in affected {
            refreshEnergy(of: seed)
        }
    }

    private func growEdgeSeenCount(toInclude edge: UInt32, slack: Int) {
        let idx = Int(edge)
        if idx >= edgeSeenCount.count {
            edgeSeenCount.append(
                contentsOf: repeatElement(UInt8(0), count: idx - edgeSeenCount.count + slack))
        }
    }

    private func insert(_ seed: Seed) {
        seed.corpusIndex = Int32(seeds.count)
        seeds.append(seed)
        for edge in seed.rareEdges where edgeSeenCount[Int(edge)] < rareEdgeLimit {
            trackers[edge, default: []].append(seed)
        }
        seed.energy = computeEnergy(for: seed)
        if seed.energy > 0.0 {
            insertIntoHeaps(seed)
        } else {
            addToZeroEnergy(seed)
        }
    }

    /// Applies `body` to the max-heap of the seed's class (in place, without copying the heap).
    private func withMaxHeap(of seed: Seed, _ body: (inout IndexedSeedHeap) -> Void) {
        if seed.isWasm {
            body(&wasmMaxHeap)
        } else {
            body(&jsMaxHeap)
        }
    }

    private func insertIntoHeaps(_ seed: Seed) {
        withMaxHeap(of: seed) { $0.insert(seed) }
        minHeap?.insert(seed)
    }

    private func updateInHeaps(_ seed: Seed) {
        withMaxHeap(of: seed) { $0.update(seed) }
        minHeap?.update(seed)
    }

    private func removeFromHeaps(_ seed: Seed) {
        withMaxHeap(of: seed) { $0.remove(seed) }
        minHeap?.remove(seed)
    }

    private func addToZeroEnergy(_ seed: Seed) {
        assert(seed.zeroEnergyIndex == -1)
        seed.energy = 0.0
        seed.zeroEnergyIndex = Int32(zeroEnergySeeds.count)
        zeroEnergySeeds.append(seed)
    }

    private func removeFromZeroEnergy(_ seed: Seed) {
        let i = Int(seed.zeroEnergyIndex)
        assert(i >= 0 && zeroEnergySeeds[i] === seed)
        let last = zeroEnergySeeds.removeLast()
        seed.zeroEnergyIndex = -1
        if i < zeroEnergySeeds.count {
            zeroEnergySeeds[i] = last
            last.zeroEnergyIndex = Int32(i)
        }
    }

    private func removeFromSeeds(_ seed: Seed) {
        let i = Int(seed.corpusIndex)
        assert(i >= 0 && seeds[i] === seed)
        let last = seeds.removeLast()
        seed.corpusIndex = -1
        if i < seeds.count {
            seeds[i] = last
            last.corpusIndex = Int32(i)
        }
    }

    private func removeFromTrackers(_ seed: Seed) {
        for edge in seed.rareEdges {
            guard var tracking = trackers[edge] else { continue }
            tracking.removeAll(where: { $0 === seed })
            trackers[edge] = tracking.isEmpty ? nil : tracking
        }
    }

    /// Recomputes the energy of a seed after its age or the count of one of its edges changed.
    /// Energy never increases (edge counts and ages only grow), so a seed with 0.0 energy stays at 0.0.
    private func refreshEnergy(of seed: Seed) {
        guard seed.maxHeapIndex >= 0 else { return }
        seed.energy = computeEnergy(for: seed)
        if seed.energy > 0.0 {
            updateInHeaps(seed)
        } else {
            removeFromHeaps(seed)
            addToZeroEnergy(seed)
        }
    }

    /// A seed with 0.0 energy can never be scheduled again, so it is evicted from RAM. The corpus must
    /// never become empty, so if no seed has positive energy, all seeds are kept.
    private func evictZeroEnergySeeds() {
        guard hasActiveSeeds else { return }
        removeAllZeroEnergySeeds()
    }

    private func removeAllZeroEnergySeeds() {
        while let seed = zeroEnergySeeds.popLast() {
            seed.zeroEnergyIndex = -1
            // Normally all rare edges of a 0.0-energy seed reached the limit and are no longer indexed.
            removeFromTrackers(seed)
            removeFromSeeds(seed)
        }
    }
}

/// Indexed binary heap of seeds ordered by `Seed.<` (max-heap when `isMax` is true, min-heap
/// otherwise). Each seed stores its heap index so updates and arbitrary removals take O(log n).
private struct IndexedSeedHeap {
    typealias Seed = RarityCorpusState.Seed

    let isMax: Bool
    private(set) var elements: [Seed] = []

    init(isMax: Bool) {
        self.isMax = isMax
    }

    var isEmpty: Bool {
        return elements.isEmpty
    }

    var count: Int {
        return elements.count
    }

    var top: Seed? {
        return elements.first
    }

    mutating func reserveCapacity(_ capacity: Int) {
        elements.reserveCapacity(capacity)
    }

    @inline(__always)
    private func precedes(_ a: Seed, _ b: Seed) -> Bool {
        return isMax ? b < a : a < b
    }

    @inline(__always)
    private func index(of seed: Seed) -> Int {
        return Int(isMax ? seed.maxHeapIndex : seed.minHeapIndex)
    }

    @inline(__always)
    private func setIndex(of seed: Seed, to i: Int) {
        if isMax {
            seed.maxHeapIndex = Int32(i)
        } else {
            seed.minHeapIndex = Int32(i)
        }
    }

    mutating func insert(_ seed: Seed) {
        assert(index(of: seed) == -1)
        let i = elements.count
        setIndex(of: seed, to: i)
        elements.append(seed)
        siftUp(i)
    }

    /// Restores the heap order after the key of `seed` changed.
    mutating func update(_ seed: Seed) {
        let i = index(of: seed)
        assert(i >= 0 && elements[i] === seed)
        if i > 0 && precedes(seed, elements[(i - 1) / 2]) {
            siftUp(i)
        } else {
            siftDown(i)
        }
    }

    mutating func remove(_ seed: Seed) {
        let i = index(of: seed)
        assert(i >= 0 && elements[i] === seed)
        let last = elements.removeLast()
        setIndex(of: seed, to: -1)
        if i < elements.count {
            elements[i] = last
            setIndex(of: last, to: i)
            update(last)
        }
    }

    mutating func removeAll() {
        for seed in elements {
            setIndex(of: seed, to: -1)
        }
        elements.removeAll(keepingCapacity: true)
    }

    func checkHeapProperty() -> String? {
        for i in 0..<elements.count {
            if index(of: elements[i]) != i {
                return
                    "heap index of seed \(elements[i].id) is \(index(of: elements[i])), expected \(i)"
            }
            if i > 0 && precedes(elements[i], elements[(i - 1) / 2]) {
                return "heap order violated at index \(i)"
            }
        }
        return nil
    }

    private mutating func siftUp(_ start: Int) {
        var i = start
        let seed = elements[i]
        while i > 0 {
            let parent = (i - 1) / 2
            guard precedes(seed, elements[parent]) else { break }
            elements[i] = elements[parent]
            setIndex(of: elements[i], to: i)
            i = parent
        }
        elements[i] = seed
        setIndex(of: seed, to: i)
    }

    private mutating func siftDown(_ start: Int) {
        var i = start
        let seed = elements[i]
        let n = elements.count
        while true {
            let left = 2 * i + 1
            guard left < n else { break }
            let right = left + 1
            let best = right < n && precedes(elements[right], elements[left]) ? right : left
            guard precedes(elements[best], seed) else { break }
            elements[i] = elements[best]
            setIndex(of: elements[i], to: i)
            i = best
        }
        elements[i] = seed
        setIndex(of: seed, to: i)
    }
}
