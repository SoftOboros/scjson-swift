// Compares native PowerPoint geometry with its exported SCJSON layout baseline.
// Part of scjson, developed by Softoboros Technology Inc. BSD 1-Clause.

import Foundation

private struct PptxMatrix {
    var a = 1.0, b = 0.0, c = 0.0, d = 1.0, x = 0.0, y = 0.0

    static func * (lhs: Self, rhs: Self) -> Self {
        let position = lhs.map(PptxPoint(rhs.x, rhs.y))
        return Self(a: lhs.a * rhs.a + lhs.c * rhs.b, b: lhs.b * rhs.a + lhs.d * rhs.b,
                    c: lhs.a * rhs.c + lhs.c * rhs.d, d: lhs.b * rhs.c + lhs.d * rhs.d, x: position.x, y: position.y)
    }

    func map(_ p: PptxPoint) -> PptxPoint { PptxPoint(a * p.x + c * p.y + x, b * p.x + d * p.y + y) }

    func inverse() throws -> Self {
        let determinant = a * d - b * c
        guard abs(determinant) > 1e-12 else { throw PptxError("Singular sheet frame.") }
        let inverse = Self(a: d / determinant, b: -b / determinant, c: -c / determinant, d: a / determinant)
        let origin = inverse.map(PptxPoint(-x, -y))
        return Self(a: inverse.a, b: inverse.b, c: inverse.c, d: inverse.d, x: origin.x, y: origin.y)
    }
}

struct PptxReview {
    struct Field {
        let chart: String
        let kind: String
        let owner: [Any]
        let name: String
        var report: PptxObject { ["chart": chart, "kind": kind, "owner": owner, "name": name] }
        var key: Data { (try? pptxJSONData(report)) ?? Data() }
    }

    struct Change {
        let field: Field
        let before: Any?
        let after: Any
        let seed: PptxObject?
    }

    private struct Reading {
        let field: Field
        let actual: Any
        let expected: Any
        let physical: Bool
        let seed: PptxObject?
    }

    private let chart: PptxObject
    private let inspection: PptxInspection
    private let conflicts: [PptxObject]
    private let diagnostics: [String]
    let changes: [Change]
    var report: PptxObject {
        ["views": inspection.baseline.views, "scope": inspection.scope,
         "changes": changes.enumerated().map { index, row -> PptxObject in
             ["id": index + 1, "field": row.field.report, "before": row.before ?? NSNull(), "after": row.after]
         }, "conflicts": conflicts, "diagnostics": diagnostics]
    }

    init(_ inspection: PptxInspection, original: PptxObject, current: PptxObject) throws {
        self.inspection = inspection
        chart = current
        if !Self.equal(Self.behavior(original, kind: "root"), Self.behavior(current, kind: "root")) {
            changes = []
            conflicts = []
            diagnostics = ["Stale chart behavior for \(inspection.baseline.chart)."]
            return
        }
        let observations = inspection.baseline.observations
        var notes = [String](), disputed = [PptxObject](), edits = [Change]()
        var frames = [String: PptxMatrix](), invalidFrames = Set<String>()
        let bindings = inspection.bindings.sorted { $0.key < $1.key }
        for (key, binding) in bindings where observations[key]?["kind"] as? String == "frame" {
            let sheet = Self.sheet(binding)
            do {
                guard frames[sheet] == nil, !invalidFrames.contains(sheet),
                      let dimensions = observations[key]?["dimensions"] as? [Double],
                      dimensions.count == 2, dimensions.allSatisfy({ $0 > 0 }) else {
                    throw PptxError("Invalid or duplicate sheet frame.")
                }
                let (matrix, width, height) = try Self.native(binding.shape)
                frames[sheet] = try (matrix * PptxMatrix(a: width / dimensions[0], d: height / dimensions[1])).inverse()
            } catch {
                invalidFrames.insert(sheet)
                frames[sheet] = nil
                notes.append("\(key): \(error.localizedDescription)")
            }
        }
        var byField = [Data: [Reading]](), order = [Data]()
        for (key, binding) in bindings {
            guard let observation = observations[key], observation["kind"] as? String != "frame" else { continue }
            do {
                guard let frame = frames[Self.sheet(binding)] else { throw PptxError("An intact sheet frame is required.") }
                var issues = [String]()
                let readings = try Self.measure(binding, observation, frame, issues: &issues)
                notes.append(contentsOf: issues.map { "\(key): \($0)" })
                for reading in readings where !Self.equal(reading.actual, reading.expected, physical: reading.physical) {
                    let field = reading.field.key
                    if byField[field] == nil { order.append(field) }
                    byField[field, default: []].append(reading)
                }
            } catch {
                notes.append("\(key): \(error.localizedDescription)")
            }
        }
        for id in order {
            guard let readings = byField[id], let candidate = readings.first(where: { !$0.physical }) ?? readings.first else {
                continue
            }
            let field = candidate.field
            do {
                let baseline = try Self.saved(original, field)
                let existing = try Self.saved(current, field)
                if ["route", "tag", "label"].contains(field.kind) { try Self.branchIdentity(original, current, field) }
                let mismatch = readings.contains { !Self.equal($0.actual, candidate.actual, physical: $0.physical || candidate.physical) }
                if !mismatch && Self.equal(candidate.actual, existing, physical: candidate.physical) { continue }
                if mismatch || !Self.equal(existing, baseline) {
                    notes.append(mismatch ? "Conflicting edits between views." : "Position changed in both the chart and deck.")
                    disputed.append(["field": field.report, "chart_value": existing ?? NSNull(),
                                      "deck_values": readings.map(\.actual)])
                    continue
                }
                let change = Change(field: field, before: existing, after: candidate.actual, seed: candidate.seed)
                _ = try Self.write(current, change)
                edits.append(change)
            } catch {
                notes.append("\(field.kind) \(field.name): \(error.localizedDescription)")
            }
        }
        changes = edits
        conflicts = disputed
        diagnostics = notes
    }

    /// Apply the explicitly selected layout fields, leaving all other chart keys untouched.
    func apply(_ selected: Set<Int>) throws -> PptxObject {
        try changes.enumerated().reduce(chart) { chart, entry in
            selected.contains(entry.offset + 1) ? try Self.write(chart, entry.element) : chart
        }
    }

    private static func equal(_ lhs: Any?, _ rhs: Any?, physical: Bool = false) -> Bool {
        if lhs == nil || rhs == nil { return lhs == nil && rhs == nil }
        if let lhs = lhs as? PptxObject, let rhs = rhs as? PptxObject {
            return Set(lhs.keys) == Set(rhs.keys) && lhs.allSatisfy { equal($0.value, rhs[$0.key], physical: physical) }
        }
        if let lhs = lhs as? [Any], let rhs = rhs as? [Any] {
            return lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { equal($0.0, $0.1, physical: physical) }
        }
        if !(lhs is String), !(rhs is String), let lhs = pptxNumber(lhs), let rhs = pptxNumber(rhs) {
            return abs(lhs - rhs) <= (physical ? (0.01 / 0.75) : 0)
        }
        let flags: JSONSerialization.WritingOptions = [.fragmentsAllowed, .sortedKeys]
        guard let lhs = lhs, let rhs = rhs, let left = try? JSONSerialization.data(withJSONObject: lhs, options: flags),
              let right = try? JSONSerialization.data(withJSONObject: rhs, options: flags) else { return false }
        return left == right
    }

    private static func sheet(_ binding: PptxBinding) -> String {
        [binding.slide, binding.descriptor["view"] as? String ?? "", binding.descriptor["sheet"] as? String ?? ""]
            .joined(separator: "\u{0}")
    }

    private static func numeric(_ node: PptxElement, _ name: String) throws -> Double {
        guard let text = node.attr(name), let value = Int64(text) else { throw PptxError("Invalid native \(name).") }
        return Double(value)
    }

    private static func transform(_ shape: PptxElement, group: Bool) throws -> (PptxMatrix, Double, Double) {
        guard let node = shape.child("spPr")?.child("xfrm", pptxA)
            ?? shape.child("grpSpPr")?.child("xfrm", pptxA) ?? shape.child("xfrm") else {
            throw PptxError("Missing native object transform.")
        }
        func pair(_ child: String, _ key: String, _ other: String) throws -> (Double, Double) {
            guard let element = node.child(child, pptxA) else { throw PptxError("Missing native \(child).") }
            return try (numeric(element, key) / pptxEMU, numeric(element, other) / pptxEMU)
        }
        let (x, y) = try pair("off", "x", "y"), (w, h) = try pair("ext", "cx", "cy")
        let radians = (Double(node.attr("rot") ?? "") ?? 0) / 60000 * .pi / 180
        let tx = ["1", "true"].contains(node.attr("flipH") ?? "") ? -1.0 : 1.0
        let ty = ["1", "true"].contains(node.attr("flipV") ?? "") ? -1.0 : 1.0
        let a = cos(radians) * tx, b = sin(radians) * tx, c = -sin(radians) * ty, d = cos(radians) * ty
        var matrix = PptxMatrix(a: a, b: b, c: c, d: d, x: x + (w - a * w - c * h) / 2, y: y + (h - b * w - d * h) / 2)
        if group {
            let (u, v) = try pair("chOff", "x", "y"), (cw, ch) = try pair("chExt", "cx", "cy")
            guard cw > 0, ch > 0 else { throw PptxError("Singular enclosing group.") }
            matrix = matrix * PptxMatrix(a: w / cw, d: h / ch, x: -u * w / cw, y: -v * h / ch)
        }
        return (matrix, w, h)
    }

    private static func native(_ shape: PptxElement) throws -> (PptxMatrix, Double, Double) {
        let (base, w, h) = try transform(shape, group: false)
        var matrix = base
        var parent = shape.parent
        while let item = parent, item.localName == "grpSp", item.uri == pptxP {
            matrix = try transform(item, group: true).0 * matrix
            parent = item.parent
        }
        return (matrix, w, h)
    }

    private static func cell(_ node: PptxElement) -> String {
        node.descendants("t", pptxA).map(\.stringValue).joined()
    }

    private static func measure(_ binding: PptxBinding, _ observation: PptxObject, _ frame: PptxMatrix,
                                issues: inout [String]) throws -> [Reading] {
        guard let host = binding.descriptor["host"] as? PptxObject, let chart = binding.descriptor["chart"] as? String,
              let kind = observation["kind"] as? String, let values = observation["values"] as? PptxObject else {
            throw PptxError("Invalid layout observation.")
        }
        if let caption = values["caption"] as? String, cell(binding.shape) != caption { issues.append("Chart-derived caption changed.") }
        if kind == "caption" { return [] }
        let (matrix, width, height) = try native(binding.shape)
        let local = frame * matrix
        let seed = observation["seed"] as? PptxObject
        func reading(_ kind: String, _ owner: [Any], _ name: String, _ actual: Any, _ expected: Any,
                     physical: Bool = true) -> Reading {
            Reading(field: Field(chart: chart, kind: kind, owner: owner, name: name), actual: actual,
                    expected: expected, physical: physical, seed: seed)
        }
        let branch: [Any] = ["source", "transition", "target", "target_id", "direction"].map { host[$0] ?? NSNull() }
        if kind == "route" {
            let paths = binding.shape.descendants("path", pptxA)
            guard paths.count == 1, let path = paths.first else { throw PptxError("Expected one editable freeform path.") }
            let pathWidth = try numeric(path, "w"), pathHeight = try numeric(path, "h")
            guard pathWidth > 0, pathHeight > 0,
                  let expected = values["points"] as? PptxObject,
                  path.elements.map(\.localName) == values["commands"] as? [String] else {
                throw PptxError("The route changes its segment sequence.")
            }
            let operations = ["moveTo": ["start"], "lnTo": ["end"], "cubicBezTo": ["first", "second", "end"]]
            var points = [Reading]()
            for (index, command) in path.elements.enumerated() {
                guard command.uri == pptxA, let names = operations[command.localName],
                      names.count == command.elements.count, (index == 0) == (command.localName == "moveTo") else {
                    throw PptxError("Unsupported freeform segment sequence.")
                }
                for (name, point) in zip(names, command.elements) {
                    let prefix = index == 0 ? name : "\(index - 1).\(name)"
                    let actual = try local.map(PptxPoint(numeric(point, "x") * width / pathWidth,
                                                        numeric(point, "y") * height / pathHeight))
                    for axis in ["x", "y"] {
                        let key = prefix + "." + axis
                        guard let old = expected[key] else { throw PptxError("Unknown route control point.") }
                        points.append(reading(kind, branch, key, axis == "x" ? actual.x : actual.y, old))
                    }
                }
            }
            return points
        }
        let sx = hypot(local.a, local.b), sy = hypot(local.c, local.d)
        let angle = (pptxNumber(values["rotation"]) ?? 0) * .pi / 180
        let orientation = [abs(local.a / sx - cos(angle)), abs(local.b / sx - sin(angle)),
                           abs(local.c / sy + sin(angle)), abs(local.d / sy - cos(angle))]
        guard sx > 0, sy > 0, orientation.allSatisfy({ $0 <= 1e-6 }) else {
            throw PptxError("The object changes orientation relative to its sheet.")
        }
        let origin = PptxPoint(local.x + (local.a * width + local.c * height - sx * width) / 2,
                               local.y + (local.b * width + local.d * height - sy * height) / 2)
        if let size = values["size"] as? [Double], !equal([width * sx, height * sy], size, physical: true) {
            throw PptxError("The object changes size relative to its sheet.")
        }
        if kind == "table" {
            let tables = binding.shape.descendants("tbl", pptxA)
            guard tables.count == 1, let table = tables.first, let grid = table.child("tblGrid", pptxA),
                  let tableID = host["table"] as? String else { throw PptxError("Expected one editable native table.") }
            let widths = try grid.elements.map { try numeric($0, "w") / pptxEMU * sx }
            var rows = [String: [String]](), heights = [String: Double](), order = [String]()
            for element in table.elements where element.localName == "tr" && element.uri == pptxA {
                let cells = element.elements.filter { $0.localName == "tc" && $0.uri == pptxA }.map(cell)
                guard cells.count == widths.count, let id = cells.first, !id.isEmpty,
                      rows[id] == nil else { throw PptxError("Missing or duplicate native table row identity.") }
                rows[id] = cells
                heights[id] = try numeric(element, "h") / pptxEMU * sy
                order.append(id)
            }
            guard let expectedOrder = values["row_order"] as? [String], Set(order) == Set(expectedOrder),
                  widths.count == (values["column_widths"] as? [Double])?.count else {
                throw PptxError("The native table no longer covers the reviewed rows and columns.")
            }
            let captions = observation["captions"] as? [String: [String: String]] ?? [:]
            for (id, columns) in captions {
                guard let row = rows[id] else { throw PptxError("Unknown table row identity.") }
                if columns.contains(where: { key, value in
                    guard let index = Int(key), row.indices.contains(index) else { return true }
                    return row[index] != value
                }) { issues.append("Chart-derived table text changed in \(id).") }
            }
            let actual: [(String, Any)] = [("origin", origin.json), ("row_order", order),
                                           ("column_widths", widths), ("row_heights", heights)]
            var readings = actual.compactMap { name, value -> Reading? in
                guard let expected = values[name] else { return nil }
                return reading("table", [tableID], name, value, expected, physical: name != "row_order")
            }
            for mapping in observation["coordinate_cells"] as? [PptxObject] ?? [] {
                guard let id = mapping["row"] as? String, let row = rows[id], let col = mapping["column"] as? Int,
                      row.indices.contains(col), let axis = mapping["axis"] as? String,
                      let path = mapping["state"] as? [String], let expected = pptxNumber(mapping["baseline"]) else {
                    throw PptxError("Invalid coordinate cell mapping.")
                }
                guard let value = pptxNumber(row[col]) else { issues.append("Invalid \(axis) coordinate in row \(id)."); continue }
                readings.append(reading("state", path, axis, value, expected, physical: false))
            }
            return readings
        }
        let owner = kind == "state" ? host["state"] as? [String] ?? [] : branch
        let axes = kind == "state" ? values["axes"] as? [String] ?? ["x", "y"] : ["x", "y"]
        return axes.compactMap { axis in
            guard let expected = (values["origin"] as? PptxObject)?[axis], let value = origin.json[axis] else { return nil }
            return reading(kind, owner, axis, value, expected)
        }
    }

    private static func state(_ chart: PptxObject, _ path: [String],
                              _ edit: (PptxObject) throws -> PptxObject) throws -> PptxObject {
        guard let part = path.first else { return try edit(chart) }
        let matches = pptxChildren(chart).filter { child in
            let id = child.raw["id"] as? String
            return id == part || ((id?.isEmpty ?? true) && part == "@\(child.kind):\(child.index)")
        }
        guard matches.count == 1, let child = matches.first,
              var siblings = chart[child.kind] as? [PptxObject] else {
            throw PptxError("State identity is missing or ambiguous: \(part).")
        }
        siblings[child.index] = try state(child.raw, Array(path.dropFirst()), edit)
        var result = chart
        result[child.kind] = siblings
        return result
    }

    private static func branch(_ chart: PptxObject, _ field: Field,
                               _ edit: (PptxObject, String, String) throws -> PptxObject) throws -> PptxObject {
        guard field.owner.count == 5, let source = field.owner[0] as? [String],
              let index = field.owner[1] as? Int, let targetIndex = field.owner[2] as? Int,
              let target = field.owner[3] as? String, let direction = field.owner[4] as? String,
              ["local", "outgoing", "incoming"].contains(direction) else { throw PptxError("Invalid branch identity.") }
        return try state(chart, source) { state in
            var state = state
            guard var transitions = state["transition"] as? [PptxObject], transitions.indices.contains(index),
                  let targets = transitions[index]["target"] as? [String], targets.indices.contains(targetIndex),
                  targets[targetIndex] == target, targets.filter({ $0 == target }).count == 1 else {
                throw PptxError("Ambiguous transition target mapping.")
            }
            transitions[index] = try edit(transitions[index], target, direction)
            state["transition"] = transitions
            return state
        }
    }

    private static func behavior(_ value: PptxObject, kind: String) -> PptxObject {
        var result = value
        if var attributes = result["other_attributes"] as? PptxObject {
            let layout: Set<String>
            switch kind {
            case "root": layout = ["pptx_table_layout"]
            case "transition": layout = ["transition_drawing"]
            default: layout = ["position", "position_x", "position_y", "positionx", "positiony",
                               "istate:position_x", "istate:position_y", "istate:positionx", "istate:positiony"]
            }
            attributes = attributes.filter { !layout.contains($0.key.lowercased()) }
            result["other_attributes"] = attributes.isEmpty ? nil : attributes
        }
        for child in ["state", "parallel", "history", "final", "transition"] {
            if let children = result[child] as? [PptxObject] {
                result[child] = children.map { behavior($0, kind: child) }
            }
        }
        return result
    }

    private static func branchIdentity(_ original: PptxObject, _ current: PptxObject, _ field: Field) throws {
        guard field.owner.count == 5, let path = field.owner[0] as? [String], let index = field.owner[1] as? Int else {
            throw PptxError("Invalid transition identity.")
        }
        var siblings = [PptxObject]()
        _ = try state(original, path) { node in siblings = node["transition"] as? [PptxObject] ?? []; return node }
        guard siblings.indices.contains(index) else { throw PptxError("Invalid transition identity.") }
        let fingerprint = behavior(siblings[index], kind: "transition")
        let matches = siblings.indices.filter { equal(behavior(siblings[$0], kind: "transition"), fingerprint) }
        if matches.count > 1 {
            _ = try state(current, path) { node in
                let peers = node["transition"] as? [PptxObject] ?? []
                guard matches.allSatisfy({ peers.indices.contains($0) && equal(siblings[$0], peers[$0]) }) else {
                    throw PptxError("Ambiguous transition order for indistinguishable siblings.")
                }
                return node
            }
        }
        if field.kind == "route" {
            func order(_ chart: PptxObject) throws -> [String] {
                var order = [String]()
                _ = try branch(chart, field) { transition, target, direction in
                    let half = try drawingPart(transition, target, direction, seed: nil).part
                    let path = half["path"] as? PptxObject
                    order = (path?["segments"] as? [PptxObject] ?? []).compactMap { $0["kind"] as? String }
                    return transition
                }
                return order
            }
            guard try order(original) == order(current) else { throw PptxError("The current chart changes the route segment sequence.") }
        }
    }

    private static func attrs(_ object: PptxObject, _ key: String, _ value: Any) -> PptxObject {
        var result = object, attributes = object["other_attributes"] as? PptxObject ?? [:]
        let original = attributes.keys.sorted().first { $0.lowercased() == key.lowercased() } ?? key
        attributes[original] = value
        result["other_attributes"] = attributes
        return result
    }

    private static func drawingPart(_ transition: PptxObject, _ target: String, _ direction: String,
                                    seed: PptxObject?) throws -> (drawing: PptxObject, branches: [PptxObject], index: Int, part: PptxObject) {
        let drawing = pptxMetadata(transition, "transition_drawing") ?? ["version": 1, "branches": []]
        var branches = drawing["branches"] as? [PptxObject] ?? []
        let matches = branches.indices.filter { branches[$0]["target"] as? String == target }
        guard matches.count <= 1 else { throw PptxError("Expected one drawing branch per target.") }
        let index = matches.first ?? branches.count
        if index == branches.count { branches.append(["target": target]) }
        if let sheets = seed?["sheets"] as? PptxObject {
            for (key, sheet) in sheets {
                if branches[index][key] == nil { branches[index][key] = ["sheet": sheet] }
                let existing = branches[index][key] as? PptxObject
                guard equal(existing?["sheet"], sheet), !(sheets.count > 1 && branches[index]["local"] != nil) else {
                    throw PptxError("The authored drawing uses another sheet.")
                }
            }
        }
        return (drawing, branches, index, branches[index][direction] as? PptxObject ?? [:])
    }

    private static func geometry(_ half: PptxObject, _ field: Field, seed: PptxObject?,
                                 _ edit: (PptxObject) throws -> PptxObject) throws -> PptxObject {
        var half = half
        let initial = seed?["geometry"] as? PptxObject ?? [:]
        if field.kind == "label" {
            half["label"] = try edit(half["label"] as? PptxObject ?? initial)
        } else if field.kind == "tag" {
            var tag = half["tag"] as? PptxObject ?? initial
            tag["origin"] = try edit(tag["origin"] as? PptxObject ?? [:])
            half["tag"] = tag
        } else {
            var path = half["path"] as? PptxObject ?? initial
            let components = field.name.split(separator: ".").map(String.init)
            if components.count == 2 {
                path[components[0]] = try edit(path[components[0]] as? PptxObject ?? [:])
            } else if components.count == 3, let index = Int(components[0]),
                      var segments = path["segments"] as? [PptxObject], segments.indices.contains(index) {
                segments[index][components[1]] = try edit(segments[index][components[1]] as? PptxObject ?? [:])
                path["segments"] = segments
            } else if seed != nil { throw PptxError("Missing route control point.") }
            half["path"] = path
        }
        return half
    }

    private static func saved(_ chart: PptxObject, _ field: Field) throws -> Any? {
        var value: Any?
        if field.kind == "state" {
            guard let path = field.owner as? [String], !path.isEmpty else { throw PptxError("Invalid state identity.") }
            _ = try state(chart, path) { node in value = pptxCoordinate(node, field.name).flatMap { pptxNumber($0.1) }; return node }
        } else if field.kind == "table" {
            guard let id = field.owner.first as? String else { throw PptxError("Invalid table identity.") }
            let tables = pptxMetadata(chart, "pptx_table_layout")?["tables"] as? [String: PptxObject]
            value = tables?[id]?[field.name]
        } else {
            _ = try branch(chart, field) { transition, target, direction in
                let record = try drawingPart(transition, target, direction, seed: nil)
                _ = try geometry(record.part, field, seed: nil) { point in
                    value = pptxNumber(point[field.name.split(separator: ".").last.map(String.init) ?? ""])
                    return point
                }
                return transition
            }
        }
        return value
    }

    private static func write(_ chart: PptxObject, _ change: Change) throws -> PptxObject {
        let field = change.field
        if field.kind == "state" {
            guard let path = field.owner as? [String], !path.isEmpty, let value = pptxNumber(change.after) else {
                throw PptxError("Invalid state coordinate.")
            }
            return try state(chart, path) { node in
                let existing = pptxCoordinate(node, field.name)
                return attrs(node, existing?.0 ?? "position_" + field.name,
                             existing?.1 is NSNumber ? value as Any : PptxScene.plain(value))
            }
        }
        if field.kind == "table" {
            guard let id = field.owner.first as? String else { throw PptxError("Invalid table identity.") }
            var layout = pptxMetadata(chart, "pptx_table_layout") ?? ["version": 1]
            var tables = layout["tables"] as? [String: PptxObject] ?? [:]
            tables[id, default: [:]][field.name] = change.after
            layout["tables"] = tables
            return try attrs(chart, "pptx_table_layout", String(decoding: pptxJSONData(layout), as: UTF8.self))
        }
        return try branch(chart, field) { transition, target, direction in
            var record = try drawingPart(transition, target, direction, seed: change.seed)
            let axis = field.name.split(separator: ".").last.map(String.init) ?? ""
            record.branches[record.index][direction] = try geometry(record.part, field, seed: change.seed) { point in
                var result = point
                result[axis] = change.after
                return result
            }
            record.drawing["branches"] = record.branches
            return try attrs(transition, "transition_drawing", String(decoding: pptxJSONData(record.drawing), as: UTF8.self))
        }
    }
}
