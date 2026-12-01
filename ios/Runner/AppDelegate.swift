import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  private let airPlayHandler = AirPlayCastHandler()
  private let chromecastHandler = ChromecastHandler()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)

    if let registrar = self.registrar(forPlugin: "AirPlayCastHandler") {
      airPlayHandler.register(with: registrar)
    }
    if let registrar = self.registrar(forPlugin: "ChromecastHandler") {
      chromecastHandler.register(with: registrar)
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
