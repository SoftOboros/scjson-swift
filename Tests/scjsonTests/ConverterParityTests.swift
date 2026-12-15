/*
Agent Name: swift-converter-parity-tests

Part of the scjson project.
Developed by Softoboros Technology Inc.
Licensed under the BSD 1-Clause License.

Check raw SCJSON metadata and the XML owners, occurrences and namespaces it reconstructs.
*/

import Foundation
import FoundationXML
import XCTest
@testable import scjson

/// Record nesting and occurrence identities independently of the converter and prefix choices.
private final class ElementTrace: NSObject, XMLParserDelegate {
    var events: [String] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let identity = ["id", "event", "cond", "href"].map { attributeDict[$0] ?? "" }
        events.append(([namespaceURI ?? "", elementName] + identity).joined(separator: "|"))
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        events.append("/")
    }
}

final class ConverterParityTests: XCTestCase {
    private typealias Object = [String: Any]
    private let ns = "http://www.w3.org/2005/07/scxml"
    private let xi = "http://www.w3.org/2001/XInclude"

    private func trace(_ xml: String) throws -> [String] {
        let parser = XMLParser(data: Data(xml.utf8))
        let delegate = ElementTrace()
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        XCTAssertTrue(parser.parse(), xml)
        return delegate.events
    }

    private func decode(_ json: String) throws -> Object {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? Object)
    }

    private func child(_ object: Object, _ key: String, _ index: Int = 0) throws -> Object {
        let children = try XCTUnwrap(object[key] as? [Object], key)
        return try XCTUnwrap(children.indices.contains(index) ? children[index] : nil, key)
    }

    func testDefaultProcessorAliasIsOmittedOnlyForTypedActions() throws {
        let source = """
        <scxml xmlns="\(ns)" xmlns:f="urn:foreign"><state>
          <onentry><send type="scxml"/><send typeexpr="p"/><send type="x-host"/>
            <assign location="v" type="replacechildren"/><f:send type="scxml"/></onentry>
          <invoke type="scxml"/><invoke typeexpr="q"/><invoke type="urn:processor"/>
        </state></scxml>
        """
        let json = try SCJSON.xmlToJson(source)
        let state = try child(decode(json), "state")
        XCTAssertEqual(try child(child(state, "onentry"), "send", 1)["type_value"] as? String, "scxml")
        XCTAssertEqual(try child(state, "invoke", 1)["type_value"] as? String, "scxml")
        let xml = try SCJSON.jsonToXml(json)
        XCTAssertEqual(xml.components(separatedBy: #" type="scxml""#).count - 1, 1)
        for attr in [#"typeexpr="p""#, #"typeexpr="q""#, #"type="x-host""#,
                     #"type="urn:processor""#, #"type="replacechildren""#, #"xmlns="urn:foreign""#] {
            XCTAssertTrue(xml.contains(attr), xml)
        }
    }

    func testMixedOrdersPreserveOccurrencesAndBranches() throws {
        let source = """
        <scxml xmlns="\(ns)">
          <state id="s"><onentry><if cond="a">
            <raise event="one"/><log/><elseif cond="b"/><raise event="two"/>
            <elseif cond="c"/><log/><else/><raise event="three"/>
          </if><send event="out"/></onentry>
          <state id="a"/><final id="b"/><state id="c"/></state>
          <parallel id="p"><state id="l"/><parallel id="m"/><state id="r"/></parallel>
          <final id="f"/><state id="t"/>
        </scxml>
        """
        for omit in [true, false] {
            let json = try SCJSON.xmlToJson(source, omitEmpty: omit)
            let chart = try decode(json)
            XCTAssertEqual(chart["state_order"] as? [String], ["state", "parallel", "final", "state"])
            let state = try child(chart, "state")
            XCTAssertEqual(state["state_order"] as? [String], ["state", "final", "state"])
            let parallel = try child(chart, "parallel")
            XCTAssertEqual(parallel["region_order"] as? [String], ["state", "parallel", "state"])
            let entry = try child(state, "onentry")
            XCTAssertEqual(entry["execution_order"] as? [String], ["if", "send"])
            let block = try child(entry, "if_value")
            XCTAssertEqual(block["execution_order"] as? [String],
                           ["raise", "log", "elseif", "raise", "elseif", "log", "else", "raise"])
            let xml = try SCJSON.jsonToXml(json)
            XCTAssertFalse(xml.contains("_order"))
            XCTAssertEqual(try trace(xml), try trace(source))
        }
    }

    func testExplicitAndLegacyStateOrder() throws {
        let fields = #""final":[{"id":"f"}],"state":[{"id":"a"},{"id":"b"}]"#
        for (prefix, children) in [
            ("", #"<state id="a"/><state id="b"/><final id="f"/>"#),
            (#""state_order":["state","final","state"],"#, #"<state id="a"/><final id="f"/><state id="b"/>"#)
        ] {
            let xml = try SCJSON.jsonToXml("{\(prefix)\(fields)}")
            XCTAssertEqual(try trace(xml), try trace("<scxml xmlns=\"\(ns)\">\(children)</scxml>"))
        }
        let single = try SCJSON.jsonToXml(#"{"state":[{"id":"a"}],"state_order":["state"]}"#)
        XCTAssertNil(try decode(SCJSON.xmlToJson(single))["state_order"])
    }

    func testRejectMalformedMetadataAndBranches() {
        for json in [
            #"{"region_order":[]}"#, #"{"state_order":null}"#, #"{"state_order":"state"}"#,
            #"{"state_order":["state","state"],"state":[{}]}"#,
            #"{"state":[{"onentry":[{"execution_order":["log"],"log":[{},{}]}]}]}"#,
            #"{"help_text":null}"#, #"{"help_text":[null]}"#, #"{"help_text":"bad"}"#
        ] {
            XCTAssertThrowsError(try SCJSON.jsonToXml(json), json)
        }
        for body in ["<else/>", "<if cond=\"a\"><else/><else/></if>", "<if cond=\"b\"><else/><elseif cond=\"c\"/></if>"] {
            let source = "<scxml xmlns=\"\(ns)\"><state><onentry>\(body)</onentry></state></scxml>"
            XCTAssertThrowsError(try SCJSON.xmlToJson(source), source)
        }
    }

    func testCommentOwnersAndRepeatedActions() throws {
        var source = """
        <!-- preface --><scxml xmlns="\(ns)">
          <!-- first --><!--second--><state id="s"><onentry>
            <!-- left --><log/><raise event="go"/><!-- right --><log/>
          </onentry><!-- tail --></state><script><!--ignore-->run()</script>
        </scxml><!-- after -->
        """
        for _ in 0..<2 {
            let json = try SCJSON.xmlToJson(source)
            let chart = try decode(json)
            XCTAssertEqual(chart["help_text"] as? [String], ["preface", "after"])
            let state = try child(chart, "state")
            XCTAssertEqual(state["help_text"] as? [String], ["first", "second", "tail"])
            let entry = try child(state, "onentry")
            XCTAssertEqual(try child(entry, "log", 0)["help_text"] as? [String], ["left"])
            XCTAssertEqual(try child(entry, "log", 1)["help_text"] as? [String], ["right"])
            XCTAssertFalse(json.contains("ignore"))
            source = try SCJSON.jsonToXml(json)
            XCTAssertFalse(source.contains("help_text"))
            XCTAssertEqual(source.components(separatedBy: "<!--").count - 1, 7)
        }
        let safe = try SCJSON.jsonToXml(#"{"help_text":["a--b-"]}"#)
        XCTAssertTrue(safe.contains("<!--a- -b- -->"))
    }

    func testEmbeddedDocumentationIsLocal() throws {
        var source = """
        <scxml xmlns="\(ns)"><state id="s"><invoke><content>
          <!--nested--><scxml version="1.0"><!--inner--><final id="f"/></scxml>
          <!--wrapper-->
        </content></invoke></state></scxml>
        """
        for _ in 0..<2 {
            let json = try SCJSON.xmlToJson(source)
            let state = try child(decode(json), "state")
            let wrapper = try child(child(state, "invoke"), "content")
            let chart = try child(wrapper, "content")
            XCTAssertEqual(wrapper["help_text"] as? [String], ["wrapper"])
            XCTAssertEqual(chart["help_text"] as? [String], ["nested"])
            XCTAssertEqual(try child(chart, "final")["help_text"] as? [String], ["inner"])
            source = try SCJSON.jsonToXml(json)
            XCTAssertEqual(source.components(separatedBy: "<!--").count - 1, 3)
        }
    }

    func testUnresolvedIncludesKeepExpandedNamesAndFallback() throws {
        let source = """
        <scxml xmlns="\(ns)" xmlns:alias="\(xi)">
          <alias:include href="absent.xml"><alias:fallback><state id="f"/></alias:fallback></alias:include>
          <alias:include href="second.xml"/>
        </scxml>
        """
        var xml = source
        for _ in 0..<2 {
            let json = try SCJSON.xmlToJson(xml)
            let chart = try decode(json)
            let includes = try XCTUnwrap(chart["other_element"] as? [Object])
            XCTAssertEqual(includes.compactMap { $0["qname"] as? String }, ["{\(xi)}include", "{\(xi)}include"])
            XCTAssertNil(chart["state"])
            xml = try SCJSON.jsonToXml(json)
            XCTAssertEqual(try trace(xml), try trace(source))
        }
    }

    func testExecutableExtensionsUseScopedNames() throws {
        let source = """
        <scxml xmlns="\(ns)" xmlns:x="urn:one"><state id="s"><onentry>
          <x:log id="a" x:label="left"/><log/><x:log xmlns:x="urn:two" id="b"/>
          <log xmlns="" id="c"/><x:log id="d"/>
        </onentry></state></scxml>
        """
        let json = try SCJSON.xmlToJson(source)
        let entry = try child(child(decode(json), "state"), "onentry")
        XCTAssertEqual(entry["execution_order"] as? [String],
                       ["{urn:one}log", "log", "{urn:two}log", "{}log", "{urn:one}log"])
        let xml = try SCJSON.jsonToXml(json)
        XCTAssertEqual(try trace(source), try trace(xml))
        let again = try child(child(decode(SCJSON.xmlToJson(xml)), "state"), "onentry")
        let first = try child(again, "other_element")
        XCTAssertEqual((first["attributes"] as? Object)?["{urn:one}label"] as? String, "left")
    }

    func testCommentIndentationAndOpaqueBodies() throws {
        let source = """
        <scxml xmlns="\(ns)">
          <!--
            opening
              continuation
            closing
          -->
          <state id="s"><onentry>
          <!--first-->text<log/><script><!--hidden--><![CDATA[/* code */]]></script>
          </onentry></state>
        </scxml>
        """
        let state = try child(decode(SCJSON.xmlToJson(source)), "state")
        XCTAssertEqual(state["help_text"] as? [String], ["opening\n  continuation\nclosing"])
        let entry = try child(state, "onentry")
        XCTAssertEqual(entry["help_text"] as? [String], ["first"])
        XCTAssertNil(try child(entry, "log")["help_text"])
        let script = try child(entry, "script")
        XCTAssertNil(script["help_text"])
        XCTAssertEqual(script["content"] as? [String], ["/* code */"])
    }

    func testSingleElseifUsesObjectAndReadsLegacyArray() throws {
        let source = """
        <scxml xmlns="\(ns)"><state><onentry><if cond="a">
          <elseif cond="b"/><log/><else/>
        </if></onentry></state></scxml>
        """
        let json = try SCJSON.xmlToJson(source)
        let entry = try child(child(decode(json), "state"), "onentry")
        let branch = try child(entry, "if_value")
        XCTAssertEqual(branch["elseif"] as? [String: String], ["cond": "b"])
        XCTAssertEqual(try trace(SCJSON.jsonToXml(json)), try trace(source))
        let legacy = #"{"state":[{"onentry":[{"if_value":[{"cond":"a","elseif":[{"cond":"b"}],"log":[{}],"else_value":{},"execution_order":["elseif","log","else"]}]}]}]}"#
        XCTAssertEqual(try trace(SCJSON.jsonToXml(legacy)), try trace(source))
    }

    func testNestedDataDoesNotPromoteComments() throws {
        let source = """
        <scxml xmlns="\(ns)"><datamodel><!--field--><data id="d">
          <state><!--ignored--><final id="f"/></state>
        </data></datamodel></scxml>
        """
        let json = try SCJSON.xmlToJson(source)
        let data = try child(child(decode(json), "datamodel"), "data")
        XCTAssertEqual(data["help_text"] as? [String], ["field"])
        XCTAssertFalse(json.contains("ignored"))
    }

    func testInitialTransitionKeepsItsOwnOrder() throws {
        let source = """
        <scxml xmlns="\(ns)" initial="p"><state id="p">
          <initial><transition target="a"><log/><raise event="ready"/></transition></initial>
          <final id="b"/><state id="a"/>
        </state></scxml>
        """
        let json = try SCJSON.xmlToJson(source)
        let state = try child(decode(json), "state")
        XCTAssertNil(state["other_element"])
        let initial = try child(state, "initial")
        let transition = try XCTUnwrap(initial["transition"] as? Object)
        XCTAssertEqual(transition["execution_order"] as? [String], ["log", "raise"])
        XCTAssertEqual(try trace(source), try trace(SCJSON.jsonToXml(json)))
    }
}
