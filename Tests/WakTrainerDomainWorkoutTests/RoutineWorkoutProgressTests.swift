import Foundation
import Testing
import WakTrainerCoreModels
import WakTrainerDomainWorkout

struct RoutineWorkoutProgressTests {
    private func record(_ id: String, equipment: StrengthEquipment,
                        completed: Int, incomplete: Int = 0) -> WorkoutExerciseRecord {
        let sets = (0..<(completed + incomplete)).map { index in
            StrengthSetRecord(setNumber: index + 1, repetitions: 10, isCompleted: index < completed)
        }
        return WorkoutExerciseRecord(exerciseID: id, name: id, kind: .strength,
                                     strengthEquipment: equipment, startDate: Date(), strengthSets: sets)
    }

    @Test func planCountsRemainSeparateFromExtraSetsAndSkippedExercises() throws {
        let squat = RoutineExercise(exerciseID: "squat", name: "Squat", equipment: .barbell,
                                   sets: [RoutineSet(), RoutineSet()])
        let press = RoutineExercise(exerciseID: "press", name: "Press", equipment: .dumbbell,
                                   sets: [RoutineSet(), RoutineSet()])
        var execution = RoutineExecution(plan: WorkoutRoutine(name: "Plan", exercises: [squat, press]))
        execution.skip(press.id)
        let session = WorkoutSession(
            workout: WorkoutIdentity(workoutID: "strength_training", name: "Plan",
                                     category: "strength", type: .staticWorkout),
            timing: WorkoutTiming(startDate: Date(), endDate: Date()),
            exerciseRecords: [
                record("squat", equipment: .barbell, completed: 3),
                record("press", equipment: .dumbbell, completed: 1, incomplete: 1),
                record("squat", equipment: .dumbbell, completed: 2)
            ], routineExecution: execution)
        let result = try #require(RoutineWorkoutProgress.evaluate(session))
        #expect(result.routineName == "Plan")
        #expect(result.plannedSets == 4)
        #expect(result.completedPlannedSets == 3)
        #expect(result.remainingSets == 1)
        #expect(result.additionalSets == 3)
        #expect(result.unplannedSets == 2)
        #expect(result.exercises[0].additionalSets == 1)
        #expect(result.exercises[1].recordedSets == 1)
        #expect(result.exercises[1].wasSkipped)
    }

    @Test func freeWorkoutHasNoRoutineProgress() {
        let session = WorkoutSession(
            workout: WorkoutIdentity(workoutID: "strength_training", name: "Strength Training",
                                     category: "strength", type: .staticWorkout),
            timing: WorkoutTiming(startDate: Date(), endDate: Date()))
        #expect(RoutineWorkoutProgress.evaluate(session) == nil)
    }
}
