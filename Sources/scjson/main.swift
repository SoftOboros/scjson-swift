/*
Agent Name: swift-cli

Part of the scjson project.
Developed by Softoboros Technology Inc.
Licensed under the BSD 1-Clause License.
*/

import Foundation
import FoundationXML
import ArgumentParser
import SCJSONKit

/**
 Conversion utilities and CLI for SCXML <-> scjson.
 */
struct SCJSON: ParsableCommand {
    static var configuration = CommandConfiguration(
        abstract: "SCXML <-> scjson converter and validator",
        subcommands: [Json.self, Xml.self, Validate.self, Pptx.self]
    )

    /**
     Convert an SCXML file or directory to scjson.
     - Parameters:
       - path: Input path to file or directory.
       - output: Optional output destination.
       - recursive: Recurse into subdirectories.
       - verify: Verify conversion without writing.
       - keepEmpty: Keep null or empty items when producing JSON.
     */
    struct Json: ParsableCommand {
        static var configuration = CommandConfiguration(abstract: "Convert SCXML to scjson")

        @Argument var path: String
        @Option(name: .shortAndLong) var output: String?
        @Flag(name: .shortAndLong) var recursive = false
        @Flag(name: .shortAndLong) var verify = false
        @Flag var keepEmpty = false

        func run() throws {
            let src = URL(fileURLWithPath: path)
            let outURL = output.map { URL(fileURLWithPath: $0) } ?? src
            if FileManager.default.directoryExists(atPath: src.path) {
                let pattern = recursive ? "**/*.scxml" : "*.scxml"
                for file in FileManager.default.enumerateFiles(base: src, pattern: pattern) {
                    let rel = file.path.replacingOccurrences(of: src.path, with: "")
                    let dest = outURL.appendingPathComponent(rel).deletingPathExtension().appendingPathExtension("scjson")
                    try convertScxmlFile(src: file, dest: verify ? nil : dest, keepEmpty: keepEmpty, verify: verify)
                }
            } else {
                let dest: URL
                if let output = output {
                    let base = URL(fileURLWithPath: output)
                    dest = (base.hasDirectoryPath ? base.appendingPathComponent(src.lastPathComponent) : base).deletingPathExtension().appendingPathExtension("scjson")
                } else {
                    dest = src.deletingPathExtension().appendingPathExtension("scjson")
                }
                try convertScxmlFile(src: src, dest: verify ? nil : dest, keepEmpty: keepEmpty, verify: verify)
            }
        }
    }

    /**
     Convert a scjson file or directory to SCXML.
     - Parameters:
       - path: Input path to file or directory.
       - output: Optional output destination.
       - recursive: Recurse into subdirectories.
       - verify: Verify conversion without writing.
       - keepEmpty: Keep null or empty items when producing JSON.
     */
    struct Xml: ParsableCommand {
        static var configuration = CommandConfiguration(abstract: "Convert scjson to SCXML")

        @Argument var path: String
        @Option(name: .shortAndLong) var output: String?
        @Flag(name: .shortAndLong) var recursive = false
        @Flag(name: .shortAndLong) var verify = false
        @Flag var keepEmpty = false

        func run() throws {
            let src = URL(fileURLWithPath: path)
            let outURL = output.map { URL(fileURLWithPath: $0) } ?? src
            if FileManager.default.directoryExists(atPath: src.path) {
                let pattern = recursive ? "**/*.scjson" : "*.scjson"
                for file in FileManager.default.enumerateFiles(base: src, pattern: pattern) {
                    let rel = file.path.replacingOccurrences(of: src.path, with: "")
                    let dest = outURL.appendingPathComponent(rel).deletingPathExtension().appendingPathExtension("scxml")
                    try convertScjsonFile(src: file, dest: verify ? nil : dest, verify: verify)
                }
            } else {
                let dest: URL
                if let output = output {
                    let base = URL(fileURLWithPath: output)
                    dest = (base.hasDirectoryPath ? base.appendingPathComponent(src.lastPathComponent) : base).deletingPathExtension().appendingPathExtension("scxml")
                } else {
                    dest = src.deletingPathExtension().appendingPathExtension("scxml")
                }
                try convertScjsonFile(src: src, dest: verify ? nil : dest, verify: verify)
            }
        }
    }

    /**
     Validate scjson or SCXML files by round-tripping them in memory.
     - Parameters:
       - path: Input file or directory.
       - recursive: Recurse into subdirectories.
     */
    struct Validate: ParsableCommand {
        static var configuration = CommandConfiguration(abstract: "Validate files by round-tripping")

        @Argument var path: String
        @Flag(name: .shortAndLong) var recursive = false

        func run() throws {
            let src = URL(fileURLWithPath: path)
            var success = true
            if FileManager.default.directoryExists(atPath: src.path) {
                let pattern = recursive ? "**/*" : "*"
                for file in FileManager.default.enumerateFiles(base: src, pattern: pattern) {
                    if file.pathExtension == "scxml" || file.pathExtension == "scjson" {
                        if !validateFile(file) { success = false }
                    }
                }
            } else {
                if src.pathExtension == "scxml" || src.pathExtension == "scjson" {
                    success = validateFile(src)
                } else {
                    throw ValidationError("Unsupported file type")
                }
            }
            if !success { throw ExitCode.failure }
        }

        private func validateFile(_ url: URL) -> Bool {
            do {
                let data = try String(contentsOf: url)
                if url.pathExtension == "scxml" {
                    let json = try xmlToJson(data, omitEmpty: true)
                    _ = try jsonToXml(json)
                } else {
                    let xml = try jsonToXml(data)
                    _ = try xmlToJson(xml, omitEmpty: true)
                }
                return true
            } catch {
                FileHandle.standardError.write(Data("Validation failed for \(url.path): \(error.localizedDescription)\n".utf8))
                return false
            }
        }
    }
}

extension SCJSON {
    /** Convert SCXML string to scjson. */
    static func xmlToJson(_ xml: String, omitEmpty: Bool = true) throws -> String {
        guard let data = xml.data(using: .utf8) else {
            throw NSError(domain: "scjson", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid UTF-8"])
        }
        let builder = XMLTreeBuilder()
        let parser = XMLParser(data: data)
        parser.delegate = builder
        if !parser.parse() {
            throw parser.parserError ?? NSError(domain: "scjson", code: 2, userInfo: [NSLocalizedDescriptionKey: "Parse failed"])
        }
        guard let root = builder.root else {
            throw NSError(domain: "scjson", code: 3, userInfo: [NSLocalizedDescriptionKey: "Empty document"])
        }
        let jsonObj = try convertElement(root)
        let jsonData = try JSONSerialization.data(withJSONObject: jsonObj, options: [.prettyPrinted])
        return String(data: jsonData, encoding: .utf8) ?? "{}"
    }

    /** Convert scjson string to SCXML. */
    static func jsonToXml(_ json: String) throws -> String {
        guard let data = json.data(using: .utf8),
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "scjson", code: 4, userInfo: [NSLocalizedDescriptionKey: "Invalid JSON"])
        }
        var root = obj
        if root["tag"] as? String == nil { root["tag"] = "scxml" }
        if root["xmlns"] == nil { root["xmlns"] = "http://www.w3.org/2005/07/scxml" }
        return try xmlFromJSONObject(root, element: "scxml")
    }

    private static func convertScxmlFile(src: URL, dest: URL?, keepEmpty: Bool, verify: Bool) throws {
        let xmlStr = try String(contentsOf: src)
        let jsonStr = try xmlToJson(xmlStr, omitEmpty: !keepEmpty)
        if verify {
            _ = try jsonToXml(jsonStr)
        } else if let dest = dest {
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jsonStr.write(to: dest, atomically: true, encoding: .utf8)
        }
    }

    private static func convertScjsonFile(src: URL, dest: URL?, verify: Bool) throws {
        let jsonStr = try String(contentsOf: src)
        let xmlStr = try jsonToXml(jsonStr)
        if verify {
            _ = try xmlToJson(xmlStr)
        } else if let dest = dest {
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try xmlStr.write(to: dest, atomically: true, encoding: .utf8)
        }
    }
}

// MARK: - XML tree builder

enum ScxmlElements {
    static let structuralFields = [
        "initial", "onentry", "onexit", "transition", "history", "state", "parallel", "final",
        "invoke", "datamodel", "data", "script", "log", "assign", "send",
        "cancel", "param", "raise", "foreach"
    ]

    static let knownTags = Set(structuralFields + [
        "scxml", "if", "elseif", "else", "donedata", "finalize", "content"
    ])
}

// MARK: - Converters

private func convertAnyElement(_ node: XMLTreeBuilder.Node) -> [String: Any] {
    var obj: [String: Any] = ["qname": node.expandedName]
    obj["text"] = node.text
    if !node.tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { obj["tail"] = node.tail }
    let attrs = node.attributes
    if !attrs.isEmpty { obj["attributes"] = attrs }
    if !node.children.isEmpty {
        obj["children"] = node.children.map { convertAnyElement($0) }
    }
    return obj
}

private func convertElement(_ node: XMLTreeBuilder.Node) throws -> [String: Any] {
    guard node.typed else { return convertAnyElement(node) }
    let tag = node.tag
    var obj: JSONObject = ["tag": tag]
    if !node.help.isEmpty { obj["help_text"] = node.help }
    let kinds = node.children.map { $0.typed ? $0.tag : "other_element" }
    try ChildOrder.validateBranches(kinds, owner: tag)
    if let field = ChildOrder.field(for: tag) {
        let tokens = zip(kinds, node.children).compactMap { kind, child -> String? in
            guard field.includes(kind) else { return nil }
            if child.typed { return kind }
            let name = child.expandedName
            return name.hasPrefix("{") ? name : "{}" + name
        }
        if Set(tokens).count > 1 { obj[field.rawValue] = tokens }
    }
    // Attributes
    for (k, v) in node.attributes {
        let key = k == "initial" && tag == "scxml" ? "initial" : remapAttributeKey(k)
        if key == "datamodel_attribute" {
            obj[key] = v
        } else if key == "version", let d = Double(v) {
            obj[key] = d
        } else if key == "initial_attribute" || key == "initial" {
            let parts = v.split { $0 == " " || $0 == "\t" || $0 == "\n" }.map(String.init)
            obj[key] = parts
        } else if key == "target" {
            let parts = v.split{ $0 == " " || $0 == "\t" || $0 == "\n" }.map(String.init)
            obj[key] = parts
        } else {
            obj[key] = v
        }
    }
    // Text content for any element
    let text = node.text.trimmingCharacters(in: .whitespacesAndNewlines)

    // Children: lift structural fields and special shapes
    var content: [Any] = []
    if !text.isEmpty && ["script", "data", "content", "assign"].contains(tag) { content.append(text) }
    var lifted: [String: [[String: Any]]] = [:]
    for child in node.children {
        if !child.typed && !["data", "script", "content", "assign"].contains(tag) {
            lifted["other_element", default: []].append(convertAnyElement(child))
            continue
        }
        let converted = try convertElement(child)
        if let childTag = converted["tag"] as? String {
            // if/elseif/else/donedata/finalize; assign nested scxml
            if tag == "if" && childTag == "elseif" {
                lifted["elseif", default: []].append(converted.filter { $0.key != "tag" })
                continue
            }
            if childTag == "content" {
                if tag == "send" {
                    var arr = (obj["content"] as? [Any]) ?? []
                    arr.append(converted)
                    obj["content"] = arr
                    continue
                }
                if tag == "donedata" {
                    obj["content"] = converted
                    continue
                }
                if tag == "data" {
                    if let nested = converted["content"] as? [Any] {
                        obj["content"] = nested
                    } else if let nestedDict = converted["content"] as? [String: Any] {
                        obj["content"] = [nestedDict]
                    } else {
                        obj["content"] = converted
                    }
                    continue
                }
            }
            if childTag == "donedata" {
                var arr = (obj["donedata"] as? [[String: Any]]) ?? []
                arr.append(converted)
                obj["donedata"] = arr
                continue
            }
            if childTag == "finalize" { lifted["finalize", default: []].append(converted); continue }
            if tag == "assign" && childTag == "scxml" {
                var minimal = converted
                if minimal["datamodel_attribute"] == nil { minimal["datamodel_attribute"] = "null" }
                var arr = (obj["content"] as? [Any]) ?? []
                arr.append(minimal); obj["content"] = arr; continue
            }
            if childTag == "if" || childTag == "raise" {
                lifted[childTag + "_value", default: []].append(converted)
                continue
            }
            if childTag == "else" {
                obj["else_value"] = converted.filter { $0.key != "tag" }
                continue
            }
            if ScxmlElements.structuralFields.contains(childTag) {
                var arr = lifted[childTag] ?? []; arr.append(converted); lifted[childTag] = arr; continue
            }
        }
        content.append(converted)
    }
    // Defaults
    if tag == "assign" && obj["type_value"] == nil { obj["type_value"] = "replacechildren" }
    if tag == "invoke" {
        if obj["autoforward"] == nil { obj["autoforward"] = "false" }
        if obj["type_value"] == nil { obj["type_value"] = "scxml" }
    }
    if tag == "send" {
        if obj["type_value"] == nil { obj["type_value"] = "scxml" }
    }
    // Merge lifted and content
    for (k, v) in lifted { obj[k] = v }
    if !content.isEmpty {
        if var existing = obj["content"] as? [Any] {
            existing.append(contentsOf: content)
            obj["content"] = existing
        } else if let existingDict = obj["content"] as? [String: Any] {
            var combined: [Any] = [existingDict]
            combined.append(contentsOf: content)
            obj["content"] = combined
        } else {
            obj["content"] = content
        }
    }
    // Retain the historical object shape for one marker.
    if let markers = lifted["elseif"], markers.count == 1 { obj["elseif"] = markers[0] }
    // Canonical single-transition dict under initial/history
    if tag == "initial", let arr = obj["transition"] as? [[String: Any]], arr.count == 1 { obj["transition"] = arr[0] }
    if tag == "history", let arr = obj["transition"] as? [[String: Any]], arr.count == 1 { obj["transition"] = arr[0] }
    // Root/nested scxml defaults
    if tag == "scxml" {
        if obj["version"] == nil { obj["version"] = 1.0 }
        if let dm = obj["datamodel"] as? String { obj["datamodel_attribute"] = dm; obj.removeValue(forKey: "datamodel") }
        if obj["datamodel_attribute"] == nil { obj["datamodel_attribute"] = "null" }
    }
    for key in ["onentry", "onexit"] {
        if var sections = obj[key] as? [[String: Any]] {
            sections.removeAll { entry in
                var copy = entry
                copy.removeValue(forKey: "tag")
                return copy.isEmpty
            }
            if sections.isEmpty {
                obj.removeValue(forKey: key)
            } else {
                obj[key] = sections
            }
        }
    }
    return obj
}

private func xmlFromJSONObject(_ obj: [String: Any], element tag: String) throws -> String {
    if ["onentry", "onexit", "finalize", "foreach", "transition", "if"].contains(tag) {
        for child in ["raise", "if", "else"] {
            let canonical = child + "_value"
            let present = [child, child + "Value", canonical].filter { obj.keys.contains($0) }
            guard !present.isEmpty else { continue }
            let diagnostic: String
            if present.count > 1 {
                diagnostic = "Conflicting spellings: " + present.joined(separator: ", ")
            } else if child == "else", tag != "if" {
                diagnostic = "else is only valid inside an if_value block"
            } else if present[0] != canonical {
                diagnostic = "Use " + canonical + " for " + present[0]
            } else {
                continue
            }
            throw NSError(domain: "scjson", code: 5, userInfo: [NSLocalizedDescriptionKey: diagnostic])
        }
    }
    var attrs: [(String, String)] = []
    // Attributes
    for (kAny, vAny) in obj {
        let k = kAny
        if k == "help_text" || ChildOrder(rawValue: k) != nil || k == "other_element" { continue }
        if k == "tag" || k == "content" || (ScxmlElements.structuralFields.contains(k) && !(tag == "scxml" && k == "initial")) { continue }
        let outKey: String
        switch k {
        case "datamodel_attribute": outKey = "datamodel"
        case "initial_attribute": outKey = "initial"
        case "type_value": outKey = "type"
        default: outKey = k
        }
        if outKey == "type", tag == "send" || tag == "invoke", vAny as? String == "scxml" {
            continue
        }
        if outKey == "target" || outKey == "initial" {
            if let arr = vAny as? [Any] {
                let items = arr.compactMap { $0 as? String }
                if !items.isEmpty { attrs.append((outKey, items.joined(separator: " "))) }
            } else if let s = vAny as? String {
                attrs.append((outKey, s))
            }
        } else if let s = vAny as? String {
            attrs.append((outKey, s))
        } else if let n = vAny as? NSNumber {
            attrs.append((outKey, n.stringValue))
        }
    }
    var children: [String] = []
    let fields = ScxmlElements.structuralFields + ["donedata", "if", "elseif", "else", "finalize", "other_element"]
    for (name, child) in try ChildOrder.children(of: obj, owner: tag, fields: fields) {
        if child["qname"] != nil {
            children.append(try xmlFromAnyElement(child))
        } else {
            children.append(try xmlFromJSONObject(child, element: name))
        }
    }
    if let payload = obj["content"] {
        let items = (payload as? [Any]) ?? [payload]
        for item in items {
            if let text = item as? String {
                children.append(escapeXML(text))
            } else if let child = item as? [String: Any] {
                let inferred = ["send", "invoke", "donedata"].contains(tag) ? "content" : "scxml"
                if child["qname"] != nil {
                    children.append(try xmlFromAnyElement(child))
                } else {
                    children.append(try xmlFromJSONObject(child, element: child["tag"] as? String ?? inferred))
                }
            }
        }
    }
    var xml = try documentation(obj) + "<\(tag)" + attributeXML(attrs)
    if children.isEmpty {
        xml += "/>"
    } else {
        xml += ">" + children.joined() + "</\(tag)>"
    }
    return xml
}

/// Decode a Clark name. Unqualified attributes never inherit a default namespace.
private func expandedParts(_ name: String) throws -> (String, String) {
    if name.hasPrefix("{"), let end = name.firstIndex(of: "}") {
        let local = String(name[name.index(after: end)...])
        guard !local.isEmpty else { throw conversionError("Missing local name") }
        return (String(name[name.index(after: name.startIndex)..<end]), local)
    }
    guard !name.isEmpty, !name.contains("{") else { throw conversionError("Invalid name \(name)") }
    return ("", name)
}

private func attributeXML(_ attributes: [(String, String)]) throws -> String {
    var result = ""
    var prefixes: [String: String] = [:]
    for (key, value) in attributes.sorted(by: { $0.0 < $1.0 }) {
        let (uri, local) = try expandedParts(key)
        var name = local
        if !uri.isEmpty {
            if uri == "http://www.w3.org/XML/1998/namespace" {
                name = "xml:" + local
            } else {
                if prefixes[uri] == nil {
                    let prefix = "attr\(prefixes.count)"
                    prefixes[uri] = prefix
                    result += " xmlns:\(prefix)=\"\(escapeXML(uri))\""
                }
                if let prefix = prefixes[uri] { name = "\(prefix):\(local)" }
            }
        }
        result += " \(name)=\"\(escapeXML(value))\""
    }
    return result
}

private func xmlFromAnyElement(_ obj: JSONObject) throws -> String {
    guard let qname = obj["qname"] as? String else { throw conversionError("Missing extension qname") }
    let (uri, local) = try expandedParts(qname)
    // Scope the default namespace to this node. Nested fallback elements can
    // switch back to SCXML or to no namespace without inheriting the include URI.
    var attributes = [(String, String)]()
    if let values = obj["attributes"] as? JSONObject {
        for (key, value) in values {
            if let text = value as? String { attributes.append((key, text)) }
            else if let number = value as? NSNumber { attributes.append((key, number.stringValue)) }
        }
    }
    if !attributes.contains(where: { $0.0 == "xmlns" }) { attributes.append(("xmlns", uri)) }
    var body = escapeXML(obj["text"] as? String ?? "")
    for item in obj["children"] as? [Any] ?? [] {
        if let child = item as? JSONObject { body += try xmlFromAnyElement(child) }
        else if let text = item as? String { body += escapeXML(text) }
    }
    let start = "<\(local)" + (try attributeXML(attributes))
    let element = body.isEmpty ? start + "/>" : start + ">" + body + "</\(local)>"
    return element + escapeXML(obj["tail"] as? String ?? "")
}

// MARK: - Helpers

private func remapAttributeKey(_ key: String) -> String {
    switch key {
    case "datamodel": return "datamodel_attribute"
    case "initial": return "initial_attribute"
    case "type": return "type_value"
    default: return key
    }
}

private func escapeXML(_ s: String) -> String {
    var r = s
    r = r.replacingOccurrences(of: "&", with: "&amp;")
    r = r.replacingOccurrences(of: "\"", with: "&quot;")
    r = r.replacingOccurrences(of: "'", with: "&apos;")
    r = r.replacingOccurrences(of: "<", with: "&lt;")
    r = r.replacingOccurrences(of: ">", with: "&gt;")
    return r
}

extension FileManager {
    fileprivate func directoryExists(atPath path: String) -> Bool {
        var isDir: ObjCBool = false
        return fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    fileprivate func enumerateFiles(base: URL, pattern: String) -> [URL] {
        var urls: [URL] = []
        if pattern.contains("**") {
            let ext = (pattern as NSString).pathExtension
            if let enumerator = enumerator(at: base, includingPropertiesForKeys: nil) {
                for case let url as URL in enumerator {
                    if !ext.isEmpty {
                        if url.pathExtension == ext { urls.append(url) }
                    } else {
                        var rel = url.path.replacingOccurrences(of: base.path, with: "")
                        if rel.hasPrefix("/") { rel.removeFirst() }
                        if rel.matches(pattern: pattern) { urls.append(url) }
                    }
                }
            }
        } else {
            if let items = try? contentsOfDirectory(at: base, includingPropertiesForKeys: nil) {
                urls = items.filter { $0.lastPathComponent.matches(pattern: pattern) }
            }
        }
        return urls
    }
}

extension String {
    fileprivate func matches(pattern: String) -> Bool {
        let regexPattern = "^" + pattern.replacingOccurrences(of: ".", with: "\\.").replacingOccurrences(of: "*", with: ".*") + "$"
        return range(of: regexPattern, options: [.regularExpression]) != nil
    }
}

SCJSON.main()
