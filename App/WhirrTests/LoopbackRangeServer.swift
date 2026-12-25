import Foundation
import Network

/// Serves one body over HTTP on loopback, honouring byte ranges, for the stream reader's tests. A
/// request without the expected Bearer gets `401`, as `/api/items/{id}/file/{ino}` does.
nonisolated final class LoopbackRangeServer: @unchecked Sendable {
  private let body: Data
  private let token: String
  private let listener: NWListener
  private let queue = DispatchQueue(label: "LoopbackRangeServer")
  private let state = NSLock()
  private var authorizedRequests = 0
  private var refusedRequests = 0

  /// Requests answered with audio, and requests refused for their credential.
  var counts: (authorized: Int, refused: Int) {
    state.withLock { (authorizedRequests, refusedRequests) }
  }

  init(body: Data, token: String) throws {
    self.body = body
    self.token = token
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    listener = try NWListener(using: parameters)
  }

  deinit { listener.cancel() }

  /// Starts listening and returns the URL the body is served at, shaped like a direct-play file.
  func start() async throws -> URL {
    listener.newConnectionHandler = { [weak self] connection in
      guard let self else { return connection.cancel() }
      connection.start(queue: self.queue)
      self.receive(on: connection, buffered: Data())
    }
    let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
      let once = OnceFlag()
      listener.stateUpdateHandler = { [listener] state in
        switch state {
        case .ready:
          if once.claim() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
        case .failed(let error):
          if once.claim() { continuation.resume(throwing: error) }
        default: break
        }
      }
      listener.start(queue: queue)
    }
    return URL(string: "http://127.0.0.1:\(port)/api/items/li_test/file/1")!
  }

  func stop() {
    listener.cancel()
  }

  private func receive(on connection: NWConnection, buffered: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) {
      [weak self] data, _, isComplete, error in
      guard let self else { return connection.cancel() }
      var buffer = buffered
      if let data { buffer.append(data) }
      while let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
        let head = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
        buffer.removeSubrange(buffer.startIndex..<end.upperBound)
        connection.send(content: response(to: head), completion: .contentProcessed { _ in })
      }
      if isComplete || error != nil {
        connection.cancel()
      } else {
        receive(on: connection, buffered: buffer)
      }
    }
  }

  private func response(to head: String) -> Data {
    var headers: [String: String] = [:]
    for line in head.components(separatedBy: "\r\n").dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      headers[line[..<colon].lowercased()] = line[line.index(after: colon)...]
        .trimmingCharacters(in: .whitespaces)
    }
    guard headers["authorization"] == "Bearer \(token)" else {
      state.withLock { refusedRequests += 1 }
      return Data("HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\n\r\n".utf8)
    }
    state.withLock { authorizedRequests += 1 }
    let total = body.count
    var lower = 0
    var upper = total - 1
    var status = "200 OK"
    var extra = ""
    if let range = headers["range"], range.hasPrefix("bytes=") {
      let bounds = range.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
      lower = Int(bounds.first ?? "") ?? 0
      if bounds.count > 1, let last = Int(bounds[1]) { upper = min(last, total - 1) }
      status = "206 Partial Content"
      extra = "Content-Range: bytes \(lower)-\(upper)/\(total)\r\n"
    }
    let slice = lower <= upper ? body[lower...upper] : Data()
    let head =
      "HTTP/1.1 \(status)\r\nContent-Type: application/octet-stream\r\nAccept-Ranges: bytes\r\n"
      + "\(extra)Content-Length: \(slice.count)\r\n\r\n"
    return Data(head.utf8) + slice
  }
}

/// True the first time only, so a continuation resumes once whichever state arrives first.
private nonisolated final class OnceFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var claimed = false

  func claim() -> Bool {
    lock.withLock {
      defer { claimed = true }
      return claimed == false
    }
  }
}
