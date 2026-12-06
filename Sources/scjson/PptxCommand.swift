// PowerPoint subcommands in the regular Swift SCJSON CLI.
// Part of scjson, developed by Softoboros Technology Inc. BSD 1-Clause.

import ArgumentParser
import Foundation

struct Pptx: ParsableCommand {
    static var configuration = CommandConfiguration(abstract: "Exchange editable SCJSON PowerPoint decks",
                                                     subcommands: [Export.self, Import.self])

    static func distinct(_ inputs: [String?], _ outputs: [String?]) throws {
        func normalized(_ path: String) -> URL {
            URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        }
        let source = Set(inputs.compactMap { $0 }.map(normalized))
        let destination = outputs.compactMap { $0 }.map(normalized)
        guard Set(destination).count == destination.count, source.isDisjoint(with: destination) else {
            throw PptxError("overlapping-paths")
        }
    }

    static func write(_ data: Data, to path: String) throws {
        let target = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: target, options: .atomic)
    }

    struct Export: ParsableCommand {
        static var configuration = CommandConfiguration(abstract: "Export an editable PowerPoint deck")

        @Argument var input: String
        @Option(name: .shortAndLong) var output: String
        @Option var view = "both"
        @Option(name: .customLong("baseline-out")) var baseline: String?

        func run() throws {
            try Pptx.distinct([input], [output, baseline])
            let result = try PptxWriter.write(PptxArchive.file(input, limit: PptxArchive.maxExpanded), view: view)
            try Pptx.write(result.deck, to: output)
            if let baseline { try Pptx.write(result.baseline, to: baseline) }
        }
    }

    struct Import: ParsableCommand {
        static var configuration = CommandConfiguration(abstract: "Review layout changes in a PowerPoint deck")

        @Argument var input: String
        @Option(name: .shortAndLong) var output: String?
        @Option var review: String?
        @Option var current: String?
        @Option var baseline: String?
        @Option var select: [String] = []
        @Option var accept: [Int] = []
        @Flag var acceptAll = false

        func run() throws {
            guard output != nil || review != nil, output != nil || (!acceptAll && accept.isEmpty) else {
                throw PptxError("missing-output")
            }
            guard !acceptAll || accept.isEmpty, Set(accept).count == accept.count, accept.allSatisfy({ $0 > 0 }),
                  Set(select).count == select.count else { throw PptxError("invalid-selection") }
            try Pptx.distinct([input, current, baseline], [output, review])
            let supplied = try baseline.map { try PptxBaseline(PptxArchive.file($0, limit: PptxArchive.maxExpanded)) }
            let inspected = try PptxInspection(PptxArchive.file(input), baseline: supplied, selection: select)
            guard inspected.attached || current != nil else { throw PptxError("fragment-current-required") }
            let original = inspected.baseline.chartData
            let target = try current.map { try PptxArchive.file($0, limit: PptxArchive.maxExpanded) } ?? original
            let edits = try PptxReview(inspected, original: pptxJSON(original), current: pptxJSON(target))
            let selection = acceptAll ? Set(edits.changes.indices.map { $0 + 1 }) : Set(accept)
            guard selection.allSatisfy({ $0 <= edits.changes.count }) else { throw PptxError("invalid-change-index") }
            if let review { try Pptx.write(pptxJSONData(edits.report), to: review) }
            if let output {
                let result = selection.isEmpty ? target : try pptxJSONData(edits.apply(selection))
                try Pptx.write(result, to: output)
            }
        }
    }
}
