/// Waiting for work that may not stop when asked.
///
/// A task group cannot do this: it returns only when every child has, and a child awaiting a task's
/// `value` or a shared token refresh does not notice that it was cancelled.
public enum WatchBoundedWait {
  /// Returns when `task` ends, or after `limit`. The task is left running: the caller decides whether to
  /// cancel it.
  public static func wait(for task: Task<Void, Never>, atMost limit: Duration) async {
    let (over, signal) = AsyncStream<Void>.makeStream()
    Task {
      await task.value
      signal.finish()
    }
    let timer = Task {
      try? await Task.sleep(for: limit)
      signal.finish()
    }
    for await _ in over {}
    timer.cancel()
  }
}
