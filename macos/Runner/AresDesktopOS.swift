// Ares desktop integration for the primary macOS window
// (docs/desktop-os-native.md):
//
//   com.hermesagent.ares/shell   setTray, showWindow, quit; onTrayAction;
//                                setPanel, showPanel, hidePanel, togglePanel;
//                                onPanelVisible, onPanelCollapse
//   com.hermesagent.ares/hotkey  register, unregister; onHotKey
//   com.hermesagent.ares/power   isSupported, setAwake; onPowerEvent
//   com.hermesagent.ares/capture status, requestPermission, openSettings,
//                                capture
//
// Only the primary process creates this. Pop-out, companion and quick-entry
// children are separate processes started with a marker argument and never
// own a menu-bar item.

import Carbon.HIToolbox
import Cocoa
import FlutterMacOS
import IOKit.pwr_mgt
import ScreenCaptureKit

/// True when this process is a child window (pop-out chat, companion or
/// quick entry), started by the primary with a marker argument.
enum AresProcessRole {
  static let childMarkers: Set<String> = [
    "--ares-workspace-chat-v1",
    "--ares-pet-companion-v1",
    "--ares-quick-entry-v1",
    "--ares-agent-bubbles-v1",
  ]

  static var isChild: Bool {
    !childMarkers.isDisjoint(with: CommandLine.arguments.dropFirst())
  }
}

final class AresDesktopOS: NSObject {
  private let shellChannel: FlutterMethodChannel
  private let hotkeyChannel: FlutterMethodChannel
  private weak var window: NSWindow?

  private var hotKeyRef: EventHotKeyRef?
  private var hotKeyHandler: EventHandlerRef?

  private let powerChannel: FlutterMethodChannel
  private let captureChannel: FlutterMethodChannel
  private var capturing = false
  private var powerObservers: [(NotificationCenter, NSObjectProtocol)] = []
  private var awakeOwners = Set<String>()
  private var awakeAssertion: IOPMAssertionID?

  private var statusItem: NSStatusItem?
  private var trayItemIds: [String] = []
  private var trayMenu: NSMenu?

  /// Menu bar mode; nil only without a window.
  private var panel: AresPanel?

  /// Closing the main window hides it while the menu-bar item is shown.
  private(set) var closeToTray = false

  /// Closing a window hides it, and Ares keeps running.
  var keepsRunning: Bool { closeToTray || (panel?.mode ?? .off) != .off }

  init(messenger: FlutterBinaryMessenger, window: NSWindow?) {
    shellChannel = FlutterMethodChannel(
      name: "com.hermesagent.ares/shell",
      binaryMessenger: messenger
    )
    hotkeyChannel = FlutterMethodChannel(
      name: "com.hermesagent.ares/hotkey",
      binaryMessenger: messenger
    )
    powerChannel = FlutterMethodChannel(
      name: "com.hermesagent.ares/power",
      binaryMessenger: messenger
    )
    captureChannel = FlutterMethodChannel(
      name: "com.hermesagent.ares/capture",
      binaryMessenger: messenger
    )
    self.window = window
    super.init()
    // A hidden window must be shown again, not recreated.
    window?.isReleasedWhenClosed = false
    if let window = window {
      panel = AresPanel(
        window: window,
        iconButton: { [weak self] in self?.statusItem?.button },
        send: { [weak self] method, arguments in
          self?.shellChannel.invokeMethod(method, arguments: arguments)
        }
      )
    }
    shellChannel.setMethodCallHandler { [weak self] call, result in
      self?.handleShell(call, result: result)
    }
    hotkeyChannel.setMethodCallHandler { [weak self] call, result in
      self?.handleHotkey(call, result: result)
    }
    powerChannel.setMethodCallHandler { [weak self] call, result in
      self?.handlePower(call, result: result)
    }
    captureChannel.setMethodCallHandler { [weak self] call, result in
      self?.handleCapture(call, result: result)
    }
    observePower()
  }

  func shutdown() {
    // Exit releases the hotkey even if Dart never got to unregister it.
    unregisterHotKey()
    if let handler = hotKeyHandler {
      RemoveEventHandler(handler)
      hotKeyHandler = nil
    }
    panel?.shutdown()
    removeStatusItem()
    for (center, token) in powerObservers {
      center.removeObserver(token)
    }
    powerObservers = []
    awakeOwners.removeAll()
    updateAwakeAssertion()
    shellChannel.setMethodCallHandler(nil)
    hotkeyChannel.setMethodCallHandler(nil)
    powerChannel.setMethodCallHandler(nil)
    captureChannel.setMethodCallHandler(nil)
  }

  // MARK: - Screen capture (frontmost window of another app)

  private static let askedKey = "ares.capture.permissionRequested"

  private func captureStatus() -> [String: Any] {
    let supported: Bool
    if #available(macOS 14.0, *) { supported = true } else { supported = false }
    let permission: String
    if CGPreflightScreenCaptureAccess() {
      permission = "granted"
    } else if UserDefaults.standard.bool(forKey: Self.askedKey) {
      permission = "denied"
    } else {
      permission = "prompt"
    }
    return ["supported": supported, "permission": permission]
  }

  private func handleCapture(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "status":
      result(captureStatus())
    case "requestPermission":
      // Shows the system prompt once; later the user grants it in Settings.
      UserDefaults.standard.set(true, forKey: Self.askedKey)
      _ = CGRequestScreenCaptureAccess()
      result(captureStatus())
    case "openSettings":
      let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
      result(url.map { NSWorkspace.shared.open($0) } ?? false)
    case "capture":
      guard let args = call.arguments as? [String: Any],
            let directory = args["directory"] as? String, !directory.isEmpty
      else {
        result(FlutterError(code: "bad-args", message: "capture expects {directory}", details: nil))
        return
      }
      guard #available(macOS 14.0, *) else {
        result(FlutterError(code: "unsupported", message: "Needs macOS 14", details: nil))
        return
      }
      guard CGPreflightScreenCaptureAccess() else {
        result(FlutterError(code: "permission-denied", message: nil, details: nil))
        return
      }
      guard !capturing else {
        result(FlutterError(code: "failed", message: "busy", details: nil))
        return
      }
      capturing = true
      Task { @MainActor [weak self] in
        defer { self?.capturing = false }
        do {
          let image = try await AresWindowCapture.frontmostImage()
          let path = try AresWindowCapture.writePNG(image, directory: directory)
          result(path)
        } catch {
          result(FlutterError(code: "failed", message: nil, details: nil))
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Power: sleep/wake, lock/unlock, keep-awake

  private func observePower() {
    let workspace = NSWorkspace.shared.notificationCenter
    let distributed = DistributedNotificationCenter.default()
    let events: [(NotificationCenter, Notification.Name, String)] = [
      (workspace, NSWorkspace.willSleepNotification, "suspend"),
      (workspace, NSWorkspace.didWakeNotification, "resume"),
      // Fast user switching away is a lock for this session.
      (workspace, NSWorkspace.sessionDidResignActiveNotification, "lock"),
      (workspace, NSWorkspace.sessionDidBecomeActiveNotification, "unlock"),
      (distributed, Notification.Name("com.apple.screenIsLocked"), "lock"),
      (distributed, Notification.Name("com.apple.screenIsUnlocked"), "unlock"),
    ]
    for (center, name, event) in events {
      let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        self?.powerChannel.invokeMethod("onPowerEvent", arguments: event)
      }
      powerObservers.append((center, token))
    }
  }

  private func handlePower(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "isSupported":
      result(true)
    case "setAwake":
      guard let args = call.arguments as? [String: Any],
            let owner = args["owner"] as? String, (1...128).contains(owner.count)
      else {
        result(FlutterError(code: "bad-args", message: "setAwake expects {owner, enabled}", details: nil))
        return
      }
      if args["enabled"] as? Bool == true {
        if awakeOwners.count < 32 { awakeOwners.insert(owner) }
      } else {
        awakeOwners.remove(owner)
      }
      updateAwakeAssertion()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Prevents idle system sleep (not display sleep) while any owner asks.
  private func updateAwakeAssertion() {
    if awakeOwners.isEmpty {
      if let id = awakeAssertion {
        IOPMAssertionRelease(id)
        awakeAssertion = nil
      }
      return
    }
    guard awakeAssertion == nil else { return }
    var id = IOPMAssertionID(0)
    let status = IOPMAssertionCreateWithName(
      kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
      IOPMAssertionLevel(kIOPMAssertionLevelOn),
      "Ares is working on a reply" as CFString,
      &id
    )
    if status == kIOReturnSuccess { awakeAssertion = id }
  }

  // MARK: - Global hotkey (Carbon; needs no Accessibility permission)

  private func handleHotkey(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "isSupported":
      // Carbon hot keys work in every macOS session.
      result(true)
    case "unregister":
      unregisterHotKey()
      result(nil)
    case "register":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "bad-args", message: "register expects a map", details: nil))
        return
      }
      result(registerHotKey(args))
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func registerHotKey(_ args: [String: Any]) -> String {
    let command = args["meta"] as? Bool == true
    let control = args["ctrl"] as? Bool == true
    let option = args["alt"] as? Bool == true
    let shift = args["shift"] as? Bool == true
    guard command || control || option,
          let key = args["key"] as? String,
          let code = AresHotkeyKeys.keyCode(for: key)
    else { return "invalid" }
    unregisterHotKey()
    guard installHotKeyHandler() else { return "unsupported" }
    var modifiers: UInt32 = 0
    if command { modifiers |= UInt32(cmdKey) }
    if control { modifiers |= UInt32(controlKey) }
    if option { modifiers |= UInt32(optionKey) }
    if shift { modifiers |= UInt32(shiftKey) }
    let id = EventHotKeyID(signature: OSType(0x4152_4553), id: 1)  // 'ARES'
    var ref: EventHotKeyRef?
    let status = RegisterEventHotKey(
      UInt32(code), modifiers, id, GetApplicationEventTarget(), 0, &ref)
    if status == noErr, let ref = ref {
      hotKeyRef = ref
      return "registered"
    }
    return status == OSStatus(eventHotKeyExistsErr) ? "conflict" : "unsupported"
  }

  private func unregisterHotKey() {
    if let ref = hotKeyRef {
      UnregisterEventHotKey(ref)
      hotKeyRef = nil
    }
  }

  private func installHotKeyHandler() -> Bool {
    if hotKeyHandler != nil { return true }
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard),
      eventKind: UInt32(kEventHotKeyPressed)
    )
    let status = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, _, userData -> OSStatus in
        guard let userData = userData else { return noErr }
        let owner = Unmanaged<AresDesktopOS>.fromOpaque(userData).takeUnretainedValue()
        DispatchQueue.main.async { owner.hotKeyPressed() }
        return noErr
      },
      1,
      &spec,
      Unmanaged.passUnretained(self).toOpaque(),
      &hotKeyHandler
    )
    return status == noErr
  }

  private func hotKeyPressed() {
    guard hotKeyRef != nil else { return }
    hotkeyChannel.invokeMethod("onHotKey", arguments: nil)
  }

  // MARK: - Shell

  private func handleShell(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "showWindow":
      showMainWindow()
      result(nil)
    case "quit":
      closeToTray = false
      removeStatusItem()
      // Reply first; terminate on the next turn of the run loop.
      result(nil)
      DispatchQueue.main.async { NSApp.terminate(nil) }
    case "isTraySupported":
      result(true)
    case "isPanelSupported":
      result(panel != nil)
    case "setPanel":
      guard let panel = panel, let args = call.arguments as? [String: Any],
            let mode = AresPanel.Mode(rawValue: args["mode"] as? String ?? "")
      else {
        result(false)
        return
      }
      panel.apply(
        mode: mode,
        size: AresPanelPlacement.requested(
          width: args["width"] as? Double, height: args["height"] as? Double),
        pinned: args["pinned"] as? Bool == true
      )
      updateTrayClick()
      result(true)
    case "showPanel":
      panel?.show()
      result(nil)
    case "hidePanel":
      panel?.hide()
      result(nil)
    case "togglePanel":
      panel?.toggle()
      result(nil)
    case "setTray":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "bad-args", message: "setTray expects a map", details: nil))
        return
      }
      result(applyTray(args))
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  func showMainWindow() {
    if let panel = panel, panel.mode == .panel {
      panel.show()
      return
    }
    panel?.releaseLaunchHold()
    NSApp.activate(ignoringOtherApps: true)
    guard let window = window else { return }
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
  }

  private func applyTray(_ args: [String: Any]) -> Bool {
    guard args["enabled"] as? Bool == true else {
      closeToTray = false
      removeStatusItem()
      return false
    }
    let item = statusItem ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    statusItem = item
    if let button = item.button {
      let image = NSImage(systemSymbolName: "bubble.left.and.bubble.right", accessibilityDescription: "Ares")
      image?.isTemplate = true
      button.image = image
      button.toolTip = AresDesktopText.clean(args["tooltip"] as? String ?? "Ares", limit: 127)
    }
    let menu = NSMenu()
    menu.autoenablesItems = false
    trayItemIds = []
    for entry in (args["items"] as? [Any] ?? []).prefix(16) {
      guard let map = entry as? [String: Any],
            let id = map["id"] as? String, AresDesktopText.isItemId(id)
      else { continue }
      let label = AresDesktopText.clean(map["label"] as? String ?? "", limit: 64)
      guard !label.isEmpty else { continue }
      if map["separatorBefore"] as? Bool == true, !trayItemIds.isEmpty {
        menu.addItem(.separator())
      }
      let menuItem = NSMenuItem(title: label, action: #selector(trayItemChosen(_:)), keyEquivalent: "")
      menuItem.target = self
      menuItem.tag = trayItemIds.count
      menuItem.state = map["checked"] as? Bool == true ? .on : .off
      menu.addItem(menuItem)
      trayItemIds.append(id)
    }
    trayMenu = menu
    updateTrayClick()
    closeToTray = args["closeToTray"] as? Bool == true
    return true
  }

  private func removeStatusItem() {
    if let item = statusItem {
      NSStatusBar.system.removeStatusItem(item)
    }
    statusItem = nil
    trayMenu = nil
    trayItemIds = []
  }

  /// Off: any click opens the menu. Menu bar mode: a click opens Ares, and a
  /// secondary (or Control) click the menu.
  private func updateTrayClick() {
    guard let item = statusItem, let button = item.button else { return }
    guard let panel = panel, panel.mode != .off else {
      button.action = nil
      item.menu = trayMenu
      return
    }
    item.menu = nil
    button.target = self
    button.action = #selector(trayClicked(_:))
    button.sendAction(on: [.leftMouseUp, .rightMouseUp])
  }

  @objc private func trayClicked(_ sender: NSStatusBarButton) {
    let event = NSApp.currentEvent
    let secondary = event?.type == .rightMouseUp ||
      event?.modifierFlags.contains(.control) == true
    if secondary, let item = statusItem {
      // The status item shows and places its own menu, then goes back to
      // plain clicks.
      item.menu = trayMenu
      sender.performClick(nil)
      item.menu = nil
      return
    }
    if panel?.mode == .panel {
      panel?.toggle()
    } else {
      showMainWindow()
    }
  }

  @objc private func trayItemChosen(_ sender: NSMenuItem) {
    guard trayItemIds.indices.contains(sender.tag) else { return }
    shellChannel.invokeMethod("onTrayAction", arguments: trayItemIds[sender.tag])
  }
}

/// Menu bar mode (docs/desktop-os-native.md): the primary window as a small
/// box under the menu-bar item. Dart owns the mode and the size; this owns
/// placement, chrome and visibility.
final class AresPanel {
  enum Mode: String { case off, panel, window }

  private struct Chrome {
    let frame: NSRect
    let styleMask: NSWindow.StyleMask
    let level: NSWindow.Level
    let collectionBehavior: NSWindow.CollectionBehavior
    let contentMinSize: NSSize
  }

  private static let startHiddenKey = "ares.panel.startHidden"

  /// The last launch ended in menu bar mode, so this one starts there too.
  static var startsHidden: Bool {
    !AresProcessRole.isChild && UserDefaults.standard.bool(forKey: startHiddenKey)
  }

  private(set) var mode = Mode.off
  private let window: NSWindow
  private let iconButton: () -> NSStatusBarButton?
  private let send: (String, Any?) -> Void
  private var size = NSSize(width: 480, height: 168)
  private var pinned = false
  private var visible = false
  private var normal: Chrome?
  private var lostFocusAt: TimeInterval = 0
  private var launchFallback: Timer?
  private var fullScreenExit: NSObjectProtocol?
  private var observers: [NSObjectProtocol] = []

  init(
    window: NSWindow,
    iconButton: @escaping () -> NSStatusBarButton?,
    send: @escaping (String, Any?) -> Void
  ) {
    self.window = window
    self.iconButton = iconButton
    self.send = send
    let center = NotificationCenter.default
    observers = [
      center.addObserver(
        forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in self?.appLostFocus() },
      center.addObserver(
        forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in self?.appGotFocus() },
      center.addObserver(
        forName: NSWindow.willCloseNotification, object: window, queue: .main
      ) { [weak self] _ in self?.windowClosing() },
    ]
    if Self.startsHidden {
      // Dart should have taken over long before this. If it could not, an
      // ordinary window beats a running app nobody can reach.
      launchFallback = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) {
        [weak self] _ in
        guard let self = self else { return }
        self.releaseLaunchHold()
        NSApp.activate(ignoringOtherApps: true)
        self.window.makeKeyAndOrderFront(nil)
      }
    }
  }

  func shutdown() {
    for token in observers + [fullScreenExit].compactMap({ $0 }) {
      NotificationCenter.default.removeObserver(token)
    }
    observers = []
    launchFallback?.invalidate()
  }

  /// Lets the window appear again after a hidden launch.
  func releaseLaunchHold() {
    guard let timer = launchFallback else { return }
    timer.invalidate()
    launchFallback = nil
    (window as? MainFlutterWindow)?.startsHidden = false
    if mode != .panel { NSApp.setActivationPolicy(.regular) }
  }

  func apply(mode next: Mode, size: NSSize, pinned: Bool) {
    UserDefaults.standard.set(next != .off, forKey: Self.startHiddenKey)
    self.size = size
    self.pinned = pinned
    let previous = mode
    guard next != previous else {
      if mode == .panel {
        window.isMovable = pinned
        // Closed too: opening must not wait for a frame of the new size.
        place()
      }
      return
    }
    if next == .panel {
      let launching = launchFallback != nil
      mode = .panel
      leaveFullScreen { [weak self] in
        guard let self = self, self.mode == .panel else { return }
        self.foldIntoPanel()
        // Opened by hand (Finder, Spotlight), not at login: show where
        // Ares is.
        if launching, NSApp.isActive { self.show() }
      }
    } else {
      mode = next
      unfold()
      if next == .window {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
      }
    }
    releaseLaunchHold()
  }

  // MARK: Chrome

  private func leaveFullScreen(_ then: @escaping () -> Void) {
    guard window.styleMask.contains(.fullScreen) else {
      then()
      return
    }
    // The style of a full-screen window cannot change under it.
    fullScreenExit = NotificationCenter.default.addObserver(
      forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main
    ) { [weak self] _ in
      if let token = self?.fullScreenExit {
        NotificationCenter.default.removeObserver(token)
        self?.fullScreenExit = nil
      }
      then()
    }
    window.toggleFullScreen(nil)
  }

  private func foldIntoPanel() {
    if normal == nil {
      normal = Chrome(
        frame: window.frame,
        styleMask: window.styleMask,
        level: window.level,
        collectionBehavior: window.collectionBehavior,
        contentMinSize: window.contentMinSize
      )
    }
    window.orderOut(nil)
    window.contentMinSize = NSSize(width: 160, height: 60)
    window.styleMask = [.titled, .closable, .fullSizeContentView]
    setTitlebar(hidden: true)
    window.isMovable = pinned
    window.level = .floating
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    place()
    NSApp.setActivationPolicy(.accessory)
  }

  private func unfold() {
    setVisible(false)
    NSApp.setActivationPolicy(.regular)
    guard let chrome = normal else { return }
    normal = nil
    window.orderOut(nil)
    window.styleMask = chrome.styleMask
    setTitlebar(hidden: false)
    window.isMovable = true
    window.level = chrome.level
    window.collectionBehavior = chrome.collectionBehavior
    window.contentMinSize = chrome.contentMinSize
    window.setFrame(chrome.frame, display: true)
  }

  private func setTitlebar(hidden: Bool) {
    window.titlebarAppearsTransparent = hidden
    window.titleVisibility = hidden ? .hidden : .visible
    for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      window.standardWindowButton(button)?.isHidden = hidden
    }
  }

  private func place() {
    var icon: NSRect?
    var screen = window.screen ?? NSScreen.main
    if let button = iconButton(), let host = button.window {
      icon = host.convertToScreen(button.convert(button.bounds, to: nil))
      screen = host.screen ?? screen
    }
    guard let area = screen?.visibleFrame else { return }
    var frame = AresPanelPlacement.frame(size: size, icon: icon, area: area)
    if visible, pinned {
      // Kept open, it may have been dragged: grow from where it is.
      frame.origin = NSPoint(
        x: window.frame.minX, y: max(area.minY, window.frame.maxY - frame.height))
    }
    window.setFrame(frame, display: true)
  }

  // MARK: Visibility

  func show() {
    guard mode == .panel, fullScreenExit == nil else { return }
    if !visible { place() }
    setVisible(true)
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    if let view = window.contentViewController?.view {
      window.makeFirstResponder(view)
    }
  }

  func hide() {
    guard mode == .panel, visible else { return }
    window.orderOut(nil)
    setVisible(false)
    // Give the keyboard back to the app the user came from.
    if NSApp.isActive { NSApp.hide(nil) }
  }

  func toggle() {
    guard mode == .panel else { return }
    if visible {
      hide()
    } else if ProcessInfo.processInfo.systemUptime - lostFocusAt >= 0.3 {
      show()
    }
  }

  private func setVisible(_ value: Bool) {
    guard visible != value else { return }
    visible = value
    // After the click that caused it has finished its own highlight.
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      self.iconButton()?.highlight(self.visible)
    }
    send("onPanelVisible", value)
  }

  private func appLostFocus() {
    guard mode == .panel, visible, !pinned else { return }
    lostFocusAt = ProcessInfo.processInfo.systemUptime
    window.orderOut(nil)
    setVisible(false)
  }

  /// Something other than the icon brought Ares forward (a notification):
  /// with no window of its own open, that means the box.
  private func appGotFocus() {
    guard mode == .panel, !visible else { return }
    show()
  }

  private func windowClosing() {
    switch mode {
    case .off:
      return
    case .panel:
      setVisible(false)
    case .window:
      // Not from inside the close itself.
      DispatchQueue.main.async { [weak self] in
        guard let self = self, self.mode == .window else { return }
        self.mode = .panel
        self.foldIntoPanel()
        NSApp.hide(nil)
        self.send("onPanelCollapse", nil)
      }
    }
  }
}

/// Where the box goes, kept free of windows.
enum AresPanelPlacement {
  static let gap: CGFloat = 8

  static func requested(width: Double?, height: Double?) -> NSSize {
    func bounded(_ value: Double?, _ fallback: Double, _ range: ClosedRange<Double>) -> CGFloat {
      guard let value = value, value.isFinite else { return CGFloat(fallback) }
      return CGFloat(min(max(value, range.lowerBound), range.upperBound))
    }
    return NSSize(
      width: bounded(width, 480, 240...1200),
      height: bounded(height, 168, 80...1600)
    )
  }

  /// Under the item and centred on it, inside the visible area; the top right
  /// corner when the item has no place on screen.
  static func frame(size: NSSize, icon: NSRect?, area: NSRect) -> NSRect {
    let width = min(size.width, area.width - 2 * gap)
    let height = min(size.height, area.height - 2 * gap)
    let middle = icon?.midX ?? area.maxX
    let x = min(max(middle - width / 2, area.minX + gap), area.maxX - gap - width)
    return NSRect(x: x, y: area.maxY - gap - height, width: width, height: height)
  }
}

/// Captures the frontmost window that does not belong to Ares (any Ares
/// process: main, pop-out, companion, quick entry), or the main display
/// without Ares' windows when there is none.
@available(macOS 14.0, *)
enum AresWindowCapture {
  enum Failure: Error { case noContent, encode }

  @MainActor
  static func frontmostImage() async throws -> CGImage {
    let content = try await SCShareableContent.excludingDesktopWindows(
      true, onScreenWindowsOnly: true)
    let ownBundle = Bundle.main.bundleIdentifier
    func isAres(_ pid: pid_t) -> Bool {
      pid == getpid() ||
        (ownBundle != nil &&
          NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == ownBundle)
    }
    // CGWindowList is front-to-back; ScreenCaptureKit's list is unordered.
    let ordered = (CGWindowListCopyWindowInfo(
      [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]]) ?? []
    for entry in ordered {
      guard (entry[kCGWindowLayer as String] as? Int) == 0,
            let pid = entry[kCGWindowOwnerPID as String] as? pid_t, !isAres(pid),
            let number = entry[kCGWindowNumber as String] as? UInt32,
            let window = content.windows.first(where: { $0.windowID == number }),
            window.frame.width >= 40, window.frame.height >= 40
      else { continue }
      let filter = SCContentFilter(desktopIndependentWindow: window)
      return try await capture(filter, size: window.frame.size)
    }
    guard let display = content.displays.first(where: {
      $0.displayID == CGMainDisplayID()
    }) ?? content.displays.first else { throw Failure.noContent }
    let ares = content.applications.filter { isAres($0.processID) }
    let filter = SCContentFilter(
      display: display, excludingApplications: ares, exceptingWindows: [])
    return try await capture(filter, size: display.frame.size)
  }

  @MainActor
  private static func capture(_ filter: SCContentFilter, size: CGSize) async throws -> CGImage {
    let config = SCStreamConfiguration()
    let scale = CGFloat(filter.pointPixelScale)
    config.width = max(1, Int(size.width * scale))
    config.height = max(1, Int(size.height * scale))
    config.showsCursor = false
    return try await SCScreenshotManager.captureImage(
      contentFilter: filter, configuration: config)
  }

  static func writePNG(_ image: CGImage, directory: String) throws -> String {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
      throw Failure.encode
    }
    let name = "screenshot-\(Int(Date().timeIntervalSince1970 * 1000)).png"
    let url = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(name)
    try data.write(to: url, options: .withoutOverwriting)
    return url.path
  }
}

/// shortcuts_store key names to Carbon virtual key codes.
enum AresHotkeyKeys {
  static func keyCode(for name: String) -> Int? {
    if name.count == 4, name.hasPrefix("key"), let letter = name.last,
       let code = letters[letter] {
      return code
    }
    if name.count == 6, name.hasPrefix("digit"), let digit = name.last,
       let code = digits[digit] {
      return code
    }
    return named[name]
  }

  private static let letters: [Character: Int] = [
    "A": kVK_ANSI_A, "B": kVK_ANSI_B, "C": kVK_ANSI_C, "D": kVK_ANSI_D,
    "E": kVK_ANSI_E, "F": kVK_ANSI_F, "G": kVK_ANSI_G, "H": kVK_ANSI_H,
    "I": kVK_ANSI_I, "J": kVK_ANSI_J, "K": kVK_ANSI_K, "L": kVK_ANSI_L,
    "M": kVK_ANSI_M, "N": kVK_ANSI_N, "O": kVK_ANSI_O, "P": kVK_ANSI_P,
    "Q": kVK_ANSI_Q, "R": kVK_ANSI_R, "S": kVK_ANSI_S, "T": kVK_ANSI_T,
    "U": kVK_ANSI_U, "V": kVK_ANSI_V, "W": kVK_ANSI_W, "X": kVK_ANSI_X,
    "Y": kVK_ANSI_Y, "Z": kVK_ANSI_Z,
  ]

  private static let digits: [Character: Int] = [
    "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3,
    "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7,
    "8": kVK_ANSI_8, "9": kVK_ANSI_9,
  ]

  private static let named: [String: Int] = [
    "space": kVK_Space, "enter": kVK_Return, "escape": kVK_Escape,
    "tab": kVK_Tab, "comma": kVK_ANSI_Comma, "period": kVK_ANSI_Period,
    "slash": kVK_ANSI_Slash, "semicolon": kVK_ANSI_Semicolon,
    "quoteSingle": kVK_ANSI_Quote, "backslash": kVK_ANSI_Backslash,
    "minus": kVK_ANSI_Minus, "equal": kVK_ANSI_Equal,
    "bracketLeft": kVK_ANSI_LeftBracket, "bracketRight": kVK_ANSI_RightBracket,
    "backquote": kVK_ANSI_Grave, "arrowLeft": kVK_LeftArrow,
    "arrowRight": kVK_RightArrow, "arrowUp": kVK_UpArrow,
    "arrowDown": kVK_DownArrow, "home": kVK_Home, "end": kVK_End,
    "pageUp": kVK_PageUp, "pageDown": kVK_PageDown,
    "delete": kVK_ForwardDelete,
  ]
}

/// Label rules shared with the Windows and Linux runners.
enum AresDesktopText {
  static func isItemId(_ id: String) -> Bool {
    guard (1...32).contains(id.count) else { return false }
    return id.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || $0 == "-" }
  }

  /// Drops control characters and bounds the length.
  static func clean(_ text: String, limit: Int) -> String {
    let scalars = text.unicodeScalars.filter { scalar in
      !(scalar.value < 0x20 || (0x7F..<0xA0).contains(scalar.value))
    }
    return String(String.UnicodeScalarView(scalars).prefix(limit))
  }
}
