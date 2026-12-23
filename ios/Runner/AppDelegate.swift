import Flutter
import LocalAuthentication
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    let documentsPath = NSSearchPathForDirectoriesInDomains(.documentDirectory, .userDomainMask, true)[0]
    let applicationSupportsPath = NSSearchPathForDirectoriesInDomains(
      .applicationSupportDirectory, .userDomainMask, true)[0]

    if let controller = self.window?.rootViewController as? FlutterViewController {
      let channel = FlutterMethodChannel(
        name: "methods", binaryMessenger: controller.binaryMessenger)

      channel.setMethodCallHandler { (call, result) in
        let finish: (Any?) -> Void = { value in
          DispatchQueue.main.async { result(value) }
        }
        if call.method == "verifyAuthentication" {
          let context = LAContext()
          let can = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
          guard can == true else {
            finish(false)
            return
          }
          context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "身份验证") { success, _ in
            finish(success)
          }
        } else if call.method == "iosGetDocumentDir" {
          finish(documentsPath)
        } else if call.method == "iosGetApplicationSupportDir" {
          finish(applicationSupportsPath)
        } else if call.method == "keepScreenOn" {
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
