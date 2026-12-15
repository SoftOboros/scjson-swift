/*
Agent Name: swift-conv-j-tests

Part of the scjson project.
Developed by Softoboros Technology Inc.
Licensed under the BSD 1-Clause License.
*/

import Foundation
import FoundationXML
import SCJSONKit
import XCTest
@testable import scjson

/// Read the actual XML attributes without applying the converter's defaults.
private final class SendCollector: NSObject, XMLParserDelegate {
    var sends: [[String: String]] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "send" { sends.append(attributeDict) }
    }
}

final class SendDelayTests: XCTestCase {
    private let delays = ["0s", "2s", "500ms", "", "  "]

    private func exportedSend(_ json: String) throws -> [String: String] {
        let xml = try SCJSON.jsonToXml(json)
        let parser = XMLParser(data: Data(xml.utf8))
        let collector = SendCollector()
        parser.delegate = collector
        XCTAssertTrue(parser.parse(), xml)
        XCTAssertEqual(collector.sends.count, 1, xml)
        return try XCTUnwrap(collector.sends.first)
    }

    private func checkRoundTrip(_ body: String, path: [String], delay: String? = nil,
                                attributes: [String: String] = ["event": "e"]) throws {
        let xml = """
        <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0">
          <state id="s">\(body)</state>
        </scxml>
        """
        for omit in [true, false] {
            let json = try SCJSON.xmlToJson(xml, omitEmpty: omit)
            let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
            var node = try XCTUnwrap(object as? [String: Any])
            for key in ["state"] + path + ["send"] {
                let children = try XCTUnwrap(node[key] as? [[String: Any]], json)
                XCTAssertEqual(children.count, 1, json)
                node = try XCTUnwrap(children.first)
            }
            if let delay {
                XCTAssertEqual(node["delay"] as? String, delay, json)
            } else if omit {
                XCTAssertFalse(node.keys.contains("delay"), json)
            } else {
                XCTAssertTrue(node["delay"] == nil || node["delay"] is NSNull, json)
            }
            let output = try exportedSend(json)
            XCTAssertEqual(output["delay"], delay, body)
            for (key, value) in attributes {
                XCTAssertEqual(output[key], value, body)
            }
        }
    }

    func testAbsentDelayAcrossExecutablePositions() throws {
        let send = #"<send event="e"/>"#
        try checkRoundTrip("<onentry>\(send)</onentry>", path: ["onentry"])
        try checkRoundTrip("<onexit>\(send)</onexit>", path: ["onexit"])
        try checkRoundTrip("<transition event=\"go\">\(send)</transition>", path: ["transition"])
        try checkRoundTrip("<onentry><if cond=\"ok\">\(send)</if></onentry>", path: ["onentry", "if_value"])
        try checkRoundTrip("<onentry><foreach array=\"xs\" item=\"x\">\(send)</foreach></onentry>",
                           path: ["onentry", "foreach"])
    }

    func testAbsentDelayWithExpressionsAndInternalTargets() throws {
        try checkRoundTrip(#"<onentry><send eventexpr="name"/></onentry>"#, path: ["onentry"],
                           attributes: ["eventexpr": "name"])
        try checkRoundTrip(#"<onentry><send event="e" delayexpr="timer"/></onentry>"#, path: ["onentry"],
                           attributes: ["event": "e", "delayexpr": "timer"])
        for target in ["#_internal", "_internal"] {
            try checkRoundTrip("<onentry><send event=\"e\" target=\"\(target)\"/></onentry>",
                               path: ["onentry"], attributes: ["event": "e", "target": target])
        }
    }

    func testAuthoredDelayStringsRemainExact() throws {
        for delay in delays {
            try checkRoundTrip("<onentry><send event=\"e\" delay=\"\(delay)\"/></onentry>",
                               path: ["onentry"], delay: delay)
        }
    }

    func testDirectExportDistinguishesNullAndMissingFromZero() throws {
        let cases: [(String, String?)] = [
            (#"{"event":"e"}"#, nil),
            (#"{"event":"e","delay":null}"#, nil),
            (#"{"event":"e","delay":"0s"}"#, "0s")
        ]
        for (fields, expected) in cases {
            let json = "{\"state\":[{\"onentry\":[{\"send\":[\(fields)]}]}]}"
            let send = try exportedSend(json)
            XCTAssertEqual(send["event"], "e")
            XCTAssertEqual(send["delay"], expected, fields)
        }
    }

    func testBindingTreatsAbsentAndNullAlike() throws {
        let empty = SendProps()
        let missing = try JSONDecoder().decode(SendProps.self, from: Data("{}".utf8))
        let null = try JSONDecoder().decode(SendProps.self, from: Data(#"{"delay":null}"#.utf8))
        XCTAssertEqual(empty, missing)
        XCTAssertEqual(missing, null)
        for model in [empty, missing, null] {
            XCTAssertNil(model.delay)
            let encoded = try JSONEncoder().encode(model)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            XCTAssertTrue(json["delay"] == nil || json["delay"] is NSNull)
        }
    }

    func testBindingKeepsExplicitStrings() throws {
        for delay in delays {
            let encoded = try JSONEncoder().encode(SendProps(delay: delay))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            XCTAssertEqual(json["delay"] as? String, delay)
            let model = try JSONDecoder().decode(SendProps.self, from: encoded)
            XCTAssertEqual(model.delay, delay)
        }
    }
}
