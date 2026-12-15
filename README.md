<p align="center"><img src="scjson.png" alt="scjson logo" width="200"/></p>

# scjson Swift Package

This directory contains the Swift implementation of **scjson**. The package exposes a reusable library (`SCJSONKit`) and a command line tool that can convert between `.scxml` and `.scjson` and perform validation using the shared schema.

## Installation

```bash
swift build -c release
```

After building, the `scjson-swift` executable will be available in `.build/release`.

## Library Usage

Add `SCJSONKit` as a dependency in your `Package.swift` and import the models:

```swift
import SCJSONKit

let doc = ScjsonDocument.makeDefault()
let encoded = try doc.encode()
let decoded = try ScjsonDocument.decode(from: encoded)
```

### Swift Package Manager

```swift
// Package.swift
dependencies: [
    .package(url: "https://github.com/softoboros/scjson-swift.git", from: "0.1.0")
]

// Target declaration
.target(
    name: "YourFeature",
    dependencies: [
        .product(name: "SCJSONKit", package: "scjson-swift")
    ]
)
```

### Documentation

You can browse the DocC catalog in Xcode (Product ▶ Build Documentation) or generate static docs via:

```bash
swift package generate-documentation --product SCJSONKit
```

## Documented API Surface

Every public symbol ships with DocC-friendly documentation comments so Xcode can display quick help and build full documentation. Highlights include:

- ``JSONValue`` and ``JSONDictionary`` for working with raw SCJSON scalars and objects.
- ``ScjsonCodable`` convenience protocol plus `encode`/`decode` helpers.
- Schema-derived models such as ``ScjsonDocument`` (alias of ``ScxmlProps``), ``AssignProps``, ``TransitionProps`` and all supporting arrays/collections.
- Enumerations including ``AssignType``/``AssignTypeDatatypeProps`` and ``ScjsonKind`` for union dispatch.

Generated sources live in `Sources/SCJSONKit/ScjsonTypes.swift`; edit the templates in `py/scjson/templates/` if you need to tweak the emitted docs or types.

## Command Line Usage

```bash
scjson json path/to/machine.scxml
scjson xml path/to/machine.scjson
scjson validate path/to/dir -r
```

## Converter behavior

Mixed state, region and action sequences use `state_order`, `region_order` and `execution_order`. Each token consumes the next matching child. An invalid explicit order fails conversion. A missing list uses the legacy grouping. Recover lost interleaving by importing the original SCXML.

Comments become `help_text` entries on their owners, including embedded charts. Export places the entries before the owning element. Exact formatting and original comment positions can change. Comments inside data, scripts and opaque extensions do not become chart documentation.

XInclude directives are preserved without reading their targets. The converter stores expanded names in `other_element`, preserves directive order and reconstructs the namespace of each fallback element. Prefix spellings may change. The format does not record where an include appeared relative to other structural child kinds.

Omitting a send delay leaves it absent. Explicit strings, including `"0s"`, survive conversion. The generated `SendProps.delay` is optional. Older files with defaulted zero delays need the original XML to distinguish them from authored zeros.

## PowerPoint Interchange

The CLI exports editable tables, bubble charts, or both views. Each deck carries the canonical chart and the layout baseline.

```bash
scjson-swift pptx export chart.scjson --view tabular -o chart-table.pptx
scjson-swift pptx export chart.scjson --view bubble -o chart-bubble.pptx
scjson-swift pptx export chart.scjson --view both -o chart.pptx --baseline-out chart-baseline.json
scjson-swift pptx import chart.pptx -o chart-recovered.scjson --review review.json
```

Review proposed edits before applying them with repeatable `--accept ID` options or `--accept-all`. Framed bubble slides support authored position, line and cubic control point, outgoing label, and paired tag edits. Tables support authored coordinate cells and table placement. Changes to chart-derived text stay in review. A copied fragment without its attached baseline requires the matching `--baseline`, `--current`, and `--select` object identities.

PPTX support uses zlib. Install the zlib development headers (`zlib1g-dev` on Ubuntu) before building the CLI.

## Repository Guide

- `Sources/SCJSONKit/SCJSONKit.docc` – DocC catalog describing the library surface.
- `Sources/SCJSONKit/ScjsonTypes.swift` – Generated Codable models.
- `CONTRIBUTING.md` – Workflow and coding conventions when contributing to the Swift package.
- `CHANGELOG.md` – Release log and upgrade notes.

All source code in this directory is released under the BSD 1-Clause license. See [LICENSE](./LICENSE) and [LEGAL.md](./LEGAL.md) for details.
