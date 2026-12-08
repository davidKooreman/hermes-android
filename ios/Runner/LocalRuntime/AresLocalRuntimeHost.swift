import Flutter
import Foundation

/// Flutter MethodChannel + EventChannel host for `com.hermesagent.ares/local_runtime`
/// on iOS. Compiled ONLY in `*-localruntime` configurations (`-DARES_LOCAL_RUNTIME`).
final class AresLocalRuntimeHost: NSObject, FlutterStreamHandler {
  private let methodChannel: FlutterMethodChannel
  private let eventChannel: FlutterEventChannel
  private let bridge: AresLocalRuntimeBridge
  private var eventSink: FlutterEventSink?

  init(messenger: FlutterBinaryMessenger, bridge: AresLocalRuntimeBridge = .shared) {
    self.bridge = bridge
    self.methodChannel = FlutterMethodChannel(
      name: AresLocalRuntimeContract.methodChannel,
      binaryMessenger: messenger
    )
    self.eventChannel = FlutterEventChannel(
      name: AresLocalRuntimeContract.eventChannel,
      binaryMessenger: messenger
    )
    super.init()
    self.eventChannel.setStreamHandler(self)
    self.methodChannel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  deinit {
    methodChannel.setMethodCallHandler(nil)
    eventChannel.setStreamHandler(nil)
    bridge.setEventListener(nil)
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.eventSink = events
    bridge.setEventListener { [weak self] payload in
      self?.eventSink?(payload)
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    self.eventSink = nil
    bridge.setEventListener(nil)
    return nil
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    switch call.method {
    case "getCapabilities":
      result(bridge.getCapabilities())
    case "getStatus":
      result(bridge.getStatus())
    case "runtimeCapabilities":
      result(bridge.runtimeCapabilities())
    case "selectModel":
      result(bridge.selectModel(modelId: args?["modelId"] as? String))
    case "startDownload":
      bridge.startDownload(modelId: args?["modelId"] as? String) { reply in result(reply) }
    case "pauseDownload":
      result(bridge.pauseDownload())
    case "cancelDownload":
      result(bridge.cancelDownload())
    case "deleteModel":
      bridge.deleteModel(modelId: args?["modelId"] as? String) { reply in result(reply) }
    case "startRuntime":
      bridge.startRuntime(modelId: args?["modelId"] as? String) { reply in result(reply) }
    case "stopRuntime":
      bridge.stopRuntime { reply in result(reply) }
    case "loadLocalModel":
      bridge.loadLocalModel { reply in result(reply) }
    case "unloadLocalModel":
      bridge.unloadLocalModel(reason: "manual") { reply in result(reply) }
    case "setBackgroundEnabled":
      let enabled = args?["enabled"] as? Bool ?? true
      result(bridge.setBackgroundEnabled(enabled))
    case "setBackgroundWork":
      result(bridge.setBackgroundWork(
        workId: args?["workId"] as? String,
        active: args?["active"] as? Bool ?? false,
        label: args?["label"] as? String
      ))
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
