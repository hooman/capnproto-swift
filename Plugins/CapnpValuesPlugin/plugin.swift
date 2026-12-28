// SwiftPM build-tool plugin for owned value types (ARCHITECTURE.md, "Owned value types"): like
// CapnpGeneratorPlugin, but it runs capnpc-swift-values, which writes each schema's readers and
// builders and, beside them, `X.capnp.values.swift`. A target using it allocates, so it is never
// an Embedded -no-allocations target; firmware uses CapnpGeneratorPlugin. A plugin can't share
// code with another, so this is CapnpGeneratorPlugin's source with the tool, outputs and messages
// changed: keep the two in sync.
//
// Consuming targets must still enable the Lifetimes experimental feature and depend on
// CapnpRuntime and CapnpValues; a build-tool plugin cannot add swiftSettings to its host target.

import Foundation
import PackagePlugin

struct CapnpPluginError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@main
struct CapnpValuesPlugin: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
        guard let module = target.sourceModule else { return [] }
        let schemas = module.sourceFiles.map(\.url)
            .filter { $0.pathExtension == "capnp" }
            .map(\.standardizedFileURL)
            .sorted { $0.path(percentEncoded: false) < $1.path(percentEncoded: false) }
        guard !schemas.isEmpty else { return [] }

        let capnp = try Self.locateCapnp()
        let generator = try context.tool(named: "capnpc-swift-values").url
        // Resolve schema names against the target's source root so nested directories and
        // cross-schema imports keep the same relative names capnp reports in the request.
        let root = module.directoryURL.standardizedFileURL
        let outputRoot = context.pluginWorkDirectoryURL
        let rootPath = root.path(percentEncoded: false)

        let relatives = try schemas.map { try Self.relativePath(of: $0, under: root) }
        let names = try Self.outputNames(for: relatives)

        return zip(schemas, zip(relatives, names)).map { schema, paths in
            let (relative, name) = paths
            return .buildCommand(
                displayName: "Generating Swift readers and values for \(relative)",
                executable: capnp,
                arguments: [
                    "compile",
                    "-o",
                    "\(generator.path(percentEncoded: false)):\(outputRoot.path(percentEncoded: false))",
                    "-I", rootPath,
                    "--src-prefix=\(rootPath)",
                    schema.path(percentEncoded: false),
                ],
                // Always, so that a variable of this name in the user's environment has no effect.
                environment: ["CAPNPC_SWIFT_OUTPUT_NAME": name],
                // Every schema in the target is an input, not just this one: a schema's
                // imports are invisible without parsing it, and an importer whose import
                // changed must regenerate. Over-declaring rebuilds more than the minimum
                // but never leaves a stale generated file behind.
                inputFiles: schemas,
                outputFiles: [
                    outputRoot.appending(path: name + ".swift"),
                    outputRoot.appending(path: name + ".values.swift"),
                ]
            )
        }
    }

    /// Swift accepts a file name only once in a module, in whatever folder it is. Schemas that
    /// share theirs are written under their whole path instead: `a/types.capnp` gives
    /// `a-types.capnp.swift`. All others keep their name. Case is ignored, as macOS file
    /// systems do.
    static func outputNames(for paths: [String]) throws -> [String] {
        func fileName(_ path: String) -> String {
            path.split(separator: "/").last.map { $0.lowercased() } ?? path
        }
        let shared = Dictionary(grouping: paths, by: fileName).filter { $0.value.count > 1 }
        let names = paths.map { path in
            shared[fileName(path)] == nil
                ? path : path.split(separator: "/").joined(separator: "-")
        }
        let clashes = Dictionary(grouping: zip(paths, names)) { fileName($0.1) }
        if let clash = clashes.values.first(where: { $0.count > 1 }) {
            throw CapnpPluginError(
                clash.map(\.0).joined(separator: " and ")
                    + " would both be generated as \(fileName(clash[0].1)).swift; rename one of them"
            )
        }
        return names
    }

    /// capnp is an external native tool, so it is located rather than built. CAPNP wins,
    /// then PATH, then the usual package-manager prefixes.
    static func locateCapnp() throws -> URL {
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["CAPNP"], !override.isEmpty {
            guard Self.isExecutableRegularFile(override) else {
                throw CapnpPluginError(
                    "CAPNP is set to \(override), which is not an executable file")
            }
            return URL(fileURLWithPath: override)
        }
        // Only absolute PATH entries are considered: a relative entry (e.g. ".") would
        // resolve against this plugin process's working directory, not the user's shell cwd.
        var candidates = (environment["PATH"] ?? "").split(separator: ":")
            .map { "\($0)/capnp" }
            .filter { $0.hasPrefix("/") }
        candidates += [
            "/opt/homebrew/bin/capnp", "/usr/local/bin/capnp", "/usr/bin/capnp",
            "/opt/local/bin/capnp",
        ]
        for candidate in candidates where Self.isExecutableRegularFile(candidate) {
            return URL(fileURLWithPath: candidate)
        }
        throw CapnpPluginError(
            "cannot find the capnp compiler; install it (brew install capnp) or set CAPNP to its path"
        )
    }

    /// `FileManager.isExecutableFile(atPath:)` alone also accepts directories with the
    /// search bit set, so a `CAPNP`/PATH entry pointing at a directory would silently pass
    /// this check and reach `executable:` in a build command, where SwiftPM's sandbox
    /// rejects it with an opaque diagnostic that never names CAPNP as the cause.
    static func isExecutableRegularFile(_ path: String) -> Bool {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue
        else {
            return false
        }
        return manager.isExecutableFile(atPath: path)
    }

    /// capnpc-swift rejects absolute and traversing output names, so every schema must sit
    /// inside the target's source directory.
    static func relativePath(of url: URL, under root: URL) throws -> String {
        let rootComponents = root.pathComponents
        let components = url.pathComponents
        guard components.count > rootComponents.count,
            Array(components.prefix(rootComponents.count)) == rootComponents
        else {
            throw CapnpPluginError(
                "schema \(url.path(percentEncoded: false)) is outside the target directory "
                    + root.path(percentEncoded: false))
        }
        return components.dropFirst(rootComponents.count).joined(separator: "/")
    }
}
