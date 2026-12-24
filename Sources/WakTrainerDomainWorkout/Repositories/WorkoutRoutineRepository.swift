import Foundation
import WakTrainerCoreModels

@MainActor
public protocol WorkoutRoutineRepository: AnyObject {
    func fetchRoutines() throws -> [WorkoutRoutine]
    func saveRoutine(_ routine: WorkoutRoutine) throws
    func deleteRoutine(id: UUID) throws
}

public struct PreviousStrengthExercise: Equatable, Sendable {
    public let date: Date
    public let sets: [StrengthSetRecord]

    public init(date: Date, sets: [StrengthSetRecord]) {
        self.date = date
        self.sets = sets
    }
}

/// The last completed workout containing the same movement AND equipment.
public enum PreviousStrengthExerciseLookup {
    public static func find(
        exerciseID: String,
        equipment: StrengthEquipment,
        in sessions: [StoredWorkoutSession],
        excluding sessionID: UUID? = nil,
        before date: Date = Date()
    ) -> PreviousStrengthExercise? {
        let ordered = sessions.filter {
            $0.persistenceState == .completed &&
            $0.session.id != sessionID &&
            ($0.session.timing.endDate.map { $0 <= date } ?? false)
        }.sorted {
            let lhs = $0.session.timing.endDate ?? .distantPast
            let rhs = $1.session.timing.endDate ?? .distantPast
            if lhs == rhs { return $0.session.id.uuidString < $1.session.id.uuidString }
            return lhs > rhs
        }
        for stored in ordered {
            let sets = stored.session.exerciseRecords.filter {
                $0.kind == .strength && $0.exerciseID == exerciseID &&
                    $0.strengthEquipment == equipment
            }.flatMap { $0.strengthSets.filter(\.isCompleted) }
            if !sets.isEmpty, let end = stored.session.timing.endDate {
                return PreviousStrengthExercise(date: end, sets: sets)
            }
        }
        return nil
    }
}
