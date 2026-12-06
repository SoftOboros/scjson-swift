// Writes editable PowerPoint slides and their SCJSON baseline manifest.
// Part of scjson, developed by Softoboros Technology Inc. BSD 1-Clause.

import Foundation

enum PptxWriter {
    private static let format = "application/vnd.openxmlformats-officedocument."
    private static let presentationFormat = format + "presentationml."
    private static let namespaces = "xmlns:p=\"\(pptxP)\" xmlns:a=\"\(pptxA)\" xmlns:r=\"\(pptxR)\""
    private static let blankTree = """
    <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
    <p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>
    """
    private static let masterMap = "<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>"

    /// Export the canonical input as the selected editable PowerPoint view and baseline bytes.
    static func write(_ source: Data, view: String) throws -> (deck: Data, baseline: Data) {
        let scene = try PptxScene(pptxJSON(source), view: view)
        var objects = [String: PptxObject](), observations = [String: PptxObject]()
        for sheet in scene.sheets {
            for mark in sheet.marks {
                var descriptor: PptxObject = ["chart": "CHART", "view": sheet.view, "sheet": sheet.key,
                                               "role": mark.role, "host": mark.host]
                descriptor["pair"] = mark.pair
                guard objects.updateValue(descriptor, forKey: mark.id) == nil else { throw PptxError("duplicate-object") }
                if !mark.observation.isEmpty { observations[mark.id] = mark.observation }
            }
        }
        let baseline = try PptxBaseline(pptxJSONData([
            "version": 1, "scope": "complete", "views": scene.views, "instance": UUID().uuidString,
            "charts": [["id": "CHART", "encoding": "base64", "scjson": source.base64EncodedString(),
                        "digest": PptxDigest.sha256(source)]], "roots": ["CHART"],
            "objects": objects, "pairs": scene.pairs, "positions": ["observations": observations]
        ]))
        var parts = [String: Data]()
        var overrides = [String]()
        func add(_ part: String, _ text: String, type: String? = nil) {
            parts[part] = Data(("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" + text).utf8)
            if let type { overrides.append("<Override PartName=\"/\(part)\" ContentType=\"\(type)\"/>") }
        }
        func link(_ id: String, _ kind: String, _ target: String) -> String {
            "<Relationship Id=\"\(id)\" Type=\"\(pptxR)/\(kind)\" Target=\"\(target)\"/>"
        }
        func relate(_ source: String, _ links: [String]) {
            add(pptxRelationshipPart(source), "<Relationships xmlns=\"\(pptxRel)\">\(links.joined())</Relationships>")
        }
        let presentation = "ppt/presentation.xml"
        let master = "ppt/slideMasters/slideMaster1.xml"
        let layout = "ppt/slideLayouts/slideLayout1.xml"
        let theme = "ppt/theme/theme1.xml"
        let carrier = "customXml/item1.xml"
        let properties = "customXml/itemProps1.xml"
        relate("", [link("rId1", "officeDocument", presentation)])
        relate(master, [link("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml"),
                        link("rId2", "theme", "../theme/theme1.xml")])
        relate(layout, [link("rId1", "slideMaster", "../slideMasters/slideMaster1.xml")])
        relate(carrier, [link("rId1", "customXmlProps", "itemProps1.xml")])
        add(master, slideMaster(), type: presentationFormat + "slideMaster+xml")
        add(layout, """
        <p:sldLayout \(namespaces) type="blank" preserve="1">
          <p:cSld name="Blank"><p:spTree>\(blankTree)</p:spTree></p:cSld>\(masterMap)
        </p:sldLayout>
        """, type: presentationFormat + "slideLayout+xml")
        add(theme, slideTheme(), type: format + "theme+xml")
        add(carrier, """
        <baseline xmlns="\(pptxBaseline)" version="1" encoding="base64" sha256="\(baseline.digest)">\(baseline.payload.base64EncodedString())</baseline>
        """, type: "application/xml")
        add(properties, """
        <ds:datastoreItem xmlns:ds="http://schemas.openxmlformats.org/officeDocument/2006/customXml" ds:itemID="{\(UUID().uuidString)}"><ds:schemaRefs/></ds:datastoreItem>
        """, type: format + "customXmlProperties+xml")
        let indices = Dictionary(uniqueKeysWithValues: scene.sheets.enumerated().map { ($0.element.key, $0.offset + 1) })
        var slides = [String]()
        var presentationLinks = [link("rId1", "slideMaster", "slideMasters/slideMaster1.xml"),
                                 link("rId2", "customXml", "../" + carrier)]
        for (offset, sheet) in scene.sheets.enumerated() {
            let number = offset + 1
            let relative = "slides/slide\(number).xml"
            let relationID = "rId\(number + 2)"
            presentationLinks.append(link(relationID, "slide", relative))
            slides.append("<p:sldId id=\"\(number + 255)\" r:id=\"\(relationID)\"/>")
            var slideLinks = [link("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml")]
            let fit = Geometry(sheet.marks.map(\.box))
            let titleBox = PptxRect(origin: PptxPoint(50, 24), width: 1170, height: 42)
            let title = PptxMark(id: "Title", role: "", host: [:], observation: [:], box: titleBox,
                                 caption: sheet.title, style: "title")
            var drawing = [shape(title, 2, box: titleBox, tag: nil, link: nil)]
            for (index, mark) in sheet.marks.enumerated() {
                let name = "slide\(number)-object\(index + 1).xml"
                let tag = "rId\(slideLinks.count + 1)"
                slideLinks.append(link(tag, "tags", "../tags/" + name))
                let records = try baseline.tags(mark.id).sorted { $0.key < $1.key }.map {
                    "<p:tag name=\"\($0.key)\" val=\"\(pptxEscape($0.value))\"/>"
                }
                add("ppt/tags/" + name, "<p:tagLst \(namespaces)>\(records.joined())</p:tagLst>",
                    type: presentationFormat + "tags+xml")
                var jump: String?
                if let destination = mark.link, let nativeIndex = indices[destination] {
                    let relation = "rId\(slideLinks.count + 1)"
                    jump = relation
                    slideLinks.append(link(relation, "slide", "slide\(nativeIndex).xml"))
                }
                let bounds = fit.map(mark.box)
                drawing.append(mark.role == "TABLE"
                    ? table(mark, index + 3, box: bounds, tag: tag, scale: fit.scale)
                    : shape(mark, index + 3, box: bounds, tag: tag, link: jump))
            }
            add("ppt/" + relative, """
            <p:sld \(namespaces)><p:cSld name="\(sheet.key)"><p:spTree>\(blankTree)\(drawing.joined())</p:spTree></p:cSld>\(masterMap)</p:sld>
            """, type: presentationFormat + "slide+xml")
            relate("ppt/" + relative, slideLinks)
        }
        add(presentation, """
        <p:presentation \(namespaces)>
          <p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst>
          <p:sldIdLst>\(slides.joined())</p:sldIdLst>
          <p:sldSz cx="\(emu(1280))" cy="\(emu(720))"/><p:notesSz cx="\(emu(720))" cy="\(emu(960))"/>
          <p:custDataLst><p:custData r:id="rId2"/></p:custDataLst>
        </p:presentation>
        """, type: presentationFormat + "presentation.main+xml")
        relate(presentation, presentationLinks)
        add("[Content_Types].xml", """
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          \(overrides.joined())
        </Types>
        """)
        return (try PptxArchive.write(parts), baseline.payload)
    }

    private struct Geometry {
        let scale: Double
        let origin: PptxPoint

        init(_ boxes: [PptxRect]) {
            let x = min(0, boxes.map(\.origin.x).min() ?? 0), y = min(0, boxes.map(\.origin.y).min() ?? 0)
            let right = max(PptxScene.width, boxes.map { $0.origin.x + $0.width }.max() ?? 0)
            let bottom = max(PptxScene.height, boxes.map { $0.origin.y + $0.height }.max() ?? 0)
            origin = PptxPoint(x, y)
            scale = min(1, 1180 / (right - x), 620 / (bottom - y))
        }

        func map(_ box: PptxRect) -> PptxRect {
            PptxRect(origin: PptxPoint(50 + (box.origin.x - origin.x) * scale, 75 + (box.origin.y - origin.y) * scale),
                     width: box.width * scale, height: box.height * scale, rotation: box.rotation)
        }
    }

    private static func emu(_ value: Double) -> Int { Int((value * pptxEMU).rounded()) }

    private static func transform(_ box: PptxRect, table: Bool = false) -> String {
        let tag = table ? "p:xfrm" : "a:xfrm"
        let rotation = Int((box.rotation.truncatingRemainder(dividingBy: 360) * 60000).rounded())
        return """
        <\(tag) rot="\(rotation)"><a:off x="\(emu(box.origin.x))" y="\(emu(box.origin.y))"/><a:ext cx="\(max(1, emu(box.width)))" cy="\(max(1, emu(box.height)))"/></\(tag)>
        """
    }

    private static func native(_ id: Int, _ mark: PptxMark, _ kind: String, _ attrs: String,
                               _ tag: String?, _ link: String?) -> String {
        let jump = link.map { "<a:hlinkClick r:id=\"\($0)\" action=\"ppaction://hlinksldjump\"/>" } ?? ""
        let data = tag.map { "<p:custDataLst><p:tags r:id=\"\($0)\"/></p:custDataLst>" } ?? ""
        return """
        <p:nv\(kind)Pr><p:cNvPr id="\(id)" name="\(pptxEscape(mark.id))">\(jump)</p:cNvPr><p:cNv\(kind)Pr\(attrs)/><p:nvPr>\(data)</p:nvPr></p:nv\(kind)Pr>
        """
    }

    private static func fill(_ color: String) -> String {
        "<a:solidFill><a:srgbClr val=\"\(color)\"/></a:solidFill>"
    }

    private static func body(_ tag: String, _ text: String, size: Int, bold: Bool = false, align: String = "ctr") -> String {
        """
        <\(tag)><a:bodyPr anchor="ctr"/><a:lstStyle/><a:p><a:pPr algn="\(align)"/><a:r><a:rPr lang="en-US" sz="\(size)" b="\(bold ? 1 : 0)">\(fill("172F48"))</a:rPr><a:t>\(pptxEscape(text))</a:t></a:r></a:p></\(tag)>
        """
    }

    private static func shape(_ mark: PptxMark, _ id: Int, box: PptxRect, tag: String?, link: String?) -> String {
        let attrs = ["title", "text"].contains(mark.style) ? " txBox=\"1\"" : ""
        let props = native(id, mark, "Sp", attrs, tag, link)
        let invisible = mark.role == "FRAME"
        var geometry = "<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom>"
        var interior = "<a:noFill/>", line = "<a:ln><a:noFill/></a:ln>"
        if !mark.commands.isEmpty {
            geometry = freeform(mark)
            line = "<a:ln w=\"19050\">\(fill("37586F"))<a:tailEnd type=\"triangle\"/></a:ln>"
        } else if ["STATE", "INPUT", "OUTPUT"].contains(mark.role) {
            let preset = mark.role == "STATE" ? (mark.style == "final" ? "ellipse" : "roundRect") : "homePlate"
            geometry = "<a:prstGeom prst=\"\(preset)\"><a:avLst/></a:prstGeom>"
            interior = fill(mark.style == "final" ? "E7F6E9" : mark.role == "STATE" ? "E7F0F8" : "F2F5E5")
            line = "<a:ln w=\"19050\">\(fill("37586F"))</a:ln>"
        }
        let caption = invisible || mark.caption.isEmpty ? "" :
            body("p:txBody", mark.caption, size: mark.style == "title" ? 2400 : 1200,
                 bold: mark.style == "title", align: mark.style == "title" ? "l" : "ctr")
        return "<p:sp>\(props)<p:spPr>\(transform(box))\(geometry)\(interior)\(line)</p:spPr>\(caption)</p:sp>"
    }

    private static func freeform(_ mark: PptxMark) -> String {
        let box = mark.box
        let commands = mark.commands.map { command in
            let points = command.points.map { _, point in
                "<a:pt x=\"\(emu(point.x - box.origin.x))\" y=\"\(emu(point.y - box.origin.y))\"/>"
            }.joined()
            return "<a:\(command.operation)>\(points)</a:\(command.operation)>"
        }.joined()
        return """
        <a:custGeom><a:avLst/><a:gdLst/><a:ahLst/><a:cxnLst/><a:rect l="l" t="t" r="r" b="b"/><a:pathLst>
          <a:path w="\(emu(box.width))" h="\(emu(box.height))" fill="none" stroke="1">\(commands)</a:path>
        </a:pathLst></a:custGeom>
        """
    }

    private static func table(_ mark: PptxMark, _ id: Int, box: PptxRect, tag: String, scale: Double) -> String {
        let values = mark.observation["values"] as? PptxObject ?? [:]
        let widths = values["column_widths"] as? [Double] ?? PptxScene.columns
        let heights = values["row_heights"] as? [String: Double] ?? [:]
        let columns = widths.map { "<a:gridCol w=\"\(max(1, emu($0 * scale)))\"/>" }.joined()
        let rows = mark.rows.enumerated().map { index, row in
            let height = max(1, emu((heights[row[0]] ?? 44) * scale))
            let cells = row.map { cell in
                let color = row[0] == "ID" ? "CCDCE9" : index.isMultiple(of: 2) ? "EEF4F8" : "FFFFFF"
                return "<a:tc>\(body("a:txBody", cell, size: 850, bold: row[0] == "ID", align: "l"))<a:tcPr>\(fill(color))</a:tcPr></a:tc>"
            }.joined()
            return "<a:tr h=\"\(height)\">\(cells)</a:tr>"
        }.joined()
        return """
        <p:graphicFrame>\(native(id, mark, "GraphicFrame", "", tag, nil))\(transform(box, table: true))
          <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/table">
            <a:tbl><a:tblPr firstRow="1" bandRow="1"/><a:tblGrid>\(columns)</a:tblGrid>\(rows)</a:tbl>
          </a:graphicData></a:graphic>
        </p:graphicFrame>
        """
    }

    private static func slideMaster() -> String {
        let accents = ["accent1", "accent2", "accent3", "accent4", "accent5", "accent6", "hlink", "folHlink"]
        let map = accents.map { "\($0)=\"\($0)\"" }.joined(separator: " ")
        return """
        <p:sldMaster \(namespaces)><p:cSld><p:spTree>\(blankTree)</p:spTree></p:cSld>
          <p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" \(map)/>
          <p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst>
          <p:txStyles><p:titleStyle/><p:bodyStyle/><p:otherStyle/></p:txStyles>
        </p:sldMaster>
        """
    }

    private static func slideTheme() -> String {
        let names = ["dk1", "lt1", "dk2", "lt2", "accent1", "accent2", "accent3", "accent4", "accent5", "accent6", "hlink", "folHlink"]
        let colors = ["000000", "FFFFFF", "172F48", "F0F6FA", "37586F", "486980", "66A8A2", "5A79A8",
                      "9669AB", "A37838", "0B65B0", "675481"]
        let palette = zip(names, colors).map { "<a:\($0)><a:srgbClr val=\"\($1)\"/></a:\($0)>" }.joined()
        let fonts = ["majorFont", "minorFont"].map {
            "<a:\($0)><a:latin typeface=\"Aptos\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/></a:\($0)>"
        }.joined()
        let fills = String(repeating: fill("FFFFFF"), count: 3)
        let lines = (1...3).map { "<a:ln w=\"\($0 * 9525)\">\(fill("37586F"))</a:ln>" }.joined()
        let effects = String(repeating: "<a:effectStyle><a:effectLst/></a:effectStyle>", count: 3)
        return """
        <a:theme \(namespaces) name="scjson"><a:themeElements>
          <a:clrScheme name="scjson">\(palette)</a:clrScheme><a:fontScheme name="Aptos">\(fonts)</a:fontScheme>
          <a:fmtScheme name="scjson"><a:fillStyleLst>\(fills)</a:fillStyleLst><a:lnStyleLst>\(lines)</a:lnStyleLst>
            <a:effectStyleLst>\(effects)</a:effectStyleLst><a:bgFillStyleLst>\(fills)</a:bgFillStyleLst></a:fmtScheme>
        </a:themeElements></a:theme>
        """
    }
}
