import Foundation

/// Why an Apple Foundation Models model can't be used right now.
///
/// Read it from ``FoundationModelsInferenceProvider/unavailability`` before you
/// create an agent. Swarm puts the same ``message`` into
/// ``AgentError/inferenceProviderUnavailable(reason:)``.
///
/// ```swift
/// if let problem = FoundationModelsInferenceProvider.unavailability {
///     showNotice(problem.message)
/// }
/// ```
public enum FoundationModelsUnavailability: Sendable, Equatable, CaseIterable {
    /// The device does not support Apple Intelligence.
    case deviceNotEligible
    /// Apple Intelligence is turned off in Settings.
    case appleIntelligenceNotEnabled
    /// The model is not ready yet, for example because it is still downloading.
    case modelNotReady
    /// Apple gave a reason this version of Swarm does not know.
    case unknown

    /// The reason and what the app can do about it, in English.
    public var message: String {
        switch self {
        case .deviceNotEligible:
            "This device does not support Apple Intelligence. Use another inference provider here."
        case .appleIntelligenceNotEnabled:
            "Apple Intelligence is turned off. Ask the user to turn it on in Settings, or use another inference provider."
        case .modelNotReady:
            "The Apple model is not ready yet. It may still be downloading. Try again later, or use another inference provider."
        case .unknown:
            "Apple Foundation Models are unavailable. Use another inference provider."
        }
    }
}

#if canImport(FoundationModels)
import FoundationModels

@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
extension FoundationModelsUnavailability {
    /// `nil` when the model is available.
    init?(_ availability: SystemLanguageModel.Availability) {
        guard case let .unavailable(reason) = availability else { return nil }
        switch reason {
        case .deviceNotEligible: self = .deviceNotEligible
        case .appleIntelligenceNotEnabled: self = .appleIntelligenceNotEnabled
        case .modelNotReady: self = .modelNotReady
        @unknown default: self = .unknown
        }
    }

    /// `nil` when the model is available.
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    init?(_ availability: PrivateCloudComputeLanguageModel.Availability) {
        guard case let .unavailable(reason) = availability else { return nil }
        switch reason {
        case .deviceNotEligible: self = .deviceNotEligible
        case .systemNotReady: self = .modelNotReady
        @unknown default: self = .unknown
        }
    }
}
#endif
