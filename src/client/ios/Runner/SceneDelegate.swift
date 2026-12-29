import Flutter
import UIKit

@MainActor
enum RideLinks {
  private static var channel: FlutterMethodChannel?
  private static var pending: String?

  static func register(messenger: FlutterBinaryMessenger) {
    let rideChannel = FlutterMethodChannel(
      name: "legacytracker/ride_links", binaryMessenger: messenger
    )
    rideChannel.setMethodCallHandler { call, result in
      guard call.method == "takePending" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(pending)
      pending = nil
    }
    channel = rideChannel
  }

  static func receive(_ url: URL) {
    guard url.scheme == "com.legacy.legacytracker.open",
          url.host == "app", url.path == "/ride" else { return }
    pending = url.absoluteString
    channel?.invokeMethod("available", arguments: nil)
  }
}

class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    for context in connectionOptions.urlContexts {
      RideLinks.receive(context.url)
    }
    super.scene(scene, willConnectTo: session, options: connectionOptions)
  }

  override func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    for context in contexts {
      RideLinks.receive(context.url)
    }
    super.scene(scene, openURLContexts: contexts)
  }
}
