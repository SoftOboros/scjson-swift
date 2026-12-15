# Changelog

All notable changes to the Swift package will be documented in this file.

## Unreleased

- Preserve omitted and explicit send delays in both converters. The generated `SendProps.delay` is now optional and defaults to nil.

- Generated `ScjsonTypes.swift` from the shared schema and exposed `ScjsonCodable` convenience utilities.
- Added DocC catalog (`Sources/SCJSONKit/SCJSONKit.docc`) describing the primary types.
- Documented SPM integration, contribution workflow, and release log.
