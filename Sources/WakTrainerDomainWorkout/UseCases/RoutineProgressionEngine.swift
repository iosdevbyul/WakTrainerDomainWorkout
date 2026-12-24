import Foundation
import WakTrainerCoreModels

/// User-chosen progression limits. A load increment is optional; the engine
/// must never invent a weight step or automatically modify a routine.
public struct RoutineProgressionSettings: Equatable, Sendable {
    public let minimumRepetitions: Int
    public let maximumRepetitions: Int
    public let weightIncrementKilograms: Double?

    public init(minimumRepetitions: Int, maximumRepetitions: Int, weightIncrementKilograms: Double? = nil) {
        self.minimumRepetitions = minimumRepetitions
        self.maximumRepetitions = maximumRepetitions
        self.weightIncrementKilograms = weightIncrementKilograms
    }

    public var isValid: Bool {
        (1...30).contains(minimumRepetitions) &&
            maximumRepetitions >= minimumRepetitions && maximumRepetitions <= 30 &&
            (weightIncrementKilograms.map { $0.isFinite && $0 > 0 } ?? true)
    }
}

public struct RoutineProgressionKey: Hashable, Sendable {
    public let exerciseID: UUID
    public let setID: UUID
}

public enum RoutineProgressionReason: String, Sendable, Equatable {
    case addRepetition
    case increaseLoad
    case insufficientRecentHistory
    case inconsistentRoutine
    case unsupportedEquipment
    case targetOutsideRange
    case missingLoad
    case targetNotMet
    case missingEffort
    case highReportedEffort
    case loadIncrementUnavailable
}

public struct RoutineProgressionReview: Identifiable, Equatable, Sendable {
    public let id: RoutineProgressionKey
    public let routineID: UUID
    public let movementID: String
    public let equipment: StrengthEquipment
    public let exerciseName: String
    public let setNumber: Int
    public let original: RoutineSet
    public let proposed: RoutineSet?
    public let reason: RoutineProgressionReason
    public let evidenceSessionIDs: [UUID]
}

public enum RoutineProgressionError: Error, LocalizedError, Equatable {
    case invalidSettings
    case staleReview

    public var errorDescription: String? {
        switch self {
        case .invalidSettings: return "Choose a valid repetition range and optional positive load increment."
        case .staleReview: return "The routine has changed. Generate a new review before applying targets."
        }
    }
}

/// Conservative, explainable progression review. Uses only completed sessions
/// from the same saved routine and two recent matching exercise snapshots.
/// The criteria are heuristics, not an assessment of readiness or injury risk.
public enum RoutineProgressionEngine {
    public static func review(
        routine: WorkoutRoutine,
        sessions: [StoredWorkoutSession],
        settings: RoutineProgressionSettings,
        asOf: Date = Date()
    ) throws -> [RoutineProgressionReview] {
        try routine.validate()
        guard settings.isValid else { throw RoutineProgressionError.invalidSettings }

        var newest: [UUID: StoredWorkoutSession] = [:]
        for stored in sessions {
            let id = stored.session.id
            if let existing = newest[id], existing.updatedAt >= stored.updatedAt { continue }
            newest[id] = stored
        }
        let recent = Array(newest.values.filter {
            guard $0.persistenceState == .completed,
                  let end = $0.session.timing.endDate,
                  $0.session.timing.startDate <= end, end <= asOf,
                  asOf.timeIntervalSince(end) <= 42 * 86_400 else { return false }
            return $0.session.routineExecution?.plan.id == routine.id
        }.sorted {
            let lhs = $0.session.timing.endDate ?? .distantPast
            let rhs = $1.session.timing.endDate ?? .distantPast
            if lhs == rhs { return $0.session.id.uuidString < $1.session.id.uuidString }
            return lhs > rhs
        }.prefix(2))

        return routine.exercises.flatMap { exercise -> [RoutineProgressionReview] in
            let actual = recent.compactMap { comparableSets(in: $0.session, exercise: exercise) }
            return exercise.sets.enumerated().compactMap { offset, target in
                guard target.kind == .working else { return nil }

                func item(_ reason: RoutineProgressionReason, proposal: RoutineSet? = nil,
                          evidence: [UUID] = []) -> RoutineProgressionReview {
                    RoutineProgressionReview(
                        id: RoutineProgressionKey(exerciseID: exercise.id, setID: target.id),
                        routineID: routine.id, movementID: exercise.exerciseID, equipment: exercise.equipment,
                        exerciseName: exercise.name, setNumber: offset + 1, original: target,
                        proposed: proposal, reason: reason, evidenceSessionIDs: evidence
                    )
                }

                guard recent.count == 2 else { return item(.insufficientRecentHistory) }
                guard actual.count == 2 else { return item(.inconsistentRoutine) }
                let evidence = recent.map { $0.session.id }

                let usesLoad: Bool
                switch exercise.equipment {
                case .barbell, .dumbbell, .machine, .kettlebell, .cable: usesLoad = true
                case .bodyweight: usesLoad = false
                case .resistanceBand, .other: return item(.unsupportedEquipment, evidence: evidence)
                }
                guard (settings.minimumRepetitions...settings.maximumRepetitions).contains(target.repetitions) else {
                    return item(.targetOutsideRange, evidence: evidence)
                }

                let performed = actual.map { $0[offset] }
                if usesLoad {
                    guard let load = target.weightKilograms, load.isFinite, load > 0,
                          performed.allSatisfy({ set in
                              guard let weight = set.weightKilograms, weight.isFinite, weight > 0 else { return false }
                              return abs(weight - load) <= 0.0001
                          }) else { return item(.missingLoad, evidence: evidence) }
                } else if target.weightKilograms != nil || performed.contains(where: { $0.weightKilograms != nil }) {
                    return item(.missingLoad, evidence: evidence)
                }
                guard performed.allSatisfy({ set in
                    guard let repetitions = set.repetitions, (1...999).contains(repetitions) else { return false }
                    return repetitions >= target.repetitions
                }) else { return item(.targetNotMet, evidence: evidence) }

                let efforts = performed.compactMap(\.effort)
                guard efforts.count == performed.count else { return item(.missingEffort, evidence: evidence) }
                guard efforts.allSatisfy({ effort in
                    if let rir = effort.rir { return rir >= 2 }
                    if let rpe = effort.rpe { return rpe <= 8 }
                    return false
                }) else { return item(.highReportedEffort, evidence: evidence) }

                var proposal = target
                if target.repetitions < settings.maximumRepetitions {
                    proposal.repetitions += 1
                    return item(.addRepetition, proposal: proposal, evidence: evidence)
                }

                // Do not invent effective load for bodyweight/bands. Load changes
                // require the user's increment and cannot exceed 5% of the target.
                guard usesLoad, let load = target.weightKilograms,
                      let increment = settings.weightIncrementKilograms,
                      increment <= load * 0.05,
                      (load + increment).isFinite, load + increment > load else {
                    return item(.loadIncrementUnavailable, evidence: evidence)
                }
                proposal.weightKilograms = load + increment
                proposal.repetitions = settings.minimumRepetitions
                return item(.increaseLoad, proposal: proposal, evidence: evidence)
            }
        }
    }

    /// Approval changes only selected draft targets, never actual history,
    /// effort/rest settings, exercise ordering, or the persisted routine.
    public static func applying(
        _ reviews: [RoutineProgressionReview],
        selected: Set<RoutineProgressionKey>,
        to routine: WorkoutRoutine
    ) throws -> WorkoutRoutine {
        var revised = routine
        guard reviews.filter({ selected.contains($0.id) }).count == selected.count else {
            throw RoutineProgressionError.staleReview
        }
        var applied = Set<RoutineProgressionKey>()
        for review in reviews where selected.contains(review.id) {
            guard applied.insert(review.id).inserted, review.routineID == routine.id,
                  let proposed = review.proposed,
                  let exerciseIndex = revised.exercises.firstIndex(where: {
                      $0.id == review.id.exerciseID &&
                          $0.matches(exerciseID: review.movementID, equipment: review.equipment)
                  }),
                  let setIndex = revised.exercises[exerciseIndex].sets.firstIndex(where: {
                      $0.id == review.id.setID && $0 == review.original
                  }) else { throw RoutineProgressionError.staleReview }
            revised.exercises[exerciseIndex].sets[setIndex].repetitions = proposed.repetitions
            revised.exercises[exerciseIndex].sets[setIndex].weightKilograms = proposed.weightKilograms
        }
        try revised.validate()
        return revised
    }

    private static func comparableSets(in session: WorkoutSession, exercise: RoutineExercise) -> [StrengthSetRecord]? {
        guard let execution = session.routineExecution,
              !execution.skippedExerciseIDs.contains(exercise.id),
              let previous = execution.plan.exercises.first(where: { $0.id == exercise.id }),
              previous.matches(exerciseID: exercise.exerciseID, equipment: exercise.equipment),
              previous.sets == exercise.sets,
              exercise.sets.allSatisfy({ $0.kind == .working || $0.kind == .warmup }) else { return nil }
        let matches = session.exerciseRecords.filter {
            $0.kind == .strength && exercise.matches(exerciseID: $0.exerciseID, equipment: $0.strengthEquipment)
        }
        guard matches.count == 1, let record = matches.first,
              record.strengthSets.count == exercise.sets.count,
              Set(record.strengthSets.map(\.id)).count == record.strengthSets.count else { return nil }
        for (index, set) in record.strengthSets.enumerated() {
            guard set.isCompleted, set.setNumber == index + 1,
                  set.isWarmup == (exercise.sets[index].kind == .warmup) else { return nil }
        }
        return record.strengthSets
    }
}
