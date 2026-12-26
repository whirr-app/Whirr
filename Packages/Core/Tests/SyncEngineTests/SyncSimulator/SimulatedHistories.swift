/// Hand-written histories, each the shortest known way to need one guard in the sync code. They
/// pass today. Section 6 of the plan names the guard each one catches when it is removed. The one
/// played again before its finish is sent checks the opposite: later listening still wins.
/// The one whose refreshes fail guards the simulator itself, which must wait long enough to settle.
/// So does the stream that becomes a download offline: its close carries no place. The one played again
/// from its end checks that starting over is not taken for a lost place.
struct SimulatedHistory: Sendable, CustomStringConvertible {
  let description: String
  let scenario: SimulatedScenario

  static let all: [SimulatedHistory] = [
    SimulatedHistory(
      description: "unsent listening, then a reset",
      scenario: SimulatedScenario(
        downloaded: [false, false],
        events: [
          .listen(0, seconds: 60), .goOffline(0), .listen(0, seconds: 30), .stop(0), .reset(0), .settle,
        ])),
    SimulatedHistory(
      description: "a saved position goes stale while its listener moves on",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [
          .listen(0, seconds: 60), .fail(0, .progressWrite, .unreachable), .fail(0, .progressWrite, .unreachable),
          .fail(0, .progressWrite, .unreachable), .restartServer, .listen(0, seconds: 60), .stop(0),
          .goOffline(0), .wait(seconds: 400), .settle,
        ])),
    SimulatedHistory(
      description: "listening resumes while a stale session's upload waits",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [
          .listen(0, seconds: 40), .goOffline(0), .listen(0, seconds: 30), .pause(0), .wait(seconds: 400),
          .fail(0, .localAll, .unreachable), .comeOnline(0), .listen(0, seconds: 120), .settle,
        ])),
    SimulatedHistory(
      description: "listening resumes before a reset reaches the server",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [
          .listen(0, seconds: 60), .stop(0), .settle, .fail(0, .progressRead, .unreachable),
          .fail(0, .progressRead, .unreachable), .reset(0), .listen(0, seconds: 20), .settle,
        ])),
    SimulatedHistory(
      description: "a killed download's sitting is resumed after the book was marked finished",
      scenario: SimulatedScenario(
        downloaded: [true],
        events: [.listen(0, seconds: 0), .relaunch(0), .markFinished(0), .listen(0, seconds: 0)])),
    SimulatedHistory(
      description: "a killed download's sitting is resumed after listening on another device",
      scenario: SimulatedScenario(
        downloaded: [true, false],
        events: [
          .listen(0, seconds: 90), .pull(0), .relaunch(0), .pull(1), .listen(1, seconds: 60), .seek(1, to: 5000),
          .listen(1, seconds: 60), .stop(1), .pull(0), .listen(0, seconds: 30), .settle,
        ])),
    SimulatedHistory(
      description: "the server forgets the session while it plays",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [.listen(0, seconds: 0), .restartServer, .listen(0, seconds: 120)])),
    SimulatedHistory(
      description: "the server forgets the session, then a pause and a resume",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [.listen(0, seconds: 0), .restartServer, .pause(0), .listen(0, seconds: 0), .settle])),
    SimulatedHistory(
      description: "two offline sittings of a title the server has no place for",
      scenario: SimulatedScenario(
        downloaded: [true],
        events: [.goOffline(0), .listen(0, seconds: 0), .stop(0), .listen(0, seconds: 1), .settle])),
    SimulatedHistory(
      description: "an older sitting is refused while a killed one waits",
      scenario: SimulatedScenario(
        downloaded: [true, false],
        events: [
          .listen(1, seconds: 0), .listen(0, seconds: 0), .goOffline(0), .markFinished(0),
          .listen(0, seconds: 14), .relaunch(0), .settle,
        ])),
    SimulatedHistory(
      description: "a stream finished offline with its last listening unsent",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [.listen(0, seconds: 4), .goOffline(0), .markFinished(0), .settle])),
    SimulatedHistory(
      description: "a stream finished just after the server refused its last sync, then played again",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [
          .listen(0, seconds: 4), .fail(0, .sync, .refused(500)), .markFinished(0), .listen(0, seconds: 0), .settle,
        ])),
    SimulatedHistory(
      description: "a finish on a row this device's own position created without a length",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [.listen(0, seconds: 4), .restartServer, .pause(0), .markFinished(0), .settle])),
    SimulatedHistory(
      description: "a stream finished offline, then played again before the finish is sent",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [
          .listen(0, seconds: 4), .goOffline(0), .markFinished(0), .fail(0, .progressWrite, .unreachable),
          .comeOnline(0), .listen(0, seconds: 40), .settle,
        ])),
    SimulatedHistory(
      description: "a device settles after its refreshes have failed often enough to wait",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [
          .stockClient(.position(0)), .goOffline(0), .foreground(0), .pull(0), .foreground(0), .wait(seconds: 1),
          .pull(0), .settle,
        ])),
    SimulatedHistory(
      description: "a stream reset after a long time offline, then played on before anything is sent",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [
          .listen(0, seconds: 0), .goOffline(0), .wait(seconds: 601), .reset(0), .listen(0, seconds: 1), .settle,
        ])),
    SimulatedHistory(
      description: "a finish on one device ties with the last listening on another",
      scenario: SimulatedScenario(
        downloaded: [true, false, true],
        events: [
          .stop(1), .listen(2, seconds: 0), .seek(2, to: 7152), .stop(0), .listen(0, seconds: 4), .pause(0),
          .listen(1, seconds: 25), .markFinished(1), .seek(1, to: 0), .fail(1, .progressWrite, .gatewayError(502)),
          .fail(1, .progressWrite, .gatewayError(502)), .fail(1, .progressWrite, .gatewayError(502)), .settle,
        ])),
    SimulatedHistory(
      description: "a last tick reaches a session the server has just forgotten",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [.listen(0, seconds: 343), .goOffline(0), .restartServer, .comeOnline(0), .settle])),
    SimulatedHistory(
      description: "the playhead moved just after a paused stream's session closed",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [.listen(0, seconds: 100), .pause(0), .background(0), .seek(0, to: 500), .settle])),
    SimulatedHistory(
      description: "the playhead moved long after a paused stream's session closed",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [
          .listen(0, seconds: 100), .pause(0), .background(0), .wait(seconds: 60), .seek(0, to: 500), .settle,
        ])),
    SimulatedHistory(
      description: "a finish on another device, then a download killed before any of it is saved",
      scenario: SimulatedScenario(
        downloaded: [true, false],
        events: [.markFinished(1), .listen(0, seconds: 0), .relaunch(0), .settle])),
    SimulatedHistory(
      description: "a finished book is played again offline, then marked finished again",
      scenario: SimulatedScenario(
        downloaded: [true],
        events: [.markFinished(0), .goOffline(0), .listen(0, seconds: 5), .markFinished(0), .settle])),
    SimulatedHistory(
      description: "a finished book is played for a moment online, then marked finished again",
      scenario: SimulatedScenario(
        downloaded: [true],
        events: [.openAndClose(0), .markFinished(0), .listen(0, seconds: 0), .markFinished(0), .settle])),
    SimulatedHistory(
      description: "a finished book is played and marked finished again while an upload cannot arrive",
      scenario: SimulatedScenario(
        downloaded: [true],
        events: [
          .markFinished(0), .fail(0, .localAll, .unreachable), .listen(0, seconds: 0), .markFinished(0), .settle,
        ])),
    SimulatedHistory(
      description: "two saved places whose replies are lost, with listening after the first",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [
          .listen(0, seconds: 0), .fail(0, .progressWrite, .replyLost), .fail(0, .progressWrite, .replyLost),
          .fail(0, .sync, .gatewayError(502)), .fail(0, .sync, .gatewayError(502)), .restartServer,
          .listen(0, seconds: 43), .restartServer, .listen(0, seconds: 9), .settle,
        ])),
    SimulatedHistory(
      description: "a saved place the server took but answered with errors, then two more restarts",
      scenario: SimulatedScenario(
        downloaded: [false, false],
        events: [
          .listen(0, seconds: 4), .fail(0, .progressWrite, .gatewayError(502)),
          .fail(0, .progressWrite, .gatewayError(502)), .fail(0, .progressWrite, .gatewayError(502)),
          .fail(0, .progressWrite, .gatewayError(502)), .restartServer, .listen(0, seconds: 14), .restartServer,
          .comeOnline(1), .fail(0, .progressWrite, .unreachable), .fail(0, .progressWrite, .unreachable),
          .restartServer, .settle,
        ])),
    SimulatedHistory(
      description: "a second saved place waits behind the first, which created the row",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [
          .listen(0, seconds: 4), .restartServer, .listen(0, seconds: 14), .restartServer,
          .fail(0, .progressWrite, .unreachable), .fail(0, .progressWrite, .unreachable), .listen(0, seconds: 9),
          .settle,
        ])),
    SimulatedHistory(
      description: "a paused player changes speed after another device moved the place on",
      scenario: SimulatedScenario(
        downloaded: [false, false],
        events: [
          .listen(0, seconds: 60), .pause(0), .listen(1, seconds: 300), .pause(1), .pull(0), .changeSpeed(0), .settle,
        ])),
    SimulatedHistory(
      description: "a paused stream becomes a download after another device moved the place on",
      scenario: SimulatedScenario(
        downloaded: [false, false],
        events: [
          .listen(0, seconds: 60), .pause(0), .listen(1, seconds: 300), .pause(1), .pull(0), .finishDownload(0),
          .settle,
        ])),
    SimulatedHistory(
      description: "a paused stream becomes a download offline, with its close still to send",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [.listen(0, seconds: 60), .pause(0), .goOffline(0), .finishDownload(0), .comeOnline(0), .settle])),
    SimulatedHistory(
      description: "a playing stream becomes a download",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [.listen(0, seconds: 60), .finishDownload(0), .listen(0, seconds: 60), .stop(0), .settle])),
    SimulatedHistory(
      description: "killed while the server takes some listening",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [
          .listen(0, seconds: 20), .fail(0, .sync, .killed(arrives: true)), .listen(0, seconds: 60), .settle,
        ])),
    SimulatedHistory(
      description: "killed before a finished sitting is uploaded",
      scenario: SimulatedScenario(
        downloaded: [true],
        events: [
          .listen(0, seconds: 60), .fail(0, .localAll, .killed(arrives: false)), .stop(0), .settle,
        ])),
    SimulatedHistory(
      description: "a stream of one book gives way to a download of another, and comes back",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [
          .finishDownload(0, book: 2), .listen(0, seconds: 60), .switchTo(0, book: 2), .listen(0, seconds: 90),
          .switchTo(0, book: 1), .listen(0, seconds: 30), .settle,
        ])),
    SimulatedHistory(
      description: "a switch to a book that cannot start stops the one playing",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [
          .finishDownload(0), .listen(0, seconds: 60), .goOffline(0), .switchTo(0, book: 2), .listen(0, seconds: 90),
          .comeOnline(0), .settle,
        ])),
    SimulatedHistory(
      description: "the stock client moves the first book while this one plays the second",
      scenario: SimulatedScenario(
        downloaded: [false, false],
        events: [
          .listen(0, seconds: 60), .switchTo(0, book: 2), .listen(0, seconds: 30), .stockClient(.position(3000)),
          .listen(0, seconds: 30), .pull(0), .switchTo(0, book: 1), .listen(0, seconds: 30), .settle,
        ])),
    SimulatedHistory(
      description: "two downloads heard offline in turn, then sent together",
      scenario: SimulatedScenario(
        downloaded: [true],
        events: [
          .goOffline(0), .listen(0, seconds: 200), .switchTo(0, book: 2), .listen(0, seconds: 90),
          .switchTo(0, book: 1), .listen(0, seconds: 30), .stop(0), .wait(seconds: 7200), .settle,
        ])),
    SimulatedHistory(
      description: "a book finished and then reset from its menu while another plays",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [
          .listen(0, seconds: 60), .switchTo(0, book: 2), .listen(0, seconds: 30), .markFinished(0, book: 1),
          .listen(0, seconds: 30), .reset(0, book: 1), .listen(0, seconds: 30), .settle,
        ])),
    SimulatedHistory(
      description: "a download reset and heard to the end offline, then played again",
      scenario: SimulatedScenario(
        downloaded: [true],
        events: [
          .goOffline(0), .listen(0, seconds: 0), .reset(0), .seek(0, to: 6687), .listen(0, seconds: 511),
          .listen(0, seconds: 0), .settle,
        ])),
    SimulatedHistory(
      description: "a download heard to the end offline, then played again",
      scenario: SimulatedScenario(
        downloaded: [true],
        events: [
          .goOffline(0), .listen(0, seconds: 0), .seek(0, to: 6687), .listen(0, seconds: 511), .listen(0, seconds: 0),
          .settle,
        ])),
    SimulatedHistory(
      description: "a download heard to the end offline, then played again for some time",
      scenario: SimulatedScenario(
        downloaded: [true],
        events: [
          .goOffline(0), .listen(0, seconds: 0), .seek(0, to: 6687), .listen(0, seconds: 511), .listen(0, seconds: 200),
          .settle,
        ])),
    SimulatedHistory(
      description: "the last moments of a download heard offline, then played again soon after",
      scenario: SimulatedScenario(
        downloaded: [true],
        events: [
          .goOffline(0), .listen(0, seconds: 0), .seek(0, to: 7190), .listen(0, seconds: 10), .listen(0, seconds: 20),
          .settle,
        ])),
    SimulatedHistory(
      description: "a download the server knows, heard to the end offline, then played again soon after",
      scenario: SimulatedScenario(
        downloaded: [true],
        events: [
          .listen(0, seconds: 60), .goOffline(0), .seek(0, to: 7190), .listen(0, seconds: 10),
          .listen(0, seconds: 20), .settle,
        ])),
    SimulatedHistory(
      description: "a stream reopened after a server restart, with its last place still to send",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [
          .listen(0, seconds: 0), .fail(0, .play, .gatewayError(502)), .restartServer, .listen(0, seconds: 11),
          .wait(seconds: 6), .settle,
        ])),
    SimulatedHistory(
      description: "a finish that made the row and lost its reply, with the download played again since",
      scenario: SimulatedScenario(
        downloaded: [true],
        events: [
          .goOffline(0), .listen(0, seconds: 0), .seek(0, to: 6687), .listen(0, seconds: 511),
          .listen(0, seconds: 200), .stop(0), .wait(seconds: 7200), .fail(0, .progressWrite, .replyLost),
          .comeOnline(0), .settle,
        ])),
    SimulatedHistory(
      description: "a download heard to the end offline, then played again and left playing as the signal returns",
      scenario: SimulatedScenario(
        downloaded: [true],
        events: [
          .goOffline(0), .listen(0, seconds: 0), .seek(0, to: 7190), .listen(0, seconds: 10),
          .listen(0, seconds: 20), .comeOnline(0), .listen(0, seconds: 40), .settle,
        ])),
    SimulatedHistory(
      description: "a stream paused at its end, then played again from the start",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [.listen(0, seconds: 0), .pause(0), .seek(0, to: 7200), .listen(0, seconds: 0), .settle])),
    SimulatedHistory(
      description: "a saved place retried as the reopened stream sends a later one",
      scenario: SimulatedScenario(
        downloaded: [false],
        events: [
          .listen(0, seconds: 7), .fail(0, .progressWrite, .unreachable), .restartServer, .listen(0, seconds: 6),
          .settle,
        ])),
    SimulatedHistory(
      description: "a paused download the server has, reset on another device before it is closed",
      scenario: SimulatedScenario(
        downloaded: [true, false],
        events: [.listen(0, seconds: 60), .pause(0), .reset(1), .settle])),
    SimulatedHistory(
      description: "a download the server has, reset on another device, with the app killed while it played",
      scenario: SimulatedScenario(
        downloaded: [true, false],
        events: [
          .listen(0, seconds: 60), .foreground(0), .foreground(0), .reset(1), .relaunch(0), .settle,
        ])),
    SimulatedHistory(
      description: "a paused download the server has, reset on another device and refreshed before it is closed",
      scenario: SimulatedScenario(
        downloaded: [true, false],
        events: [
          .listen(0, seconds: 60), .pause(0), .pull(0), .reset(1), .pull(0), .pull(0), .settle,
        ])),
    SimulatedHistory(
      description: "a download reset on another device and refreshed while it plays, which goes on playing",
      scenario: SimulatedScenario(
        downloaded: [true, false],
        events: [
          .listen(0, seconds: 60), .pull(0), .reset(1), .pull(0), .listen(0, seconds: 60), .settle,
        ])),
    SimulatedHistory(
      description: "a paused download reset on another device and refreshed, then played on from the player's place",
      scenario: SimulatedScenario(
        downloaded: [true, false],
        events: [
          .listen(0, seconds: 60), .pause(0), .pull(0), .reset(1), .pull(0), .listen(0, seconds: 60), .settle,
        ])),
    SimulatedHistory(
      description: "a paused stream reset on another device and refreshed, then played on from the player's place",
      scenario: SimulatedScenario(
        downloaded: [false, false],
        events: [
          .listen(0, seconds: 60), .pause(0), .pull(0), .reset(1), .pull(0), .listen(0, seconds: 60), .settle,
        ])),
    SimulatedHistory(
      description: "a stream reset on another device and refreshed while it plays, which goes on playing",
      scenario: SimulatedScenario(
        downloaded: [false, false],
        events: [
          .listen(0, seconds: 60), .pull(0), .reset(1), .pull(0), .listen(0, seconds: 60), .settle,
        ])),
  ]
}
