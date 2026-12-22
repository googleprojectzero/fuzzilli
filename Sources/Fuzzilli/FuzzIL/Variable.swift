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

/// A variable in the FuzzIL language.
///
/// Variables names (numbers) are local to a program. Different programs
/// will have the same variable names referring to different things.
public struct Variable: Hashable, CustomStringConvertible {
    // Programs are capped at `Code.maxNumberOfVariables` (0x10000). We store the number as UInt32
    // (with UInt32.max as the uninitialized sentinel) only so mutators can temporarily overflow
    // that limit while building a program and have the oversized result caught and discarded
    // afterwards instead of trapping mid-construction.
    private let num: UInt32

    public init(number: Int) {
        precondition(Variable.isValidVariableNumber(number), "Invalid variable number: \(number)")
        self.num = UInt32(number)
    }

    public init() {
        self.num = UInt32.max
    }

    public var number: Int {
        precondition(num != UInt32.max, "Accessed uninitialized Variable")
        return Int(num)
    }

    public var description: String {
        return identifier
    }

    public var identifier: String {
        return "v\(number)"
    }

    public static func == (lhs: Variable, rhs: Variable) -> Bool {
        return lhs.number == rhs.number
    }

    public static func isValidVariableNumber(_ number: Int) -> Bool {
        return number >= 0 && number < Int(UInt32.max)
    }
}

extension Variable: Comparable {
    public static func < (lhs: Variable, rhs: Variable) -> Bool {
        return lhs.number < rhs.number
    }
}
