import Foundation
import Testing
import WakTrainerCoreModels
import WakTrainerDomainWorkout

struct RoutineProgressionEngineTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let settings = RoutineProgressionSettings(minimumRepetitions: 8, maximumRepetitions: 12,
                                                       weightIncrementKilograms: 2.5)

    private func routine(reps: Int = 10, equipment: StrengthEquipment = .barbell,
                         load: Double? = 100) -> WorkoutRoutine {
        WorkoutRoutine(name: "Strength", notes: "Keep notes", exercises: [
            RoutineExercise(exerciseID: "squat", name: "Squat", equipment: equipment, sets: [
                RoutineSet(kind: .warmup, repetitions: 8, weightKilograms: load.map { $0 / 2 }),
                RoutineSet(repetitions: reps, weightKilograms: load, effort: StrengthSetEffort(rir: 3), restSeconds: 120),
                RoutineSet(repetitions: reps, weightKilograms: load, restSeconds: 90)
            ])
        ])
    }

    private func history(_ routine: WorkoutRoutine, daysAgo: Int,
                         id: UUID = UUID(), state: WorkoutSessionPersistenceState = .completed,
                         effort: StrengthSetEffort? = StrengthSetEffort(rir: 2),
                         actualReps: Int? = nil, skip: Bool = false,
                         extraSet: Bool = false, actualLoad: Double? = nil,
                         updatedAt: Date? = nil) -> StoredWorkoutSession {
        let start = now.addingTimeInterval(-Double(daysAgo) * 86_400 - 600)
        let exercise = routine.exercises[0]
        var sets = exercise.sets.enumerated().map { index, target in
            StrengthSetRecord(setNumber: index + 1,
                              weightKilograms: target.kind == .warmup ? target.weightKilograms : (actualLoad ?? target.weightKilograms),
                              repetitions: target.kind == .warmup ? target.repetitions : (actualReps ?? target.repetitions),
                              isWarmup: target.kind == .warmup, isCompleted: true, effort: effort)
        }
        if extraSet { sets.append(StrengthSetRecord(setNumber: sets.count + 1, repetitions: 10, isCompleted: true)) }
        var execution = RoutineExecution(plan: routine)
        if skip { execution.skip(exercise.id) }
        let session = WorkoutSession(id: id,
            workout: WorkoutIdentity(workoutID: "strength_training", name: "Strength",
                                     category: "strength", type: .staticWorkout),
            timing: WorkoutTiming(startDate: start, endDate: start.addingTimeInterval(600)),
            exerciseRecords: [WorkoutExerciseRecord(exerciseID: exercise.exerciseID, name: exercise.name,
                 kind: .strength, strengthEquipment: exercise.equipment, startDate: start, strengthSets: sets)],
            routineExecution: execution)
        return StoredWorkoutSession(session: session, persistenceState: state,
                                    syncState: .pending, updatedAt: updatedAt ?? start)
    }

    @Test func proposesOneMoreRepAndOnlyAppliesSelectedDraftSets() throws {
        let plan = routine()
        let first = history(plan, daysAgo: 4)
        let second = history(plan, daysAgo: 1, effort: StrengthSetEffort(rpe: 8))
        let result = try RoutineProgressionEngine.review(routine: plan, sessions: [first, second],
                                                         settings: settings, asOf: now)
        #expect(result.count == 2)
        #expect(result.allSatisfy { $0.reason == .addRepetition })
        #expect(result[0].setNumber == 2)
        #expect(result[0].evidenceSessionIDs == [second.session.id, first.session.id])
        #expect(result[0].proposed?.repetitions == 11)
        #expect(result[0].proposed?.weightKilograms == 100)
        let revised = try RoutineProgressionEngine.applying(result, selected: [result[0].id], to: plan)
        #expect(revised.exercises[0].sets[0] == plan.exercises[0].sets[0])
        #expect(revised.exercises[0].sets[1].repetitions == 11)
        #expect(revised.exercises[0].sets[1].effort == plan.exercises[0].sets[1].effort)
        #expect(revised.exercises[0].sets[1].restSeconds == 120)
        #expect(revised.exercises[0].sets[2] == plan.exercises[0].sets[2])
        #expect(revised.notes == plan.notes)
        #expect(plan.exercises[0].sets[1].repetitions == 10)
        #expect(first.session.routineExecution?.plan == plan)
    }

    @Test func increasesLoadOnlyAtRepCeilingAndWithBoundedExplicitIncrement() throws {
        let plan = routine(reps: 12)
        let sessions = [history(plan, daysAgo: 4), history(plan, daysAgo: 1)]
        let result = try RoutineProgressionEngine.review(routine: plan, sessions: sessions,
                                                         settings: settings, asOf: now)
        #expect(result.allSatisfy { $0.reason == .increaseLoad })
        #expect(result[0].proposed?.weightKilograms == 102.5)
        #expect(result[0].proposed?.repetitions == 8)
        for increment in [nil, 6.0] as [Double?] {
            let unavailable = try RoutineProgressionEngine.review(routine: plan, sessions: sessions,
                settings: RoutineProgressionSettings(minimumRepetitions: 8, maximumRepetitions: 12,
                                                     weightIncrementKilograms: increment), asOf: now)
            #expect(unavailable.allSatisfy { $0.reason == .loadIncrementUnavailable && $0.proposed == nil })
        }
    }

    @Test func omitsLoadProgressionForBodyweightAndUnsupportedEquipment() throws {
        let plan = routine(reps: 12, equipment: .bodyweight, load: nil)
        let result = try RoutineProgressionEngine.review(routine: plan,
            sessions: [history(plan, daysAgo: 1), history(plan, daysAgo: 2)], settings: settings, asOf: now)
        #expect(result.allSatisfy { $0.proposed == nil && $0.reason == .loadIncrementUnavailable })
        let band = routine(equipment: .resistanceBand, load: nil)
        let unavailable = try RoutineProgressionEngine.review(routine: band,
            sessions: [history(band, daysAgo: 1), history(band, daysAgo: 2)], settings: settings, asOf: now)
        #expect(unavailable.allSatisfy { $0.reason == .unsupportedEquipment })
    }

    @Test func rejectsMissingEffortHighEffortMissedTargetsAndChangedLoad() throws {
        let plan = routine()
        let valid = history(plan, daysAgo: 2)
        let cases: [(StoredWorkoutSession, RoutineProgressionReason)] = [
            (history(plan, daysAgo: 1, effort: nil), .missingEffort),
            (history(plan, daysAgo: 1, effort: StrengthSetEffort(rir: 0)), .highReportedEffort),
            (history(plan, daysAgo: 1, actualReps: 9), .targetNotMet),
            (history(plan, daysAgo: 1, actualLoad: 95), .missingLoad),
            (history(plan, daysAgo: 1, skip: true), .inconsistentRoutine),
            (history(plan, daysAgo: 1, extraSet: true), .inconsistentRoutine)
        ]
        for (invalid, reason) in cases {
            let result = try RoutineProgressionEngine.review(routine: plan, sessions: [valid, invalid],
                                                             settings: settings, asOf: now)
            #expect(result.allSatisfy { $0.reason == reason && $0.proposed == nil })
        }
    }

    @Test func rejectsOldFutureInProgressDuplicateAndDifferentRoutineHistory() throws {
        let plan = routine()
        let valid = history(plan, daysAgo: 2)
        let replaced = history(plan, daysAgo: 1)
        let newer = history(plan, daysAgo: 1, id: replaced.session.id, state: .inProgress, updatedAt: now)
        let sessions = [valid, valid, history(plan, daysAgo: 43), history(plan, daysAgo: -1),
                        history(routine(), daysAgo: 1), replaced, newer]
        let result = try RoutineProgressionEngine.review(routine: plan, sessions: sessions,
                                                         settings: settings, asOf: now)
        #expect(result.allSatisfy { $0.reason == .insufficientRecentHistory && $0.proposed == nil })
    }

    @Test func rejectsChangedPlanStaleApprovalAndInvalidRange() throws {
        let plan = routine()
        let sessions = [history(plan, daysAgo: 1), history(plan, daysAgo: 2)]
        let review = try RoutineProgressionEngine.review(routine: plan, sessions: sessions,
                                                         settings: settings, asOf: now)
        var changed = plan
        changed.exercises[0].sets[1].repetitions = 11
        let result = try RoutineProgressionEngine.review(routine: changed, sessions: sessions,
                                                         settings: settings, asOf: now)
        #expect(result.allSatisfy { $0.reason == .inconsistentRoutine && $0.proposed == nil })
        #expect(throws: RoutineProgressionError.staleReview) {
            try RoutineProgressionEngine.applying(review, selected: [review[0].id], to: changed)
        }
        #expect(throws: RoutineProgressionError.invalidSettings) {
            try RoutineProgressionEngine.review(routine: plan, sessions: sessions,
                settings: RoutineProgressionSettings(minimumRepetitions: 31, maximumRepetitions: 12), asOf: now)
        }
    }
}
