import Foundation
import TestSupport

@testable import Whirr

/// Test double for `BackgroundDownloadTaskHandle`. No real `URLSessionDownloadTask` is involved:
/// tests drive it directly. `nonisolated` over `Locked` boxes: the protocol declares every member
/// `nonisolated`, so the conformance cannot take the target's default MainActor isolation.
/// `@unchecked`: the adapter and the test drive one handle from one test task, never concurrently.
nonisolated final class FakeBackgroundDownloadTaskHandle: BackgroundDownloadTaskHandle,
  @unchecked Sendable
{
  let originalRequest: URLRequest?
  private let taskDescriptionBox: Locked<String?>
  private let expectedBytesBox = Locked<Int64>(0)
  private let resumeBox = Locked(0)
  private let suspendBox = Locked(0)
  private let cancelBox = Locked(0)

  var taskDescription: String? {
    get { taskDescriptionBox.value }
    set { taskDescriptionBox.withValue { $0 = newValue } }
  }

  var countOfBytesClientExpectsToReceive: Int64 {
    get { expectedBytesBox.value }
    set { expectedBytesBox.withValue { $0 = newValue } }
  }

  var resumeCallCount: Int { resumeBox.value }
  var suspendCallCount: Int { suspendBox.value }
  var cancelCallCount: Int { cancelBox.value }

  init(taskDescription: String? = nil, originalRequest: URLRequest? = nil) {
    // Keep only the network flags in the task fake. The session records the full request.
    self.originalRequest = originalRequest.map { original in
      var flags = URLRequest(url: URL(fileURLWithPath: "/"))
      flags.allowsCellularAccess = original.allowsCellularAccess
      flags.allowsExpensiveNetworkAccess = original.allowsExpensiveNetworkAccess
      flags.allowsConstrainedNetworkAccess = original.allowsConstrainedNetworkAccess
      return flags
    }
    taskDescriptionBox = Locked(taskDescription)
  }

  func resume() {
    resumeBox.withValue { $0 += 1 }
  }

  func suspend() {
    suspendBox.withValue { $0 += 1 }
  }

  func cancel() {
    cancelBox.withValue { $0 += 1 }
  }
}
