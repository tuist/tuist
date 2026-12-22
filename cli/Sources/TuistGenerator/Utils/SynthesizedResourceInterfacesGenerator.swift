import Foundation
import Path
import PathKit
import Stencil
import StencilSwiftKit
import SwiftGenKit
import TuistSupport
import XcodeGraph

protocol SynthesizedResourceInterfacesGenerating {
    func render(
        parser: ResourceSynthesizer.Parser,
        parserOptions: [String: ResourceSynthesizer.Parser.Option],
        templateString: String,
        name: String,
        bundleName: String?,
        paths: [AbsolutePath]
    ) throws -> String
}

struct SynthesizedResourceInterfacesGenerator: SynthesizedResourceInterfacesGenerating {
    private let templates = TemplateCache()

    func render(
        parser: ResourceSynthesizer.Parser,
        parserOptions: [String: ResourceSynthesizer.Parser.Option],
        templateString: String,
        name: String,
        bundleName: String?,
        paths: [AbsolutePath]
    ) throws -> String {
        let parser = try self.parser(for: parser, with: parserOptions)

        try paths.forEach { try parser.parse(path: Path($0.pathString), relativeTo: Path("")) }
        var context = parser.stencilContext()
        context = try StencilContext.enrich(
            context: context,
            parameters: makeParams(name: name, bundleName: bundleName)
        )
        return try templates.render(templateString: templateString, context: context)
    }

    // MARK: - Helpers

    private func parser(
        for parser: ResourceSynthesizer.Parser,
        with parserOptions: [String: ResourceSynthesizer.Parser.Option]
    ) throws -> Parser {
        let options = parserOptions.mapValues(\.value)
        switch parser {
        case .assets:
            return try AssetsCatalog.Parser(options: options)
        case .strings:
            return try Strings.Parser(options: options)
        case .plists:
            return try Plist.Parser(options: options)
        case .fonts:
            return try Fonts.Parser(options: options)
        case .coreData:
            return try CoreData.Parser(options: options)
        case .interfaceBuilder:
            return try InterfaceBuilder.Parser(options: options)
        case .json:
            return try JSON.Parser(options: options)
        case .yaml:
            return try Yaml.Parser(options: options)
        case .files:
            return try Files.Parser(options: options)
        case .stringsCatalog:
            fatalError("WIP on: https://github.com/tuist/tuist/pull/6296")
        }
    }

    private func makeParams(name: String, bundleName: String?) -> [String: Any] {
        var params: [String: Any] = [:]
        params["publicAccess"] = true
        params["name"] = name
        if let bundleName {
            params["bundle"] = bundleName
        }
        return params
    }
}

/// Templates by their source. Every target with resources renders one of a few templates, and tokenizing a template
/// costs about ten times more than rendering it. Rendering stays behind the lock: a `Template` shares its tokens across
/// renders, and a token computes its components lazily on first use.
private final class TemplateCache: @unchecked Sendable {
    private let lock = NSLock()
    private var templates: [String: Template] = [:]

    func render(templateString: String, context: [String: Any]) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        let template = templates[templateString] ?? Template(
            templateString: templateString,
            environment: stencilSwiftEnvironment()
        )
        templates[templateString] = template
        return try template.render(context)
    }
}
