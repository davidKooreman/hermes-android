import Flutter
import Foundation

/// Flutter MethodChannel `com.hermesagent.ares/phone_use` on iOS.
///
/// Mirrors Android's `PhoneUseHost` + `PhoneUseHostApi` contract so the Dart
/// broker and Settings → Phone use page speak one cross-platform protocol,
/// with `supported_categories` advertising the iOS-supported subset.
final class PhoneUsePlugin {
  static let channelName = "com.hermesagent.ares/phone_use"

  private let channel: FlutterMethodChannel
  private let engine: PhoneUseEngine
  private let workerQueue = DispatchQueue(
    label: "com.hermesagent.ares.phone_use.channel",
    qos: .userInitiated
  )

  init(
    messenger: FlutterBinaryMessenger,
    engine: PhoneUseEngine? = nil
  ) {
    self.engine = engine ?? PhoneUseEngine(
      store: PhoneUseSettingsStore(),
      audit: PhoneAuditLog(),
      device: IOSPhoneDevice()
    )
    channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  deinit {
    channel.setMethodCallHandler(nil)
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let reply = SingleShotReply(result)
    let args = call.arguments as? [String: Any]

    switch call.method {
    case "openAccessibilitySettings", "openNotificationAccessSettings":
      // Not available on iOS.
      reply.send(false)

    case "openAppSettings":
      engine.openAppSettings { ok in
        reply.send(ok)
      }

    case "requestPermission":
      let group = (args?["group"] as? String) ?? ""
      engine.requestPermission(group: group) { granted in
        reply.send(granted)
      }

    case "getStatus":
      workerQueue.async { [engine] in
        reply.send(engine.getStatus())
      }

    case "saveSettings":
      let rawSettings = args?["settings"]
      workerQueue.async { [engine] in
        reply.send(engine.saveSettings(rawSettings))
      }

    case "readAudit":
      let limit = PhoneValidation.optionalIntArg(args ?? [:], key: "limit", defaultValue: 100, min: 1, max: 500)
      workerQueue.async { [engine] in
        reply.send(engine.readAudit(limit: limit))
      }

    case "clearAudit":
      workerQueue.async { [engine] in
        reply.send(engine.clearAudit())
      }

    case "execute":
      let method = (args?["method"] as? String) ?? ""
      let toolArgs = args?["args"] as? [String: Any]
      let timeoutMs = PhoneValidation.optionalIntArg(
        args ?? [:],
        key: "timeoutMs",
        defaultValue: 20_000,
        min: 500,
        max: 120_000
      )
      workerQueue.async { [engine] in
        engine.execute(method: method, args: toolArgs, timeoutMs: timeoutMs) { payload in
          reply.send(payload)
        }
      }

    default:
      reply.send(FlutterMethodNotImplemented)
    }
  }
}

/// Guarantees every `FlutterResult` is invoked on the main thread and at most once.
private final class SingleShotReply {
  private let lock = NSLock()
  private var result: FlutterResult?

  init(_ result: @escaping FlutterResult) {
    self.result = result
  }

  func send(_ value: Any?) {
    lock.lock()
    let callback = result
    result = nil
    lock.unlock()

    guard let callback else { return }
    if Thread.isMainThread {
      callback(value)
    } else {
      DispatchQueue.main.async {
        callback(value)
      }
    }
  }
}
