import Testing
import WatchPlayback

struct WatchBoundedWaitTests {
  @Test func aWaitEndsAtItsLimitWhenTheWorkDoesNotStop() async {
    let (held, release) = AsyncStream<Void>.makeStream()
    let shared = Task { for await _ in held {} }
    // Awaiting another task's value ignores cancellation, as an upload waiting on a shared refresh does.
    let work = Task { await shared.value }
    // Lets a wait that ignores its limit fail the test instead of hanging it.
    let rescue = Task {
      do { try await Task.sleep(for: .seconds(10)) } catch {}
      release.finish()
    }

    let started = ContinuousClock.now
    await WatchBoundedWait.wait(for: work, atMost: .milliseconds(20))

    #expect(ContinuousClock.now - started < .seconds(5))
    #expect(work.isCancelled == false)
    rescue.cancel()
    release.finish()
    await work.value
  }

  @Test func aWaitEndsWithTheWork() async {
    let work = Task {}
    let started = ContinuousClock.now
    await WatchBoundedWait.wait(for: work, atMost: .seconds(60))
    #expect(ContinuousClock.now - started < .seconds(30))
  }
}
