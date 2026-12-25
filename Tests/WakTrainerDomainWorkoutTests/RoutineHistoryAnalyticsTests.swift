import Foundation
import Testing
import WakTrainerCoreModels
import WakTrainerDomainWorkout

struct RoutineHistoryAnalyticsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func routine() -> WorkoutRoutine {
        WorkoutRoutine(name: "Original", exercises: [
            RoutineExercise(exerciseID: "squat", name: "Squat", equipment: .barbell, sets: [
                RoutineSet(kind: .warmup, repetitions: 8, weightKilograms: 40),
                RoutineSet(repetitions: 10, weightKilograms: 100),
                RoutineSet(repetitions: 8, weightKilograms: 110)
            ]),
            RoutineExercise(exerciseID: "pushup", name: "Push-up", equipment: .bodyweight,
                            sets: [RoutineSet(repetitions: 10)])
        ])
    }

    private func record(_ exercise: RoutineExercise, sets: [StrengthSetRecord]) -> WorkoutExerciseRecord {
        WorkoutExerciseRecord(exerciseID: exercise.exerciseID, name: exercise.name,
                              kind: .strength, strengthEquipment: exercise.equipment,
                              startDate: now, strengthSets: sets)
    }

    private func set(_ number: Int, _ reps: Int?, _ load: Double?, warmup: Bool = false,
                     completed: Bool = true) -> StrengthSetRecord {
        StrengthSetRecord(setNumber: number, weightKilograms: load, repetitions: reps,
                          isWarmup: warmup, isCompleted: completed)
    }

    private func stored(_ plan: WorkoutRoutine, daysAgo: Int,
                        records: [WorkoutExerciseRecord]? = nil,
                        skipped: Bool = false, id: UUID = UUID(),
                        state: WorkoutSessionPersistenceState = .completed,
                        updatedAt: Date? = nil, includePlan: Bool = true) -> StoredWorkoutSession {
        let end = now.addingTimeInterval(-Double(daysAgo) * 86_400)
        var execution = RoutineExecution(plan: plan)
        if skipped { execution.skip(plan.exercises[1].id) }
        let defaults = [
            record(plan.exercises[0], sets: [set(1, 8, 40, warmup: true), set(2, 10, 100), set(3, 8, 100)]),
            record(plan.exercises[1], sets: [set(1, 12, nil)])
        ]
        let session = WorkoutSession(id: id,
            workout: WorkoutIdentity(workoutID: "strength_training", name: "Strength",
                                     category: "strength", type: .staticWorkout),
            timing: WorkoutTiming(startDate: end.addingTimeInterval(-600), endDate: end),
            exerciseRecords: records ?? defaults,
            routineExecution: includePlan ? execution : nil)
        return StoredWorkoutSession(session: session, persistenceState: state,
                                    syncState: .pending, updatedAt: updatedAt ?? end)
    }

    @Test func comparesRepetitionsAndExplicitLoadAndExcludesWarmups() throws {
        let plan = routine()
        let result = try #require(RoutineHistoryAnalytics.summarize(stored(plan, daysAgo: 1).session))
        #expect(result.counts.planned == 3)
        #expect(result.counts.achieved == 2)
        #expect(result.counts.belowTarget == 1)
        #expect(result.counts.comparable == 3)
        #expect(result.counts.verifiedAchievementRate == 2.0 / 3.0)
        #expect(result.counts.comparisonCoverage == 1)
        #expect(result.exercises[0].targets.map(\.setNumber) == [2, 3])
        #expect(result.exercises[0].recordedNonWarmupSets == 2)
    }

    @Test func usesEachHistoricalPlanAndStableRoutineIDAfterEditing() throws {
        let original = routine()
        var edited = original
        edited.name = "Renamed"
        edited.exercises[0].sets[1].repetitions = 12
        let before = stored(original, daysAgo: 4)
        let after = stored(edited, daysAgo: 1)
        let result = RoutineHistoryAnalytics.evaluate(routineID: original.id,
            sessions: [before, after, stored(original.duplicated(name: "Original"), daysAgo: 1)], asOf: now)
        #expect(result.sessions.map(\.id) == [after.session.id, before.session.id])
        #expect(result.sessions.map(\.routineName) == ["Renamed", "Original"])
        #expect(result.sessions[0].exercises[0].targets[0].outcome == .belowTarget)
        #expect(result.sessions[1].exercises[0].targets[0].outcome == .achieved)
        #expect(result.counts.planned == 6)
        #expect(result.counts.achieved == 3)
    }

    @Test func keepsSkippedMissingAndUnverifiableOutOfComparableDenominator() throws {
        let plan = routine()
        let source = stored(plan, daysAgo: 1, records: [
            record(plan.exercises[0], sets: [set(1, 8, 40, warmup: true), set(2, 10, nil),
                                            set(3, 8, 110, completed: false)])
        ], skipped: true)
        let result = try #require(RoutineHistoryAnalytics.summarize(source.session))
        #expect(result.counts.notComparable == 1)
        #expect(result.counts.notRecorded == 1)
        #expect(result.counts.skipped == 1)
        #expect(result.counts.comparable == 0)
        #expect(result.counts.verifiedAchievementRate == nil)
        #expect(result.counts.comparisonCoverage == 0)
    }

    @Test func refusesAmbiguousOrdinalMatchesOrMultipleExerciseRecords() throws {
        let plan = routine()
        let squat = plan.exercises[0]
        let warmup = set(1, 8, 40, warmup: true)
        let first = set(2, 10, 100)
        let last = set(3, 8, 110)
        let cases = [
            [record(squat, sets: [warmup, last])],
            [record(squat, sets: [warmup, first, first])],
            [record(squat, sets: [warmup, last, first])],
            [record(squat, sets: [warmup, first, last, set(4, 8, 110)])],
            [record(squat, sets: [warmup, first]), record(squat, sets: [last])],
            [record(squat, sets: [warmup, set(2, 10, 100, warmup: true), last])]
        ]
        for records in cases {
            let result = try #require(RoutineHistoryAnalytics.summarize(stored(plan, daysAgo: 1, records: records).session))
            #expect(result.exercises[0].targets.allSatisfy { $0.outcome == .notComparable && $0.actual == nil })
            #expect(result.counts.notRecorded == 1)
        }
    }

    @Test func filtersTimeStateLegacyAndNewestDuplicateWithoutCountingTwice() {
        let plan = routine()
        let valid = stored(plan, daysAgo: 2)
        let old = stored(plan, daysAgo: 3)
        let latest = stored(plan, daysAgo: 3, id: old.session.id, state: .inProgress, updatedAt: now)
        let conflicting = stored(plan, daysAgo: 1)
        let tie = stored(plan, daysAgo: 1, records: [], id: conflicting.session.id)
        let result = RoutineHistoryAnalytics.evaluate(routineID: plan.id, sessions: [
            valid, valid, old, latest, conflicting, tie, stored(plan, daysAgo: 40),
            stored(plan, daysAgo: -1), stored(plan, daysAgo: 1, includePlan: false)
        ], since: now.addingTimeInterval(-30 * 86_400), asOf: now)
        #expect(result.sessions.map(\.id) == [valid.session.id])
        let empty = RoutineHistoryAnalytics.evaluate(routineID: UUID(), sessions: [valid], asOf: now)
        #expect(empty.counts.planned == 0)
        #expect(empty.counts.verifiedAchievementRate == nil)
        #expect(empty.counts.comparisonCoverage == nil)
    }

    @Test func distinguishesUnplannedWorkAndRepetitionOnlyTargets() throws {
        var plan = routine()
        plan.exercises[0].sets[1].weightKilograms = nil
        let extra = WorkoutExerciseRecord(exerciseID: "row", name: "Row", kind: .strength,
            strengthEquipment: .cable, startDate: now,
            strengthSets: [set(1, 10, 20), set(2, 10, 20, warmup: true)])
        let result = try #require(RoutineHistoryAnalytics.summarize(stored(plan, daysAgo: 1, records: [
            record(plan.exercises[0], sets: [set(1, 8, 40, warmup: true), set(2, 10, nil), set(3, 7, 110)]),
            record(plan.exercises[1], sets: [set(1, nil, nil)]), extra
        ]).session))
        #expect(result.counts.achieved == 1)
        #expect(result.counts.belowTarget == 1)
        #expect(result.counts.notComparable == 1)
        #expect(result.recordedUnplannedNonWarmupSets == 1)
        #expect(result.counts.verifiedAchievementRate == 0.5)
        #expect(result.counts.comparisonCoverage == 2.0 / 3.0)
    }
}
