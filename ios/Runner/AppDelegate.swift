import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    if let controller = self.window?.rootViewController as? FlutterViewController {
      let channel = FlutterMethodChannel(
        name: "methods", binaryMessenger: controller.binaryMessenger)

      channel.setMethodCallHandler { (call, result) in
        let finish: (Any?) -> Void = { value in
          DispatchQueue.main.async { result(value) }
        }
        if call.method == "keepScreenOn" {
          let args = call.arguments as? [String: Any]
          let flag = (args?["flag"] as? Bool) ?? false
          DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = flag
            result(nil)
          }
        } else {
          finish(FlutterMethodNotImplemented)
        }
      }
    }

    GeneratedPluginRegistrant.register(with: self)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
