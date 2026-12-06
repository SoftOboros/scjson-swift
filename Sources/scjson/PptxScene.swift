// Maps ordered SCJSON states and transition branches to editable slide objects.
// Part of scjson, developed by Softoboros Technology Inc. BSD 1-Clause.

import Foundation

struct PptxPoint {
    var x: Double
    var y: Double
    var json: PptxObject { ["x": x, "y": y] }

    init(_ x: Double, _ y: Double) { self.x = x; self.y = y }

    init?(_ value: Any?) {
        guard let object = value as? PptxObject,
              let x = pptxNumber(object["x"]), let y = pptxNumber(object["y"]) else { return nil }
        self.init(x, y)
    }
}

struct PptxRect {
    var origin: PptxPoint
    var width: Double
    var height: Double
    var rotation: Double = 0

    var json: PptxObject {
        ["origin": origin.json, "width": width, "height": height, "rotation": rotation]
    }
}

struct PptxRouteCommand {
    let operation: String
    let points: [(String, PptxPoint)]
}

struct PptxMark {
    let id: String
    let role: String
    let host: PptxObject
    let observation: PptxObject
    let box: PptxRect
    var caption = ""
    var style = ""
    var pair: String?
    var link: String?
    var commands: [PptxRouteCommand] = []
    var rows: [[String]] = []
}

final class PptxSheet {
    let key: String
    let view: String
    let title: String
    let owner: String?
    var marks: [PptxMark] = []
    var inputCount = 0
    var outputCount = 0

    init(_ key: String, _ view: String, _ title: String, owner: String? = nil) {
        self.key = key
        self.view = view
        self.title = title
        self.owner = owner
    }
}

private final class PptxState {
    let key: String
    let path: [String]
    let kind: String
    let raw: PptxObject
    let sheet: PptxSheet
    let origin: PptxPoint
    var detail: PptxSheet?
    var table: PptxSheet?
    var axes: [String] = []
    var name: String { path.last ?? key }

    init(_ key: String, _ path: [String], _ kind: String, _ raw: PptxObject, _ sheet: PptxSheet, _ fallback: PptxPoint) {
        self.key = key
        self.path = path
        self.kind = kind
        self.raw = raw
        self.sheet = sheet
        let x = pptxCoordinate(raw, "x").flatMap { pptxNumber($0.1) }
        let y = pptxCoordinate(raw, "y").flatMap { pptxNumber($0.1) }
        origin = PptxPoint(x ?? fallback.x, y ?? fallback.y)
        if x != nil { axes.append("x") }
        if y != nil { axes.append("y") }
    }
}

struct PptxChild {
    let kind: String
    let index: Int
    let raw: PptxObject
}

func pptxChildren(_ owner: PptxObject) -> [PptxChild] {
    let kinds = ["state", "parallel", "final", "history"]
    let order = (owner["state_order"] as? [String] ?? []).filter(kinds.contains)
    let states = Dictionary(uniqueKeysWithValues: kinds.map { ($0, owner[$0] as? [PptxObject] ?? []) })
    var offsets = [String: Int]()
    var children = [PptxChild]()
    for kind in order + kinds.flatMap({ Array(repeating: $0, count: states[$0]?.count ?? 0) }) {
        let next = offsets[kind, default: 0]
        guard let values = states[kind], values.indices.contains(next) else { continue }
        children.append(PptxChild(kind: kind, index: next, raw: values[next]))
        offsets[kind] = next + 1
    }
    return children
}

func pptxCoordinate(_ state: PptxObject, _ axis: String) -> (String, Any)? {
    let aliases = ["position_" + axis, "position" + axis, "istate:position_" + axis, "istate:position" + axis]
    let attrs = state["other_attributes"] as? PptxObject ?? [:]
    for key in aliases {
        if let value = attrs[key] { return (key, value) }
        if let original = attrs.keys.sorted().first(where: { $0.lowercased() == key }), let value = attrs[original] {
            return (original, value)
        }
    }
    return nil
}

func pptxMetadata(_ owner: PptxObject, _ field: String) -> PptxObject? {
    let attrs = owner["other_attributes"] as? PptxObject ?? [:]
    guard let key = attrs.keys.first(where: { $0.caseInsensitiveCompare(field) == .orderedSame }),
          let text = attrs[key] as? String else { return nil }
    return try? pptxJSON(Data(text.utf8))
}

final class PptxScene {
    static let width = 1120.0
    static let height = 590.0
    static let views = ["tabular": ["TABULAR"], "bubble": ["BUBBLE"], "both": ["TABULAR", "BUBBLE"]]
    static let columns: [Double] = [76, 186, 68, 68, 135, 158, 181]
    private static let header = ["ID", "State / source", "X", "Y", "Event / kind", "Guard", "Target / invoke"]
    private static let stateWidth = 178.0
    private static let stateHeight = 64.0

    let views: [String]
    let title: String
    private(set) var pairs = [String: [String]]()
    private var states = [PptxState]()
    private var tableSheets = [PptxSheet]()
    private var bubbleSheets = [PptxSheet]()
    var sheets: [PptxSheet] { tableSheets + (views.contains("BUBBLE") ? bubbleSheets : []) }

    private struct Branch {
        let state: PptxState
        let ordinal: Int
        let targetIndex: Int
        let target: String
        let transition: PptxObject

        func host(_ direction: String) -> PptxObject {
            ["source": state.path, "transition": ordinal, "target": targetIndex,
             "target_id": target, "direction": direction]
        }
    }

    init(_ document: PptxObject, view: String) throws {
        guard let views = Self.views[view] else { throw PptxError("invalid-view") }
        self.views = views
        title = Self.clean(document["name"] as? String ?? "Statechart")
        let overview = PptxSheet("B-001", "BUBBLE", title + " · Overview")
        bubbleSheets.append(overview)
        try index(document, path: [], sheet: overview, depth: 0)
        if views.contains("TABULAR") { tables(document) }
        if views.contains("BUBBLE") { try bubbles() }
        for sheet in sheets {
            let frame = PptxMark(id: "FRAME-" + sheet.key, role: "FRAME", host: ["frame": sheet.key],
                                 observation: ["kind": "frame", "dimensions": [Self.width, Self.height]],
                                 box: PptxRect(origin: PptxPoint(0, 0), width: Self.width, height: Self.height))
            sheet.marks.insert(frame, at: 0)
        }
    }

    private static func clean(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    private func index(_ owner: PptxObject, path: [String], sheet: PptxSheet, depth: Int) throws {
        guard depth < 64 else { throw PptxError("chart-depth-limit") }
        for (slot, child) in pptxChildren(owner).enumerated() {
            let key = String(format: "S-%03d", states.count + 1)
            let id = child.raw["id"] as? String
            let name = id.flatMap { $0.isEmpty ? nil : $0 } ?? "@\(child.kind):\(child.index)"
            let fallback = PptxPoint(100 + Double(slot % 4) * 235, 110 + Double(slot / 4) * 120)
            let state = PptxState(key, path + [name], child.kind, child.raw, sheet, fallback)
            states.append(state)
            if !pptxChildren(child.raw).isEmpty {
                let detail = PptxSheet(String(format: "B-%03d", bubbleSheets.count + 1), "BUBBLE",
                                       title + " · " + state.path.joined(separator: " / "), owner: name)
                bubbleSheets.append(detail)
                state.detail = detail
                try index(child.raw, path: state.path, sheet: detail, depth: depth + 1)
            }
        }
    }

    private func target(_ branch: Branch) -> PptxState? {
        let matches = states.filter { $0.name == branch.target }
        let same = matches.filter { $0.sheet === branch.state.sheet }
        return same.count == 1 ? same.first : (matches.count == 1 ? matches.first : nil)
    }

    private func branches(_ state: PptxState, _ ordinal: Int, _ transition: PptxObject) -> [Branch] {
        let targets = transition["target"] as? [String]
            ?? (transition["target"] as? String)?.split(whereSeparator: \.isWhitespace).map(String.init) ?? []
        return targets.enumerated().map {
            Branch(state: state, ordinal: ordinal, targetIndex: $0.offset, target: $0.element, transition: transition)
        }
    }

    private func event(_ transition: PptxObject) -> String {
        if let event = transition["event"] as? String, !event.isEmpty { return Self.clean(event) }
        if let events = transition["event"] as? [String], !events.isEmpty { return events.joined(separator: " ") }
        return "Eventless"
    }

    private func invocation(_ value: PptxObject) -> String {
        let pieces = ["id", "src", "srcexpr", "type"].compactMap { value[$0] as? String }
        return pieces.isEmpty ? "inline" : Self.clean(pieces.joined(separator: " · "))
    }

    private func tables(_ document: PptxObject) {
        var rows = [(cells: [String], state: PptxState?, branches: [Branch])]()
        var deferred = [(PptxSheet, String, Branch)]()
        for state in states {
            let path = Self.clean(state.path.joined(separator: " / "))
            let x = state.axes.contains("x") ? Self.plain(state.origin.x) : ""
            let y = state.axes.contains("y") ? Self.plain(state.origin.y) : ""
            rows.append(([state.key, path, x, y, state.kind, "", ""], state, []))
            for (ordinal, transition) in (state.raw["transition"] as? [PptxObject] ?? []).enumerated() {
                let targets = branches(state, ordinal, transition)
                let id = "T-\(state.key)-" + String(format: "%03d", ordinal + 1)
                let destination = targets.isEmpty ? "Stays" : targets.map(\.target).joined(separator: " ")
                let guardText = Self.clean(transition["cond"] as? String ?? "")
                rows.append(([id, path, "", "", event(transition), guardText, destination], nil, targets))
            }
            for (ordinal, value) in (state.raw["invoke"] as? [PptxObject] ?? []).enumerated() {
                rows.append((["I-\(state.key)-\(ordinal + 1)", path, "", "", "Invoke", "", invocation(value)], nil, []))
            }
        }
        let layouts = pptxMetadata(document, "pptx_table_layout")?["tables"] as? [String: PptxObject] ?? [:]
        for offset in stride(from: 0, to: max(1, rows.count), by: 12) {
            let key = String(format: "T-%03d", tableSheets.count + 1)
            let sheet = PptxSheet(key, "TABULAR", title + " · Transition table \(tableSheets.count + 1)")
            tableSheets.append(sheet)
            let page = rows.dropFirst(offset).prefix(12)
            var actual = [Self.header]
            var coordinateCells = [PptxObject]()
            var captions = [String: [String: String]]()
            for row in page {
                actual.append(row.cells)
                let rowID = row.cells[0]
                for branch in row.branches { deferred.append((sheet, rowID, branch)) }
                if let state = row.state {
                    state.table = sheet
                    for axis in state.axes {
                        let column = axis == "x" ? 2 : 3
                        coordinateCells.append(["row": rowID, "column": column, "axis": axis,
                                                "state": state.path, "baseline": row.cells[column]])
                    }
                }
            }
            var heights = Dictionary(uniqueKeysWithValues: actual.map { ($0[0], $0[0] == "ID" ? 34.0 : 44.0) })
            var widths = Self.columns
            let saved = layouts[key]
            let origin = PptxPoint(saved?["origin"]) ?? PptxPoint(0, 0)
            if let values = saved?["column_widths"] as? [Double], values.count == widths.count, values.allSatisfy({ $0 > 0 }) {
                widths = values
            }
            if let values = saved?["row_heights"] as? [String: Double],
               Set(values.keys) == Set(heights.keys), values.values.allSatisfy({ $0 > 0 }) { heights = values }
            if let order = saved?["row_order"] as? [String], order.count == actual.count, Set(order) == Set(heights.keys) {
                let inventory = Dictionary(uniqueKeysWithValues: actual.map { ($0[0], $0) })
                actual = order.compactMap { inventory[$0] }
            }
            for row in actual {
                captions[row[0]] = Dictionary(uniqueKeysWithValues: row.indices.dropFirst().compactMap { index in
                    if coordinateCells.contains(where: { $0["row"] as? String == row[0] && $0["column"] as? Int == index }) {
                        return nil
                    }
                    return (String(index), row[index])
                })
            }
            let values: PptxObject = ["origin": origin.json, "column_widths": widths,
                                      "row_heights": heights, "row_order": actual.map { $0[0] }]
            let box = PptxRect(origin: origin, width: widths.reduce(0, +), height: heights.values.reduce(0, +))
            let observation: PptxObject = ["kind": "table", "values": values,
                                           "coordinate_cells": coordinateCells, "captions": captions]
            sheet.marks.append(PptxMark(id: "GRID-" + key, role: "TABLE", host: ["table": key],
                                        observation: observation, box: box, rows: actual))
        }
        for (sheet, row, branch) in deferred {
            guard let end = target(branch), let destination = end.table, destination !== sheet else { continue }
            _ = pair(sheet, destination, branch, end: end, authored: nil, row: row)
        }
    }

    static func plain(_ value: Double) -> String {
        let text = String(format: "%.8f", locale: Locale(identifier: "en_US_POSIX"), value)
        return text.replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }

    private func bubbles() throws {
        for state in states {
            for (ordinal, transition) in (state.raw["transition"] as? [PptxObject] ?? []).enumerated() {
                let targets = branches(state, ordinal, transition)
                if targets.isEmpty {
                    caption(state.sheet, "STAY-\(state.key)-\(ordinal)", ["state": state.path, "transition": ordinal],
                            event(transition) + " · stays", PptxPoint(state.origin.x, state.origin.y + 69 + Double(ordinal) * 20))
                }
                for branch in targets {
                    guard let end = target(branch) else { continue }
                    let drawing = pptxMetadata(transition, "transition_drawing")
                    let authored = (drawing?["branches"] as? [PptxObject] ?? []).filter { $0["target"] as? String == end.name }
                    guard authored.count <= 1 else { throw PptxError("invalid-layout: duplicate drawing branch") }
                    let editable = targets.filter { $0.target == branch.target }.count == 1
                    try draw(branch, end: end, authored: authored.first, editable: editable)
                }
            }
            for (ordinal, value) in (state.raw["invoke"] as? [PptxObject] ?? []).enumerated() {
                caption(state.sheet, "INVOKE-\(state.key)-\(ordinal)", ["state": state.path, "invoke": ordinal],
                        "Invoke · " + invocation(value), PptxPoint(state.origin.x, state.origin.y + 87 + Double(ordinal) * 20))
            }
        }
        for state in states {
            let box = PptxRect(origin: state.origin, width: Self.stateWidth, height: Self.stateHeight)
            let name = Self.clean(state.name)
            var values = box.json
            values["axes"] = state.axes
            values["caption"] = name
            state.sheet.marks.append(PptxMark(id: state.key, role: "STATE", host: ["state": state.path],
                                             observation: ["kind": "state", "values": values],
                                             box: box, caption: name, style: state.kind, link: state.detail?.key))
        }
    }

    private func caption(_ sheet: PptxSheet, _ key: String, _ host: PptxObject, _ title: String, _ point: PptxPoint,
                         seed: PptxObject? = nil) {
        let box = PptxRect(origin: point, width: 220, height: 22)
        var values = box.json
        values["caption"] = title
        var observation: PptxObject = ["kind": seed == nil ? "caption" : "label", "values": values]
        observation["seed"] = seed
        sheet.marks.append(PptxMark(id: key, role: "LABEL", host: host, observation: observation, box: box,
                                    caption: title, style: "text"))
    }

    private func pair(_ source: PptxSheet, _ destination: PptxSheet, _ branch: Branch, end: PptxState,
                      authored: PptxObject?, row: String? = nil, sheets: PptxObject = [:],
                      editable: Bool = false) -> (PptxPoint, PptxPoint) {
        let medium = row == nil ? "B" : "T"
        let key = "PAIR-\(medium)-\(branch.state.key)-\(branch.ordinal)-\(branch.targetIndex)"
        pairs[key] = ["OUT-" + key, "IN-" + key]
        func tag(_ sheet: PptxSheet, _ peer: PptxSheet, incoming: Bool, title: String) -> PptxPoint {
            let direction = incoming ? "incoming" : "outgoing"
            let slot = incoming ? sheet.inputCount : sheet.outputCount
            if incoming { sheet.inputCount += 1 } else { sheet.outputCount += 1 }
            let part = authored?[direction] as? PptxObject
            let geometry = part?["tag"] as? PptxObject
            let width = max(1, pptxNumber(geometry?["width"]) ?? 142)
            let height = max(1, pptxNumber(geometry?["height"]) ?? 30)
            let x = incoming ? 14.0 : (row == nil ? 954.0 : 900.0)
            let point = PptxPoint(geometry?["origin"]) ?? PptxPoint(x, 50 + Double(slot) * 38)
            let box = PptxRect(origin: point, width: width, height: height, rotation: pptxNumber(geometry?["rotation"]) ?? 0)
            var host = branch.host(direction)
            host["row"] = row
            let text = Self.clean(title)
            var values = box.json
            values["caption"] = text
            var observation: PptxObject = ["kind": editable ? "tag" : "caption", "values": values]
            if editable { observation["seed"] = ["sheets": sheets, "geometry": box.json] as PptxObject }
            sheet.marks.append(PptxMark(id: (incoming ? "IN-" : "OUT-") + key,
                                        role: incoming ? "INPUT" : "OUTPUT", host: host, observation: observation,
                                        box: box, caption: text, style: incoming ? "input" : "output",
                                        pair: key, link: peer.key))
            return PptxPoint(point.x + (incoming ? width : 0), point.y + height / 2)
        }
        return (tag(source, destination, incoming: false, title: end.name),
                tag(destination, source, incoming: true, title: branch.state.name))
    }

    private func line(_ start: PptxPoint, _ end: PptxPoint) -> PptxObject {
        ["start": start.json, "segments": [["kind": "line", "end": end.json]], "from": "free", "to": "free"]
    }

    private func draw(_ branch: Branch, end: PptxState, authored: PptxObject?, editable: Bool) throws {
        let start = branch.state
        let from = PptxPoint(start.origin.x + Self.stateWidth, start.origin.y + Self.stateHeight / 2)
        let to = PptxPoint(end.origin.x, end.origin.y + Self.stateHeight / 2)
        let guardText = Self.clean(branch.transition["cond"] as? String ?? "")
        let label = event(branch.transition) + (guardText.isEmpty ? "" : " [\(guardText)]")
        let sourceOwner: Any = start.sheet.owner.map { $0 as Any } ?? NSNull()
        let endOwner: Any = end.sheet.owner.map { $0 as Any } ?? NSNull()
        if start.sheet === end.sheet {
            let alt = start === end ? [
                "start": from.json, "from": "free", "to": "free",
                "segments": [["kind": "cubic", "first": PptxPoint(from.x + 64, from.y - 75).json,
                              "second": PptxPoint(to.x - 64, to.y - 75).json, "end": to.json]]
            ] as PptxObject : line(from, to)
            try route(start.sheet, branch, "local", sheets: ["local": sourceOwner], authored: authored,
                      fallback: alt, label: label, editable: editable)
        } else {
            let sheets = ["outgoing": sourceOwner, "incoming": endOwner]
            let (output, input) = pair(start.sheet, end.sheet, branch, end: end, authored: authored,
                                       sheets: sheets, editable: editable)
            try route(start.sheet, branch, "outgoing", sheets: sheets, authored: authored,
                      fallback: line(from, output), label: label, editable: editable)
            try route(end.sheet, branch, "incoming", sheets: sheets, authored: authored,
                      fallback: line(input, to), label: "", editable: editable)
        }
    }

    private func route(_ sheet: PptxSheet, _ branch: Branch, _ direction: String,
                       sheets: PptxObject, authored: PptxObject?, fallback: PptxObject,
                       label: String, editable: Bool) throws {
        let part = authored?[direction] as? PptxObject
        let path = part?["path"] as? PptxObject ?? fallback
        guard let start = PptxPoint(path["start"]), let segments = path["segments"] as? [PptxObject], !segments.isEmpty else {
            throw PptxError("invalid-layout: transition path")
        }
        var commands = [PptxRouteCommand(operation: "moveTo", points: [("start", start)])]
        var values: PptxObject = ["start.x": start.x, "start.y": start.y]
        for (index, segment) in segments.enumerated() {
            let command: String
            let names: [String]
            switch segment["kind"] as? String {
            case "line": command = "lnTo"; names = ["end"]
            case "cubic": command = "cubicBezTo"; names = ["first", "second", "end"]
            default: throw PptxError("invalid-layout: transition segment")
            }
            let points = try names.map { name -> (String, PptxPoint) in
                guard let point = PptxPoint(segment[name]) else { throw PptxError("invalid-layout: transition control point") }
                values["\(index).\(name).x"] = point.x
                values["\(index).\(name).y"] = point.y
                return (name, point)
            }
            commands.append(PptxRouteCommand(operation: command, points: points))
        }
        let points = commands.flatMap { $0.points.map { $0.1 } }
        let minX = points.map(\.x).min() ?? start.x, minY = points.map(\.y).min() ?? start.y
        let maxX = points.map(\.x).max() ?? start.x, maxY = points.map(\.y).max() ?? start.y
        let box = PptxRect(origin: PptxPoint(minX, minY), width: max(1, maxX - minX), height: max(1, maxY - minY))
        let suffix = "\(sheet.key)-\(branch.state.key)-\(branch.ordinal)-\(branch.targetIndex)-\(direction.uppercased())"
        let observation: PptxObject = editable ? [
            "kind": "route", "values": ["commands": commands.map(\.operation), "points": values],
            "seed": ["sheets": sheets, "geometry": path]
        ] : [:]
        sheet.marks.insert(PptxMark(id: "ROUTE-" + suffix, role: "ROUTE", host: branch.host(direction),
                                    observation: observation, box: box, commands: commands), at: 1 > sheet.marks.count ? 0 : 1)
        if !label.isEmpty {
            let position = PptxPoint(part?["label"]) ?? PptxPoint((minX + maxX) / 2 - 45, minY - 24)
            caption(sheet, "LABEL-" + suffix, branch.host(direction), label, position,
                    seed: editable && direction == "outgoing" ? ["sheets": sheets, "geometry": position.json] : nil)
        }
    }
}
