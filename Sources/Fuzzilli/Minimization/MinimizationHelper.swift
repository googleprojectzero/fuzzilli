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

/// The MinimizationHelper provides functions for testing whether a code change alters the programs interesting behaviour. It also provides access to the fuzzer instance for executing programs or other tasks.
class MinimizationHelper {
    var totalReductions = 0
    var failedReductions = 0
    var didReduce = false
    /// Whether the last candidate timed out.
    private(set) var lastCandidateTimedOut = false

    /// Fuzzer instance to schedule execution of programs on.
    let fuzzer: Fuzzer

    let logger = Logger(withLabel: "MinimizationHelper")

    /// The aspects of the program to preserve during minimization.
    private let aspects: ProgramAspects

    /// The code that is being reduced.
    /// All methods essentially modify this code.
    /// The Minimizer then takes this out of helper with `.finalize()`
    private(set) var code: Code

    /// This signals that the code is not expected to be changed anymore.
    private var finalized = false

    /// Whether we are running on the fuzzer queue (synchronous minimization) or not (asynchronous minimization).
    private let runningOnFuzzerQueue: Bool

    /// The slowest known run of the current code in seconds, if any.
    private var parentExecTime: TimeInterval?

    /// How many times we execute the modified code by default to determine whether its (relevant) behaviour has changed due to a modification.
    private static let defaultNumExecutions = 1

    /// If set, the coverage of every committed reduction is copied to `lastCommittedCoverage`, so the final
    /// code does not need to run again.
    private let coverageEvaluator: ProgramCoverageEvaluator?
    /// Coverage of the last committed reduction. Nil if no reduction was committed (yet).
    private(set) var lastCommittedCoverage: CoverageBitmap? = nil

    /// Tracks non-nop instruction index sets whose removal already failed on the current `code`.
    private var failedNopSets = Set<Set<Int>>()

    init(
        for aspects: ProgramAspects, forCode code: Code, of fuzzer: Fuzzer,
        runningOnFuzzerQueue: Bool, parentExecTime: TimeInterval? = nil,
        collectCoverageOf coverageEvaluator: ProgramCoverageEvaluator? = nil
    ) {
        assert(code.filter({ $0.isNop }).count == 0)
        self.aspects = aspects
        self.fuzzer = fuzzer
        self.runningOnFuzzerQueue = runningOnFuzzerQueue
        self.code = code
        self.parentExecTime = parentExecTime
        self.coverageEvaluator = coverageEvaluator
    }

    func performOnFuzzerQueue(_ task: () -> Void) {
        if runningOnFuzzerQueue {
            return task()
        } else {
            return fuzzer.sync(do: task)
        }
    }

    /// Updates the current code without executing the target.
    func setCode(_ newCode: Code) {
        assert(!self.finalized)
        newCode.assertIsStaticallyValid()
        self.code = newCode
        self.failedNopSets.removeAll()
    }

    func removeNops() {
        assert(!self.finalized)
        code.removeNops()
        failedNopSets.removeAll()
    }

    /// Returns the final reduced code.
    /// after this, we don't expect the code to change anymore.
    func finalize() -> Code {
        assert(!self.finalized)
        self.finalized = true
        return self.code
    }

    /// Test a reduction and returns true if the reduction was Ok, false otherwise.
    @discardableResult
    func testAndCommit(
        _ newCode: Code, expectCodeToBeValid: Bool = true,
        numExecutions: Int = defaultNumExecutions
    ) -> Bool {
        assert(!self.finalized)
        assert(numExecutions > 0)
        lastCandidateTimedOut = false
        #if DEBUG
            if expectCodeToBeValid {
                newCode.assertIsStaticallyValid()
            }
        #endif

        // Reducers are allowed to nop instructions without verifying whether their outputs are used.
        // They are also allowed to remove blocks without verifying whether their opened contexts are required.
        // Therefore, we need to check if the code is valid here before executing it. This approach is much
        // simpler than forcing reducers to always generate valid code.
        // However, we expect the variables to be numbered continuously. If a reducer reorders variables,
        // it needs to renumber the variables afterwards as the code will otherwise always be rejected.
        totalReductions += 1
        assert(newCode.variablesAreNumberedContinuously())
        guard newCode.isStaticallyValid(), newCode.isWithinLimits else {
            failedReductions += 1
            return false
        }

        var timeoutMs = fuzzer.config.timeout * 2
        // Cut candidates that run over twice as long as their parent, plus 50 ms for noise.
        // Not when fuzzing differentially, since the reference engine's run time isn't known.
        // Not with --fixedMinimizationTimeout, for targets whose run times vary too much for this.
        if aspects.outcome == .succeeded, !fuzzer.isDifferentialFuzzing,
            !fuzzer.config.fixedMinimizationTimeout, let parentExecTime
        {
            timeoutMs = min(timeoutMs, UInt32(2 * parentExecTime * 1000) + 50)
        }

        // Run the modified program and see if the reduction altered its behaviour
        var stillHasAspects = false
        var slowestRun: TimeInterval = 0
        performOnFuzzerQueue {
            for _ in 0..<numExecutions {
                let execution = fuzzer.execute(
                    Program(with: newCode), withTimeout: timeoutMs, purpose: .minimization)
                slowestRun = max(slowestRun, execution.execTime)
                lastCandidateTimedOut = execution.outcome == .timedOut
                stillHasAspects = fuzzer.evaluator.hasAspects(execution, aspects)
                guard stillHasAspects else { break }
            }
            // Copy coverage on the fuzzer queue before another execution overwrites it.
            // `context.shmem->edges` still holds the coverage of the last execution above until the
            // next `PreExecute` clears it, and `makeCoverageBitmap()` only allocates a buffer.
            if stillHasAspects, let evaluator = coverageEvaluator {
                if lastCommittedCoverage == nil {
                    lastCommittedCoverage = evaluator.makeCoverageBitmap()
                }
                evaluator.copyCurrentCoverage(into: lastCommittedCoverage!)
            }
        }

        if stillHasAspects {
            // Commit this new code to this instance.
            // This will later be the minimized sample.
            self.code = newCode
            parentExecTime = slowestRun
            didReduce = true
            failedNopSets.removeAll()
            return true
        } else {
            failedReductions += 1
            return false
        }
    }

    /// Replace the instruction at the given index with the provided replacement if it does not negatively influence the programs previous behaviour.
    /// The replacement instruction must produce the same output variables as the original instruction.
    @discardableResult
    func tryReplacing(
        instructionAt index: Int, with newInstr: Instruction, expectCodeToBeValid: Bool = true,
        numExecutions: Int = defaultNumExecutions
    ) -> Bool {
        var newCode = self.code
        assert(newCode[index].allOutputs == newInstr.allOutputs)
        newCode[index] = newInstr

        return testAndCommit(
            newCode, expectCodeToBeValid: expectCodeToBeValid, numExecutions: numExecutions)
    }

    @discardableResult
    func tryInserting(
        _ newInstr: Instruction, at index: Int, expectCodeToBeValid: Bool = true,
        numExecutions: Int = defaultNumExecutions
    ) -> Bool {
        // For simplicity, just build a copy of the input code here. This logic is not particularly performance sensitive.
        var newCode = Code(isBundle: code.isBundle)
        for instr in code {
            if instr.index == index {
                newCode.append(newInstr)
            }
            newCode.append(instr)
        }

        return testAndCommit(
            newCode, expectCodeToBeValid: expectCodeToBeValid, numExecutions: numExecutions)
    }

    /// Attempt multiple replacements at once.
    @discardableResult
    func tryReplacements(
        _ replacements: [(Int, Instruction)], renumberVariables: Bool = false,
        expectCodeToBeValid: Bool = true, numExecutions: Int = defaultNumExecutions
    ) -> Bool {
        assert(
            Set(replacements.map { $0.0 }).count == replacements.count,
            "duplicate replacement indices")
        var newCode = self.code

        for (index, newInstr) in replacements {
            newCode[index] = newInstr
        }

        if renumberVariables {
            newCode.renumberVariables()
        }
        assert(newCode.variablesAreNumberedContinuously())

        return testAndCommit(
            newCode, expectCodeToBeValid: expectCodeToBeValid, numExecutions: numExecutions)
    }

    @discardableResult
    func tryReplacing(
        range: ClosedRange<Int>, with newCode: [Instruction], renumberVariables: Bool = false,
        expectCodeToBeValid: Bool = true, numExecutions: Int = defaultNumExecutions
    ) -> Bool {
        assert(range.count >= newCode.count)

        var replacements = [(Int, Instruction)]()
        for indexOfInstructionToReplace in range {
            let indexOfReplacementInstruction = indexOfInstructionToReplace - range.lowerBound
            let replacement: Instruction
            if newCode.indices.contains(indexOfReplacementInstruction) {
                replacement = newCode[indexOfReplacementInstruction]
            } else {
                // Pad with Nops if necessary
                replacement = Instruction(Nop())
            }
            replacements.append((indexOfInstructionToReplace, replacement))
        }

        return tryReplacements(
            replacements, renumberVariables: renumberVariables,
            expectCodeToBeValid: expectCodeToBeValid, numExecutions: numExecutions)
    }

    /// Records that nopping `indices` together has already failed on the current `code`.
    func markNopFailed(_ indices: [Int]) {
        let nonNopIndices = Set(indices.filter { !code[$0].isNop })
        if !nonNopIndices.isEmpty {
            failedNopSets.insert(nonNopIndices)
        }
    }

    /// Returns true if any output defined by `indices` is used by a non-nop instruction outside `indices`.
    private func hasExternalOutputUses(of indices: Set<Int>) -> Bool {
        var definedVars = VariableSet()
        for idx in indices {
            definedVars.formUnion(code[idx].allOutputs)
        }
        guard !definedVars.isEmpty, let minIdx = indices.min() else { return false }
        return ((minIdx + 1)..<code.count).contains { j in
            !code[j].isNop && !indices.contains(j) && !definedVars.isDisjoint(with: code[j].inputs)
        }
    }

    /// Attempt the removal of multiple instructions at once.
    /// Returns false if nothing was changed, including when all candidates are already nops or the set was previously rejected.
    @discardableResult
    func tryNopping(
        _ indices: [Int], expectCodeToBeValid: Bool = false
    ) -> Bool {
        let nonNopIndices = Set(indices.filter { !code[$0].isNop })
        guard !nonNopIndices.isEmpty, failedNopSets.insert(nonNopIndices).inserted else {
            return false
        }
        if !expectCodeToBeValid && hasExternalOutputUses(of: nonNopIndices) {
            return false
        }
        return tryReplacements(
            nonNopIndices.map { ($0, nop(for: code[$0])) },
            expectCodeToBeValid: expectCodeToBeValid)
    }

    /// Create a Nop instruction for replacing the given instruction with.
    func nop(for instr: Instruction) -> Instruction {
        // We must preserve outputs here to keep variable number contiguous.
        return Instruction(
            Nop(numOutputs: instr.numOutputs + instr.numInnerOutputs), inouts: instr.allOutputs)
    }
}

protocol Reducer {
    /// Attempt to reduce the given program in some way and return the result.
    ///
    /// The returned program can have non-contiguous variable names but must otherwise be valid.
    func reduce(with tester: MinimizationHelper)
}
