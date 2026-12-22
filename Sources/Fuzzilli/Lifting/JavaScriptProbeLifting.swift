// Copyright 2022 Google LLC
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

/// This file contains the JavaScript specific implementation of the Probe operation. See ProbingMutator.swift for an overview of this feature.
struct JavaScriptProbeLifting {
    static let prefixCode = """
        // If a sample with this instrumentation crashes, it may need the `fuzzilli` function to reproduce the crash.
        if (typeof fuzzilli === 'undefined') fuzzilli = function() {};

        const Probe = (function() {
            //
            // "Import" the common runtime-assisted mutator code. This will make various utility functions available.
            //
            \(JavaScriptRuntimeAssistedMutatorLifting.commonCode)

            // Action constants.
            const PROPERTY_LOAD = "loads";
            const PROPERTY_STORE = "stores";

            // Property access outcomes.
            const PROPERTY_NOT_FOUND = 0;
            const PROPERTY_FOUND = 1;

            // Limit the number of recorded properties to prevent the serialized results from growing
            // unboundedly (e.g., when iterating over a large sparse array) and overflowing FUZZOUT.
            const MAX_PROPERTIES_PER_PROBE_ACTION = 100;
            const MAX_TOTAL_PROPERTIES = 5000;

            //
            // Result recording and reporting.
            //
            let results = { __proto__: null };
            let propertyCounts = { __proto__: null };
            let totalProperties = 0;

            function reportError(msg) {
                fuzzilli('FUZZILLI_PRINT', 'PROBING_ERROR: ' + msg);
            }

            function reportResults() {
                fuzzilli('FUZZILLI_PRINT', 'PROBING_RESULTS: ' + stringify(results));
            }

            // Record a property action performed on a probe.
            // |target| is expected to be the original prototype of the probe object. It is used to determine whether the accessed property exists anywhere in the prototype chain of the probe.
            function recordAction(action, id, target, key) {
                if (totalProperties >= MAX_TOTAL_PROPERTIES) {
                    return;
                }
                if (hasOwnProperty(propertyCounts, id) && propertyCounts[id][action] >= MAX_PROPERTIES_PER_PROBE_ACTION) {
                    return;
                }

                let outcome = PROPERTY_NOT_FOUND;
                if (ReflectHas(target, key)) {
                    outcome = PROPERTY_FOUND;
                }

                let keyString = key;
                if (typeof keyString !== 'string') {
                    try {
                        keyString = key.toString();
                        if (typeof keyString !== 'string') throw 'not a string';
                    } catch(e) {
                        // Got some "weird" property key. Ignore it.
                        return;
                    }
                }

                if (!isShortString(keyString) && !isNumericString(keyString) && !isSymbol(key)) {
                    // Cannot deal with this property name. Ignore it.
                    return;
                }

                if (isSymbol(key) && !stringStartsWith(keyString, 'Symbol(Symbol.')) {
                    // We can only deal with well-known symbols (e.g. "Symbol(Symbol.toPrimitive)"), and this isn't one. Ignore it.
                    return;
                }

                if (!hasOwnProperty(results, id)) {
                    results[id] = { __proto__: null, [PROPERTY_LOAD]: { __proto__: null }, [PROPERTY_STORE]: { __proto__: null } };
                    propertyCounts[id] = { __proto__: null, [PROPERTY_LOAD]: 0, [PROPERTY_STORE]: 0 };
                }

                let actionResults = results[id][action];
                if (!hasOwnProperty(actionResults, keyString)) {
                    propertyCounts[id][action] += 1;
                    totalProperties += 1;
                }

                // If the same action is performed on the same probe multiple times, we keep the last result.
                actionResults[keyString] = outcome;
            }

            function recordActionWithErrorHandling(action, id, target, key) {
                try {
                    recordAction(action, id, target, key);
                } catch(e) {
                    reportError(e);
                }
            }

            //
            // Probe implementation.
            //
            function probe(id, value) {
                let originalPrototype, newPrototype;
                let handler = {
                    get(target, key, receiver) {
                        // Special logic to deal with programs that fetch the prototype of an object after it was turned into a probe.
                        // In that case, the probe Proxy would leak to the script, potentially causing incorrect behaviour. To deal with that,
                        // we (1) return the original prototype when __proto__ is loaded (but this can be "bypassed" through Object.getPrototypeOf)
                        // and (2) attempt to detect property accesses on the prototype itself (instead of on the probe) and handle those separately.
                        if (key === '__proto__' && receiver === value) return originalPrototype;
                        if (receiver === newPrototype) return ReflectGet(target, key);
                        recordActionWithErrorHandling(PROPERTY_LOAD, id, target, key);
                        return ReflectGet(target, key, receiver);
                    },
                    set(target, key, value, receiver) {
                        if (receiver === newPrototype) return ReflectSet(target, key, value);
                        recordActionWithErrorHandling(PROPERTY_STORE, id, target, key);
                        return ReflectSet(target, key, value, receiver);
                    },
                    has(target, key) {
                        // Treat this as a load.
                        recordActionWithErrorHandling(PROPERTY_LOAD, id, target, key);
                        return ReflectHas(target, key);
                    },
                };

                try {
                    // This can fail, e.g. due to "Cannot convert undefined or null to object" or if the object is non-extensible. In that case, do nothing.
                    originalPrototype = getPrototypeOf(value);
                    newPrototype = new ProxyConstructor(originalPrototype, handler);
                    setPrototypeOf(value, newPrototype);
                } catch (e) {}
            }

            function probeWithErrorHandling(id, value) {
                try {
                    probe(id, value);
                } catch(e) {
                    reportError(e);
                }
            }

            return {
                probe: probeWithErrorHandling,
                reportResults: reportResults
            };
        })();

        """

    static let probeFunc = "Probe.probe"

    static let suffixCode = """
        Probe.reportResults();

        """
}
