import Foundation
import WakTrainerCoreModels

/// Achievement compares only recorded repetitions and explicitly planned
/// external load. It does not evaluate effort, technique, rest or readiness.
public enum RoutineTargetOutcome: String, Codable, Hashable, Sendable {
    case achieved, belowTarget, notRecorded, skipped, notComparable
}

public struct RoutineSetAchievement: Identifiable, Equatable, Sendable {
    public var id: UUID { target.id }
    public let setNumber: Int
    public let target: RoutineSet
    public let actual: StrengthSetRecord?
    public let outcome: RoutineTargetOutcome
}

public struct RoutineExerciseAchievement: Identifiable, Equatable, Sendable {
    public var id: UUID { exercise.id }
    public let exercise: RoutineExercise
    public let recordedNonWarmupSets: Int
    public let targets: [RoutineSetAchievement]
}

public struct RoutineAchievementCounts: Equatable, Sendable {
    public let achieved: Int
    public let belowTarget: Int
    public let notRecorded: Int
    public let skipped: Int
    public let notComparable: Int

    public var planned: Int { achieved + belowTarget + notRecorded + skipped + notComparable }
    public var comparable: Int { achieved + belowTarget }
    public var verifiedAchievementRate: Double? {
        comparable > 0 ? Double(achieved) / Double(comparable) : nil
    }
    public var comparisonCoverage: Double? {
        planned > 0 ? Double(comparable) / Double(planned) : nil
    }

    fileprivate init(outcomes: [RoutineTargetOutcome]) {
        var counts: [RoutineTargetOutcome: Int] = [:]
        for outcome in outcomes { counts[outcome, default: 0] += 1 }
        achieved = counts[.achieved, default: 0]
        belowTarget = counts[.belowTarget, default: 0]
        notRecorded = counts[.notRecorded, default: 0]
        skipped = counts[.skipped, default: 0]
        notComparable = counts[.notComparable, default: 0]
    }
}

public struct RoutineSessionAchievement: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let routineID: UUID
    public let routineName: String
    public let startDate: Date
    public let endDate: Date
    public let exercises: [RoutineExerciseAchievement]
    public let recordedUnplannedNonWarmupSets: Int

    public var counts: RoutineAchievementCounts {
        RoutineAchievementCounts(outcomes: exercises.flatMap { $0.targets.map(\.outcome) })
    }
}

public struct RoutineHistorySummary: Equatable, Sendable {
    public let routineID: UUID
    public let sessions: [RoutineSessionAchievement]

    public var counts: RoutineAchievementCounts {
        RoutineAchievementCounts(outcomes: sessions.flatMap { session in
            session.exercises.flatMap { $0.targets.map(\.outcome) }
        })
    }
}

/// Reports each session against its own immutable plan snapshot, never the
/// latest edited routine. Legacy actual sets carry set numbers but no planned
/// set UUID, so only a unique, complete ordinal match can establish attribution.
public enum RoutineHistoryAnalytics {
    public static func evaluate(
        routineID: UUID,
        sessions: [StoredWorkoutSession],
        since: Date? = nil,
        asOf: Date = Date()
    ) -> RoutineHistorySummary {
        var latest: [UUID: StoredWorkoutSession] = [:]
        var ambiguous = Set<UUID>()
        for entry in sessions {
            let id = entry.session.id
            if let current = latest[id] {
                if entry.updatedAt < current.updatedAt { continue }
                if entry.updatedAt == current.updatedAt {
                    if entry.session != current.session || entry.persistenceState != current.persistenceState {
                        ambiguous.insert(id)
                    }
                    continue
                }
            }
            latest[id] = entry
            ambiguous.remove(id)
        }

        let matches = latest.values.compactMap { entry -> RoutineSessionAchievement? in
            guard !ambiguous.contains(entry.session.id), entry.persistenceState == .completed,
                  entry.session.routineExecution?.plan.id == routineID,
                  let result = summarize(entry.session), result.endDate <= asOf,
                  since.map({ result.endDate >= $0 }) ?? true else { return nil }
            return result
        }.sorted {
            if $0.endDate == $1.endDate { return $0.id.uuidString < $1.id.uuidString }
            return $0.endDate > $1.endDate
        }
        return RoutineHistorySummary(routineID: routineID, sessions: matches)
    }

    /// Also usable by an existing completed-workout report when its saved
    /// routine has since been renamed or deleted.
    public static func summarize(_ session: WorkoutSession) -> RoutineSessionAchievement? {
        guard let execution = session.routineExecution,
              let end = session.timing.endDate,
              end >= session.timing.startDate,
              (try? execution.plan.validate()) != nil else { return nil }

        let records = session.exerciseRecords.filter { $0.kind == .strength }
        let exercises = execution.plan.exercises.map { exercise -> RoutineExerciseAchievement in
            let matching = records.filter {
                exercise.matches(exerciseID: $0.exerciseID, equipment: $0.strengthEquipment)
            }
            let actual = matching.flatMap(\.strengthSets)
            let recorded = actual.filter { $0.isCompleted && !$0.isWarmup }.count
            let wasSkipped = execution.skippedExerciseIDs.contains(exercise.id)
            let aligned = !wasSkipped && matching.count == 1 &&
                actual.count == exercise.sets.count &&
                Set(actual.map(\.id)).count == actual.count &&
                exercise.sets.allSatisfy { $0.kind == .working || $0.kind == .warmup } &&
                actual.enumerated().allSatisfy { index, set in
                    set.setNumber == index + 1 && set.isWarmup == (exercise.sets[index].kind == .warmup)
                }

            let targets = exercise.sets.enumerated().compactMap { index, target -> RoutineSetAchievement? in
                guard target.kind == .working else { return nil }
                let matched: StrengthSetRecord? = aligned ? actual[index] : nil
                let outcome: RoutineTargetOutcome
                if wasSkipped && actual.isEmpty {
                    outcome = .skipped
                } else if actual.isEmpty {
                    outcome = .notRecorded
                } else if let matched {
                    outcome = compare(target, with: matched, equipment: exercise.equipment)
                } else {
                    outcome = .notComparable
                }
                return RoutineSetAchievement(setNumber: index + 1, target: target,
                                             actual: matched, outcome: outcome)
            }
            return RoutineExerciseAchievement(exercise: exercise, recordedNonWarmupSets: recorded, targets: targets)
        }
        let unplanned = records.filter { record in
            !execution.plan.exercises.contains {
                $0.matches(exerciseID: record.exerciseID, equipment: record.strengthEquipment)
            }
        }.flatMap(\.strengthSets).filter { $0.isCompleted && !$0.isWarmup }.count
        return RoutineSessionAchievement(id: session.id, routineID: execution.plan.id,
            routineName: execution.plan.name, startDate: session.timing.startDate,
            endDate: end, exercises: exercises, recordedUnplannedNonWarmupSets: unplanned)
    }

    private static func compare(_ target: RoutineSet, with actual: StrengthSetRecord,
                                equipment: StrengthEquipment) -> RoutineTargetOutcome {
        guard actual.isCompleted else { return .notRecorded }
        guard let reps = actual.repetitions, (1...999).contains(reps) else { return .notComparable }
        if let plannedLoad = target.weightKilograms {
            switch equipment {
            case .barbell, .dumbbell, .machine, .kettlebell, .cable: break
            case .bodyweight, .resistanceBand, .other: return .notComparable
            }
            guard let actualLoad = actual.weightKilograms, actualLoad.isFinite, actualLoad > 0 else {
                return .notComparable
            }
            if actualLoad + 0.0001 < plannedLoad { return .belowTarget }
        }
        return reps >= target.repetitions ? .achieved : .belowTarget
    }
}
