// Adapted from T3 Code (MIT, (c) 2026 T3 Tools Inc.), commit
// dc7270581800518b9d7d4db6c8e13852067c8c2d:
// packages/client-runtime/src/providerUpdateRequiredModels.ts
// (formatProviderUpdateRequiredNotice), via Uriel web port
// apps/aionui/packages/desktop/src/renderer/utils/model/providerUpdateRequired.ts and
// hooks/agent/useModelManifestHints.ts. Endpoint: POST /api/model-manifest/annotate.
import Foundation

/// A catalog model the installed CLI is too old to offer.
public struct UpdateRequiredModel: Decodable, Sendable, Equatable {
    public let slug: String
    public let name: String
    public let badgeNew: Bool
    public let minVersion: String

    public init(slug: String, name: String, badgeNew: Bool = false, minVersion: String) {
        self.slug = slug
        self.name = name
        self.badgeNew = badgeNew
        self.minVersion = minVersion
    }
}

public struct AnnotatedModel: Decodable, Sendable, Equatable {
    public let slug: String
    public let isLegacy: Bool
    public let isDefault: Bool
    public let badgeNew: Bool

    public init(slug: String, isLegacy: Bool = false, isDefault: Bool = false, badgeNew: Bool = false) {
        self.slug = slug
        self.isLegacy = isLegacy
        self.isDefault = isDefault
        self.badgeNew = badgeNew
    }
}

public struct ModelManifestHints: Decodable, Sendable, Equatable {
    public var models: [AnnotatedModel]
    public var updateRequiredModels: [UpdateRequiredModel]
    public var installedVersion: String?

    /// A failed lookup is not an error state: the picker shows the CLI's own list.
    public static let empty = ModelManifestHints(models: [], updateRequiredModels: [], installedVersion: nil)

    public init(models: [AnnotatedModel], updateRequiredModels: [UpdateRequiredModel], installedVersion: String?) {
        self.models = models
        self.updateRequiredModels = updateRequiredModels
        self.installedVersion = installedVersion
    }

    public var newSlugs: Set<String> { Set(models.filter(\.badgeNew).map(\.slug)) }

    /// "Needs a newer CLI (v2.1.0+)" for a model, or nil when the CLI is new enough.
    public func needsNewerCLI(slug: String) -> String? {
        updateRequiredModels.first { $0.slug == slug }.map { "needs a newer CLI (\(ModelManifest.displayVersion($0.minVersion))+)" }
    }
}

public enum ModelManifest {
    /// The two agents the manifest covers (`manifestDriverForBackend`).
    public static func driver(forBackend backend: String?) -> String? {
        switch backend?.lowercased() {
        case "claude": "claudeAgent"
        case "codex": "codex"
        default: nil
        }
    }

    public static func displayVersion(_ version: String) -> String {
        version.hasPrefix("v") ? version : "v\(version)"
    }

    /// Dotted numeric comparison, ignoring a leading `v` and any pre-release suffix.
    public static func compareVersions(_ a: String, _ b: String) -> Int {
        func parts(_ value: String) -> [Int] {
            var text = Substring(value)
            if text.hasPrefix("v") { text = text.dropFirst() }
            let core = text.split(whereSeparator: { $0 == "-" || $0 == "+" }).first ?? ""
            return core.split(separator: ".").map { Int($0) ?? 0 }
        }
        let (left, right) = (parts(a), parts(b))
        for index in 0 ..< max(left.count, right.count) {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r { return l < r ? -1 : 1 }
        }
        return 0
    }

    /// "Update the CLI to vX or newer to use A, B, and C", or nil with nothing to say.
    public static func updateNotice(_ models: [UpdateRequiredModel]) -> String? {
        guard let highest = models.map(\.minVersion).reduce(nil, { (best: String?, version) in
            guard let best else { return version }
            return compareVersions(version, best) > 0 ? version : best
        }) else { return nil }
        let names = models.map(\.name)
        let list = names.count <= 2
            ? names.joined(separator: " and ")
            : names.dropLast().joined(separator: ", ") + ", and " + names[names.count - 1]
        return "Update the CLI on your host Mac to \(displayVersion(highest)) or newer to use \(list)."
    }
}

extension CommandCenterAPIClient {
    /// Annotate a picker's model ids; any failure yields no hints.
    public func modelManifestHints(backend: String?, modelIDs: [String]) async -> ModelManifestHints {
        guard let driver = ModelManifest.driver(forBackend: backend), !modelIDs.isEmpty else { return .empty }
        struct Model: Encodable { let slug: String }
        struct Body: Encodable { let driver: String; let models: [Model] }
        do {
            let body = try JSONEncoder().encode(Body(driver: driver, models: modelIDs.map(Model.init)))
            let data = try await rawRequest("/api/model-manifest/annotate", method: "POST", body: body)
            let envelope = try JSONDecoder().decode(APIEnvelope<ModelManifestHints>.self, from: data)
            return envelope.success ? (envelope.data ?? .empty) : .empty
        } catch {
            return .empty
        }
    }
}
