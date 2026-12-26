import BackgroundTasks
import Foundation

@available(iOS 27.0, *)
@MainActor enum LibraryRefill {
  static let id = "com.remoteconcern.whirr.spotlight-fill"
  struct Work: Sendable {
    let task: Task<Void, Error>
    let shared: Bool
    nonisolated func expire() { if !shared { task.cancel() } }
  }

  static func register() {
    BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { task in
      MainActor.assumeIsolated {
        guard AppRuntime.shared.prepare() != nil else {
          schedule()
          task.setTaskCompleted(success: false)
          return
        }
        let discovery = LibraryDiscovery.shared
        let work = discovery.backgroundWork()
        // Expiration must finish this wake promptly even if the foreground still owns
        // the baseline. Only the first completion wins.
        let (results, result) = AsyncStream<Bool>.makeStream()
        task.expirationHandler = {
          work.expire()
          result.yield(false)
        }
        Task {
          do {
            try await work.task.value
            result.yield(true)
          } catch { result.yield(false) }
        }
        Task {
          for await success in results {
            result.finish()
            if !success { schedule() }
            task.setTaskCompleted(success: success)
            break
          }
        }
      }
    }
  }
  static func schedule() {
    let request = BGProcessingTaskRequest(identifier: id)
    request.requiresNetworkConnectivity = false
    try? BGTaskScheduler.shared.submit(request)
  }
  static func cancel() { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id) }
}
