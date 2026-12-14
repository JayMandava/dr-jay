import BackgroundTasks
import UIKit

/// Holds one iOS background allowance for all outstanding user-initiated generation.
@MainActor
final class GenerationBackgroundTask {
    private static let identifier = "dev.jeyanth.roastie.generation"
    private static var registered = false
    private static var active: Session?

    private let id = UUID()
    private let session: Session

    static func register() {
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated {
                guard let continued = task as? BGContinuedProcessingTask,
                      let session = active else {
                    task.setTaskCompleted(success: false)
                    return
                }
                session.attach(continued)
            }
        }
    }

    init(title: String, expire: @escaping @MainActor () -> Void) {
        let current = Self.active ?? Session()
        session = current
        current.jobs[id] = Session.Job(title: title, expire: expire)
        if Self.active == nil {
            Self.active = current
            current.start(title: title)
        }
        current.updateProgress()
    }

    func preparedInput() {
        session.jobs[id]?.prepared = true
        session.updateProgress()
    }

    func finish(success: Bool) {
        guard let job = session.jobs.removeValue(forKey: id) else { return }
        session.completedSteps += success ? 2 : (job.prepared ? 1 : 0)
        session.succeeded = session.succeeded && success
        session.updateProgress()
        if session.jobs.isEmpty { session.close(success: session.succeeded) }
    }

    @MainActor
    private final class Session {
        struct Job {
            let title: String
            let expire: @MainActor () -> Void
            var prepared = false
        }

        var jobs: [UUID: Job] = [:]
        var completedSteps: Int = 0
        var succeeded = true
        private var fallback: UIBackgroundTaskIdentifier = .invalid
        private var scheduled = false
        private var task: BGContinuedProcessingTask?

        func start(title: String) {
            fallback = UIApplication.shared.beginBackgroundTask(withName: "Dr Jay Generation") { [weak self] in
                Task { @MainActor in
                    guard let self, self.fallback != .invalid else { return }
                    self.expire()
                }
            }
            guard GenerationBackgroundTask.registered else { return }
            let request = BGContinuedProcessingTaskRequest(
                identifier: GenerationBackgroundTask.identifier, title: "Dr Jay", subtitle: title
            )
            request.strategy = .fail
            do {
                try BGTaskScheduler.shared.submit(request)
                scheduled = true
            } catch {
                AppLogger.report(error, operation: "Continue generation in background", logger: AppLogger.background)
            }
        }

        func attach(_ task: BGContinuedProcessingTask) {
            self.task = task
            updateProgress()
            task.expirationHandler = { [weak self] in
                Task { @MainActor in self?.expire() }
            }
            endFallback()
        }

        func updateProgress() {
            guard let task else { return }
            task.progress.totalUnitCount = Int64(max(1, completedSteps + jobs.count * 2))
            task.progress.completedUnitCount = Int64(completedSteps + jobs.values.filter(\.prepared).count)
            if let label = jobs.count > 1 ? "Preparing your requests" : jobs.values.first?.title {
                task.updateTitle("Dr Jay", subtitle: label)
            }
        }

        func close(success: Bool) {
            guard GenerationBackgroundTask.active === self else { return }
            GenerationBackgroundTask.active = nil
            if let task {
                task.setTaskCompleted(success: success)
            } else if scheduled {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: GenerationBackgroundTask.identifier)
            }
            task = nil
            endFallback()
        }

        private func expire() {
            let expiredJobs = jobs.values
            jobs.removeAll()
            close(success: false)
            expiredJobs.forEach { $0.expire() }
        }

        private func endFallback() {
            guard fallback != .invalid else { return }
            UIApplication.shared.endBackgroundTask(fallback)
            fallback = .invalid
        }
    }
}
