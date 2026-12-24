import Foundation
import WakTrainerCoreModels

/// Set-count progress, not an assertion that the recorded weight, repetitions,
/// or effort met the corresponding planned targets.
public struct RoutineExerciseProgress: Identifiable, Equatable, Sendable {
    public let exercise: RoutineExercise
    public let recordedSets: Int
    public let wasSkipped: Bool

    public var id: UUID { exercise.id }
    public var plannedSets: Int { exercise.sets.count }
    public var completedPlannedSets: Int { min(plannedSets, recordedSets) }
    public var remainingSets: Int { max(0, plannedSets - recordedSets) }
    public var additionalSets: Int { max(0, recordedSets - plannedSets) }
}

public struct RoutineWorkoutProgress: Equatable, Sendable {
    public let routineName: String
    public let exercises: [RoutineExerciseProgress]
    public let unplannedSets: Int

    public var plannedSets: Int { exercises.reduce(0) { $0 + $1.plannedSets } }
    public var completedPlannedSets: Int { exercises.reduce(0) { $0 + $1.completedPlannedSets } }
    public var remainingSets: Int { exercises.reduce(0) { $0 + $1.remainingSets } }
    public var additionalSets: Int { exercises.reduce(unplannedSets) { $0 + $1.additionalSets } }

    public static func evaluate(_ session: WorkoutSession) -> RoutineWorkoutProgress? {
        guard let execution = session.routineExecution else { return nil }
        let records = session.exerciseRecords.filter { $0.kind == .strength }
        let progress = execution.plan.exercises.map { exercise in
            let count = records.filter {
                exercise.matches(exerciseID: $0.exerciseID, equipment: $0.strengthEquipment)
            }.flatMap(\.strengthSets).filter(\.isCompleted).count
            return RoutineExerciseProgress(
                exercise: exercise, recordedSets: count,
                wasSkipped: execution.skippedExerciseIDs.contains(exercise.id)
            )
        }
        let unplanned = records.filter { record in
            !execution.plan.exercises.contains {
                $0.matches(exerciseID: record.exerciseID, equipment: record.strengthEquipment)
            }
        }.flatMap(\.strengthSets).filter(\.isCompleted).count
        return RoutineWorkoutProgress(routineName: execution.plan.name, exercises: progress,
                                      unplannedSets: unplanned)
    }
}
