import AVFoundation
import AVKit
import Flutter
import UIKit

final class AirPlayCastHandler: NSObject, FlutterStreamHandler {
  private var player: AVPlayer?
  private var timeObserver: Any?
  private var eventSink: FlutterEventSink?
  private var statusObservation: NSKeyValueObservation?

  func register(with registrar: FlutterPluginRegistrar) {
    let methodChannel = FlutterMethodChannel(
      name: "com.luminacast/airplay",
      binaryMessenger: registrar.messenger()
    )
    methodChannel.setMethodCallHandler(handle)

    let eventChannel = FlutterEventChannel(
      name: "com.luminacast/airplay_events",
      binaryMessenger: registrar.messenger()
    )
    eventChannel.setStreamHandler(self)
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.eventSink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    self.eventSink = nil
    return nil
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "playViaAirPlay":
      guard let args = call.arguments as? [String: Any],
            let urlStr = args["url"] as? String,
            let url = URL(string: urlStr) else {
        result(FlutterError(code: "INVALID_ARGS", message: "Missing stream url", details: nil))
        return
      }
      let startMs = (args["startPositionMs"] as? NSNumber)?.intValue ?? 0
      startAirPlayPlayback(url: url, startPositionMs: startMs)
      presentSystemRoutePicker()
      result(nil)

    case "play":
      player?.play()
      emitState(status: "playing")
      result(nil)

    case "pause":
      player?.pause()
      emitState(status: "paused")
      result(nil)

    case "seek":
      if let args = call.arguments as? [String: Any],
         let ms = (args["positionMs"] as? NSNumber)?.doubleValue {
        let target = CMTime(seconds: ms / 1000.0, preferredTimescale: 600)
        player?.seek(to: target)
      }
      result(nil)

    case "stop":
      cleanupPlayer()
      emitState(status: "stopped")
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func startAirPlayPlayback(url: URL, startPositionMs: Int) {
    cleanupPlayer()
    configureAudioSession()

    let item = AVPlayerItem(url: url)
    let avPlayer = AVPlayer(playerItem: item)
    avPlayer.allowsExternalPlayback = true
    avPlayer.usesExternalPlaybackWhileExternalScreenIsActive = true
    self.player = avPlayer

    if startPositionMs > 0 {
      let target = CMTime(seconds: Double(startPositionMs) / 1000.0, preferredTimescale: 600)
      avPlayer.seek(to: target)
    }

    statusObservation = avPlayer.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
      switch p.timeControlStatus {
      case .playing:
        self?.emitState(status: "playing")
      case .paused:
        self?.emitState(status: "paused")
      case .waitingToPlayAtSpecifiedRate:
        self?.emitState(status: "buffering")
      @unknown default:
        break
      }
    }

    let interval = CMTime(seconds: 1.0, preferredTimescale: 600)
    timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] _ in
      self?.emitState(status: avPlayer.timeControlStatus == .playing ? "playing" : "paused")
    }

    avPlayer.play()
  }

  private func presentSystemRoutePicker() {
    DispatchQueue.main.async {
      guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
            let rootView = windowScene.windows.first?.rootViewController?.view else {
        return
      }
      let picker = AVRoutePickerView(frame: CGRect(x: -100, y: -100, width: 1, height: 1))
      picker.prioritizesVideoDevices = true
      rootView.addSubview(picker)
      for subview in picker.subviews {
        if let button = subview as? UIButton {
          button.sendActions(for: .touchUpInside)
          break
        }
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
        picker.removeFromSuperview()
      }
    }
  }

  private func configureAudioSession() {
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo)
      try session.setActive(true)
    } catch {
      print("AVAudioSession error: \(error)")
    }
  }

  private func emitState(status: String) {
    guard let sink = eventSink else { return }
    let posSec = player?.currentTime().seconds ?? 0
    let durSec = player?.currentItem?.duration.seconds ?? 0
    let posMs = posSec.isFinite ? Int(posSec * 1000) : 0
    let durMs = durSec.isFinite ? Int(durSec * 1000) : 0
    sink([
      "status": status,
      "positionMs": max(0, posMs),
      "durationMs": max(0, durMs),
    ])
  }

  private func cleanupPlayer() {
    if let observer = timeObserver {
      player?.removeTimeObserver(observer)
      timeObserver = nil
    }
    statusObservation?.invalidate()
    statusObservation = nil
    player?.pause()
    player = nil
  }
}
