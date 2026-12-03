// swift-tools-version:6.3
//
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

import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .unsafeFlags(["-warnings-as-errors"])
]

let package = Package(
    name: "Fuzzilli",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "Fuzzilli", targets: ["Fuzzilli"])
    ],
    dependencies: [
        // We use an exact version here as we also use this version to generate the .pb.swift to
        // ensure that they are always regenerated with a consistent version. So this entry locks
        // the version. It can be bumped arbitrarily, however, the generated files should be
        // regenerated, whenever the version is bumped.
        .package(url: "https://github.com/apple/swift-protobuf.git", exact: "1.35.0"),
        .package(
            url: "https://github.com/apple/swift-collections.git",
            .upToNextMinor(from: "1.2.0")
        ),
        .package(
            url: "https://github.com/apple/swift-algorithms.git",
            .upToNextMinor(from: "1.2.1")
        ),
    ],
    targets: [
        .target(
            name: "libsocket",
            dependencies: []),

        .target(
            name: "libreprl",
            dependencies: []),

        .target(
            name: "libcoverage",
            dependencies: [],
            cSettings: [.unsafeFlags(["-O3"])],  // Using '-c release' when building uses '-O2', so '-O3' provides a performance gain
            linkerSettings: [.linkedLibrary("rt", .when(platforms: [.linux]))]),

        .target(
            name: "Fuzzilli",
            dependencies: [
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
                .product(name: "Collections", package: "swift-collections"),
                .product(name: "Algorithms", package: "swift-algorithms"),
                "libsocket",
                "libreprl",
                "libcoverage",
            ],
            exclude: [
                "Protobuf/operations.proto",
                "Protobuf/program.proto",
                "Protobuf/sync.proto",
                "Protobuf/README.md",
                "Protobuf/gen_programproto.py",
            ],
            resources: [
                // The ast.proto file is required by the node.js parser
                .copy("Protobuf/ast.proto"),
                .copy("Compiler/Parser"),
            ],
            swiftSettings: swiftSettings),

        .executableTarget(
            name: "REPRLRun",
            dependencies: ["libreprl"],
            swiftSettings: swiftSettings),

        .executableTarget(
            name: "FuzzilliCli",
            dependencies: ["Fuzzilli"],
            swiftSettings: swiftSettings),

        .executableTarget(
            name: "FuzzILTool",
            dependencies: ["Fuzzilli"],
            swiftSettings: swiftSettings),

        // Tool that runs d8 in Dumpling mode. First time it runs with Maglev
        // and Turbofan. Second time without. In both runs frames are dumped
        // in certain points to the files. The dumps are later compared for
        // equality. If they are not equal, it means that there's likely a bug
        // in V8.
        .executableTarget(
            name: "RelateTool",
            dependencies: ["Fuzzilli"],
            swiftSettings: swiftSettings),

        .executableTarget(
            name: "FuzzilliDetectMissingBuiltins",
            dependencies: ["Fuzzilli"],
            swiftSettings: swiftSettings),

        .testTarget(
            name: "FuzzilliTests",
            dependencies: ["Fuzzilli", .product(name: "Algorithms", package: "swift-algorithms")],
            resources: [.copy("CompilerTests")],
            swiftSettings: swiftSettings),
    ],
    swiftLanguageModes: [.v5]
)
