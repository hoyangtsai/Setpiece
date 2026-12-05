import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's on-device model (Apple Intelligence), through the Foundation Models framework.
/// It runs on this Mac only: nothing is sent anywhere. Needs macOS 26 with Apple
/// Intelligence turned on; otherwise `availability()` says why and nothing is asked.
struct OnDeviceSceneClassifier: SceneClassifier {
    func availability() -> ClassifierAvailability {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return Self.describe(SystemLanguageModel.default.availability)
        }
        #endif
        return .unavailable("Apple Intelligence needs macOS 26 or later")
    }

    func answer(for item: ActivityDescription, scenes: [SceneSummary]) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return try await Self.ask(item, scenes: scenes)
        }
        #endif
        throw Unavailable()
    }

    struct Unavailable: Error, CustomStringConvertible {
        var description: String { "Apple Intelligence needs macOS 26 or later" }
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    @Generable(description: "Which of the person's scenes a new app or website belongs with")
    struct SceneChoice {
        @Guide(description: "The name of one scene, copied exactly from the list, or none if no scene clearly fits")
        var scene: String
    }

    @available(macOS 26.0, *)
    static func describe(_ availability: SystemLanguageModel.Availability) -> ClassifierAvailability {
        switch availability {
        case .available:
            return .available
        case .unavailable(.deviceNotEligible):
            return .unavailable("This Mac can't run Apple Intelligence")
        case .unavailable(.appleIntelligenceNotEnabled):
            return .unavailable("Apple Intelligence is off (System Settings › Apple Intelligence & Siri)")
        case .unavailable(.modelNotReady):
            return .unavailable("Apple Intelligence is still getting ready (downloading its model)")
        case .unavailable(let other):
            return .unavailable("Apple Intelligence is unavailable (\(other))")
        @unknown default:
            return .unavailable("Apple Intelligence is unavailable")
        }
    }

    @available(macOS 26.0, *)
    private static func ask(_ item: ActivityDescription, scenes: [SceneSummary]) async throws -> String {
        // A fresh session each time: one question, no history carried between apps.
        let session = LanguageModelSession(model: .default, instructions: ScenePrompt.instructions)
        let response = try await session.respond(to: ScenePrompt.prompt(for: item, scenes: scenes),
                                                 generating: SceneChoice.self,
                                                 options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 64))
        return response.content.scene
    }
    #endif
}
