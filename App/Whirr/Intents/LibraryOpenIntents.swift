import AppIntents
import AppModel
import CoreSpotlight
import Foundation
import Persistence

@available(iOS 27.0, *)
@AppIntent(schema: .system.open)
struct OpenLibraryBookIntent: OpenIntent {
  var target: BookEntity
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
  func perform() async throws -> some IntentResult {
    try await LibraryDiscovery.shared.open(target.id)
    return .result()
  }
}

@available(iOS 27.0, *)
@AppIntent(schema: .system.open)
struct OpenLibraryEbookIntent: OpenIntent {
  var target: EbookEntity
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
  func perform() async throws -> some IntentResult {
    try await LibraryDiscovery.shared.open(target.id)
    return .result()
  }
}

@available(iOS 27.0, *)
@AppIntent(schema: .system.open)
struct OpenLibraryPodcastShowIntent: OpenIntent {
  var target: PodcastShowEntity
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
  func perform() async throws -> some IntentResult {
    try await LibraryDiscovery.shared.open(target.id)
    return .result()
  }
}

@available(iOS 27.0, *)
@AppIntent(schema: .system.open)
struct OpenLibraryPodcastEpisodeIntent: OpenIntent {
  var target: PodcastEpisodeEntity
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
  func perform() async throws -> some IntentResult {
    try await LibraryDiscovery.shared.open(target.id)
    return .result()
  }
}

@available(iOS 27.0, *)
@AppIntent(schema: .system.open)
struct OpenLibraryAuthorIntent: OpenIntent {
  var target: AuthorEntity
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
  func perform() async throws -> some IntentResult {
    try await LibraryDiscovery.shared.open(target.id)
    return .result()
  }
}

@available(iOS 27.0, *)
@AppIntent(schema: .system.open)
struct OpenLibrarySeriesIntent: OpenIntent {
  var target: SeriesEntity
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
  func perform() async throws -> some IntentResult {
    try await LibraryDiscovery.shared.open(target.id)
    return .result()
  }
}

@available(iOS 27.0, *)
@AppIntent(schema: .system.search)
struct LibrarySearchIntent: ShowInAppSearchResultsIntent {
  static let searchScopes: [StringSearchScope] = [.general]
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
  var criteria: StringSearchCriteria
  func perform() async throws -> some IntentResult {
    try await LibraryDiscovery.shared.search(criteria.term)
    return .result()
  }
}
