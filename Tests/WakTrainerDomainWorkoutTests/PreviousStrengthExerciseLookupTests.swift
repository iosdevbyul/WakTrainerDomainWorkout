import Foundation
import Testing
import WakTrainerCoreModels
import WakTrainerDomainWorkout

struct PreviousStrengthExerciseLookupTests {
    private func stored(at seconds: TimeInterval, equipment: StrengthEquipment,
                        state: WorkoutSessionPersistenceState = .completed,
                        completed: Bool = true) -> StoredWorkoutSession {
        let date = Date(timeIntervalSince1970: seconds)
        let record = WorkoutExerciseRecord(exerciseID: "squat", name: "Squat",
            kind: .strength, strengthEquipment: equipment, startDate: date,
            strengthSets: [StrengthSetRecord(setNumber: 1, weightKilograms: 80,
                repetitions: 8, isCompleted: completed, effort: StrengthSetEffort(rir: 2))])
        let session = WorkoutSession(workout: WorkoutIdentity(workoutID: "strength_training",
            name: "Strength Training", category: "strength", type: .staticWorkout),
            timing: WorkoutTiming(startDate: date, endDate: date),
            exerciseRecords: [record])
        return StoredWorkoutSession(session: session, persistenceState: state,
                                    syncState: .pending, updatedAt: date)
    }

    @Test func findsLatestCompletedMatchingEquipment() {
        let older = stored(at: 100, equipment: .barbell)
        let matching = stored(at: 200, equipment: .barbell)
        let wrongEquipment = stored(at: 300, equipment: .dumbbell)
        let incomplete = stored(at: 400, equipment: .barbell, state: .inProgress)
        let noSets = stored(at: 500, equipment: .barbell, completed: false)
        let result = PreviousStrengthExerciseLookup.find(
            exerciseID: "squat", equipment: .barbell,
            in: [older, matching, wrongEquipment, incomplete, noSets]
        )
        #expect(result?.date == matching.session.timing.endDate)
        #expect(result?.sets.first?.effort?.rir == 2)
        #expect(result?.sets.first?.weightKilograms == 80)
        #expect(PreviousStrengthExerciseLookup.find(exerciseID: "squat",
            equipment: .barbell, in: [matching], excluding: matching.session.id) == nil)
        #expect(PreviousStrengthExerciseLookup.find(exerciseID: "bench_press",
            equipment: .barbell, in: [matching]) == nil)
    }
}
