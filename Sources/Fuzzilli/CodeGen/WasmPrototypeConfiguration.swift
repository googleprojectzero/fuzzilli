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

/// Structured representation and binary encoder for the `data` byte stream consumed by the
/// `"wasm:js-prototypes"` `"configureAll"` compile-time builtin.
///
/// Grammar (from the Custom Descriptors proposal):
/// ```
/// data              ::= vec(protoconfig)
/// protoconfig       ::= parentidx:s32
///                       vec(constructorconfig) (size <= 1)
///                       vec(methodconfig)
/// constructorconfig ::= constructorname:name
///                       vec(methodconfig)
/// methodconfig      ::= 0x00 name   ;; method
///                     | 0x01 name   ;; getter
///                     | 0x02 name   ;; setter
/// ```
public struct WasmPrototypeConfiguration {
    public enum MethodKind: UInt8, CaseIterable {
        case method = 0x00
        case getter = 0x01
        case setter = 0x02
    }

    public struct MethodConfig {
        public let kind: MethodKind
        public let name: String

        public init(kind: MethodKind, name: String) {
            self.kind = kind
            self.name = name
        }
    }

    public struct ConstructorConfig {
        public let name: String
        public let staticMethods: [MethodConfig]

        public init(name: String, staticMethods: [MethodConfig] = []) {
            self.name = name
            self.staticMethods = staticMethods
        }
    }

    public struct ProtoConfig {
        public let constructor: ConstructorConfig?
        public let methods: [MethodConfig]
        public let parentIndex: Int32

        public init(
            constructor: ConstructorConfig? = nil,
            methods: [MethodConfig] = [],
            parentIndex: Int32 = -1
        ) {
            self.constructor = constructor
            self.methods = methods
            self.parentIndex = parentIndex
        }

        public var functionCount: Int {
            var count = methods.count
            if let ctor = constructor {
                // 1 for the constructor itself + its static methods.
                count += 1 + ctor.staticMethods.count
            }
            return count
        }
    }

    public let prototypes: [ProtoConfig]

    public init(prototypes: [ProtoConfig]) {
        self.prototypes = prototypes
    }

    public var totalFunctionCount: Int {
        prototypes.reduce(0) { $0 + $1.functionCount }
    }

    public func encode() -> [UInt8] {
        var bytes: [UInt8] = []

        func appendName(_ name: String) {
            let utf8 = Array(name.utf8)
            bytes.append(contentsOf: Leb128.unsignedEncode(utf8.count))
            bytes.append(contentsOf: utf8)
        }

        func appendMethods(_ methods: [MethodConfig]) {
            bytes.append(contentsOf: Leb128.unsignedEncode(methods.count))
            for method in methods {
                bytes.append(method.kind.rawValue)
                appendName(method.name)
            }
        }

        bytes.append(contentsOf: Leb128.unsignedEncode(prototypes.count))
        for proto in prototypes {
            bytes.append(contentsOf: Leb128.signedEncode(Int(proto.parentIndex)))
            if let ctor = proto.constructor {
                bytes.append(0x01)
                appendName(ctor.name)
                appendMethods(ctor.staticMethods)
            } else {
                bytes.append(0x00)
            }
            appendMethods(proto.methods)
        }

        return bytes
    }
}
