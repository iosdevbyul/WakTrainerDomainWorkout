import WakTrainerCoreModels

public struct StrengthExerciseDefinition:
    Identifiable,
    Codable,
    Sendable,
    Equatable,
    Hashable {

    public let id: String
    public let name: String
    public let supportedEquipment:
        [StrengthEquipment]
    /// Nil when the exercise has no verified muscle classification.
    public let muscleTargets: StrengthMuscleTargets?

    public init(
        id: String,
        name: String,
        supportedEquipment:
            [StrengthEquipment],
        muscleTargets: StrengthMuscleTargets? = nil
    ) {
        self.id = id
        self.name = name
        self.supportedEquipment =
            supportedEquipment
        self.muscleTargets = muscleTargets
    }
}
