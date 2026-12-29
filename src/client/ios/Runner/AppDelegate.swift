import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var trackingChannel: TrackingChannel?
  private var eventNavigationChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // First, before Flutter: when iOS relaunches the app in the background
    // for a region exit / significant change / visit, the event is delivered
    // to the location manager that exists at launch — and no UI (so possibly
    // no Flutter engine) ever starts in that case.
    TrackingEngine.shared.bootstrap(launchOptions: launchOptions)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LegacyTrackingChannel") {
      trackingChannel = TrackingChannel(messenger: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LegacyRideLinks") {
      RideLinks.register(messenger: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LegacyEventNavigation") {
      let channel = FlutterMethodChannel(
        name: "legacytracker/event_navigation", binaryMessenger: registrar.messenger()
      )
      channel.setMethodCallHandler { [weak self] call, result in
        guard call.method == "chooseMapApp" else {
          result(FlutterMethodNotImplemented)
          return
        }
        let links = call.arguments as? [String] ?? []
        result(self?.chooseMapApp(links) ?? false)
      }
      eventNavigationChannel = channel
    }
  }

  private func chooseMapApp(_ links: [String]) -> Bool {
    let app = UIApplication.shared
    let allowedApps = [
      "maps": "Apple Maps",
      "comgooglemaps": "Google Maps",
      "waze": "Waze",
      "om": "Organic Maps",
    ]
    let options = links.compactMap { link -> (name: String, url: URL)? in
      guard let url = URL(string: link), let scheme = url.scheme,
            let name = allowedApps[scheme], app.canOpenURL(url) else { return nil }
      return (name, url)
    }
    guard !options.isEmpty,
          var presenter = app.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .filter({ $0.activationState == .foregroundActive })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?.rootViewController else { return false }
    while let presented = presenter.presentedViewController {
      presenter = presented
    }
    guard !(presenter is UIAlertController) else { return false }

    let picker = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
    for (name, url) in options {
      picker.addAction(UIAlertAction(title: name, style: .default) { _ in
        app.open(url, options: [:], completionHandler: nil)
      })
    }
    picker.addAction(UIAlertAction(title: "Cancel", style: .cancel))
    if let popover = picker.popoverPresentationController {
      guard let view = presenter.viewIfLoaded else { return false }
      popover.sourceView = view
      popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
      popover.permittedArrowDirections = []
    }
    presenter.present(picker, animated: true)
    return true
  }

  // Tracking commands from the server arrive as silent (content-available)
  // pushes; the engine handles them natively, then Flutter plugins
  // (firebase_messaging) still get the call as before.
  override func application(
    _ application: UIApplication,
    didReceiveRemoteNotification userInfo: [AnyHashable: Any],
    fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
  ) {
    TrackingEngine.shared.handleRemoteNotification(userInfo)
    super.application(application, didReceiveRemoteNotification: userInfo, fetchCompletionHandler: completionHandler)
  }
}
