import Foundation
import Persistence

@testable import ABSApi
@testable import SyncEngine

/// The plan's rules AC1 to AC4, read from the server, the Keychain and the files rather than from what
/// the app says of itself. A broken rule is reported by name, with nothing private in it.
enum SimulatedAccountRules {
  /// What the history knows, and the app is not asked.
  struct Expected {
    /// The last place heard under the account that is signed in.
    var place: Double?
    /// How often somebody tried to recover the account with the other person's name.
    var wrongUserAttempts = 0
  }

  // MARK: - At any moment

  /// Whoever is signed in, and whatever is on its way.
  static func broken(on phone: SimulatedAccountPhone, expecting expected: Expected) async throws -> [String] {
    var broken = delivery(phone.server.arrivals, expected)
    if phone.tokens.count > (phone.app == nil ? 0 : 1) { broken.append("AC1: an old sign-in is still stored") }
    for app in phone.retired + [phone.app].compactMap(\.self) {
      if app.profiles.value.contains(where: { $0 != app.user.userID }) {
        broken.append("AC1: \(app.user) was shown somebody else's account")
      }
      if app.authEvents.unwarranted > 0 { broken.append("AC3: \(app.user) was asked to sign in for nothing") }
    }
    guard let app = phone.app else { return try broken + emptiness(of: phone) }
    if try AccountDAO(database: phone.database).fetch()?.credentialTokenAccount != app.account {
      broken.append("AC2: \(app.user)'s account is not the one that signed in")
    }
    if try phone.fileContents() != [app.user.fileContents] {
      broken.append("AC1: the downloads are not \(app.user)'s one file")
    }
    guard let stored = phone.tokens.load(for: app.account) else {
      return broken + ["AC2: \(app.user) has no stored sign-in"]
    }
    if phone.server.login(of: stored) != phone.server.lastLogin(of: app.user) {
      broken.append("AC3: the stored sign-in is not \(app.user)'s latest")
    }
    if phone.server.gaveLaterPair(than: stored) { broken.append("AC3: \(app.user)'s renewed sign-in was not kept") }
    if phone.server.canRenew(stored), await app.client.isReauthenticationRequired(for: app.account) {
      broken.append("AC3: \(app.user) is locked out")
    }
    return broken
  }

  /// For a phone nobody is signed in to, with no removal cut short.
  private static func emptiness(of phone: SimulatedAccountPhone) throws -> [String] {
    var broken: [String] = []
    if try AccountDAO(database: phone.database).fetch() != nil { broken.append("AC4: the account is still there") }
    if try phone.fileContents().isEmpty == false { broken.append("AC4: a download is still there") }
    if try AccountRemovalJournalStore(database: phone.database).fetch() != nil {
      broken.append("AC4: the removal is still unfinished")
    }
    return broken
  }

  private static func delivery(
    _ arrivals: [SimulatedAccountServer.Arrival], _ expected: Expected
  ) -> [String] {
    var broken: [String] = []
    var strayLogins: [SimulatedAccountRoute: Int] = [:]
    for arrival in arrivals {
      guard let recipient = arrival.recipient else { continue }
      if let place = arrival.place, recipient.owns(place) == false {
        broken.append("AC1: a place reached the wrong account")
      }
      guard let sender = arrival.sender, sender != recipient else { continue }
      // Trying the other person's name makes a login of theirs, which the app must end again.
      if arrival.route == .login || arrival.route == .logout {
        strayLogins[arrival.route, default: 0] += 1
      } else {
        broken.append("AC1: a \(arrival.route.rawValue) from \(sender) reached the wrong account")
      }
    }
    for route in [SimulatedAccountRoute.login, .logout]
    where strayLogins[route, default: 0] != expected.wrongUserAttempts {
      broken.append("AC2: \(strayLogins[route, default: 0]) strange \(route.rawValue)s")
    }
    let refusals = arrivals.count { $0.status == 401 && $0.route != .refresh && $0.route != .login }
    if arrivals.count(where: { $0.route == .refresh }) > refusals {
      broken.append("AC3: more renewals than refused requests")
    }
    return broken + repeats(arrivals)
  }

  /// The place is sent again only when the app cannot know that it arrived.
  private static func repeats(_ arrivals: [SimulatedAccountServer.Arrival]) -> [String] {
    let taken = arrivals.filter { $0.status == 200 && $0.place != nil }
    return Dictionary(grouping: taken, by: \.place).values
      .filter { $0.count { $0.isReplyLost == false } > 1 }
      .map { _ in "AC2: one listening was sent twice" }
  }

  // MARK: - Once everything has settled

  /// Returns what is broken, and whether an older place of the same person's arrived last. Only a
  /// request that was already on its way when they signed out and in again can do that.
  static func brokenAtRest(
    on phone: SimulatedAccountPhone, expecting expected: Expected
  ) async throws -> (broken: [String], olderArrivedLast: Bool) {
    var broken = try await Self.broken(on: phone, expecting: expected)
    guard let app = phone.app else { return (broken, false) }
    if try app.waitingEdits() > 0 { broken.append("AC2: \(app.user)'s listening was not sent") }
    guard let place = expected.place, await phone.server.place(of: app.user) != place else {
      return (broken, false)
    }
    let taken = phone.server.arrivals.filter { $0.status == 200 && $0.recipient == app.user && $0.place != nil }
    guard taken.contains(where: { $0.place == place }) else {
      return (broken + ["AC2: \(app.user)'s listening is not on the server"], false)
    }
    if taken.last?.isOld == true { return (broken, true) }
    return (broken + ["AC2: \(app.user)'s last listening was replaced by an older one"], false)
  }
}
