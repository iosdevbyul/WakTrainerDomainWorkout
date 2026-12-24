import Foundation

/// Broad muscle groups for exercise classification, not measured activation.
public enum StrengthMuscle: String, Codable, CaseIterable, Sendable, Hashable {
    case chest
    case lats
    case upperBack
    case trapezius
    case anteriorDeltoids
    case lateralDeltoids
    case posteriorDeltoids
    case rotatorCuff
    case biceps
    case triceps
    case forearms
    case abdominals
    case obliques
    case spinalErectors
    case glutes
    case quadriceps
    case hamstrings
    case hipAbductors
    case hipAdductors
    case hipFlexors
    case calves
    case tibialisAnterior
}

/// Approximate primary and assisting muscle groups for a catalog exercise.
/// Arrays retain catalog order. No activation percentages are inferred.
public struct StrengthMuscleTargets: Codable, Equatable, Hashable, Sendable {
    public let primary: [StrengthMuscle]
    public let secondary: [StrengthMuscle]

    public init?(primary: [StrengthMuscle], secondary: [StrengthMuscle] = []) {
        let primarySet = Set(primary)
        let secondarySet = Set(secondary)
        guard !primary.isEmpty,
              primarySet.count == primary.count,
              secondarySet.count == secondary.count,
              primarySet.isDisjoint(with: secondarySet) else { return nil }
        self.primary = primary
        self.secondary = secondary
    }

    private enum CodingKeys: String, CodingKey {
        case primary, secondary
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let primary = try container.decode([StrengthMuscle].self, forKey: .primary)
        let secondary = try container.decodeIfPresent([StrengthMuscle].self, forKey: .secondary) ?? []
        guard let valid = Self(primary: primary, secondary: secondary) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath,
                      debugDescription: "Muscle groups must be unique, disjoint, and have a primary target")
            )
        }
        self = valid
    }
}
