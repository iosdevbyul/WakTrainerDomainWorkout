import Foundation
import Testing
import WakTrainerCoreModels
import WakTrainerDomainWorkout

struct StrengthTrainingAnalyticsTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func day(_ day: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: 12))!
    }

    private func set(_ weight: Double?, _ reps: Int?, warmup: Bool = false,
                     completed: Bool = true) -> StrengthSetRecord {
        StrengthSetRecord(setNumber: 1, weightKilograms: weight, repetitions: reps,
                          isWarmup: warmup, isCompleted: completed)
    }

    private func record(_ id: String?, equipment: StrengthEquipment?, sets: [StrengthSetRecord],
                        date: Date) -> WorkoutExerciseRecord {
        WorkoutExerciseRecord(exerciseID: id, name: id ?? "Legacy", kind: .strength,
                              strengthEquipment: equipment, startDate: date, strengthSets: sets)
    }

    private func stored(_ records: [WorkoutExerciseRecord], date: Date,
                        id: UUID = UUID(), state: WorkoutSessionPersistenceState = .completed,
                        updatedAt: Date? = nil) -> StoredWorkoutSession {
        StoredWorkoutSession(
            session: WorkoutSession(id: id,
                workout: WorkoutIdentity(workoutID: "strength_training", name: "Strength",
                                         category: "strength", type: .staticWorkout),
                timing: WorkoutTiming(startDate: date, endDate: date.addingTimeInterval(1200)),
                exerciseRecords: records),
            persistenceState: state, syncState: .pending, updatedAt: updatedAt ?? date)
    }

    private var catalog: [StrengthExerciseDefinition] {
        [StrengthExerciseDefinition(id: "squat", name: "Squat",
            supportedEquipment: [.barbell, .dumbbell, .bodyweight],
            muscleTargets: StrengthMuscleTargets(primary: [.quadriceps, .glutes],
                                                 secondary: [.hamstrings]))]
    }

    @Test func separatesEquipmentAndPreservesChronologicalRecords() throws {
        let old = stored([record("squat", equipment: .barbell,
            sets: [set(100, 5), set(200, 1, warmup: true), set(999, 1, completed: false)],
            date: day(17))], date: day(17))
        let new = stored([
            record("squat", equipment: .barbell, sets: [set(110, 3)], date: day(22)),
            record("squat", equipment: .barbell, sets: [set(90, 8)], date: day(22)),
            record("squat", equipment: .dumbbell, sets: [set(40, 10)], date: day(22)),
            record("squat", equipment: .bodyweight, sets: [set(100, 20)], date: day(22))
        ], date: day(22))
        let result = StrengthTrainingAnalytics.evaluate(sessions: [new, old],
            catalog: catalog, asOf: day(24), calendar: calendar, weekCount: 2)
        #expect(result.exercises.count == 3)
        let squat = try #require(result.exercises.first { $0.key.equipment == .barbell })
        #expect(squat.points.map(\.id) == [old.session.id, new.session.id])
        #expect(squat.points[0].workingSets == 1)
        #expect(squat.points[0].maximumWeightKilograms == 100)
        #expect(squat.points[1].workingSets == 2)
        #expect(squat.points[1].totalRepetitions == 11)
        #expect(squat.points[1].loggedVolumeKilograms == 1050)
        #expect(squat.bestPoint(for: .maximumWeight)?.id == new.session.id)
        let bodyweight = try #require(result.exercises.first { $0.key.equipment == .bodyweight })
        #expect(bodyweight.points[0].totalRepetitions == 20)
        #expect(bodyweight.points[0].maximumWeightKilograms == nil)
        #expect(bodyweight.points[0].loggedVolumeKilograms == nil)
        #expect(bodyweight.points[0].estimatedOneRepMaxKilograms == nil)
    }

    @Test func countsMuscleRolesAndUnknownsWithoutInferringActivation() throws {
        let day22 = day(22)
        let repeated = set(80, 10)
        let session = stored([
            record("squat", equipment: .barbell, sets: [repeated, repeated, set(50, 10, warmup: true)], date: day22),
            record("unknown", equipment: .machine, sets: [set(30, 10)], date: day22),
            record("squat", equipment: .cable, sets: [set(40, 10)], date: day22),
            record(nil, equipment: nil, sets: [set(nil, nil)], date: day22)
        ], date: day22)
        let result = StrengthTrainingAnalytics.evaluate(sessions: [session],
            catalog: catalog, asOf: day(24), calendar: calendar, weekCount: 2)
        #expect(result.weeks.count == 2)
        #expect(result.weeks[0].totalWorkingSets == 0)
        let current = try #require(result.weeks.last)
        #expect(current.totalWorkingSets == 4)
        #expect(current.unclassifiedWorkingSets == 3)
        #expect(current.primarySets[.quadriceps] == 1)
        #expect(current.primarySets[.glutes] == 1)
        #expect(current.secondarySets[.hamstrings] == 1)
    }

    @Test func excludesFutureInProgressAndStaleDuplicates() {
        let date = day(22)
        let id = UUID()
        let valid = record("squat", equipment: .barbell, sets: [set(90, 5)], date: date)
        let older = stored([valid], date: date, id: id)
        let replacement = stored([valid], date: date, id: id, state: .inProgress, updatedAt: day(23))
        let future = stored([valid], date: day(25))
        let result = StrengthTrainingAnalytics.evaluate(sessions: [older, future, replacement],
            catalog: catalog, asOf: day(24), calendar: calendar)
        #expect(result.exercises.isEmpty)
        #expect(result.weeks.allSatisfy { $0.totalWorkingSets == 0 })
    }

    @Test func estimatesOnlyFinitePositiveLowRepExternalLoads() throws {
        #expect(StrengthTrainingAnalytics.estimatedOneRepMax(weightKilograms: 100, repetitions: 1) == 100)
        let estimate = try #require(StrengthTrainingAnalytics.estimatedOneRepMax(weightKilograms: 90, repetitions: 5))
        #expect(abs(estimate - 105) < 0.00001)
        #expect(StrengthTrainingAnalytics.estimatedOneRepMax(weightKilograms: 100, repetitions: 11) == nil)
        #expect(StrengthTrainingAnalytics.estimatedOneRepMax(weightKilograms: .infinity, repetitions: 5) == nil)
        #expect(StrengthTrainingAnalytics.estimatedOneRepMax(weightKilograms: 0, repetitions: 5) == nil)
    }

    @Test func missingLoadAndRepetitionsRemainUnavailableRatherThanZero() throws {
        let date = day(22)
        let session = stored([record("squat", equipment: .barbell,
            sets: [set(nil, nil), set(.infinity, 5), set(90, 8)], date: date)], date: date)
        let result = StrengthTrainingAnalytics.evaluate(sessions: [session], catalog: catalog,
            asOf: day(24), calendar: calendar)
        let point = try #require(result.exercises.first?.points.first)
        #expect(point.workingSets == 3)
        #expect(point.totalRepetitions == 13)
        #expect(point.maximumWeightKilograms == 90)
        #expect(point.volumeSetCount == 1)
        #expect(point.loggedVolumeKilograms == 720)
    }
}
