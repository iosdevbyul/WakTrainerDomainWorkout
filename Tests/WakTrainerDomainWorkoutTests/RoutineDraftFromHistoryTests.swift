import Foundation
import Testing
import WakTrainerCoreModels
import WakTrainerDomainWorkout

struct RoutineDraftFromHistoryTests {
    private let date = Date(timeIntervalSince1970: 1000)

    private func record(_ id: String?, equipment: StrengthEquipment,
                        sets: [StrengthSetRecord]) -> WorkoutExerciseRecord {
        WorkoutExerciseRecord(exerciseID: id, name: id ?? "Legacy exercise", kind: .strength,
                              strengthEquipment: equipment, startDate: date, strengthSets: sets)
    }

    private func stored(_ records: [WorkoutExerciseRecord],
                        state: WorkoutSessionPersistenceState = .completed) -> StoredWorkoutSession {
        let session = WorkoutSession(
            workout: WorkoutIdentity(workoutID: "strength_training", name: "Strength",
                                     category: "strength", type: .staticWorkout),
            timing: WorkoutTiming(startDate: date, endDate: date), exerciseRecords: records)
        return StoredWorkoutSession(session: session, persistenceState: state,
                                    syncState: .pending, updatedAt: date)
    }

    @Test func copiesOnlyUsableCompletedSetsWithIndependentIdentifiers() throws {
        let warmup = StrengthSetRecord(setNumber: 1, weightKilograms: 40, repetitions: 10,
                                       restDuration: 45, isWarmup: true, isCompleted: true,
                                       effort: StrengthSetEffort(rpe: 7))
        let work = StrengthSetRecord(setNumber: 2, weightKilograms: 60, repetitions: 8,
                                     restDuration: 90, isCompleted: true)
        let incomplete = StrengthSetRecord(setNumber: 3, weightKilograms: 70, repetitions: 5)
        let bodyweight = StrengthSetRecord(setNumber: 1, weightKilograms: 100, repetitions: 12,
                                           isCompleted: true)
        let source = stored([
            record("squat", equipment: .barbell, sets: [warmup, incomplete]),
            record("squat", equipment: .barbell, sets: [work]),
            record("squat", equipment: .bodyweight, sets: [bodyweight]),
            record(nil, equipment: .barbell, sets: [work])
        ])
        let draft = try #require(RoutineDraftFromHistory.make(from: source, now: date))
        try draft.validate()
        #expect(draft.exercises.count == 2)
        #expect(draft.exercises[0].sets.map(\.repetitions) == [10, 8])
        #expect(draft.exercises[0].sets[0].kind == .warmup)
        #expect(draft.exercises[0].sets[0].id != warmup.id)
        #expect(draft.exercises[0].sets[0].effort == nil)
        #expect(draft.exercises[0].sets[1].weightKilograms == 60)
        #expect(draft.exercises[0].sets[1].restSeconds == 90)
        #expect(draft.exercises[1].sets[0].weightKilograms == nil)
        #expect(draft.createdAt == date)
        #expect(source.session.exerciseRecords[0].strengthSets[0].effort?.rpe == 7)
    }

    @Test func rejectsInProgressAndEmptyHistory() {
        let valid = record("squat", equipment: .barbell,
                           sets: [StrengthSetRecord(setNumber: 1, repetitions: 8, isCompleted: true)])
        #expect(RoutineDraftFromHistory.make(from: stored([valid], state: .inProgress)) == nil)
        #expect(RoutineDraftFromHistory.make(from: stored([])) == nil)
    }
}
