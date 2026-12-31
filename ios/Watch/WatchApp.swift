import HealthKit
import LiftLogCore
import SwiftUI
import WatchKit

@main
struct LiftLogWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchDelegate.self) private var delegate
    @StateObject private var phone = PhoneLink.shared

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if ProcessInfo.processInfo.environment["LIFTLOG_DEMO"] == "complication" { ComplicationGallery() } else { MainScreen() }
                #else
                MainScreen()
                #endif
            }
            .environmentObject(phone)
            .environmentObject(WorkoutRecorder.shared)
        }
    }
}

final class WatchDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() { PhoneLink.shared.activate() }
    func applicationDidBecomeActive() { PhoneLink.shared.becameActive() }
    func applicationWillResignActive() { PhoneLink.shared.willResignActive() }

    /// The first set was logged on the phone (WatchLink.openWorkoutOnWatch).
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) { PhoneLink.shared.wakeForWorkout() }

    /// iOS wakes the app here when the phone sent something, so the complication stays current.
    func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        for task in backgroundTasks {
            Task { @MainActor in
                if task is WKWatchConnectivityRefreshBackgroundTask { try? await Task.sleep(for: .seconds(2)) }
                task.setTaskCompletedWithSnapshot(false)
            }
        }
    }
}

struct MainScreen: View {
    @EnvironmentObject private var phone: PhoneLink
    @State private var picking = false

    var body: some View {
        if let exercise = phone.state.workout.currentExercise {
            SetLogger(exercise: exercise) { picking = true }
                .sheet(isPresented: $picking) { ExercisePicker { picking = false } }
        } else if phone.state.workout.exercises.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "iphone").font(.title2)
                Text("Open Lift Log on your iPhone").multilineTextAlignment(.center)
            }
            .foregroundStyle(.secondary)
        } else {
            ExercisePicker {}
        }
    }
}

struct ExercisePicker: View {
    @EnvironmentObject private var phone: PhoneLink
    @EnvironmentObject private var recorder: WorkoutRecorder
    let done: () -> Void

    private struct Group { var title: String, exercises: [Workout.Exercise] }

    /// Today's body-part group first. An exercise in several groups is listed once.
    private var sections: [Group] {
        let workout = phone.state.workout
        var titles = workout.category.map { [$0] } ?? []
        for title in workout.exercises.compactMap(\.groups.first) where !titles.contains(title) { titles.append(title) }
        var used = Set<String>()
        return titles.map { title in
            Group(title: title, exercises: workout.exercises.filter { $0.groups.contains(title) && used.insert($0.id).inserted })
        }.filter { !$0.exercises.isEmpty }
    }

    var body: some View {
        List {
            ForEach(sections, id: \.title) { section in
                Section(section.title) {
                    ForEach(section.exercises) { exercise in
                        Button {
                            phone.pick(exercise)
                            done()
                        } label: {
                            HStack {
                                Text(exercise.name).lineLimit(2)
                                Spacer()
                                if exercise.loggedCount > 0 {
                                    Text("\(exercise.loggedCount)").foregroundStyle(.green)
                                        .accessibilityLabel("\(exercise.loggedCount) done")
                                }
                            }
                        }
                    }
                }
            }
            Text(recorder.status).font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
        }
    }
}
