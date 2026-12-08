import Foundation
import Persistence
import Testing

@testable import AppModel
@testable import SyncEngine

@Suite struct NoOpDeviceStorageCapacityReadingTests {
  @Test func noOpDeviceCapacityReaderReturnsUnavailable() async {
    #expect(await NoOpDeviceStorageCapacityReading().availableCapacityBytes() == nil)
  }
}
