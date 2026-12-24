import Foundation
import WakTrainerCoreModels

/// Creates an editable draft from performed sets, without modifying history.
/// Measured effort is intentionally not converted into a future effort target.
public enum RoutineDraftFromHistory {
    public static func make(from stored: StoredWorkoutSession, now: Date = Date()) -> WorkoutRoutine? {
        let session = stored.session
        guard stored.persistenceState == .completed,
              session.timing.endDate != nil,
              session.workout.category == "strength" else { return nil }

        var exercises: [RoutineExercise] = []
        for record in session.exerciseRecords where record.kind == .strength {
            guard let exerciseID = record.exerciseID,
                  !exerciseID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !record.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let equipment = record.strengthEquipment else { continue }
            let sets = record.strengthSets.compactMap { set -> RoutineSet? in
                guard set.isCompleted, let repetitions = set.repetitions,
                      (1...999).contains(repetitions) else { return nil }
                let usesWeight: Bool
                switch equipment {
                case .barbell, .dumbbell, .machine, .kettlebell, .cable: usesWeight = true
                case .bodyweight, .resistanceBand, .other: usesWeight = false
                }
                let weight = set.weightKilograms.flatMap { value in
                    usesWeight && value.isFinite && value > 0 ? value : nil
                }
                let rest = set.restDuration.flatMap { duration -> Int? in
                    guard duration.isFinite, duration >= 0 else { return nil }
                    return Int(min(duration, 3600).rounded())
                } ?? RoutineSet().restSeconds
                return RoutineSet(kind: set.isWarmup ? .warmup : .working,
                                  repetitions: repetitions, weightKilograms: weight,
                                  effort: nil, restSeconds: rest)
            }
            guard !sets.isEmpty else { continue }
            // Preserve first appearance and set order even for legacy sessions
            // with multiple records for the same exercise/equipment pair.
            if let index = exercises.firstIndex(where: {
                $0.matches(exerciseID: exerciseID, equipment: equipment)
            }) {
                exercises[index].sets.append(contentsOf: sets)
            } else {
                exercises.append(RoutineExercise(exerciseID: exerciseID, name: record.name,
                                                 equipment: equipment, sets: sets))
            }
        }

        let originalName = session.workout.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let routine = WorkoutRoutine(name: originalName.isEmpty ? "Workout Routine" : originalName + " Routine",
                                     exercises: exercises, createdAt: now, updatedAt: now)
        guard (try? routine.validate()) != nil else { return nil }
        return routine
    }
}
