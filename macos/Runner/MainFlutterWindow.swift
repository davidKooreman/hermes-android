import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  /// Menu bar mode: the launch must not put the window on screen. The nib
  /// orders it in once, which also starts the engine, so it is taken out
  /// again in the same turn, before anything is drawn.
  var startsHidden = AresPanel.startsHidden {
    didSet { if !startsHidden { alphaValue = 1 } }
  }

  override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
    if startsHidden { alphaValue = 0 }
    super.order(place, relativeTo: otherWin)
    if startsHidden, place != .out { super.order(.out, relativeTo: 0) }
  }

  override func awakeFromNib() {
    let arguments = Array(CommandLine.arguments.dropFirst())
    let flutterViewController: FlutterViewController
    var minimumSize = NSSize(width: 480, height: 420)
    if !AresProcessRole.childMarkers.isDisjoint(with: arguments) {
      let project = FlutterDartProject()
      project.dartEntrypointArguments = arguments
      flutterViewController = FlutterViewController(project: project)
      let companion = arguments.contains("--ares-pet-companion-v1")
      let quickEntry = arguments.contains("--ares-quick-entry-v1")
      let agentBubbles = arguments.contains("--ares-agent-bubbles-v1")
      self.title = agentBubbles
        ? "Ares — Agent bubbles"
        : quickEntry ? "Ares — Quick entry" : companion ? "Ares — Companion" : "Ares — Chat"
      self.isRestorable = false
      if companion {
        self.level = .floating
        self.setContentSize(NSSize(width: 360, height: 520))
      }
      if agentBubbles {
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.styleMask = [.borderless]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.isMovableByWindowBackground = true
        minimumSize = NSSize(width: 76, height: 120)
        let size = NSSize(width: 86, height: 220)
        self.setContentSize(size)
        if let screen = NSScreen.main {
          let area = screen.visibleFrame
          self.setFrameOrigin(NSPoint(
            x: area.maxX - size.width - 16,
            y: area.midY - size.height / 2
          ))
        }
        let bubbleChannel = FlutterMethodChannel(
          name: "com.hermesagent.ares/bubble_window",
          binaryMessenger: flutterViewController.engine.binaryMessenger
        )
        bubbleChannel.setMethodCallHandler { [weak self] call, result in
          guard let self = self else { result(nil); return }
          if call.method == "setExpanded", let args = call.arguments as? [String: Any] {
            let expanded = args["expanded"] as? Bool ?? false
            let count = max(1, min(8, args["count"] as? Int ?? 1))
            let newSize = expanded
              ? NSSize(width: 420, height: 500)
              : NSSize(width: 86, height: CGFloat(count * 58 + 72))
            let oldFrame = self.frame
            let newOrigin = NSPoint(
              x: oldFrame.maxX - newSize.width,
              y: oldFrame.maxY - newSize.height
            )
            self.setFrame(NSRect(origin: newOrigin, size: newSize), display: true, animate: true)
            result(nil)
          } else {
            result(FlutterMethodNotImplemented)
          }
        }
      }
      if quickEntry {
        // A small always-on-top panel over the current Space, also over
        // full-screen apps, a fifth of the way down the active screen.
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        minimumSize = NSSize(width: 420, height: 180)
        let size = NSSize(width: 640, height: 220)
        self.setContentSize(size)
        if let screen = NSScreen.main {
          let area = screen.visibleFrame
          let frame = self.frameRect(forContentRect: NSRect(origin: .zero, size: size))
          self.setFrameOrigin(NSPoint(
            x: area.midX - frame.width / 2,
            y: area.maxY - area.height / 5 - frame.height
          ))
        }
      }
    } else {
      // Menu bar mode: no Dock icon, not even for the launch.
      if startsHidden { NSApp.setActivationPolicy(.accessory) }
      flutterViewController = FlutterViewController()
    }
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    self.contentMinSize = minimumSize

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
    if arguments.contains("--ares-quick-entry-v1") {
      NSApp.activate(ignoringOtherApps: true)
      self.makeKeyAndOrderFront(nil)
    }
  }
}
