import Foundation

/// A model provider from `GET /api/providers`, for Uriel CLI (aionrs) chats,
/// which run on a provider model instead of a CLI agent's own list.
public struct ModelProvider: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let models: [String]
    public let modelEnabled: [String: Bool]

    public init(id: String, name: String, models: [String], modelEnabled: [String: Bool] = [:]) {
        self.id = id
        self.name = name
        self.models = models
        self.modelEnabled = modelEnabled
    }

    enum CodingKeys: String, CodingKey {
        case id, name, models
        case modelEnabled = "model_enabled"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? ""
        models = (try? container.decodeIfPresent([String].self, forKey: .models)) ?? []
        modelEnabled = (try? container.decodeIfPresent([String: Bool].self, forKey: .modelEnabled)) ?? [:]
    }

    /// `getAvailableModels` without the web's name-based capability filter:
    /// the models not switched off.
    public var availableModels: [String] { models.filter { modelEnabled[$0] != false } }

    /// `useGuidModelSelection` plus the assistant default: the saved model when
    /// a provider offers it, else the first provider's first model; nil when
    /// there is none (the web then refuses to start: "No model configured").
    public static func defaultModel(in providers: [ModelProvider], preferred: String?) -> NewChatRequestBody.ProviderModel? {
        let usable = providers.filter { !$0.availableModels.isEmpty }
        if let preferred, let provider = usable.first(where: { $0.availableModels.contains(preferred) }) {
            return .init(providerID: provider.id, model: preferred)
        }
        guard let first = usable.first, let model = first.availableModels.first else { return nil }
        return .init(providerID: first.id, model: model)
    }
}

extension CommandCenterAPIClient {
    /// Configured model providers (`GET /api/providers`).
    public func modelProviders() async throws -> [ModelProvider] {
        let data = try await rawGet("/api/providers")
        let envelope = try JSONDecoder().decode(APIEnvelope<[Lossy<ModelProvider>]>.self, from: data)
        guard envelope.success, let items = envelope.data else { throw APIClientError.missingData }
        return items.compactMap(\.value)
    }
}
