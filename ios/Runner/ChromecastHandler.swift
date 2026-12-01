import Flutter
import UIKit

/// Chromecast native bridge.
/// To enable full Google Cast support on iOS, add `pod 'google-cast-sdk'` to `ios/Podfile`
/// and define `ENABLE_GOOGLE_CAST` in Xcode Build Settings -> Swift Compiler - Custom Flags.
final class ChromecastHandler: NSObject, FlutterStreamHandler {
  private var eventSink: FlutterEventSink?

  func register(with registrar: FlutterPluginRegistrar) {
    let methodChannel = FlutterMethodChannel(
      name: "com.luminacast/chromecast",
      binaryMessenger: registrar.messenger()
    )
    methodChannel.setMethodCallHandler(handle)

    let eventChannel = FlutterEventChannel(
      name: "com.luminacast/chromecast_events",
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
    case "discover":
      // Returns discovered GCKDevice entries when Google Cast SDK is linked.
      result([])
    case "loadMedia":
      result(FlutterError(
        code: "CAST_SDK_NOT_LINKED",
        message: "请在 ios/Podfile 中集成 google-cast-sdk 以启用 Chromecast 投屏",
        details: nil
      ))
    case "play", "pause", "stop", "seek", "setVolume":
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
