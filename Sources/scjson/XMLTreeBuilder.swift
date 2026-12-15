/*
Agent Name: swift-scxml-tree
Part of the scjson project.
Developed by Softoboros Technology Inc.
Licensed under the BSD 1-Clause License.

Retain scoped names and attach SCXML documentation before grouping children.
*/

import Foundation
import FoundationXML

let scxmlNamespace = "http://www.w3.org/2005/07/scxml"
private let xmlNamespace = "http://www.w3.org/XML/1998/namespace"

private func repairedComment(_ raw: String) -> String {
    guard raw.contains("\n") else { return raw.trimmingCharacters(in: .whitespacesAndNewlines) }
    var lines = raw.components(separatedBy: "\n")[...]
    let blank: (String) -> Bool = { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    while let first = lines.first, blank(first) { lines.removeFirst() }
    while let last = lines.last, blank(last) { lines.removeLast() }
    let margin = lines.filter { !blank($0) }.map { $0.prefix { $0 == " " || $0 == "\t" }.count }.min() ?? 0
    return lines.map { $0.count < margin ? $0 : String($0.dropFirst(margin)) }.joined(separator: "\n")
}

func documentation(_ obj: JSONObject) throws -> String {
    guard let value = obj["help_text"] else { return "" }
    guard let entries = value as? [String] else {
        throw conversionError("help_text must be an array of strings")
    }
    return entries.map { entry in
        var safe = entry
        while safe.contains("--") { safe = safe.replacingOccurrences(of: "--", with: "- -") }
        if safe.hasSuffix("-") { safe += " " }
        return "<!--\(safe)-->"
    }.joined()
}

final class XMLTreeBuilder: NSObject, XMLParserDelegate {
    final class Node {
        let tag: String
        let expandedName: String
        let namespaces: [String: String]
        let attributes: [String: String]
        let typed: Bool
        let acceptsComments: Bool
        var children: [Node] = []
        var text = ""
        var tail = ""
        var help: [String] = []
        var pending: [String] = []

        init(name: String, attributes: [String: String], parent: Node?) {
            var scope = parent?.namespaces ?? ["xml": xmlNamespace]
            for (key, uri) in attributes {
                if key == "xmlns" { scope[""] = uri }
                if key.hasPrefix("xmlns:") { scope[String(key.dropFirst(6))] = uri }
            }
            namespaces = scope
            let parts = name.split(separator: ":", maxSplits: 1)
            let prefix = parts.count == 2 ? String(parts[0]) : ""
            let uri = scope[prefix]
            tag = String(parts.last ?? "")
            if let uri, !uri.isEmpty {
                expandedName = "{\(uri)}\(tag)"
            } else {
                expandedName = tag
            }
            typed = (parent?.typed ?? true) && (uri == scxmlNamespace || (uri == nil && prefix.isEmpty))
                && ScxmlElements.knownTags.contains(tag)
            acceptsComments = typed && (parent?.acceptsComments ?? true) && !["script", "data"].contains(tag)
            var attrs: [String: String] = [:]
            for (key, value) in attributes where key != "xmlns" && !key.hasPrefix("xmlns:") {
                let pair = key.split(separator: ":", maxSplits: 1)
                if pair.count == 2, let namespace = scope[String(pair[0])] {
                    attrs["{\(namespace)}\(pair[1])"] = value
                } else {
                    attrs[key] = value
                }
            }
            self.attributes = attrs
        }

        func flush() {
            help.append(contentsOf: pending)
            pending.removeAll()
        }
    }

    private var stack: [Node] = []
    private var prologue: [String] = []
    private(set) var root: Node?

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let node = Node(name: qName ?? elementName, attributes: attributeDict, parent: stack.last)
        if let parent = stack.last {
            if node.typed {
                node.help = parent.pending
                parent.pending.removeAll()
            } else {
                parent.flush()
            }
        } else {
            node.help = prologue
        }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundComment comment: String) {
        let entry = repairedComment(comment)
        if let owner = stack.last {
            if owner.acceptsComments { owner.pending.append(entry) }
        } else if let root {
            root.help.append(entry)
        } else {
            prologue.append(entry)
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard let node = stack.last else { return }
        if !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { node.flush() }
        if let child = node.children.last {
            child.tail += string
        } else {
            node.text += string
        }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        self.parser(parser, foundCharacters: String(decoding: data, as: UTF8.self))
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        guard let node = stack.popLast() else { return }
        node.flush()
        if let parent = stack.last {
            parent.children.append(node)
        } else {
            root = node
        }
    }
}
