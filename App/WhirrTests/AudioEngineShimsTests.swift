import AVFoundation
import Testing

@testable import Whirr

/// Covers the `AudioEngineShims` types the engine is built over: the player item factory's asset
/// options and the real item handle's failure trace.
@MainActor
@Suite("AudioEngineShims")
struct AudioEngineShimsTests {

  private struct StreamError: Error, LocalizedError {
    var errorDescription: String? { "boom" }
  }

  @Test("the player item factory gives AVFoundation the catalog MIME type")
  func playerItemFactoryOverridesAmbiguousLocalExtensionWithMIMEType() {
    let options = AVFoundationPlayerItemFactory.assetOptions(
      headers: [:], mimeType: "audio/mpeg")

    #expect(options[AVURLAssetOverrideMIMETypeKey] as? String == "audio/mpeg")
  }

  @Test("failure trace carries fixed fields only, never an error description or comment text")
  func failureTraceMessageIsBoundedToValidatedFields() {
    let canary = "canary-secret-comment"
    let underlying = NSError(
      domain: "CoreMediaErrorDomain", code: -12_660,
      userInfo: [NSLocalizedDescriptionKey: canary])
    let error = NSError(
      domain: "AVFoundationErrorDomain", code: -11_828,
      userInfo: [NSLocalizedDescriptionKey: canary, NSUnderlyingErrorKey: underlying])

    let message = RealAudioPlayerItemHandle.failureTraceMessage(
      isLocal: false,
      isCredentialled: true,
      path: "/hls/session/output.m3u8",
      statusCode: 404,
      error: error,
      hasErrorComment: true)

    #expect(message.contains(canary) == false, "no free-form error text may enter the trace")
    #expect(message.contains("source=stream"))
    #expect(message.contains("credentialled=1"))
    #expect(message.contains("path=/hls/session/output.m3u8"))
    #expect(message.contains("status=404"))
    #expect(message.contains("domain=AVFoundationErrorDomain"))
    #expect(message.contains("code=-11828"))
    #expect(message.contains("underlyingDomain=CoreMediaErrorDomain"))
    #expect(message.contains("underlyingCode=-12660"))
    #expect(message.contains("commentPresent=1"))
  }

  @Test("failure trace renders absent path and comment as placeholders")
  func failureTraceMessageHandlesAbsentEventFields() {
    let message = RealAudioPlayerItemHandle.failureTraceMessage(
      isLocal: true,
      isCredentialled: false,
      path: nil,
      statusCode: 0,
      error: StreamError(),
      hasErrorComment: false)

    #expect(message.contains("source=local"))
    #expect(message.contains("path=- "))
    #expect(message.contains("underlyingDomain=- "))
    #expect(message.contains("commentPresent=0"))
  }
}
