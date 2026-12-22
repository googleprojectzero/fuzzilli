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
import Fuzzilli

//
// Process commandline arguments.
//
let args = Arguments.parse(from: CommandLine.arguments)

if args["-h"] != nil || args["--help"] != nil || args.numPositionalArguments != 1 {
    print(
        """
        Usage:
        \(args.programName) [options] --profile=<profile> /path/to/jsshell

        Options:
            --profile=name               : Select one of several preconfigured profiles.
                                           Available profiles: \(profiles.keys).
            --jobs=n                     : Total number of fuzzing jobs. This will start a main instance and n-1 worker instances.
            --parallelImport             : Import the corpus (with --resume or --importCorpus) in parallel using n temporary import
                                           workers before fuzzing starts. The worker instances are started once the import is
                                           complete. Only supported with the basic corpus.
            --workerDelay=n              : The delay in seconds before starting the worker instances. If not specified, a random
                                           delay between 1 and 10 minutes is used for each worker (default: random), otherwise all workers
                                           are started at the same time.
            --engine=name                : The fuzzing engine to use. Available engines: "mutation" (default), "hybrid", "multi".
                                           Only the mutation engine should be regarded stable at this point.
            --corpus=name                : The corpus scheduler to use. Available schedulers: "basic" (default), "markov", "rarity"
            --logLevel=level             : The log level to use. Valid values: "verbose", "info", "warning", "error", "fatal" (default: "info").
            --maxIterations=n            : Run for the specified number of iterations (default: unlimited).
            --maxRuntime=n<s>|<m>|<h>    : Run for the specified amount of time.
                                           E.g. 30s for 30 seconds, 15m for 15 minutes, 1h for 1 hour.
            --timeout=n                  : Timeout in ms after which to interrupt execution of programs (default depends
                                           on the profile). Or provide an interval like --timeout=200,400. The actual
                                           timeout in this interval will be determined by the start-up tests.
            --fixedMinimizationTimeout   : Give minimization candidates a fixed timeout (twice the timeout above) instead
                                           of one derived from the parent's execution time.
            --minMutationsPerSample=n    : Discard samples from the corpus only after they have been mutated at least this many times (default: 25).
            --minCorpusSize=n            : Keep at least this many samples in the corpus regardless of the number of times
                                           they have been mutated (default: 1000).
            --maxCorpusSize=n            : Only allow the corpus to grow to this many samples. Otherwise the oldest samples
                                           will be discarded (default: unlimited).
            --markovDropoutRate=p        : Rate at which low edge samples are not selected, in the Markov Corpus Scheduler,
                                           per round of sample selection. Used to ensure diversity between fuzzer instances
                                           (default: 0.10)
            --rarityAgeExponent=x        : Exponent controlling how fast seed energy decays with age (mutation rounds and splicing uses) in the Rarity Corpus (default: 1.5).
            --raritySizeExponent=x       : Exponent controlling the program size penalty in the Rarity Corpus (default: 2.0).
            --rarityExponent=x           : Exponent controlling how fast an edge's weight decays as more seeds hit it in the Rarity Corpus (default: 3.0).
            --rareEdgeLimit=n            : Maximum number of corpus seeds that can hit an edge before it is no longer considered rare (default: 8).
            --rarity-splicing-pool-size=n : Number of random non-zero-energy seeds sampled when selecting a program for splicing in the Rarity Corpus (default: 3).
            --rarity-splicing-age-increment=x : Age increment added to a seed each time it is selected as a splicing donor in the Rarity Corpus (default: 0.2).
            --rarity-min-wasm-pick-probability=x : Minimum probability with which the Rarity Corpus picks a seed containing a Wasm module for mutation
                                           or splicing (if any exist). If Wasm seeds make up a larger share of the active corpus, that share is
                                           used instead (default: 0.3).
            --rarityMaxSeeds=n           : Size of the Rarity Corpus seed table, allocated at startup. When the table is full, adding a seed first
                                           evicts the seeds with zero energy, then if needed the seed with the lowest energy (default: unlimited).
            --consecutiveMutations=n     : Perform this many consecutive mutations on each sample (default: 5).
            --corpusGenerationIterations=n : Switch from corpus generation to the main fuzzing phase after this many
                                           iterations without finding a new interesting sample (default: 100).
            --storagePath=path           : Path at which to store output files (crashes, corpus, etc.) to.
            --resume                     : If storage path exists, import the programs from the corpus/ subdirectory
            --overwrite                  : If storage path exists, delete all data in it and start a fresh fuzzing session
            --preserveSettings           : Restore settings of the resumed session instead of deciding them anew: whether
                                           Wasm is enabled, whether --swarmTesting was specified, and the JS engine
                                           arguments chosen by --argumentRandomization. --swarmTesting and
                                           --argumentRandomization are then ignored. If the resumed session stored no
                                           settings, they are decided anew. Requires --resume. Must not be combined with
                                           --wasm or --no-wasm. Only supported for standalone instances.
            --staticCorpus               : In this mode, we will just mutate the existing corpus and look for crashes.
                                           No new samples are added to the corpus, regardless of their coverage.
                                           This can be used to find different manifestations of bugs and
                                           also to try and reproduce a flaky crash or turn it into a deterministic one.
            --trackConvergencePatterns   : Track and print convergence patterns of interesting samples during corpus import.
            --exportStatistics           : If enabled, fuzzing statistics will be collected and saved to disk in regular intervals.
                                           Requires --storagePath.
            --statisticsExportInterval=n : Interval in minutes for saving fuzzing statistics to disk (default: 10).
                                           Requires --exportStatistics.
            --execPurposeStats           : Log the number of executions and the execution time per purpose (fuzzing, minimization,
                                           determinism check, import, ...) summed over all instances of this process. With
                                           --corpus=rarity, also log how often a program picked for mutation was picked by another
                                           instance shortly before. Logged every 10 minutes and on shutdown.
            --machine-readable-stats     : Emit single-line JSON objects immediately before each statistics block for
                                           machine parsing.
            --shutdownAfterImport        : Terminate the fuzzer after the initial corpus import is complete.
                                           Requires --resume or --importCorpus.
            --importCorpus=path          : Imports an existing corpus of FuzzIL programs to build the initial corpus for fuzzing.
                                           The provided path must point to a directory, and all .fzil files in that directory will be imported.
            --corpusImportMode=mode      : The corpus import mode. Possible values:
                                                     default : Keep samples that are interesting (e.g. those that increase code coverage) and minimize them (default).
                                                        full : Keep all samples that execute successfully without minimization.
                                                 unminimized : Keep samples that are interesting but do not minimize them.

            --instanceType=type          : Specifies the instance type for distributed fuzzing over a network.
                                           In distributed fuzzing, instances form a tree hierarchy, so the possible values are:
                                                       root: Accept connections from other instances.
                                                       leaf: Connect to a parent instance and synchronize with it.
                                               intermediate: Connect to a parent instance and synchronize with it but also accept incoming connections.
                                                 standalone: Don't participate in distributed fuzzing (default).
                                           Note: it is *highly* recommended to run distributed fuzzing in an isolated network!
            --bindTo=host:port           : When running as a root or intermediate node, bind to this address (default: 127.0.0.1:1337).
            --connectTo=host:port        : When running as a leaf or intermediate node, connect to the parent instance at this address (default: 127.0.0.1:1337).
            --corpusSyncMode=mode        : How the corpus is synchronized during distributed fuzzing. Possible values:
                                                          up: newly discovered corpus samples are only sent to parent nodes but
                                                              not to chjild nodes. This way, the child nodes are forced to generate their
                                                              own corpus, which may lead to more diverse samples overall. However, parent
                                                              instances will still have the full corpus.
                                                        down: newly discovered corpus samples are only sent to child nodes but not to
                                                              parent nodes. This may make sense when importing a corpus in the parent.
                                              full (default): newly discovered corpus samples are sent in both direction. This is the
                                                              default behaviour and will generally cause all instances in the network
                                                              to have very roughly the same corpus.
                                                       none : corpus samples are not shared with any other instances in the network.
                                           Note: thread workers (--jobs=X) always fully synchronize their corpus.
            --diagnostics                : Enable saving of programs that failed or timed-out during execution. Also tracks
                                           executions on the current REPRL instance.
            --swarmTesting               : Enable Swarm Testing mode. The fuzzer will choose random weights for the code generators per process.
            --inspect                    : Enable inspection for generated programs. When enabled, additional .fuzzil.history files are written
                                           to disk for every interesting or crashing program. These describe in detail how the program was generated
                                           through mutations, code generation, and minimization.
            --argumentRandomization      : Enable JS engine argument randomization
            --additionalArguments=args   : Pass additional arguments to the JS engine. If multiple arguments are passed, they should be separated by a comma.
            --tag=tag                    : Optional string tag associated with this instance which will be stored in the settings.json file as well as in crashing samples.
                                           This can for example be used to remember the target revision that is being fuzzed.
            --wasm                       : Enable Wasm CodeGenerators (see WasmCodeGenerators.swift).
            --no-wasm                    : Disable Wasm CodeGenerators.
                                           If neither --wasm nor --no-wasm is specified, the profile decides: profiles
                                           without Wasm support (all non-V8 profiles and v8Dumpling) disable Wasm. The other
                                           V8 profiles enable Wasm, except with --argumentRandomization on a standalone
                                           instance, where Wasm is enabled with a probability of 70%. Instances participating
                                           in distributed fuzzing over a network never decide randomly as all nodes must agree.
            --wasm-features=features     : Enable experimental Wasm features. A comma-separated list. Available: "custom-descriptors".
                                           Has no effect if Wasm is disabled.
            --wasm-opt-path=path         : Path to the wasm-opt binary to enable Binaryen Wasm generation.
            --forDifferentialFuzzing     : Enable additional features for better support of external differential fuzzing.
            --bundle                     : Generate bundles containing multiple JS scripts and modules
            --reprlBundleHistory=n       : Remember the last n scripts that the target process ran, to reproduce crashes that only occur
                                           after earlier scripts (default: 0, which disables it; otherwise at least 2).

        """)
    exit(0)
}

// Helper function that prints out an error message, then exits the process.
func configError(_ msg: String) -> Never {
    print(msg)
    exit(-1)
}

// Initialize the logger such that we can print to the screen.
let logger = Logger(withLabel: "Cli")

let jsShellPath = args[0]

if !FileManager.default.fileExists(atPath: jsShellPath) {
    configError("Invalid JS shell path \"\(jsShellPath)\", file does not exist")
}

var profile: Profile! = nil
var profileName: String! = nil
if let val = args["--profile"], let p = profiles[val] {
    profile = p
    profileName = val
}
if profile == nil || profileName == nil {
    configError(
        "Please provide a valid profile with --profile=profile_name. Available profiles: \(profiles.keys)"
    )
}

let numJobs = args.int(for: "--jobs") ?? 1
let parallelImport = args.has("--parallelImport")
let workerDelay = args.int(for: "--workerDelay")
let logLevelName = args["--logLevel"] ?? "info"
let engineName = args["--engine"] ?? "mutation"
let corpusName = args["--corpus"] ?? "basic"
let maxIterations = args.int(for: "--maxIterations") ?? -1
let maxRuntimeInHours = args.int(for: "--maxRuntimeInHours") ?? -1
if maxRuntimeInHours != -1 {
    print("Warning: --maxRuntimeInHours is deprecated, please use --maxRuntime instead")
}
var maxRuntime = -1.0
if let val = args["--maxRuntime"] {
    if val.hasSuffix("s") {
        maxRuntime = Double(val.dropLast()) ?? -1.0
    } else if val.hasSuffix("m") {
        maxRuntime = (Double(val.dropLast()) ?? -1.0) * Minutes
    } else if val.hasSuffix("h") {
        maxRuntime = (Double(val.dropLast()) ?? -1.0) * Hours
    }
    if maxRuntime <= 0 {
        configError("Invalid value for --maxRuntime: \(val)")
    }
}
let minMutationsPerSample = args.int(for: "--minMutationsPerSample") ?? 25
let minCorpusSize = args.int(for: "--minCorpusSize") ?? 1000
let maxCorpusSize = args.int(for: "--maxCorpusSize") ?? Int.max
// Exponents for the RarityCorpus energy formula:
// energy = rarity / ((age + 1)^ageExponent * (1 + ln(size)^sizeExponent)), where rarity = sum(1 / count^rarityExponent).
let ageExponent = args.double(for: "--rarityAgeExponent") ?? 1.5
let sizeExponent = args.double(for: "--raritySizeExponent") ?? 2.0
let rarityExponent = args.double(for: "--rarityExponent") ?? 3.0
// Maximum number of seeds that can hit an edge before it is no longer considered rare in RarityCorpus.
let rareEdgeLimit = args.int(for: "--rareEdgeLimit") ?? 8
let raritySplicingPoolSize = args.int(for: "--rarity-splicing-pool-size") ?? 3
let raritySplicingAgeIncrement = args.double(for: "--rarity-splicing-age-increment") ?? 0.2
let rarityMaxSeeds = args.int(for: "--rarityMaxSeeds")
let rarityMinWasmPickProbability = args.double(for: "--rarity-min-wasm-pick-probability") ?? 0.3
let markovDropoutRate = args.double(for: "--markovDropoutRate") ?? 0.10
let consecutiveMutations = args.int(for: "--consecutiveMutations") ?? 5
let corpusGenerationIterations = args.int(for: "--corpusGenerationIterations") ?? 100
let storagePath = args["--storagePath"]
var resume = args.has("--resume")
let overwrite = args.has("--overwrite")
let preserveSettings = args.has("--preserveSettings")
let staticCorpus = args.has("--staticCorpus")
let trackConvergencePatterns = args.has("--trackConvergencePatterns")
let fixedMinimizationTimeout = args.has("--fixedMinimizationTimeout")
let exportStatistics = args.has("--exportStatistics")
let statisticsExportInterval = args.uint(for: "--statisticsExportInterval") ?? 10
let execPurposeStatistics = args.has("--execPurposeStats") ? ExecutionPurposeStatistics() : nil
let machineReadableStats = args.has("--machine-readable-stats")
let shutdownAfterImport = args.has("--shutdownAfterImport")
let corpusImportPath = args["--importCorpus"]
let corpusImportModeName = args["--corpusImportMode"] ?? "default"
let instanceType = args["--instanceType"] ?? "standalone"
let corpusSyncMode = args["--corpusSyncMode"] ?? "full"
let diagnostics = args.has("--diagnostics")
let inspect = args.has("--inspect")
let swarmTestingOnCommandline = args.has("--swarmTesting")
let argumentRandomization = args.has("--argumentRandomization")
let additionalArguments = args["--additionalArguments"] ?? ""
let tag = args["--tag"]
// Whether Wasm was explicitly enabled or disabled on the commandline. If not, the profile decides.
let wasmOverride: Bool?
switch (args.has("--wasm"), args.has("--no-wasm")) {
case (true, true):
    configError("Must only specify one of --wasm and --no-wasm")
case (true, false):
    wasmOverride = true
case (false, true):
    wasmOverride = false
case (false, false):
    wasmOverride = nil
}
// The resumable settings of this session are whether Wasm is enabled, whether swarm testing is
// enabled, and the arguments chosen by argument randomization. With --preserveSettings, they are
// those of the resumed session. Each session stores its settings, also without this flag.
//
// All nodes of a network must agree on whether Wasm is enabled, so they neither decide it randomly
// nor restore it.
let isStandalone = instanceType == "standalone"

// What --preserveSettings finds in the storage path of the session to resume.
enum StoredSettingsOfResumedSession {
    // The settings that the session stored.
    case settings(ResumableSettings)
    // There is no session to resume, or it stored no settings.
    case none
    // The settings of the session could not be loaded, with the reason.
    case error(String)
}

// Loads the settings of the session to resume from its storage path.
func loadSettingsOfResumedSession(fromStoragePath path: String) -> StoredSettingsOfResumedSession {
    // Without a corpus, there is no session to resume.
    guard FileManager.default.fileExists(atPath: path + "/corpus") else {
        return .none
    }
    do {
        guard let settings = try ResumableSettings.load(fromStorageDir: path) else {
            return .none
        }
        return .settings(settings)
    } catch {
        return .error("\(error)")
    }
}

// The settings of the resumed session that this session uses instead of deciding them anew.
let restoredSettings: ResumableSettings?
if preserveSettings {
    if !resume {
        configError("--preserveSettings requires --resume")
    }
    if !isStandalone {
        configError("--preserveSettings is only supported for standalone instances")
    }
    // Whether Wasm is enabled is restored, so it can't be specified in addition. Swarm testing
    // and argument randomization can: they are ignored if there are settings to restore, and
    // apply to the settings that are decided anew otherwise.
    if wasmOverride != nil {
        configError("--preserveSettings must not be combined with --wasm or --no-wasm")
    }
    // A session can only be resumed with a storage path, which is checked below.
    switch storagePath.map(loadSettingsOfResumedSession(fromStoragePath:)) ?? .none {
    case .settings(let settings):
        if settings.profile != profileName! {
            configError(
                "--preserveSettings can't restore the settings of the resumed session, which used the \(settings.profile) profile"
            )
        }
        logger.info("Restored the settings of the resumed session")
        restoredSettings = settings
    case .none:
        logger.info("Found no settings of a resumed session to restore, deciding them anew")
        restoredSettings = nil
    case .error(let reason):
        logger.warning(
            "Failed to load the settings of the resumed session, deciding them anew: \(reason)")
        restoredSettings = nil
    }
} else {
    restoredSettings = nil
}
let enableWasm =
    restoredSettings?.isWasmEnabled
    ?? profile.chooseWasmEnabled(
        override: wasmOverride, randomize: argumentRandomization && isStandalone)
// Only whether swarm testing is enabled is restored. Its weights are chosen anew below.
let swarmTesting = restoredSettings?.swarmTesting ?? swarmTestingOnCommandline
let wasmFeaturesRaw = args["--wasm-features"]?.split(separator: ",").map(String.init) ?? []
let validWasmFeatures = ["custom-descriptors"]
if let unknownFeature = wasmFeaturesRaw.first(where: { !validWasmFeatures.contains($0) }) {
    configError(
        "Unknown Wasm feature \"\(unknownFeature)\". Valid features are: \(validWasmFeatures.joined(separator: ", "))"
    )
}
// The Wasm features are ignored if Wasm is disabled. Callers can so pass them also if they leave
// the decision whether Wasm is enabled to the profile.
let enableCustomDescriptors = enableWasm && wasmFeaturesRaw.contains("custom-descriptors")
let wasmOptPath = args["--wasm-opt-path"]
let generateBundle = args.has("--bundle")
let reprlBundleHistory = args.int(for: "--reprlBundleHistory") ?? 0
// A history of only the crashing script can't reproduce a crash that needs earlier scripts.
if reprlBundleHistory < 0 || reprlBundleHistory == 1 {
    configError("--reprlBundleHistory must be 0 or at least 2")
}
let forDifferentialFuzzing = args.has("--forDifferentialFuzzing")

var timeout: Timeout
if let raw_timeout = args.string(for: "--timeout") {
    if raw_timeout.contains(",") {
        let parts = raw_timeout.split(separator: ",")
        guard parts.count == 2 else {
            configError(
                "Timeout intervals must be specified by two boundaries, e.g. --timeout=200,400")
        }
        guard let lower = UInt32(parts[0]) else {
            configError("The lower bound for --timeout must be an integer")
        }
        guard let upper = UInt32(parts[1]) else {
            configError("The upper bound for --timeout must be an integer")
        }
        guard lower <= upper else {
            configError("The --timeout=lower,upper boundaries must adhere to lower <= upper")
        }
        timeout = Timeout.interval(lower, upper)
    } else {
        guard let int_timeout = UInt32(raw_timeout) else {
            configError("The value for --timeout must be an integer or interval")
        }
        timeout = Timeout.value(int_timeout)
    }
} else {
    timeout = profile.timeout
}

guard numJobs >= 1 else {
    configError("Must have at least 1 job")
}

var exitCondition = Fuzzer.ExitCondition.none
var numExitConditions = 0
if maxIterations != -1 { numExitConditions += 1 }
if maxRuntimeInHours != -1 { numExitConditions += 1 }
if maxRuntime != -1.0 { numExitConditions += 1 }

if numExitConditions > 1 {
    configError("Must only specify one of --maxIterations, --maxRuntimeInHours, and --maxRuntime")
}

if maxIterations != -1 {
    exitCondition = .iterationsPerformed(maxIterations)
} else if maxRuntimeInHours != -1 {
    exitCondition = .timeFuzzed(Double(maxRuntimeInHours) * Hours)
} else if maxRuntime != -1.0 {
    exitCondition = .timeFuzzed(maxRuntime)
}

let logLevelByName: [String: LogLevel] = [
    "verbose": .verbose, "info": .info, "warning": .warning, "error": .error, "fatal": .fatal,
]
guard let logLevel = logLevelByName[logLevelName] else {
    configError("Invalid log level \(logLevelName)")
}

let validEngines = ["mutation", "hybrid", "multi"]
guard validEngines.contains(engineName) else {
    configError("--engine must be one of \(validEngines)")
}

let validCorpora = ["basic", "markov", "rarity"]
guard validCorpora.contains(corpusName) else {
    configError("--corpus must be one of \(validCorpora)")
}

if corpusName != "markov" && args.double(for: "--markovDropoutRate") != nil {
    configError("The markovDropoutRate setting is only compatible with the markov corpus")
}

if markovDropoutRate < 0 || markovDropoutRate > 1 {
    print("The markovDropoutRate must be between 0 and 1")
}

if corpusName == "markov"
    && (args.int(for: "--maxCorpusSize") != nil || args.int(for: "--minCorpusSize") != nil
        || args.int(for: "--minMutationsPerSample") != nil)
{
    configError(
        "--maxCorpusSize, --minCorpusSize, --minMutationsPerSample are not compatible with the Markov corpus"
    )
}

// TODO(rherouart): Honour --maxCorpusSize, --minCorpusSize, and --minMutationsPerSample in RarityCorpus like BasicCorpus (it currently only evicts 0.0-energy seeds).
if corpusName == "rarity"
    && (args.int(for: "--maxCorpusSize") != nil || args.int(for: "--minCorpusSize") != nil
        || args.int(for: "--minMutationsPerSample") != nil)
{
    print(
        "Warning: --maxCorpusSize, --minCorpusSize, and --minMutationsPerSample are ignored when using the Rarity corpus"
    )
}

if corpusName != "rarity"
    && (args.double(for: "--rarityAgeExponent") != nil
        || args.double(for: "--raritySizeExponent") != nil
        || args.double(for: "--rarityExponent") != nil
        || args.int(for: "--rareEdgeLimit") != nil)
{
    print(
        "Warning: --rarityAgeExponent, --raritySizeExponent, --rarityExponent, and --rareEdgeLimit are ignored when not using the Rarity corpus"
    )
}

if corpusName != "rarity" && args.has("--rarity-splicing-pool-size") {
    configError("--rarity-splicing-pool-size is only compatible with the rarity corpus")
}
if corpusName != "rarity" && args.has("--rarity-splicing-age-increment") {
    configError("--rarity-splicing-age-increment is only compatible with the rarity corpus")
}
if corpusName != "rarity" && args.has("--rarity-min-wasm-pick-probability") {
    configError("--rarity-min-wasm-pick-probability is only compatible with the rarity corpus")
}
if !(0.0...1.0).contains(rarityMinWasmPickProbability) {
    configError("--rarity-min-wasm-pick-probability must be between 0.0 and 1.0")
}
if corpusName != "rarity" && args.has("--rarityMaxSeeds") {
    configError("--rarityMaxSeeds is only compatible with the rarity corpus")
}
if let rarityMaxSeeds, rarityMaxSeeds < 1 {
    configError("--rarityMaxSeeds must be at least 1")
}
if rareEdgeLimit < 1 || rareEdgeLimit >= Int(UInt8.max) {
    configError("--rareEdgeLimit must be between 1 and \(UInt8.max - 1)")
}
if raritySplicingPoolSize < 1 {
    configError("--rarity-splicing-pool-size must be at least 1")
}
if !raritySplicingAgeIncrement.isFinite || raritySplicingAgeIncrement < 0.0 {
    configError("--rarity-splicing-age-increment must be a non-negative finite number")
}
if !ageExponent.isFinite || ageExponent < 0.0 {
    configError("--rarityAgeExponent must be a non-negative finite number")
}
if !sizeExponent.isFinite || sizeExponent < 0.0 {
    configError("--raritySizeExponent must be a non-negative finite number")
}
if !rarityExponent.isFinite || rarityExponent < 0.0 {
    configError("--rarityExponent must be a non-negative finite number")
}

if (resume || overwrite) && storagePath == nil {
    configError("--resume and --overwrite require --storagePath")
}

if shutdownAfterImport && !resume && corpusImportPath == nil {
    configError("--shutdownAfterImport requires --resume or --importCorpus")
}

if (corpusName == "markov" || corpusName == "rarity") && staticCorpus {
    configError("\(corpusName.capitalized) corpus is not compatible with --staticCorpus")
}

if let path = storagePath {
    let directory = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
    if !directory.isEmpty && !resume && !overwrite {
        configError(
            "Storage path \(path) exists and is not empty. Please specify either --resume or --overwrite or delete the directory manually"
        )
    }
}

if resume && overwrite {
    configError("Must only specify one of --resume and --overwrite")
}

if exportStatistics && storagePath == nil {
    configError("--exportStatistics requires --storagePath")
}

if statisticsExportInterval <= 0 {
    configError("statisticsExportInterval needs to be > 0")
}

if args.has("--statisticsExportInterval") && !exportStatistics {
    configError("statisticsExportInterval requires --exportStatistics")
}

if minCorpusSize < 1 {
    configError("--minCorpusSize must be at least 1")
}

if maxCorpusSize < minCorpusSize {
    configError("--maxCorpusSize must be larger than --minCorpusSize")
}

let corpusImportModeByName: [String: CorpusImportMode] = [
    "default": .interestingOnly(shouldMinimize: true), "full": .full,
    "unminimized": .interestingOnly(shouldMinimize: false),
]
guard let corpusImportMode = corpusImportModeByName[corpusImportModeName] else {
    configError("Invalid corpus import mode \(corpusImportModeName)")
}

if corpusImportPath != nil && corpusImportMode == .full && corpusName == "markov" {
    // The markov corpus probably won't have edges associated with some samples, which will then never be mutated.
    configError("Markov corpus is not compatible with the .full corpus import mode")
}

guard !resume || corpusImportPath == nil else {
    configError("Cannot resume and import an existing corpus at the same time")
}

let validInstanceTypes = ["root", "leaf", "intermediate", "standalone"]
guard validInstanceTypes.contains(instanceType) else {
    configError("--instanceType must be one of \(validInstanceTypes)")
}
var isNetworkParentNode = instanceType == "root" || instanceType == "intermediate"
var isNetworkChildNode = instanceType == "leaf" || instanceType == "intermediate"

if args.has("--bindTo") && !isNetworkParentNode {
    configError("--bindTo is only valid for the \"root\" and \"intermediate\" instanceType")
}
if args.has("--connectTo") && !isNetworkChildNode {
    configError("--connectTo is only valid for the \"leaf\" and \"intermediate\" instanceType")
}

// The parallel import merges the states of the import workers, which is currently only supported
// for the basic corpus, and is scoped to in-process instances.
if parallelImport && corpusName != "basic" {
    configError("--parallelImport currently only supports --corpus=basic")
}
if parallelImport && (isNetworkParentNode || isNetworkChildNode) {
    configError("--parallelImport is not supported for distributed (network) fuzzing")
}

func parseAddress(_ argName: String) -> (String, UInt16) {
    var result: (ip: String, port: UInt16) = ("127.0.0.1", 1337)
    if let address = args[argName] {
        if let parsedAddress = Arguments.parseHostPort(address) {
            result = parsedAddress
        } else {
            configError("Argument \(argName) must be of the form \"host:port\"")
        }
    }
    return result
}

var addressToBindTo: (ip: String, port: UInt16) = parseAddress("--bindTo")
var addressToConnectTo: (ip: String, port: UInt16) = parseAddress("--connectTo")

let corpusSyncModeByName: [String: CorpusSynchronizationMode] = [
    "up": .up, "down": .down, "full": .full, "none": .none,
]
guard let corpusSyncMode = corpusSyncModeByName[corpusSyncMode] else {
    configError("Invalid corpus synchronization mode \(corpusSyncMode)")
}

if staticCorpus && !(resume || isNetworkChildNode || corpusImportPath != nil) {
    configError(
        "Static corpus requires this instance to import a corpus or to participate in distributed fuzzing as a child node"
    )
}

if let path = wasmOptPath {
    guard FileManager.default.isExecutableFile(atPath: path) else {
        configError("Invalid wasm-opt path \"\(path)\", file does not exist or is not executable")
    }
    if storagePath == nil {
        configError("--wasm-opt-path requires --storagePath")
    }
}

// Make it easy to detect typos etc. in command line arguments
if args.unusedOptionals.count > 0 {
    configError("Invalid arguments: \(args.unusedOptionals)")
}

if profile.isDifferential && storagePath == nil {
    configError("Differential fuzzing mode requires storage path")
}

///
/// Chose the code generator weights.
///

// With restored settings, the commandline does not tell whether swarm testing is enabled.
logger.info(
    "Swarm testing is \(swarmTesting ? "enabled" : "disabled") (\(restoredSettings != nil ? "restored from the resumed session" : "as specified on the commandline"))"
)
if swarmTesting {
    logger.info("Choosing the following weights for Swarm Testing mode.")
    logger.info("Weight | CodeGenerator")
}

let disableCodeGenerators = Set(profile.disabledCodeGenerators)
let additionalCodeGenerators = profile.additionalCodeGenerators

var codeGeneratorsToUse =
    enableWasm
    ? CodeGenerators + wasmCodeGenerators(enableCustomDescriptors: enableCustomDescriptors)
    : CodeGenerators
if wasmOptPath != nil {
    codeGeneratorsToUse.append(BinaryenWasmGenerator)
}

let standardCodeGenerators: [(CodeGenerator, Int)] = codeGeneratorsToUse.map {
    guard let weight = codeGeneratorWeights[$0.name] else {
        logger.fatal("Missing weight for CodeGenerator \($0.name) in CodeGeneratorWeights.swift")
    }
    return ($0, weight)
}
var codeGenerators: WeightedList<CodeGenerator> = WeightedList<CodeGenerator>([])

for (generator, var weight) in (additionalCodeGenerators + standardCodeGenerators) {
    if disableCodeGenerators.contains(generator.name) {
        continue
    }

    if swarmTesting {
        weight = Int.random(in: 1...30)
        logger.info(String(format: "%6d | \(generator.name)", weight))
    }

    codeGenerators.append(generator, withWeight: weight)
}

//
// Construct a fuzzer instance.
//

func loadCorpus(from dirPath: String) -> [Program] {
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: dirPath, isDirectory: &isDir) && isDir.boolValue
    else {
        logger.fatal("Cannot import programs from \(dirPath), it is not a directory!")
    }

    var programs = [Program]()
    let fileEnumerator = FileManager.default.enumerator(atPath: dirPath)
    while let filename = fileEnumerator?.nextObject() as? String {
        guard filename.hasSuffix(".fzil") else { continue }
        let path = dirPath + "/" + filename
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let pb = try Fuzzilli_Protobuf_Program(serializedBytes: data)
            let program = try Program.init(from: pb)
            if program.code.isBundle != generateBundle {
                logger.fatal(
                    "Program \(path) has the wrong bundle-ness (expected \(generateBundle), got \(program.code.isBundle))"
                )
            }
            if !program.isEmpty {
                programs.append(program)
            }
        } catch {
            logger.error("Failed to load program \(path): \(error). Skipping")
        }
    }

    return programs
}

// When using multiple jobs, all Fuzzilli instances should use the same arguments for the JS shell, even if
// argument randomization is enabled. This way, their corpora are "compatible" and crashes that require
// (a subset of) the randomly chosen flags can be reproduced on the main instance.
//
// The arguments chosen by argument randomization are part of the settings of the session, so that
// they can be restored on resume.
let processArgsConfig = ProcessArgsConfig(
    isWasmEnabled: enableWasm,
    enableCustomDescriptors: enableCustomDescriptors
)
let randomizedArguments =
    if let restoredSettings {
        restoredSettings.randomizedArguments
    } else if argumentRandomization {
        profile.randomizedProcessArgs(processArgsConfig)
    } else {
        [String]()
    }
let jsShellArguments =
    profile.processArgs(processArgsConfig) + randomizedArguments
    + additionalArguments.split(separator: ",").map(String.init)
let resumableSettings = ResumableSettings(
    profile: profileName!, isWasmEnabled: enableWasm, swarmTesting: swarmTesting,
    randomizedArguments: randomizedArguments)

let wasmDecisionSource =
    if restoredSettings != nil {
        "restored from the resumed session"
    } else if wasmOverride != nil {
        "set on the commandline"
    } else {
        "decided by the \(profileName!) profile"
    }
logger.info("Using the following arguments for the target engine: \(jsShellArguments)")
logger.info("Wasm is \(enableWasm ? "enabled" : "disabled") (\(wasmDecisionSource))")
if !wasmFeaturesRaw.isEmpty && !enableWasm {
    logger.info("Ignoring --wasm-features as Wasm is disabled")
}

func makeFuzzer(with configuration: Configuration) -> Fuzzer {
    let createRunner = {
        (baseArgs: [String], forReferenceRunner: Bool, maxHistorySize: Int) -> REPRL in
        let finalArgs =
            baseArgs
            + configuration.getInstanceSpecificArguments(forReferenceRunner: forReferenceRunner)
            // TODO(mliedtke): The flag should be controllable via the profile.
            + (configuration.generateBundle ? ["--bundle"] : [])
        return REPRL(
            executable: jsShellPath,
            processArguments: finalArgs,
            processEnvironment: profile.processEnv,
            maxExecsBeforeRespawn: profile.maxExecsBeforeRespawn,
            maxHistorySize: maxHistorySize
        )
    }

    // A script runner to execute JavaScript code in an instrumented JS engine.
    let runner = createRunner(jsShellArguments, false, reprlBundleHistory)

    // A script runner used to verify that the samples are indeed differential samples.
    let referenceRunner: REPRL? = {
        guard profile.isDifferential, let refArgs = profile.processArgsReference else {
            return nil
        }
        return createRunner(refArgs, true, 0)
    }()

    /// The mutation fuzzer responsible for mutating programs from the corpus and evaluating the outcome.
    let disabledMutators = Set(profile.disabledMutators)

    var mutators = WeightedList([
        (ExplorationMutator(), 3),
        (CodeGenMutator(), 2),
        (SpliceMutator(), 2),
        (ProbingMutator(), 2),
        (InputMutator(typeAwareness: .loose), 2),
        (InputMutator(typeAwareness: .aware), 1),
        // Can be enabled for experimental use, ConcatMutator is a limited version of CombineMutator
        // (ConcatMutator(),                   1),
        (OperationMutator(), 1),
        (PropertyAccessorMutator(), 1),
        (CombineMutator(), 1),
        // Include this once it does more than just remove unneeded try-catch
        // (FixupMutator()),                   1),
    ])

    if wasmOptPath != nil {
        mutators.append(BinaryenWasmMutator(), withWeight: 1)
    }
    let mutatorsSet = Set(mutators.map { $0.name })
    if !disabledMutators.isSubset(of: mutatorsSet) {
        configError(
            "The following mutators in \(profileName!) profile's disabledMutators do not exist: \(disabledMutators.subtracting(mutatorsSet)). Please check and remove them from your profile configuration."
        )
    }
    if !disabledMutators.isEmpty {
        mutators = mutators.filter({ !disabledMutators.contains($0.name) })
    }
    logger.info("Enabled mutators: \(mutators.map { $0.name })")
    if mutators.isEmpty {
        configError(
            "List of enabled mutators is empty. There needs to be at least one mutator available.")
    }

    // Engines to execute programs.
    let engine: FuzzEngine
    switch engineName {
    case "hybrid":
        engine = HybridEngine(numConsecutiveMutations: consecutiveMutations)
    case "multi":
        let mutationEngine = MutationEngine(numConsecutiveMutations: consecutiveMutations)
        let hybridEngine = HybridEngine(numConsecutiveMutations: consecutiveMutations)
        let engines = WeightedList<FuzzEngine>([
            (mutationEngine, 1),
            (hybridEngine, 1),
        ])
        // We explicitly want to start with the MutationEngine since we'll probably be finding
        // lots of new samples during early fuzzing. The samples generated by the HybridEngine tend
        // to be much larger than those from the MutationEngine and will therefore take much longer
        // to minimize, making the fuzzer less efficient.
        // For the same reason, we also use a relatively larger iterationsPerEngine value, so that
        // the MutationEngine can already find most "low-hanging fruits" in its first run.
        engine = MultiEngine(
            engines: engines, initialActive: mutationEngine, iterationsPerEngine: 1000)
    default:
        engine = MutationEngine(numConsecutiveMutations: consecutiveMutations)
    }

    // Add a post-processor if the profile defines one.
    if let postProcessor = profile.optionalPostProcessor {
        engine.registerPostProcessor(postProcessor)
    }

    // Program templates to use.
    var programTemplates = profile.additionalProgramTemplates

    for template in ProgramTemplates {
        guard let weight = programTemplateWeights[template.name] else {
            print(
                "Missing weight for program template \(template.name) in ProgramTemplateWeights.swift"
            )
            exit(-1)
        }

        programTemplates.append(template, withWeight: weight)
    }

    if wasmOptPath != nil {
        programTemplates.append(BinaryenWasmFuzzer, withWeight: 2)
    }

    // Filter out ProgramTemplates that will use Wasm if we have not enabled it.
    if !enableWasm {
        programTemplates = programTemplates.filter {
            !($0 is WasmProgramTemplate)
        }
    }

    // The environment containing available builtins, property names, and method names.
    let environment = JavaScriptEnvironment(
        additionalBuiltins: profile.additionalBuiltins,
        additionalObjectGroups: profile.additionalObjectGroups,
        additionalEnumerations: profile.additionalEnumerations,
        additionalOptionsBags: profile.additionalOptionsBags)
    if !profile.additionalBuiltins.isEmpty {
        logger.verbose(
            "Loaded additional builtins from profile: \(profile.additionalBuiltins.map { $0.key })")
    }
    if !profile.additionalObjectGroups.isEmpty {
        logger.verbose(
            "Loaded additional ObjectGroups from profile: \(profile.additionalObjectGroups.map { $0.name })"
        )
    }
    if !profile.additionalEnumerations.isEmpty {
        logger.verbose(
            "Loaded additional Enumerations from profile: \(profile.additionalEnumerations.map { $0.group! })"
        )
    }
    if !profile.additionalOptionsBags.isEmpty {
        logger.verbose(
            "Loaded additional OptionsBags from profile: \(profile.additionalOptionsBags.map { $0.group.name })"
        )
    }

    // A lifter to translate FuzzIL programs to JavaScript.
    let lifter = JavaScriptLifter(
        prefix: profile.codePrefix,
        suffix: profile.codeSuffix,
        ecmaVersion: profile.ecmaVersion,
        environment: environment,
        alwaysEmitVariables: configuration.forDifferentialFuzzing)

    // The evaluator to score produced samples.
    let evaluator = ProgramCoverageEvaluator(runner: runner)

    // Corpus managing interesting programs that have been found during fuzzing.
    let corpus: Corpus
    switch corpusName {
    case "basic":
        corpus = BasicCorpus(
            minSize: minCorpusSize, maxSize: maxCorpusSize,
            minMutationsPerSample: minMutationsPerSample)
    case "markov":
        corpus = MarkovCorpus(
            covEvaluator: evaluator as ProgramCoverageEvaluator, dropoutRate: markovDropoutRate)
    case "rarity":
        corpus = RarityCorpus(
            ageExponent: ageExponent, sizeExponent: sizeExponent,
            rarityExponent: rarityExponent, rareEdgeLimit: rareEdgeLimit,
            splicingPoolSize: raritySplicingPoolSize,
            splicingAgeIncrement: raritySplicingAgeIncrement,
            minWasmPickProbability: rarityMinWasmPickProbability,
            covEvaluator: evaluator as ProgramCoverageEvaluator,
            maxSeeds: rarityMaxSeeds)
    default:
        logger.fatal("Invalid corpus name provided")
    }

    // Minimizer to minimize crashes and interesting programs.
    let minimizer = Minimizer()

    // Construct the fuzzer instance.
    return Fuzzer(
        configuration: configuration,
        scriptRunner: runner,
        referenceScriptRunner: referenceRunner,
        engine: engine,
        mutators: mutators,
        codeGenerators: codeGenerators,
        programTemplates: programTemplates,
        evaluator: evaluator,
        environment: environment,
        lifter: lifter,
        corpus: corpus,
        minimizer: minimizer)
}

// The configuration of the main fuzzer instance.
let mainConfig = Configuration(
    arguments: CommandLine.arguments,
    timeout: timeout.maxTimeout(),
    fixedMinimizationTimeout: fixedMinimizationTimeout,
    logLevel: logLevel,
    startupTests: profile.startupTests,
    enableDiagnostics: diagnostics,
    enableInspection: inspect,
    staticCorpus: staticCorpus,
    tag: tag,
    isWasmEnabled: enableWasm,
    wasmOptPath: wasmOptPath,
    generateBundle: generateBundle,
    storagePath: storagePath,
    corpusGenerationIterations: corpusGenerationIterations,
    forDifferentialFuzzing: forDifferentialFuzzing,
    instanceId: 0,
    dumplingEnabled: profile.isDifferential,
    enableCustomDescriptors: enableCustomDescriptors,
    trackConvergencePatterns: trackConvergencePatterns,
    machineReadableStats: machineReadableStats)

let fuzzer = makeFuzzer(with: mainConfig)

// Create a "UI". We do this now, before fuzzer initialization, so
// we are able to print log messages generated during initialization.
let ui = TerminalUI(for: fuzzer)

// DispatchGroup to ensure all fuzzer instances (main + workers) finish shutting down before process exits.
let shutdownGroup = DispatchGroup()
var workers: [Fuzzer] = []
var mainShutdownReason: ShutdownReason? = nil

// Install signal handlers to terminate the fuzzer gracefully.
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGINT, SIGTERM] {
    // Seems like we need this so the dispatch sources work correctly?
    signal(sig, SIG_IGN)

    let source = DispatchSource.makeSignalSource(signal: sig, queue: DispatchQueue.main)
    source.setEventHandler {
        fuzzer.async {
            fuzzer.shutdown(reason: .userInitiated)
        }
    }
    source.activate()
    signalSources.append(source)
}

// Exit this process when all fuzzer instances have stopped.
shutdownGroup.enter()
shutdownGroup.notify(queue: DispatchQueue.main) {
    if resume, let path = storagePath {
        // Check if we have an old_corpus directory on disk, this can happen if the user Ctrl-C's during an import.
        if FileManager.default.fileExists(atPath: path + "/old_corpus") {
            logger.info(
                "Corpus import aborted. The old corpus is now in \(path + "/old_corpus").")
            logger.info("You can recover the old corpus by moving it to \(path + "/corpus").")
        }
    }
    let code = mainShutdownReason?.toExitCode() ?? 0
    if code != 0 {
        print("Aborting execution after a fatal error.")
    }
    exit(code)
}

// Remaining fuzzer initialization must happen on the fuzzer's dispatch queue.
fuzzer.sync {
    // Always want some statistics.
    fuzzer.addModule(Statistics())
    if let execPurposeStatistics {
        fuzzer.addModule(execPurposeStatistics)
    }

    // ---- Marker for patch insertion ----
    // An internal V8 component needs to insert a module for the ClusterFuzz uploader.
    // This module should be inserted
    // <<--- here
    // and these extra comments are just padding increasing the chance that the patch applies
    // cleanly.
    // ---- End of marker ----

    fuzzer.registerEventListener(for: fuzzer.events.Shutdown) { _ in
        DispatchQueue.main.async {
            for worker in workers {
                worker.async {
                    worker.shutdown(reason: .parentShutdown)
                }
            }
        }
    }

    fuzzer.registerEventListener(for: fuzzer.events.ShutdownComplete) { reason in
        DispatchQueue.main.async {
            mainShutdownReason = reason
            shutdownGroup.leave()
        }
    }

    // Store samples to disk if requested.
    if let path = storagePath {
        if resume {
            // Move the old corpus to a new directory from which the files will be imported afterwards
            // before the directory is deleted.
            if FileManager.default.fileExists(atPath: path + "/old_corpus") {
                logger.fatal(
                    "Unexpected /old_corpus directory found! Was a previous import aborted? Please check if you need to recover the old corpus manually by moving to to /corpus or deleting it."
                )
            }
            do {
                try FileManager.default.moveItem(
                    atPath: path + "/corpus", toPath: path + "/old_corpus")
            } catch {
                logger.info("Nothing to resume from: \(path)/corpus does not exist")
                resume = false
            }
        } else if overwrite {
            logger.info("Deleting all files in \(path) due to --overwrite")
            try? FileManager.default.removeItem(atPath: path)
        } else {
            // The corpus directory must be empty. We already checked this above, so just assert here
            let directory =
                (try? FileManager.default.contentsOfDirectory(atPath: path + "/corpus")) ?? []
            assert(directory.isEmpty)
        }

        fuzzer.addModule(
            Storage(
                for: fuzzer,
                storageDir: path,
                statisticsExportInterval: exportStatistics
                    ? Double(statisticsExportInterval) * Minutes : nil,
                resumableSettings: resumableSettings
            ))
    }

    // Synchronize over the network if requested.
    if isNetworkParentNode {
        fuzzer.addModule(
            NetworkParent(
                for: fuzzer, address: addressToBindTo.ip, port: addressToBindTo.port,
                corpusSynchronizationMode: corpusSyncMode))
    }
    if isNetworkChildNode {
        fuzzer.addModule(
            NetworkChild(
                for: fuzzer, hostname: addressToConnectTo.ip, port: addressToConnectTo.port,
                corpusSynchronizationMode: corpusSyncMode))
    }

    // Synchronize with thread workers if requested.
    if numJobs > 1 {
        fuzzer.addModule(ThreadParent(for: fuzzer))
    }

    // Check for potential misconfiguration.
    if !isNetworkChildNode && storagePath == nil {
        logger.warning("No filesystem storage configured, found crashes will be discarded!")
    }

    // Resume a previous fuzzing session ...
    if resume, let path = storagePath {
        let start = Date()
        var corpus = loadCorpus(from: path + "/old_corpus")
        logger.info("Scheduling import of \(corpus.count) programs from previous fuzzing run.")

        // Reverse the order of the programs, so that older programs are imported first.
        corpus.reverse()

        fuzzer.registerEventListener(for: fuzzer.events.CorpusImportComplete) {
            // Delete the old corpus directory as soon as the corpus import is complete.
            try? FileManager.default.removeItem(atPath: path + "/old_corpus")

            let duration = Date().timeIntervalSince(start)
            let humanReadableDuration = Duration.seconds(duration).formatted(
                .time(pattern: .hourMinuteSecond))
            logger.info(
                "Corpus import after resume took \((String(format: "%.0f", duration)))s (\(humanReadableDuration))."
            )

            if shutdownAfterImport {
                fuzzer.async {
                    fuzzer.shutdown(reason: .finished)
                }
            }
        }

        // Assume that the programs are already minimized unless explicitly requested otherwise.
        let defaultResumeImportMode = CorpusImportMode.interestingOnly(shouldMinimize: false)
        let mode = args.has("--corpusImportMode") ? corpusImportMode : defaultResumeImportMode
        fuzzer.scheduleCorpusImport(corpus, importMode: mode)
    }

    // ... or import an existing corpus.
    if let path = corpusImportPath {
        assert(!resume)
        let start = Date()
        let corpus = loadCorpus(from: path)
        guard !corpus.isEmpty else {
            logger.fatal("Cannot import an empty corpus.")
        }
        logger.info(
            "Scheduling corpus import of \(corpus.count) programs with mode \(corpusImportModeName)."
        )

        fuzzer.registerEventListener(for: fuzzer.events.CorpusImportComplete) {
            let duration = Date().timeIntervalSince(start)
            let humanReadableDuration = Duration.seconds(duration).formatted(
                .time(pattern: .hourMinuteSecond))
            logger.info(
                "Existing corpus import took \((String(format: "%.0f", duration)))s (\(humanReadableDuration))."
            )

            if shutdownAfterImport {
                fuzzer.async {
                    fuzzer.shutdown(reason: .finished)
                }
            }
        }

        fuzzer.scheduleCorpusImport(corpus, importMode: corpusImportMode)
    }

    // Initialize the fuzzer, and run startup tests
    fuzzer.initialize()
    timeout = fuzzer.runStartupTests(with: timeout)
}

/// Adds the worker modules, registers the worker with the main instance and initializes it.
/// Must be called on the worker's dispatch queue.
func initializeWorker(_ worker: Fuzzer) {
    worker.addModule(Statistics())
    if let execPurposeStatistics {
        worker.addModule(ExecutionPurposeStatistics(addingTo: execPurposeStatistics))
    }
    worker.addModule(ThreadChild(for: worker, parent: fuzzer))
    worker.initialize()
}

/// Returns the configuration of the worker instance with the given id.
/// Worker instances use a slightly different configuration, mostly just a lower log level.
/// Must only be called after the startup tests of the main instance, which can determine the timeout.
func makeWorkerConfig(instanceId: Int) -> Configuration {
    return Configuration(
        arguments: CommandLine.arguments,
        timeout: timeout.maxTimeout(),
        fixedMinimizationTimeout: fixedMinimizationTimeout,
        logLevel: .warning,
        startupTests: profile.startupTests,
        enableDiagnostics: false,
        enableInspection: inspect,
        staticCorpus: staticCorpus,
        tag: tag,
        isWasmEnabled: enableWasm,
        wasmOptPath: wasmOptPath,
        generateBundle: generateBundle,
        storagePath: storagePath,
        corpusGenerationIterations: corpusGenerationIterations,
        forDifferentialFuzzing: forDifferentialFuzzing,
        instanceId: instanceId,
        dumplingEnabled: profile.isDifferential,
        enableCustomDescriptors: enableCustomDescriptors,
        trackConvergencePatterns: trackConvergencePatterns,
        machineReadableStats: false)
}

/// Creates the worker instances and starts them, after a delay if requested.
func startWorkers(withDelay: Bool = true) {
    for i in 1..<numJobs {
        // Add thread worker instances if requested
        let worker = makeFuzzer(with: makeWorkerConfig(instanceId: i))
        workers.append(worker)

        // Add each worker to the shutdownGroup. When they shutdown, they leave the group making it easy
        // for the main process to wait for the "final" process-wide shutdown until all workers have
        // shut down gracefully.
        shutdownGroup.enter()
        worker.sync {
            worker.registerEventListener(for: worker.events.ShutdownComplete) { _ in
                shutdownGroup.leave()
            }
        }

        // Wait some time between starting workers to reduce the load on the main instance.
        // If we start the workers right away, they will all very quickly find new coverage
        // and send lots of (probably redundant) programs to the main instance.
        let minDelay: Double
        let maxDelay: Double
        if !withDelay {
            minDelay = 0
            maxDelay = 0
        } else if let delay = workerDelay {
            minDelay = Double(delay) * Seconds
            maxDelay = Double(delay) * Seconds
        } else {
            minDelay = 1 * Minutes
            maxDelay = 10 * Minutes
        }
        let delay = Double.random(in: minDelay...maxDelay)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            worker.async {
                guard !worker.isStopped else { return }
                initializeWorker(worker)
                worker.start()
            }
        }
    }
}

/// Creates a temporary import worker for a parallel corpus import.
/// This is called concurrently for all import workers: it only reads the global configuration, and
/// the shutdownGroup is thread-safe.
func makeImportWorker(instanceId: Int) -> Fuzzer {
    let worker = makeFuzzer(with: makeWorkerConfig(instanceId: instanceId))
    // Like the regular workers, the import workers are part of the shutdownGroup, so that the
    // process only exits once they have shut down.
    shutdownGroup.enter()
    worker.sync {
        worker.registerEventListener(for: worker.events.ShutdownComplete) { _ in
            shutdownGroup.leave()
        }
    }
    return worker
}

// Start the main fuzzing job and the workers.
var parallelImporter: ParallelCorpusImporter? = nil
if parallelImport, let importJob = fuzzer.sync(do: { fuzzer.currentImportJob }) {
    // Import the corpus in parallel with temporary import workers while the main instance is idle.
    // Afterwards, the main instance starts fuzzing and the workers start right away, as the corpus
    // is complete at that point. They receive it when they synchronize with the main instance.
    // During the import, the periodic statistics of the main instance show the import workers as
    // connected nodes, so e.g. the executions per second are those of the import.
    parallelImporter = ParallelCorpusImporter(
        parent: fuzzer, importQueue: importJob.queue, importMode: importJob.importMode,
        numWorkers: numJobs, makeWorker: makeImportWorker)
    parallelImporter!.start {
        fuzzer.start(runUntil: exitCondition)
        DispatchQueue.main.async {
            startWorkers(withDelay: false)
        }
    }
} else {
    fuzzer.sync {
        fuzzer.start(runUntil: exitCondition)
    }
    startWorkers()
}

// Start dispatching tasks on the main queue.
RunLoop.main.run()
