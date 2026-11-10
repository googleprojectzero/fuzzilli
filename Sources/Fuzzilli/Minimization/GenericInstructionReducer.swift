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

/// Removes simple instructions from a program if they are not required.
struct GenericInstructionReducer: Reducer {
    func reduce(with helper: MinimizationHelper) {
        guard !helper.code.isEmpty else { return }

        var ddmin = DefUseClosedReducer(helper: helper)
        var currentChunkSize = 1

        var cursor = helper.code.count - 1
        while cursor >= 0 {
            var batch = [Int]()
            var idx = cursor
            while idx >= 0 && batch.count < currentChunkSize {
                let instr = helper.code[idx]
                idx -= 1
                guard instr.isSimple && !instr.isNop else { continue }
                if ddmin.trySelectCandidate(instr.index...instr.index) {
                    batch.append(instr.index)
                }
            }
            guard let lastIdx = batch.last else { break }

            // When a batch splits, callbacks run from back to front on each leaf sub-batch, so
            // the final `currentChunkSize` update reflects the earliest (left-most) sub-batch.
            ddmin.reduceBatch(
                batch,
                rangeOf: { $0...$0 },
                onBatchSuccess: { nopped in
                    let nextSize = nopped.count == 1 ? 4 : nopped.count * 2
                    currentChunkSize = min(DefUseClosedReducer.maxChunkSize, nextSize)
                },
                onSingleFailure: { _, _ in
                    currentChunkSize = 1
                })
            cursor = lastIdx - 1
        }
    }
}
