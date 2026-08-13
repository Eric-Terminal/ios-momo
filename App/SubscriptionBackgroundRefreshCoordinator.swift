import BackgroundTasks
import Foundation

@MainActor
final class SubscriptionBackgroundRefreshCoordinator {
    private weak var controller: ConfigurationController?
    private var registered = false

    private var taskIdentifier: String {
        "\(Bundle.main.bundleIdentifier ?? "io.clashverge.ios").subscription-refresh"
    }

    func register() {
        guard !registered else { return }
        registered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: taskIdentifier,
            using: nil
        ) { [weak self] task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let taskBox = BackgroundRefreshTaskBox(refreshTask)
            let operation = Task { @MainActor [weak self, taskBox] in
                guard let self, let controller else {
                    taskBox.complete(success: false)
                    return
                }
                await controller.refreshDueSubscriptions()
                schedule()
                taskBox.complete(success: !Task.isCancelled)
            }
            taskBox.setExpirationHandler {
                operation.cancel()
            }
        }
    }

    func bind(controller: ConfigurationController) {
        self.controller = controller
        schedule()
    }

    func schedule() {
        guard registered else { return }
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
        guard let nextDate = controller?.nextSubscriptionRefreshDate else { return }
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = max(nextDate, Date().addingTimeInterval(60))
        try? BGTaskScheduler.shared.submit(request)
    }
}

private final class BackgroundRefreshTaskBox: @unchecked Sendable {
    private let task: BGAppRefreshTask

    init(_ task: BGAppRefreshTask) {
        self.task = task
    }

    func setExpirationHandler(_ handler: @escaping @Sendable () -> Void) {
        task.expirationHandler = handler
    }

    func complete(success: Bool) {
        task.expirationHandler = nil
        task.setTaskCompleted(success: success)
    }
}
