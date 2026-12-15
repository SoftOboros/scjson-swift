# Changelog

All notable changes to the Swift package will be documented in this file.

## Unreleased

- Omit the default `scxml` processor alias from send and invoke XML while keeping it in SCJSON. Preserve literal alternatives and dynamic expressions.
- Preserve omitted and explicit send delays in both converters. The generated `SendProps.delay` is now optional and defaults to nil.
- Preserve mixed child order, documentation owners and unresolved XInclude namespaces in CLI conversions. Reject inconsistent order metadata.
- Generated `ScjsonTypes.swift` from the shared schema and exposed `ScjsonCodable` convenience utilities.
- Added DocC catalog (`Sources/SCJSONKit/SCJSONKit.docc`) describing the primary types.
- Documented SPM integration, contribution workflow, and release log.
