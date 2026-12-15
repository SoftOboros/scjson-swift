/*
Agent Name: swift-converter-order
Part of the scjson project.
Developed by Softoboros Technology Inc.
Licensed under the BSD 1-Clause License.

Record and replay mixed SCXML child kinds by occurrence within each owner.
*/

import Foundation

typealias JSONObject = [String: Any]

func conversionError(_ message: String) -> NSError {
    NSError(domain: "scjson", code: 6, userInfo: [NSLocalizedDescriptionKey: message])
}

enum ChildOrder: String, CaseIterable {
    case state = "state_order"
    case region = "region_order"
    case execution = "execution_order"

    static func field(for owner: String) -> ChildOrder? {
        switch owner {
        case "scxml", "state": return .state
        case "parallel": return .region
        case "onentry", "onexit", "transition", "if", "foreach", "finalize": return .execution
        default: return nil
        }
    }

    func includes(_ name: String) -> Bool {
        switch self {
        case .state: return ["state", "parallel", "final"].contains(name)
        case .region: return ["state", "parallel"].contains(name)
        case .execution:
            return ["log", "send", "cancel", "raise", "assign", "script", "foreach", "if",
                    "elseif", "else", "other_element"].contains(name)
        }
    }

    static func validateBranches(_ tokens: [String], owner: String) throws {
        var sawElse = false
        for token in tokens where token == "elseif" || token == "else" {
            guard owner == "if" && !sawElse else {
                throw conversionError("Invalid \(token) marker in \(owner)")
            }
            sawElse = token == "else"
        }
    }

    /// Resolve the wire keys before reading the order tokens. An extension's
    /// identity includes its namespace, even if its local name is an action.
    static func children(of obj: JSONObject, owner: String, fields: [String]) throws -> [(String, JSONObject)] {
        let field = field(for: owner)
        for other in allCases where other != field && obj[other.rawValue] != nil {
            throw conversionError("\(other.rawValue) is invalid on \(owner)")
        }
        let explicit = field.flatMap { obj[$0.rawValue] }
        var children: [(String, JSONObject)] = []
        var insertionIndex: Int?
        var queues: [String: [JSONObject]] = [:]
        for name in fields {
            let key = ["raise", "else", "if"].contains(name) ? name + "_value" : name
            guard let value = obj[key] else { continue }
            let ordered = explicit != nil && field?.includes(name) == true
            for item in value as? [Any] ?? [value] {
                let child: JSONObject
                if let payload = item as? JSONObject {
                    child = payload
                } else if name == "else" && item is NSNull {
                    // Older Swift documents represent an empty branch marker as null.
                    child = [:]
                } else if ordered {
                    throw conversionError("\(key) requires object children")
                } else {
                    continue
                }
                if ordered {
                    if insertionIndex == nil { insertionIndex = children.count }
                    var token = name
                    if name == "other_element" {
                        guard let qname = child["qname"] as? String, !qname.isEmpty,
                              !qname.hasPrefix("{\(scxmlNamespace)}") else {
                            throw conversionError("Expected an extension name")
                        }
                        token = qname.hasPrefix("{") ? qname : "{}" + qname
                    }
                    queues[token, default: []].append(child)
                } else {
                    children.append((name, child))
                }
            }
        }
        guard let explicit, let field else {
            try validateBranches(children.map { $0.0 }, owner: owner)
            return children
        }
        guard let tokens = explicit as? [String] else {
            throw conversionError("\(field.rawValue) must be an array of strings")
        }
        try validateBranches(tokens, owner: owner)
        var offsets: [String: Int] = [:]
        var sequence: [(String, JSONObject)] = []
        for token in tokens {
            let index = offsets[token, default: 0]
            guard let queue = queues[token], index < queue.count else {
                throw conversionError("Unknown or excess \(token) in \(field.rawValue)")
            }
            sequence.append((token, queue[index]))
            offsets[token] = index + 1
        }
        guard queues.allSatisfy({ offsets[$0.key] == $0.value.count }) else {
            throw conversionError("Missing occurrence in \(field.rawValue)")
        }
        // Keep unrelated fields in their normal traversal positions.
        children.insert(contentsOf: sequence, at: insertionIndex ?? children.endIndex)
        return children
    }
}
