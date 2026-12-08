import AppModel
import Foundation
import SwiftUI
import SyncEngine
import Testing

@testable import Whirr

@Suite("Setup flow step motion")
struct SetupFlowMotionTests {

  private static let failure = RecoveryMessage(key: .generic, text: "Failed")

  @Test("a failed check stays on the server step, so the typed address and focus survive")
  func failedServerCheckKeepsTheServerStep() throws {
    let url = try #require(URL(string: "https://abs.example.com"))
    #expect(SetupFlowStep(.idle) == .serverEntry)
    #expect(
      SetupFlowStep(.serverValidationFailed(url: url, customHeaders: [:], message: Self.failure))
        == .serverEntry)
    #expect(SetupFlowStep(.validatingServer) == .checkingServer)
  }

  @Test("a failed or in-flight sign-in keeps its own steps, and a failed one stays on credentials")
  func failedLoginKeepsTheCredentialsStep() throws {
    let server = ValidatedServer(
      serverURL: try #require(URL(string: "https://abs.example.com")), serverVersion: "2.30.0",
      isPlainHTTP: false)
    #expect(SetupFlowStep(.needsCredentials(server: server)) == .credentials)
    #expect(SetupFlowStep(.loginFailed(server: server, message: Self.failure)) == .credentials)
    #expect(SetupFlowStep(.loggingIn(server: server, username: "reader")) == .signingIn)
  }

  @Test("each other state is a distinct step")
  func remainingStatesAreDistinctSteps() {
    let steps: [SetupFlowStep] = [
      SetupFlowStep(.validatingServer), SetupFlowStep(.loadingLibraries),
      SetupFlowStep(.choosingLibraries(libraries: [], selectedIDs: [])),
      SetupFlowStep(.savingLibrarySelection), SetupFlowStep(.authenticated),
      SetupFlowStep(.libraryDiscoveryFailed(message: Self.failure)),
    ]
    #expect(Set(steps).count == steps.count)
    #expect(SetupFlowStep(.authenticated) == .success)
  }

  @Test("steps fade, and the fade is shorter under Reduce Motion")
  func stepAnimationRespectsReduceMotion() {
    #expect(SetupFlowMotion.stepAnimation(reduceMotion: false) == .smooth(duration: 0.3))
    #expect(SetupFlowMotion.stepAnimation(reduceMotion: true) == .easeInOut(duration: 0.15))
  }

  @Test("the success checkmark bounces only when motion is allowed")
  func successBounceRespectsReduceMotion() {
    #expect(SetupFlowMotion.bouncesSuccessSymbol(reduceMotion: false))
    #expect(SetupFlowMotion.bouncesSuccessSymbol(reduceMotion: true) == false)
  }

}
