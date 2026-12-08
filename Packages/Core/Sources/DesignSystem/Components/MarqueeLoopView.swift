#if canImport(UIKit) && !os(watchOS)
  import SwiftUI
  import UIKit

  /// Plays a `MarqueeLoopTimeline` with Core Animation. The line is drawn once by SwiftUI in a
  /// hosted view that never changes while it moves; the travel and the leading fade are layer
  /// animations, so the render server keeps them running however busy the main thread gets.
  struct MarqueeLoopHost<Content: View>: UIViewRepresentable {
    let content: Content
    let timeline: MarqueeLoopTimeline
    let identity: MarqueeAnimationIdentity
    let fadeWidths: (leading: CGFloat, trailing: CGFloat)

    func makeUIView(context: Context) -> MarqueeLoopView {
      MarqueeLoopView(rootView: AnyView(content))
    }

    func updateUIView(_ view: MarqueeLoopView, context: Context) {
      view.update(
        rootView: AnyView(content), timeline: timeline, identity: identity, fadeWidths: fadeWidths)
    }
  }

  final class MarqueeLoopView: UIView {
    private static let travelKey = "marquee.travel"
    private static let coverKey = "marquee.leadingCover"

    private let host: UIHostingController<AnyView>
    private let fadeMask = CALayer()
    private let leadingFade = CAGradientLayer()
    private let leadingCover = CALayer()
    private let middle = CALayer()
    private let trailingFade = CAGradientLayer()

    private var timeline: MarqueeLoopTimeline?
    private var identity: MarqueeAnimationIdentity?
    private var fadeWidths: (leading: CGFloat, trailing: CGFloat) = (0, 0)

    init(rootView: AnyView) {
      host = UIHostingController(rootView: rootView)
      super.init(frame: .zero)
      isUserInteractionEnabled = false
      clipsToBounds = true
      accessibilityElementsHidden = true

      host.safeAreaRegions = []
      host.view.backgroundColor = .clear
      host.view.isUserInteractionEnabled = false
      addSubview(host.view)

      let opaque = UIColor.white.cgColor
      let clear = UIColor.white.withAlphaComponent(0).cgColor
      for gradient in [leadingFade, trailingFade] {
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
      }
      leadingFade.colors = [clear, opaque]
      trailingFade.colors = [opaque, clear]
      leadingCover.backgroundColor = opaque
      middle.backgroundColor = opaque
      for sublayer in [leadingFade, leadingCover, middle, trailingFade] {
        fadeMask.addSublayer(sublayer)
      }
      layer.mask = fadeMask

      // Backgrounding can strip layer animations; the loop starts again from rest on return.
      NotificationCenter.default.addObserver(
        self, selector: #selector(restartIfStripped),
        name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    func update(
      rootView: AnyView,
      timeline: MarqueeLoopTimeline,
      identity: MarqueeAnimationIdentity,
      fadeWidths: (leading: CGFloat, trailing: CGFloat)
    ) {
      host.rootView = rootView
      self.timeline = timeline
      self.fadeWidths = fadeWidths
      setNeedsLayout()
      // A new title or a material width change starts the cycle again from rest. Anything else,
      // such as an environment change re-evaluating the parent, leaves the running loop alone.
      if identity != self.identity {
        self.identity = identity
        restart()
      }
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window != nil { restart() }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let fitting = host.sizeThatFits(
        in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: bounds.height))
      host.view.frame = CGRect(
        x: 0, y: (bounds.height - fitting.height) / 2, width: fitting.width, height: fitting.height)

      CATransaction.begin()
      CATransaction.setDisableActions(true)
      let leading = min(fadeWidths.leading, bounds.width / 2)
      let trailing = min(fadeWidths.trailing, bounds.width - leading)
      fadeMask.frame = bounds
      leadingFade.frame = CGRect(x: 0, y: 0, width: leading, height: bounds.height)
      leadingCover.frame = leadingFade.frame
      middle.frame = CGRect(
        x: leading, y: 0, width: bounds.width - leading - trailing, height: bounds.height)
      trailingFade.frame = CGRect(
        x: bounds.width - trailing, y: 0, width: trailing, height: bounds.height)
      CATransaction.commit()
    }

    @objc private func restartIfStripped() {
      if host.view.layer.animation(forKey: Self.travelKey) == nil { restart() }
    }

    private func restart() {
      let travelLayer = host.view.layer
      travelLayer.removeAnimation(forKey: Self.travelKey)
      leadingCover.removeAnimation(forKey: Self.coverKey)
      guard window != nil, let timeline else { return }

      let begin = travelLayer.convertTime(CACurrentMediaTime(), from: nil) + timeline.startDelay
      travelLayer.add(
        Self.animation("transform.translation.x", timeline.offset, timeline, begin),
        forKey: Self.travelKey)
      leadingCover.add(
        Self.animation("opacity", timeline.leadingEdgeCover, timeline, begin),
        forKey: Self.coverKey)
    }

    private static func animation(
      _ keyPath: String,
      _ track: MarqueeKeyframeTrack,
      _ timeline: MarqueeLoopTimeline,
      _ beginTime: CFTimeInterval
    ) -> CAKeyframeAnimation {
      let animation = CAKeyframeAnimation(keyPath: keyPath)
      animation.values = track.values
      animation.keyTimes = track.keyTimes.map { NSNumber(value: $0) }
      animation.timingFunctions = track.segments.map(timingFunction)
      animation.duration = timeline.cycleDuration
      animation.repeatCount = .infinity
      animation.beginTime = beginTime
      // Holds the first keyframe (at rest, prefix clear) through the start delay.
      animation.fillMode = .backwards
      animation.isRemovedOnCompletion = false
      return animation
    }

    private static func timingFunction(_ segment: MarqueeKeyframeTrack.Segment)
      -> CAMediaTimingFunction
    {
      switch segment {
      case .linear:
        return CAMediaTimingFunction(name: .linear)
      case .fade:
        return CAMediaTimingFunction(name: .easeInEaseOut)
      case .travel:
        let curve = MarqueeTextGeometry.travelCurveControlPoints
        return CAMediaTimingFunction(
          controlPoints: Float(curve.start.x), Float(curve.start.y), Float(curve.end.x),
          Float(curve.end.y))
      }
    }
  }
#endif
