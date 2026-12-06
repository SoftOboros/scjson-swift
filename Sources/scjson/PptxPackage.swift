// Native PresentationML package identity and admission for SCJSON.
// Part of scjson, developed by Softoboros Technology Inc. BSD 1-Clause.

import CoreFoundation
import Foundation
import FoundationXML

typealias PptxObject = [String: Any]
let pptxP = "http://schemas.openxmlformats.org/presentationml/2006/main"
let pptxA = "http://schemas.openxmlformats.org/drawingml/2006/main"
let pptxR = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
let pptxRel = "http://schemas.openxmlformats.org/package/2006/relationships"
let pptxBaseline = "urn:scjson:pptx:baseline:1"
let pptxEMU = 9525.0

func pptxJSON(_ data: Data) throws -> PptxObject {
    guard let object = try JSONSerialization.jsonObject(with: data) as? PptxObject else {
        throw PptxError("invalid-json-object")
    }
    return object
}

func pptxJSONData(_ value: PptxObject) throws -> Data {
    try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
}

func pptxNumber(_ value: Any?) -> Double? {
    let number: Double?
    if let text = value as? String {
        number = Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
    } else if let boxed = value as? NSNumber, CFGetTypeID(boxed) != CFBooleanGetTypeID() {
        number = boxed.doubleValue
    } else {
        number = nil
    }
    return number.flatMap { $0.isFinite && abs($0) <= 1e9 ? $0 : nil }
}

func pptxXML(_ data: Data) throws -> PptxElement {
    guard let text = String(data: data, encoding: .utf8),
          !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY") else {
        throw PptxError("invalid-package-xml")
    }
    let parser = XMLParser(data: data)
    let tree = PptxXMLTree()
    parser.shouldProcessNamespaces = true
    parser.shouldReportNamespacePrefixes = true
    parser.shouldResolveExternalEntities = false
    parser.delegate = tree
    guard parser.parse(), let root = tree.root else { throw PptxError("invalid-package-xml") }
    return root
}

final class PptxElement {
    let localName: String
    let uri: String
    let attributes: [String: String]
    let relationshipID: String?
    weak var parent: PptxElement?
    var elements = [PptxElement]()
    var text = ""
    var stringValue: String { text }

    init(_ name: String, _ uri: String, _ attributes: [String: String], relationshipID: String?) {
        localName = name
        self.uri = uri
        self.attributes = attributes
        self.relationshipID = relationshipID
    }

    func attr(_ name: String) -> String? { attributes[name] }

    func child(_ name: String, _ uri: String = pptxP) -> PptxElement? {
        elements.first { $0.localName == name && $0.uri == uri }
    }

    func descendants(_ name: String, _ uri: String = pptxP) -> [PptxElement] {
        elements.flatMap { element in
            let own = (element.localName == name && element.uri == uri) ? [element] : []
            return own + element.descendants(name, uri)
        }
    }
}

private final class PptxXMLTree: NSObject, XMLParserDelegate {
    var root: PptxElement?
    private var stack = [PptxElement]()
    private var prefixes = [String: [String]]()
    private var elements = 0

    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        prefixes[prefix, default: []].append(namespaceURI)
    }

    func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
        _ = prefixes[prefix]?.popLast()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        elements += 1
        guard stack.count < 128, elements <= 250_000 else { parser.abortParsing(); return }
        let relationshipID = attributeDict.first { key, _ in
            let names = key.split(separator: ":", maxSplits: 1)
            return names.count == 2 && names[1] == "id" && prefixes[String(names[0])]?.last == pptxR
        }?.value
        let element = PptxElement(elementName, namespaceURI ?? "", attributeDict, relationshipID: relationshipID)
        if let parent = stack.last {
            parent.elements.append(element)
            element.parent = parent
        } else {
            root = element
        }
        stack.append(element)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        _ = stack.popLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text.append(string) }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let text = String(data: CDATABlock, encoding: .utf8) { stack.last?.text.append(text) }
    }
}

func pptxRelationshipPart(_ source: String) -> String {
    guard let index = source.lastIndex(of: "/") else { return "_rels/" + source + ".rels" }
    return source[...index] + "_rels/" + source[source.index(after: index)...] + ".rels"
}

func pptxEscape(_ value: String) -> String {
    value.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
}

struct PptxBaseline {
    let payload: Data
    let digest: String
    let instance: String
    let scope: String
    let chart: String
    let chartData: Data
    let views: [String]
    let objects: [String: PptxObject]
    let pairs: [String: [String]]
    let observations: [String: PptxObject]
    let available: Set<String>

    init(_ payload: Data) throws {
        let manifest = try pptxJSON(payload)
        guard pptxNumber(manifest["version"]) == 1,
              let instance = manifest["instance"] as? String, UUID(uuidString: instance)?.uuidString == instance,
              let scope = manifest["scope"] as? String, ["complete", "selected"].contains(scope),
              let views = manifest["views"] as? [String], !views.isEmpty,
              Set(views).count == views.count, Set(views).isSubset(of: ["TABULAR", "BUBBLE"]),
              let roots = manifest["roots"] as? [String], roots.count == 1, let chart = roots.first,
              let records = manifest["charts"] as? [PptxObject],
              let objects = manifest["objects"] as? [String: PptxObject], !objects.isEmpty,
              let pairs = manifest["pairs"] as? [String: [String]],
              let positions = manifest["positions"] as? PptxObject else {
            throw PptxError("invalid-baseline")
        }
        var charts = [String: Data]()
        for record in records {
            guard let id = record["id"] as? String, !id.isEmpty, charts[id] == nil,
                  record["encoding"] as? String == "base64", let encoded = record["scjson"] as? String,
                  let bytes = Data(base64Encoded: encoded),
                  record["digest"] as? String == PptxDigest.sha256(bytes) else {
                throw PptxError("invalid-baseline")
            }
            charts[id] = bytes
        }
        guard let chartData = charts[chart] else { throw PptxError("invalid-baseline") }
        let omitted = manifest["omitted"] as? [String] ?? []
        let keys = Set(objects.keys), omissions = Set(omitted)
        guard omissions.isSubset(of: keys), omissions.count == omitted.count, omissions.isEmpty || scope == "selected" else {
            throw PptxError("invalid-baseline")
        }
        for (key, object) in objects {
            guard key.range(of: "^[A-Z0-9][A-Z0-9_./:-]*$", options: .regularExpression) != nil,
                  object["chart"] as? String == chart, let view = object["view"] as? String, views.contains(view),
                  object["sheet"] is String, object["role"] is String,
                  let host = object["host"] as? PptxObject, !host.isEmpty else { throw PptxError("invalid-baseline") }
            if let pair = object["pair"] as? String, pairs[pair]?.contains(key) != true {
                throw PptxError("invalid-baseline")
            }
        }
        for (key, members) in pairs {
            guard members.count == 2, members[0] != members[1],
                  let left = objects[members[0]], let right = objects[members[1]],
                  left["pair"] as? String == key, right["pair"] as? String == key,
                  left["view"] as? String == right["view"] as? String,
                  left["sheet"] as? String != right["sheet"] as? String,
                  Set([left["role"] as? String, right["role"] as? String]) == ["INPUT", "OUTPUT"] else {
                throw PptxError("invalid-baseline")
            }
        }
        self.payload = payload
        self.instance = instance
        self.scope = scope
        self.chart = chart
        self.chartData = chartData
        self.views = views
        self.objects = objects
        self.pairs = pairs
        self.available = keys.subtracting(omissions)
        self.observations = positions["observations"] as? [String: PptxObject] ?? [:]
        digest = PptxDigest.sha256(payload)
    }

    func tags(_ key: String) throws -> [String: String] {
        guard let object = objects[key] else { throw PptxError("unknown-object") }
        var tags = ["SCJSON_INSTANCE": instance, "SCJSON_BASELINE": digest, "SCJSON_OBJECT": key]
        for field in ["view", "sheet", "role", "pair"] {
            if let value = object[field] as? String { tags["SCJSON_" + field.uppercased()] = value }
        }
        return tags
    }
}

struct PptxBinding {
    let shape: PptxElement
    let slide: String
    let descriptor: PptxObject
}

struct PptxInspection {
    let baseline: PptxBaseline
    let attached: Bool
    let scope: String
    let bindings: [String: PptxBinding]
    private let slideRoots: [PptxElement]

    init(_ data: Data, baseline supplied: PptxBaseline?, selection: [String]) throws {
        let parts = try PptxArchive.read(data)
        func xml(_ path: String) throws -> PptxElement {
            guard let part = parts[path] else { throw PptxError("missing-package-part: " + path) }
            return try pptxXML(part)
        }
        func relationships(_ source: String) throws -> [String: PptxElement] {
            let root = try xml(pptxRelationshipPart(source))
            var result = [String: PptxElement]()
            for relation in root.elements where relation.localName == "Relationship" && relation.uri == pptxRel {
                guard let id = relation.attr("Id"), result[id] == nil else {
                    throw PptxError("invalid-package-relationship")
                }
                result[id] = relation
            }
            return result
        }
        func related(_ source: String, _ relation: PptxElement?, _ role: String) throws -> String {
            guard let relation, relation.attr("Type") == pptxR + "/" + role,
                  relation.attr("TargetMode") != "External",
                  let target = relation.attr("Target")?.removingPercentEncoding,
                  !target.contains(":"), !target.contains("\\"), !target.contains("?"), !target.contains("#") else {
                throw PptxError("invalid-package-relationship")
            }
            var segments = target.hasPrefix("/") ? [] : source.split(separator: "/").dropLast().map(String.init)
            for part in target.split(separator: "/") where part != "." {
                if part == ".." {
                    guard !segments.isEmpty else { throw PptxError("invalid-package-relationship") }
                    segments.removeLast()
                } else {
                    segments.append(String(part))
                }
            }
            return segments.joined(separator: "/")
        }
        let roots = try relationships("").values.filter { $0.attr("Type") == pptxR + "/officeDocument" }
        guard roots.count == 1 else { throw PptxError("missing-presentation") }
        let presentation = try related("", roots.first, "officeDocument")
        let root = try xml(presentation)
        guard root.localName == "presentation", root.uri == pptxP else { throw PptxError("missing-presentation") }
        let rels = try relationships(presentation)
        var found: PptxBaseline?
        for ref in root.child("custDataLst")?.elements ?? [] where ref.localName == "custData" && ref.uri == pptxP {
            let path = try related(presentation, ref.relationshipID.flatMap { rels[$0] }, "customXml")
            let carrier = try xml(path)
            guard carrier.localName == "baseline", carrier.uri == pptxBaseline else { continue }
            guard found == nil else { throw PptxError("multiple-baselines") }
            guard carrier.attr("version") == "1", carrier.attr("encoding") == "base64",
                  carrier.elements.isEmpty, let bytes = Data(base64Encoded: carrier.stringValue) else {
                throw PptxError("invalid-baseline")
            }
            let candidate = try PptxBaseline(bytes)
            guard candidate.digest == carrier.attr("sha256") else { throw PptxError("baseline-digest-mismatch") }
            found = candidate
        }
        if let found, let supplied, found.payload != supplied.payload { throw PptxError("baseline-digest-mismatch") }
        guard let verified = found ?? supplied, found != nil || !selection.isEmpty else {
            throw PptxError("matching-baseline-required")
        }
        var bindings = [String: PptxBinding]()
        var sheets = [String: String]()
        var slideRoots = [PptxElement]()
        for ref in root.child("sldIdLst")?.elements ?? [] where ref.localName == "sldId" && ref.uri == pptxP {
            let slide = try related(presentation, ref.relationshipID.flatMap { rels[$0] }, "slide")
            let slideRoot = try xml(slide)
            slideRoots.append(slideRoot)
            let props = slideRoot.descendants("nvPr")
            guard props.contains(where: { $0.child("custDataLst")?.child("tags") != nil }) else { continue }
            let slideRels = try relationships(slide)
            for node in props {
                guard let tag = node.child("custDataLst")?.child("tags") else { continue }
                let tagPath = try related(slide, tag.relationshipID.flatMap { slideRels[$0] }, "tags")
                let entries = try xml(tagPath).elements.filter { $0.localName == "tag" && $0.uri == pptxP }
                var tags = [String: String]()
                for entry in entries {
                    guard let name = entry.attr("name"), let value = entry.attr("val"), tags[name] == nil else {
                        throw PptxError("object-identity-mismatch")
                    }
                    tags[name] = value
                }
                tags = tags.filter { $0.key.hasPrefix("SCJSON_") }
                guard !tags.isEmpty else { continue }
                guard tags["SCJSON_INSTANCE"] == verified.instance else { throw PptxError("export-instance-mismatch") }
                guard tags["SCJSON_BASELINE"] == verified.digest else { throw PptxError("baseline-digest-mismatch") }
                let key = tags["SCJSON_OBJECT"] ?? ""
                guard bindings[key] == nil else { throw PptxError("duplicate-object") }
                guard tags == (try verified.tags(key)), let descriptor = verified.objects[key],
                      let view = descriptor["view"] as? String, let logical = descriptor["sheet"] as? String,
                      let native = node.parent, native.child("cNvPr")?.attr("id") != nil,
                      let shape = native.parent else { throw PptxError("object-identity-mismatch") }
                let sheet = view + "|" + logical
                guard sheets[sheet] == nil || sheets[sheet] == slide else { throw PptxError("split-sheet") }
                sheets[sheet] = slide
                bindings[key] = PptxBinding(shape: shape, slide: slide, descriptor: descriptor)
            }
        }
        let required = selection.isEmpty ? verified.available : Set(selection)
        guard required.isSubset(of: verified.available), required == Set(bindings.keys) else {
            throw PptxError("requested-scope-mismatch")
        }
        baseline = verified
        attached = found != nil
        scope = selection.isEmpty ? verified.scope : "selected"
        self.bindings = bindings
        self.slideRoots = slideRoots
    }
}
