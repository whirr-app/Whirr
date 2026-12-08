import AppModel
import DesignSystem
import Foundation
import SwiftUI
import SyncEngine
import Testing

@testable import Whirr

@Suite("Control and setup haptics")
struct ControlHapticsTests {

  // MARK: - Vocabulary

  @Test("a skip is a softer tap than play/pause, so the two read apart under the thumb")
  func skipIsDistinctFromTransport() {
    #expect(ControlHaptics.skip != ControlHaptics.transport)
  }

  @Test("picking one of an exclusive set of options is the system selection tick")
  func pickIsSelection() {
    #expect(ControlHaptics.pick == .selection)
  }

  // MARK: - Setup outcomes

  private static let message = RecoveryMessage(key: .unreachable, text: "Unreachable")

  private static func server() throws -> ValidatedServer {
    ValidatedServer(
      serverURL: try #require(URL(string: "https://books.example.test")),
      serverVersion: "2.37.2", isPlainHTTP: false, authMethods: nil)
  }

  @Test("a failed server check buzzes an error")
  func serverValidationFailureIsError() throws {
    let url = try #require(URL(string: "https://books.example.test"))
    let feedback = SetupFlowHaptics.feedback(
      from: .validatingServer,
      to: .serverValidationFailed(url: url, customHeaders: [:], message: Self.message))
    #expect(feedback == .error)
  }

  @Test("a failed sign-in buzzes an error")
  func loginFailureIsError() throws {
    let server = try Self.server()
    let feedback = SetupFlowHaptics.feedback(
      from: .loggingIn(server: server, username: "rhys"),
      to: .loginFailed(server: server, message: Self.message))
    #expect(feedback == .error)
  }

  @Test("a failed library discovery buzzes an error")
  func libraryDiscoveryFailureIsError() {
    let feedback = SetupFlowHaptics.feedback(
      from: .loadingLibraries, to: .libraryDiscoveryFailed(message: Self.message))
    #expect(feedback == .error)
  }

  @Test("finishing setup is the one success notification")
  func authenticatedIsSuccess() {
    #expect(SetupFlowHaptics.feedback(from: .savingLibrarySelection, to: .authenticated) == .success)
    #expect(SetupFlowHaptics.feedback(from: .loadingLibraries, to: .authenticated) == .success)
  }

  @Test("progress between steps is silent")
  func progressIsSilent() throws {
    let server = try Self.server()
    #expect(SetupFlowHaptics.feedback(from: .idle, to: .validatingServer) == nil)
    #expect(
      SetupFlowHaptics.feedback(from: .validatingServer, to: .needsCredentials(server: server))
        == nil)
    #expect(
      SetupFlowHaptics.feedback(
        from: .needsCredentials(server: server), to: .loggingIn(server: server, username: "rhys"))
        == nil)
  }

  @Test("leaving a failure for a retry is silent, and so is a failure that does not change")
  func retryAndRepeatAreSilent() {
    let failed = SetupFlowModel.State.libraryDiscoveryFailed(message: Self.message)
    #expect(SetupFlowHaptics.feedback(from: failed, to: .loadingLibraries) == nil)
    #expect(SetupFlowHaptics.feedback(from: failed, to: failed) == nil)
  }

  // MARK: - Item detail download control

  @Test("starting, pausing, resuming and removing a download each tap once")
  func listenerDownloadActionsTap() {
    let felt: [(DownloadControlKind, DownloadControlKind)] = [
      (.notDownloaded, .queued), (.notDownloaded, .downloading), (.notDownloaded, .waitingForWiFi),
      (.downloading, .paused), (.paused, .downloading), (.paused, .queued),
      (.completed, .deleting), (.completed, .notDownloaded), (.queued, .notDownloaded),
    ]
    for (old, new) in felt {
      #expect(
        ItemDetailViewPresentation.downloadHaptic(from: old, to: new) == ItemActionHaptics.mutation,
        "\(old) → \(new)")
    }
  }

  @Test("progress the listener did not ask for is silent")
  func automaticDownloadChangesAreSilent() {
    let silent: [(DownloadControlKind, DownloadControlKind)] = [
      (.queued, .downloading), (.waitingForWiFi, .downloading), (.downloading, .completed),
      (.downloading, .interrupted), (.interrupted, .downloading), (.failed, .queued),
      (.downloading, .pausedAuth), (.deleting, .notDownloaded), (.completed, .completed),
    ]
    for (old, new) in silent {
      #expect(ItemDetailViewPresentation.downloadHaptic(from: old, to: new) == nil, "\(old) → \(new)")
    }
  }
}
