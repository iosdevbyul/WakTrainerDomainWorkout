import Foundation
import Testing
import WakTrainerCoreModels
import WakTrainerDomainWorkout

struct StrengthPersonalRecordsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func set(_ load: Double?, _ reps: Int?, warmup: Bool = false,
                     completed: Bool = true, id: UUID = UUID()) -> StrengthSetRecord {
        StrengthSetRecord(id: id, setNumber: 1, weightKilograms: load, repetitions: reps,
                          isWarmup: warmup, isCompleted: completed)
    }

    private func record(_ equipment: StrengthEquipment?, _ sets: [StrengthSetRecord],
                        movement: String? = "squat") -> WorkoutExerciseRecord {
        WorkoutExerciseRecord(exerciseID: movement, name: "Squat", kind: .strength,
                              strengthEquipment: equipment, startDate: now, strengthSets: sets)
    }

    private func stored(_ daysAgo: Int, _ records: [WorkoutExerciseRecord],
                        id: UUID = UUID(), state: WorkoutSessionPersistenceState = .completed,
                        updatedAt: Date? = nil) -> StoredWorkoutSession {
        let end = now.addingTimeInterval(-Double(daysAgo) * 86_400)
        let session = WorkoutSession(id: id,
            workout: WorkoutIdentity(workoutID: "strength_training", name: "Strength",
                                     category: "strength", type: .staticWorkout),
            timing: WorkoutTiming(startDate: end.addingTimeInterval(-600), endDate: end),
            exerciseRecords: records)
        return StoredWorkoutSession(session: session, persistenceState: state,
                                    syncState: .pending, updatedAt: updatedAt ?? end)
    }

    @Test func tracksStrictImprovementsAndKeepsOriginalSetEvidence() throws {
        let baseSet = set(80, 8)
        let improvedSet = set(90, 8)
        let first = stored(30, [record(.barbell, [baseSet, set(70, 8)])])
        let second = stored(20, [record(.barbell, [improvedSet, set(85, 10)])])
        let tie = stored(10, [record(.barbell, [set(90, 8)])])
        let lower = stored(1, [record(.barbell, [set(85, 8)])])
        let result = StrengthPersonalRecords.evaluate(sessions: [lower, tie, first, second], asOf: now)
        let exercise = try #require(result.first)
        let series = try #require(exercise.series.first { $0.metric == .heaviestLoad })
        #expect(series.events.map(\.sessionID) == [first.session.id, second.session.id])
        #expect(series.events.map(\.setID) == [baseSet.id, improvedSet.id])
        #expect(series.events.map(\.value) == [80, 90])
        #expect(series.events[0].previousValue == nil)
        #expect(series.best?.improvement == 10)
        let range = series.period(since: now.addingTimeInterval(-25 * 86_400))
        #expect(range.baseline?.value == 80)
        #expect(range.events.map(\.value) == [90])
        #expect(range.change == 10)
        #expect(range.improvementCount == 1)
        let quiet = series.period(since: now.addingTimeInterval(-5 * 86_400))
        #expect(quiet.events.isEmpty)
        #expect(quiet.change == nil)
        #expect(quiet.improvementCount == 0)
        #expect(series.period().change == 10)
    }

    @Test func comparesExactRepCountAndExactStoredLoadSeparately() throws {
        let result = StrengthPersonalRecords.evaluate(sessions: [
            stored(4, [record(.barbell, [set(80, 8), set(100, 3)])]),
            stored(3, [record(.barbell, [set(85, 8), set(80, 9)])]),
            stored(2, [record(.barbell, [set(90, 6), set(80, 10)])]),
            stored(1, [record(.dumbbell, [set(120, 8)])])
        ], asOf: now)
        #expect(result.count == 2)
        let barbell = try #require(result.first { $0.key.equipment == .barbell })
        let exactReps = try #require(barbell.series.first { $0.metric == .loadAtRepetitions(8) })
        #expect(exactReps.events.map(\.value) == [80, 85])
        let exactLoad = try #require(barbell.series.first { $0.metric == .repetitionsAtLoad(80) })
        #expect(exactLoad.events.map(\.value) == [8, 9, 10])
        let maxLoad = try #require(barbell.series.first { $0.metric == .heaviestLoad })
        #expect(maxLoad.best?.value == 100)
        let e1rm = try #require(barbell.series.first { $0.metric == .estimatedOneRepMax })
        #expect(e1rm.best?.weightKilograms == 100)
        #expect(e1rm.best?.repetitions == 3)
    }

    @Test func excludesWarmupsInvalidValuesAndNonComparableEquipment() throws {
        let result = StrengthPersonalRecords.evaluate(sessions: [
            stored(1, [
                record(.barbell, [set(500, 8, warmup: true), set(400, 8, completed: false),
                                  set(.infinity, 8), set(300, nil), set(200, 0), set(0, 8), set(80, 12)]),
                record(.bodyweight, [set(nil, 15), set(100, 99), set(nil, 0)]),
                record(.resistanceBand, [set(100, 20)]), record(.other, [set(200, 10)]),
                record(nil, [set(200, 10)]), record(.barbell, [set(200, 10)], movement: nil)
            ])
        ], asOf: now)
        #expect(result.count == 2)
        let barbell = try #require(result.first { $0.key.equipment == .barbell })
        #expect(barbell.series.first { $0.metric == .heaviestLoad }?.best?.value == 80)
        #expect(!barbell.series.contains { $0.metric == .estimatedOneRepMax })
        let bodyweight = try #require(result.first { $0.key.equipment == .bodyweight })
        #expect(bodyweight.series.map(\.metric) == [.mostBodyweightRepetitions])
        #expect(bodyweight.series.first?.best?.value == 15)
    }

    @Test func excludesRepeatedSetIDsAndConflictingOrStaleSessionRevisions() throws {
        let base = stored(6, [record(.barbell, [set(80, 8)])])
        let duplicate = set(400, 8)
        let repeated1 = stored(4, [record(.barbell, [duplicate, duplicate])])
        let repeated2 = stored(3, [record(.barbell, [duplicate])])
        let old = stored(2, [record(.barbell, [set(200, 8)])])
        let replacement = stored(2, [], id: old.session.id, state: .inProgress, updatedAt: now)
        let conflict = stored(1, [record(.barbell, [set(300, 8)])])
        let tie = stored(1, [], id: conflict.session.id)
        let result = StrengthPersonalRecords.evaluate(sessions: [base, base, repeated1, repeated2,
            old, replacement, conflict, tie, stored(-1, [record(.barbell, [set(900, 8)])])], asOf: now)
        let series = try #require(result.first?.series.first { $0.metric == .heaviestLoad })
        #expect(series.events.map(\.value) == [80])
        #expect(series.period().change == nil)
    }

    @Test func doesNotInventAnOrderForIdenticalCompletionTimes() throws {
        let one = stored(1, [record(.barbell, [set(90, 8), set(95, 8)])])
        let two = stored(1, [record(.barbell, [set(110, 8)])])
        let result = StrengthPersonalRecords.evaluate(sessions: [one, two], asOf: now)
        let series = try #require(result.first?.series.first { $0.metric == .heaviestLoad })
        #expect(series.events.map(\.value) == [110])
        #expect(series.best?.sessionID == two.session.id)
        #expect(series.period().improvementCount == 0)
    }
}
