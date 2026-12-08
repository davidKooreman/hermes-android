import Foundation

// MARK: - Model

/// Phone-use capability categories, identical to Kotlin `PhoneCategory.key` and
/// Dart `PhoneCategories`.
enum PhoneCategory: String, CaseIterable, Hashable {
  case screenRead = "screen_read"
  case screenControl = "screen_control"
  case apps = "apps"
  case calendar = "calendar"
  case contacts = "contacts"
  case messaging = "messaging"
  case alarms = "alarms"
  case location = "location"
  case notifications = "notifications"
  case clipboard = "clipboard"

  /// Categories iOS can implement within App Store / sandbox rules, in display order.
  static let iosSupportedOrder: [PhoneCategory] = [
    .apps,
    .calendar,
    .contacts,
    .messaging,
    .location,
    .clipboard,
  ]

  static let iosSupported: Set<PhoneCategory> = Set(iosSupportedOrder)

  var isSupportedOnIOS: Bool {
    Self.iosSupported.contains(self)
  }

  static func fromKey(_ key: String?) -> PhoneCategory? {
    guard let key else { return nil }
    return PhoneCategory(rawValue: key)
  }
}

/// Every phone-use tool wire name (`phone_<wire>`), identical to Kotlin `PhoneTool`.
enum PhoneTool: String, CaseIterable, Hashable {
  case status = "status"
  case screenRead = "screen_read"
  case screenshot = "screenshot"
  case tap = "tap"
  case type = "type"
  case swipe = "swipe"
  case scroll = "scroll"
  case navigate = "navigate"
  case openApp = "open_app"
  case openUrl = "open_url"
  case calendarRead = "calendar_read"
  case calendarCreate = "calendar_create"
  case contactsSearch = "contacts_search"
  case smsDraft = "sms_draft"
  case callDraft = "call_draft"
  case alarm = "alarm"
  case location = "location"
  case notificationsRead = "notifications_read"
  case clipboardRead = "clipboard_read"
  case clipboardWrite = "clipboard_write"

  var wire: String { rawValue }
  var toolName: String { "phone_\(rawValue)" }

  var category: PhoneCategory? {
    switch self {
    case .status:
      return nil
    case .screenRead, .screenshot:
      return .screenRead
    case .tap, .type, .swipe, .scroll, .navigate:
      return .screenControl
    case .openApp, .openUrl:
      return .apps
    case .calendarRead, .calendarCreate:
      return .calendar
    case .contactsSearch:
      return .contacts
    case .smsDraft, .callDraft:
      return .messaging
    case .alarm:
      return .alarms
    case .location:
      return .location
    case .notificationsRead:
      return .notifications
    case .clipboardRead, .clipboardWrite:
      return .clipboard
    }
  }

  var stateChanging: Bool {
    switch self {
    case .tap, .type, .swipe, .scroll, .navigate,
         .openApp, .openUrl, .calendarCreate,
         .smsDraft, .callDraft, .alarm, .clipboardWrite:
      return true
    case .status, .screenRead, .screenshot, .calendarRead,
         .contactsSearch, .location, .notificationsRead, .clipboardRead:
      return false
    }
  }

  var isSupportedOnIOS: Bool {
    guard let category else { return true }
    return category.isSupportedOnIOS
  }

  static func fromWire(_ raw: String?) -> PhoneTool? {
    guard let raw, !raw.isEmpty else { return nil }
    if let direct = PhoneTool(rawValue: raw) {
      return direct
    }
    if raw.hasPrefix("phone_") {
      return PhoneTool(rawValue: String(raw.dropFirst("phone_".count)))
    }
    return nil
  }
}

/// User-controlled phone-use settings. Defaults are fail-closed: everything off.
struct PhoneUseSettings: Equatable {
  let masterEnabled: Bool
  let enabled: Set<PhoneCategory>
  let allowWithoutAsking: Set<PhoneCategory>

  init(
    masterEnabled: Bool = false,
    enabled: Set<PhoneCategory> = [],
    allowWithoutAsking: Set<PhoneCategory> = []
  ) {
    self.masterEnabled = masterEnabled
    self.enabled = enabled
    self.allowWithoutAsking = allowWithoutAsking
  }

  func categoryEnabled(_ category: PhoneCategory) -> Bool {
    masterEnabled && enabled.contains(category)
  }

  func requiresApproval(_ tool: PhoneTool) -> Bool {
    if !tool.stateChanging { return false }
    guard let category = tool.category else { return true }
    return !allowWithoutAsking.contains(category)
  }

  /// Same map shape as Kotlin `PhoneUseSettings.toJson` and Dart `PhoneUseSettings.toMap`.
  func toMap() -> [String: Any] {
    var categories: [String: Bool] = [:]
    var allow: [String: Bool] = [:]
    for c in PhoneCategory.allCases {
      categories[c.rawValue] = enabled.contains(c)
      allow[c.rawValue] = allowWithoutAsking.contains(c)
    }
    return [
      "version": 1,
      "master_enabled": masterEnabled,
      "categories": categories,
      "allow_without_asking": allow,
    ]
  }

  func toJsonString() -> String? {
    guard JSONSerialization.isValidJSONObject(toMap()),
          let data = try? JSONSerialization.data(withJSONObject: toMap(), options: [.sortedKeys]),
          let text = String(data: data, encoding: .utf8)
    else { return nil }
    return text
  }

  /// Only literal boolean `true` enables anything (mirrors Kotlin and Dart).
  static func fromMap(_ raw: Any?) -> PhoneUseSettings {
    guard let map = raw as? [String: Any] else { return PhoneUseSettings() }
    return PhoneUseSettings(
      masterEnabled: PhoneValidation.isLiteralTrue(map["master_enabled"]),
      enabled: parseFlags(map["categories"]),
      allowWithoutAsking: parseFlags(map["allow_without_asking"])
    )
  }

  static func fromJson(_ raw: String?) -> PhoneUseSettings {
    guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          let data = raw.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data, options: [])
    else { return PhoneUseSettings() }
    return fromMap(obj)
  }

  private static func parseFlags(_ raw: Any?) -> Set<PhoneCategory> {
    guard let dict = raw as? [String: Any] else { return [] }
    var out = Set<PhoneCategory>()
    for c in PhoneCategory.allCases {
      if PhoneValidation.isLiteralTrue(dict[c.rawValue]) {
        out.insert(c)
      }
    }
    return out
  }
}

// MARK: - Policy

struct PolicyDecision: Equatable {
  let allowed: Bool
  let code: String
  let message: String

  static let allow = PolicyDecision(allowed: true, code: "ok", message: "")

  static func refuse(_ code: String, _ message: String) -> PolicyDecision {
    PolicyDecision(allowed: false, code: code, message: message)
  }
}

/// Authoritative iOS phone-use policy. Runs inside the native plugin on every
/// execute call regardless of what Dart or the remote model sent.
enum PhonePolicy {
  static func decide(tool: PhoneTool, settings: PhoneUseSettings) -> PolicyDecision {
    guard let category = tool.category else {
      return .allow // status only
    }
    if !settings.masterEnabled {
      return .refuse(
        "phone_use_disabled",
        "Phone use is turned off. The user can enable it in Ares → Settings → Phone use."
      )
    }
    if !tool.isSupportedOnIOS {
      return .refuse("phone_unavailable", "Not available on iPhone.")
    }
    if !settings.enabled.contains(category) {
      return .refuse(
        "category_disabled",
        "The '\(category.rawValue)' phone-use category is turned off in Ares → Settings → Phone use."
      )
    }
    return .allow
  }
}

// MARK: - Validation & Pure Helpers

enum TimeArgResult: Equatable {
  case absent
  case value(Int64)
  case invalid(String)
}

enum IntArgResult: Equatable {
  case value(Int)
  case invalid(String)
}

enum PhoneValidation {
  /// Disallowed schemes for `open_app` (web URLs belong to `open_url`; dangerous
  /// or Ares's own scheme `hermes` are always blocked).
  private static let blockedAppSchemes: Set<String> = [
    "http", "https", "file", "javascript", "data", "about", "blob", "hermes",
  ]

  /// Returns `true` only when `value` is a genuine boolean `true` — rejects
  /// strings (`"true"`), integers (`1`), etc., including bridged `NSNumber`s.
  static func isLiteralTrue(_ value: Any?) -> Bool {
    guard let value else { return false }
    if let number = value as? NSNumber {
      return CFGetTypeID(number) == CFBooleanGetTypeID() && number.boolValue
    }
    if let boolValue = value as? Bool {
      return boolValue
    }
    return false
  }

  static func isBooleanObject(_ value: Any?) -> Bool {
    guard let value else { return false }
    if let number = value as? NSNumber {
      return CFGetTypeID(number) == CFBooleanGetTypeID()
    }
    return value is Bool
  }

  /// Plain `http://` or `https://` URLs only. Rejects `javascript:`, `file:`,
  /// `tel:`, control characters, whitespace, and missing hosts.
  static func validateHttpUrl(_ raw: String) -> (url: URL, normalized: String, host: String)? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 4096 else { return nil }
    if containsWhitespaceOrControl(trimmed) { return nil }

    guard let colonIdx = trimmed.firstIndex(of: ":") else { return nil }
    let scheme = String(trimmed[..<colonIdx]).lowercased()
    guard scheme == "http" || scheme == "https" else { return nil }
    let afterScheme = trimmed[colonIdx...]
    guard afterScheme.hasPrefix("://"), afterScheme.count > 3 else { return nil }

    guard let url = URL(string: trimmed),
          let urlScheme = url.scheme?.lowercased(),
          urlScheme == "http" || urlScheme == "https",
          let host = url.host,
          !host.isEmpty
    else { return nil }

    return (url, trimmed, String(host.prefix(100)))
  }

  /// Bare URL scheme only (e.g. `"maps:"`, `"music:"`, `"shortcuts://"`).
  /// Rejects plain app names, bundle IDs, web URLs, Ares's own scheme, and
  /// URLs with paths/queries/numbers.
  static func validateAppScheme(_ raw: String) -> (url: URL, scheme: String, normalized: String)? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 200 else { return nil }
    if containsWhitespaceOrControl(trimmed) { return nil }

    // RFC 3986 scheme followed strictly by `:` or `://` with nothing after.
    guard let colonIdx = trimmed.firstIndex(of: ":") else { return nil }
    let schemePart = String(trimmed[..<colonIdx])
    let suffix = String(trimmed[trimmed.index(after: colonIdx)...])
    guard suffix.isEmpty || suffix == "//" else { return nil }
    guard isValidSchemeName(schemePart) else { return nil }

    let lowerScheme = schemePart.lowercased()
    guard !blockedAppSchemes.contains(lowerScheme) else { return nil }

    let normalized = lowerScheme + ":" + suffix
    guard let url = URL(string: normalized) else { return nil }
    return (url, lowerScheme, normalized)
  }

  /// Digits plus standard formatting only: no USSD (`*`, `#`), letters, or control chars.
  static func isValidPhoneNumber(_ number: String?) -> Bool {
    guard let number, !number.isEmpty, number.count <= 40 else { return false }
    var hasDigit = false
    for scalar in number.unicodeScalars {
      let v = scalar.value
      if v >= 48 && v <= 57 { // 0-9
        hasDigit = true
      } else if v == 43 || v == 40 || v == 41 || v == 32 || v == 46 || v == 45 {
        // + ( ) space . -
        continue
      } else {
        return false
      }
    }
    return hasDigit
  }

  static func parseRecipients(_ raw: String) -> [String]? {
    let parts = raw
      .split { $0 == "," || $0 == ";" }
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    if parts.contains(where: { !isValidPhoneNumber($0) }) {
      return nil
    }
    return parts
  }

  static func telUrl(forNumber number: String) -> URL? {
    let trimmed = number.trimmingCharacters(in: .whitespacesAndNewlines)
    guard isValidPhoneNumber(trimmed) else { return nil }
    // Strip spaces so URL(string:) succeeds cleanly while preserving digits, +, -, ., (, ).
    let compact = trimmed.replacingOccurrences(of: " ", with: "")
    return URL(string: "tel:\(compact)")
  }

  /// `<key>_ms` (epoch ms) or `<key>_local` (`yyyy-MM-ddTHH:mm` in local time zone).
  static func parseTimeArg(
    _ args: [String: Any],
    key: String,
    timeZone: TimeZone = .current
  ) -> TimeArgResult {
    let msKey = "\(key)_ms"
    if let rawMs = args[msKey], !(rawMs is NSNull) {
      guard let ms = exactInt64(rawMs) else {
        return .invalid("'\(msKey)' must be epoch milliseconds.")
      }
      return .value(ms)
    }

    let localKey = "\(key)_local"
    let local = (args[localKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if local.isEmpty {
      return .absent
    }

    guard let parsed = parseLocalMinute(local, timeZone: timeZone) else {
      return .invalid("'\(key)' must be a valid date/time like 2026-12-07T09:30.")
    }
    return .value(parsed)
  }

  static func parseIntArg(
    _ args: [String: Any],
    key: String,
    min: Int,
    max: Int
  ) -> IntArgResult {
    guard let raw = args[key], !(raw is NSNull) else {
      return .invalid("'\(key)' is required.")
    }
    if isBooleanObject(raw) {
      return .invalid("'\(key)' must be a number.")
    }
    let dbl: Double?
    if let n = raw as? NSNumber {
      dbl = n.doubleValue
    } else if let s = raw as? String {
      dbl = Double(s.trimmingCharacters(in: .whitespacesAndNewlines))
    } else {
      dbl = nil
    }
    guard let value = dbl, value.isFinite,
          value.truncatingRemainder(dividingBy: 1.0) == 0.0,
          value >= Double(min), value <= Double(max)
    else {
      return .invalid("'\(key)' must be an integer in \(min)...\(max).")
    }
    return .value(Int(value))
  }

  static func optionalIntArg(
    _ args: [String: Any],
    key: String,
    defaultValue: Int,
    min: Int,
    max: Int
  ) -> Int {
    guard let raw = args[key], !(raw is NSNull), !isBooleanObject(raw) else {
      return defaultValue
    }
    let intVal: Int?
    if let n = raw as? NSNumber {
      intVal = n.intValue
    } else if let s = raw as? String {
      intVal = Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
    } else {
      intVal = nil
    }
    guard let v = intVal else { return defaultValue }
    return Swift.min(Swift.max(v, min), max)
  }

  static func optionalInt64Arg(_ args: [String: Any], key: String) -> Int64? {
    guard let raw = args[key], !(raw is NSNull) else { return nil }
    return exactInt64(raw)
  }

  /// Rounds a coordinate to 2 decimal places (~1.1 km at the equator), matching
  /// Android's `Math.round(v * 100.0) / 100.0`.
  static func roundCoarseCoordinate(_ value: Double) -> Double {
    (value * 100.0).rounded() / 100.0
  }

  /// Formats a location result matching Android `AndroidPhoneDevice.lastLocation()`.
  static func formatLocation(
    latitude: Double,
    longitude: Double,
    accuracyM: Double,
    timeMs: Int64,
    nowMs: Int64,
    fine: Bool,
    provider: String = "corelocation"
  ) -> [String: Any] {
    let safeAccuracy = accuracyM.isFinite && accuracyM >= 0 ? accuracyM : 0.0
    return [
      "latitude": fine ? latitude : roundCoarseCoordinate(latitude),
      "longitude": fine ? longitude : roundCoarseCoordinate(longitude),
      "accuracy_m": fine ? safeAccuracy : Swift.max(safeAccuracy, 1000.0),
      "time_ms": timeMs,
      "age_s": Swift.max(Int64(0), (nowMs - timeMs) / 1000),
      "provider": provider,
      "precision": fine ? "fine" : "coarse",
    ]
  }

  // MARK: Private helpers

  private static func containsWhitespaceOrControl(_ s: String) -> Bool {
    for scalar in s.unicodeScalars {
      if scalar.value < 0x20 || CharacterSet.whitespacesAndNewlines.contains(scalar) {
        return true
      }
    }
    return false
  }

  private static func isValidSchemeName(_ s: String) -> Bool {
    guard let first = s.unicodeScalars.first else { return false }
    let isAsciiAlpha = (first.value >= 65 && first.value <= 90) || (first.value >= 97 && first.value <= 122)
    guard isAsciiAlpha else { return false }
    for scalar in s.unicodeScalars.dropFirst() {
      let v = scalar.value
      let ok = (v >= 65 && v <= 90)
        || (v >= 97 && v <= 122)
        || (v >= 48 && v <= 57)
        || v == 43 || v == 45 || v == 46 // + - .
      if !ok { return false }
    }
    return true
  }

  private static func exactInt64(_ raw: Any) -> Int64? {
    if isBooleanObject(raw) { return nil }
    if let i = raw as? Int64 { return i }
    if let i = raw as? Int { return Int64(i) }
    if let n = raw as? NSNumber {
      let d = n.doubleValue
      guard d.isFinite, d.truncatingRemainder(dividingBy: 1.0) == 0.0 else { return nil }
      return n.int64Value
    }
    if let s = raw as? String {
      return Int64(s.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    return nil
  }

  private static func parseLocalMinute(_ text: String, timeZone: TimeZone) -> Int64? {
    // Expect prefix YYYY-MM-DDTHH:MM (same regex as Kotlin PhoneUseEngine.timeArg).
    let chars = Array(text)
    guard chars.count >= 16,
          chars[4] == "-", chars[7] == "-", chars[10] == "T", chars[13] == ":"
    else { return nil }

    guard let year = Int(String(chars[0...3])),
          let month = Int(String(chars[5...6])),
          let day = Int(String(chars[8...9])),
          let hour = Int(String(chars[11...12])),
          let minute = Int(String(chars[14...15]))
    else { return nil }

    guard (1...12).contains(month),
          (1...31).contains(day),
          (0...23).contains(hour),
          (0...59).contains(minute)
    else { return nil }

    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = timeZone

    var comps = DateComponents()
    comps.calendar = cal
    comps.timeZone = timeZone
    comps.year = year
    comps.month = month
    comps.day = day
    comps.hour = hour
    comps.minute = minute
    comps.second = 0

    guard let date = cal.date(from: comps) else { return nil }
    // Verify non-lenient round-trip (rejects e.g. Feb 30).
    let check = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    guard check.year == year, check.month == month, check.day == day,
          check.hour == hour, check.minute == minute
    else { return nil }

    return Int64((date.timeIntervalSince1970 * 1000.0).rounded())
  }
}

// MARK: - Persistence (Settings + Audit)

/// UserDefaults-backed settings store using the same JSON shape as Android
/// `PhoneUseSettingsStore`. Thread-safe; malformed data fails closed.
final class PhoneUseSettingsStore {
  static let defaultKey = "com.hermesagent.ares.phone_use.settings.v1"

  private let defaults: UserDefaults
  private let key: String
  private let lock = NSLock()

  init(defaults: UserDefaults = .standard, key: String = defaultKey) {
    self.defaults = defaults
    self.key = key
  }

  func load() -> PhoneUseSettings {
    lock.lock()
    defer { lock.unlock() }
    return PhoneUseSettings.fromJson(defaults.string(forKey: key))
  }

  func save(_ settings: PhoneUseSettings) {
    lock.lock()
    defer { lock.unlock() }
    if let json = settings.toJsonString() {
      defaults.set(json, forKey: key)
    }
  }
}

/// Persisted, bounded JSON-lines audit log mirroring Kotlin `PhoneAuditLog`.
/// Entries never contain typed text, SMS bodies, clipboard contents, or contact
/// search queries — only counts, lengths, schemes, and result codes.
final class PhoneAuditLog {
  static let fileName = "audit.jsonl"

  private let fileURL: URL
  private let maxEntries: Int
  private let queue = DispatchQueue(label: "com.hermesagent.ares.phone_use.audit")

  init(fileURL: URL? = nil, maxEntries: Int = 500) {
    self.maxEntries = max(1, maxEntries)
    if let fileURL {
      self.fileURL = fileURL
    } else {
      let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? FileManager.default.temporaryDirectory
      self.fileURL = base
        .appendingPathComponent("phone_use", isDirectory: true)
        .appendingPathComponent(Self.fileName)
    }
  }

  func append(_ entry: [String: Any]) {
    guard JSONSerialization.isValidJSONObject(entry),
          let data = try? JSONSerialization.data(withJSONObject: entry, options: []),
          let rawLine = String(data: data, encoding: .utf8)
    else { return }
    let line = rawLine.replacingOccurrences(of: "\n", with: " ")

    queue.sync {
      let fm = FileManager.default
      let dir = fileURL.deletingLastPathComponent()
      try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

      var lines = readLinesLocked()
      lines.append(line)
      if lines.count > maxEntries * 2 {
        lines = Array(lines.suffix(maxEntries))
        writeLinesAtomicallyLocked(lines)
      } else {
        appendLineLocked(line + "\n")
      }
    }
  }

  /// Returns up to `limit` newest entries in chronological order (oldest first).
  func tail(limit: Int) -> [[String: Any]] {
    guard limit > 0 else { return [] }
    return queue.sync {
      let slice = readLinesLocked().suffix(limit)
      return slice.compactMap { line in
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]
        else { return nil }
        return obj
      }
    }
  }

  /// Returns up to `limit` (clamped 1..500) entries newest-first, matching
  /// Kotlin `PhoneUseHostApi.readAudit`.
  func readNewestFirst(limit: Int) -> [[String: Any]] {
    let clamped = min(max(limit, 1), 500)
    return tail(limit: clamped).reversed()
  }

  func clear() {
    queue.sync {
      try? FileManager.default.removeItem(at: fileURL)
    }
  }

  private func readLinesLocked() -> [String] {
    guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else {
      return []
    }
    return content
      .split(whereSeparator: \.isNewline)
      .map(String.init)
      .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
  }

  private func appendLineLocked(_ lineWithNewline: String) {
    guard let data = lineWithNewline.data(using: .utf8) else { return }
    let fm = FileManager.default
    if !fm.fileExists(atPath: fileURL.path) {
      try? data.write(to: fileURL, options: .atomic)
      return
    }
    if let handle = try? FileHandle(forWritingTo: fileURL) {
      defer { try? handle.close() }
      _ = try? handle.seekToEnd()
      try? handle.write(contentsOf: data)
    } else {
      try? data.write(to: fileURL, options: .atomic)
    }
  }

  private func writeLinesAtomicallyLocked(_ lines: [String]) {
    let text = lines.joined(separator: "\n") + "\n"
    guard let data = text.data(using: .utf8) else { return }
    try? data.write(to: fileURL, options: .atomic)
  }
}

// MARK: - Device Seam

struct PhonePermissions: Equatable {
  let calendar: Bool
  let contacts: Bool
  let location: Bool
  let locationFine: Bool

  func toMap() -> [String: Bool] {
    [
      "calendar": calendar,
      "contacts": contacts,
      "location": location,
      "locationFine": locationFine,
    ]
  }
}

struct PhoneDeviceResult {
  let ok: Bool
  let error: String?
  let message: String?
  let data: [String: Any]

  static func ok(_ data: [String: Any] = [:]) -> PhoneDeviceResult {
    PhoneDeviceResult(ok: true, error: nil, message: nil, data: data)
  }

  static func fail(_ error: String, _ message: String) -> PhoneDeviceResult {
    PhoneDeviceResult(ok: false, error: error, message: message, data: [:])
  }
}

protocol PhoneDeviceProtocol: AnyObject {
  var bundleIdentifier: String { get }
  var osVersionString: String { get }

  func permissions() -> PhonePermissions
  func requestPermission(group: String, completion: @escaping (Bool) -> Void)
  func openAppSettings(completion: @escaping (Bool) -> Void)

  func openUrl(_ url: URL, completion: @escaping (PhoneDeviceResult) -> Void)
  func openAppScheme(_ url: URL, scheme: String, completion: @escaping (PhoneDeviceResult) -> Void)
  func calendarEvents(fromMs: Int64, toMs: Int64, limit: Int, completion: @escaping (PhoneDeviceResult) -> Void)
  func calendarCreate(
    title: String,
    startMs: Int64,
    endMs: Int64,
    allDay: Bool,
    location: String?,
    description: String?,
    timeoutMs: Int,
    completion: @escaping (PhoneDeviceResult) -> Void
  )
  func contactsSearch(query: String, limit: Int, completion: @escaping (PhoneDeviceResult) -> Void)
  func smsDraft(recipients: [String], body: String, timeoutMs: Int, completion: @escaping (PhoneDeviceResult) -> Void)
  func callDraft(url: URL, completion: @escaping (PhoneDeviceResult) -> Void)
  func location(timeoutMs: Int, completion: @escaping (PhoneDeviceResult) -> Void)
  func clipboardRead(completion: @escaping (PhoneDeviceResult) -> Void)
  func clipboardWrite(text: String, completion: @escaping (PhoneDeviceResult) -> Void)
}

// MARK: - Engine

/// Pure dispatch, policy enforcement, argument validation, and auditing for
/// `com.hermesagent.ares/phone_use` on iOS.
final class PhoneUseEngine {
  private let store: PhoneUseSettingsStore
  private let audit: PhoneAuditLog?
  private let device: PhoneDeviceProtocol
  private let clock: () -> Int64
  private let timeZone: () -> TimeZone

  init(
    store: PhoneUseSettingsStore,
    audit: PhoneAuditLog?,
    device: PhoneDeviceProtocol,
    clock: @escaping () -> Int64 = { Int64((Date().timeIntervalSince1970 * 1000.0).rounded()) },
    timeZone: @escaping () -> TimeZone = { TimeZone.current }
  ) {
    self.store = store
    self.audit = audit
    self.device = device
    self.clock = clock
    self.timeZone = timeZone
  }

  // MARK: Host API methods

  func getStatus() -> [String: Any] {
    [
      "supported": true,
      "sdkInt": 0,
      "screenshotSupported": false,
      "packageName": device.bundleIdentifier,
      "settings": store.load().toMap(),
      "accessibilityEnabled": false,
      "notificationAccessEnabled": false,
      "permissions": device.permissions().toMap(),
      "supported_categories": PhoneCategory.iosSupportedOrder.map(\.rawValue),
    ]
  }

  func saveSettings(_ rawSettings: Any?) -> [String: Any] {
    let before = store.load()
    let parsed = PhoneUseSettings.fromMap(rawSettings)
    store.save(parsed)
    audit?.append([
      "ts": clock(),
      "tool": "settings",
      "allowed": true,
      "result": "ok",
      "detail": [
        "master_enabled": parsed.masterEnabled,
        "was_master_enabled": before.masterEnabled,
        "categories": parsed.enabled.map(\.rawValue).sorted(),
        "allow_without_asking": parsed.allowWithoutAsking.map(\.rawValue).sorted(),
      ],
    ])
    return getStatus()
  }

  func readAudit(limit: Int) -> [[String: Any]] {
    audit?.readNewestFirst(limit: limit) ?? []
  }

  func clearAudit() -> Bool {
    audit?.clear()
    return true
  }

  func requestPermission(group: String, completion: @escaping (Bool) -> Void) {
    device.requestPermission(group: group, completion: completion)
  }

  func openAppSettings(completion: @escaping (Bool) -> Void) {
    device.openAppSettings(completion: completion)
  }

  // MARK: Tool execution

  func execute(
    method: String,
    args rawArgs: [String: Any]?,
    timeoutMs: Int = 20_000,
    completion: @escaping ([String: Any]) -> Void
  ) {
    let args = rawArgs ?? [:]
    let boundedTimeoutMs = min(max(timeoutMs, 500), 120_000)

    if method == "get_settings" {
      completion(settingsReport())
      return
    }

    guard let tool = PhoneTool.fromWire(method) else {
      let err = makeError("unknown_method", "Unknown phone-use method '\(method)'.")
      recordUnknown(method: method, result: err)
      completion(err)
      return
    }

    if tool == .status {
      completion(toolStatus())
      return
    }

    let settings = store.load()
    let decision = PhonePolicy.decide(tool: tool, settings: settings)
    if !decision.allowed {
      let err = makeError(decision.code, decision.message)
      record(tool: tool, result: err, targetPackage: nil, detail: [:])
      completion(err)
      return
    }

    func finish(_ result: [String: Any], target: String? = nil, detail: [String: Any] = [:]) {
      record(tool: tool, result: result, targetPackage: target, detail: detail)
      completion(result)
    }

    func finishDevice(
      _ deviceResult: PhoneDeviceResult,
      extra: [String: Any] = [:],
      target: String? = nil,
      detail: [String: Any] = [:]
    ) {
      if !deviceResult.ok {
        let err = makeError(
          deviceResult.error ?? "action_failed",
          deviceResult.message ?? "The action failed."
        )
        finish(err, target: target, detail: detail)
        return
      }
      var merged = deviceResult.data
      for (k, v) in extra {
        merged[k] = v
      }
      merged["ok"] = true
      finish(merged, target: target, detail: detail)
    }

    switch tool {
    case .status:
      completion(toolStatus())

    case .openUrl:
      let rawUrl = args["url"] as? String ?? ""
      guard let validated = PhoneValidation.validateHttpUrl(rawUrl) else {
        finish(makeError("invalid_argument", "Only http:// and https:// URLs can be opened."))
        return
      }
      let detail: [String: Any] = ["host": validated.host]
      device.openUrl(validated.url) { res in
        finishDevice(
          res,
          extra: ["url": validated.normalized],
          detail: detail
        )
      }

    case .openApp:
      let rawApp = (args["app"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !rawApp.isEmpty, rawApp.count <= 200 else {
        finish(makeError("invalid_argument", "'app' must be a URL scheme such as 'maps:' or 'music:'."))
        return
      }
      guard let validated = PhoneValidation.validateAppScheme(rawApp) else {
        finish(makeError(
          "invalid_argument",
          "On iPhone, 'app' must be a URL scheme such as 'maps:' or 'music:' (plain app names and web URLs are not accepted)."
        ))
        return
      }
      let detail: [String: Any] = ["scheme": validated.scheme]
      device.openAppScheme(validated.url, scheme: validated.scheme) { res in
        finishDevice(
          res,
          extra: ["scheme": validated.scheme, "url": validated.normalized],
          target: validated.scheme,
          detail: detail
        )
      }

    case .calendarRead:
      let now = clock()
      let days: Int
      if args["days_ahead"] != nil && !(args["days_ahead"] is NSNull) {
        switch PhoneValidation.parseIntArg(args, key: "days_ahead", min: 1, max: 366) {
        case .value(let v):
          days = v
        case .invalid(let msg):
          finish(makeError("invalid_argument", msg))
          return
        }
      } else {
        days = 7
      }
      let fromMs = PhoneValidation.optionalInt64Arg(args, key: "from_ms") ?? now
      let toMs = PhoneValidation.optionalInt64Arg(args, key: "to_ms") ?? (fromMs + Int64(days) * 86_400_000)
      let maxSpan: Int64 = 366 * 86_400_000
      if toMs < fromMs || (toMs - fromMs) > maxSpan {
        finish(makeError("invalid_argument", "Range must be 0-366 days."))
        return
      }
      let limit = PhoneValidation.optionalIntArg(args, key: "limit", defaultValue: 25, min: 1, max: 100)
      device.calendarEvents(fromMs: fromMs, toMs: toMs, limit: limit) { res in
        let count = (res.data["events"] as? [Any])?.count ?? 0
        finishDevice(res, detail: ["count": count])
      }

    case .calendarCreate:
      let title = (args["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !title.isEmpty, title.count <= 300 else {
        finish(makeError("invalid_argument", "'title' is required (max 300 chars)."))
        return
      }
      let tz = timeZone()
      let startMs: Int64
      switch PhoneValidation.parseTimeArg(args, key: "start", timeZone: tz) {
      case .value(let ms):
        startMs = ms
      case .absent:
        finish(makeError("invalid_argument", "'start' is required."))
        return
      case .invalid(let msg):
        finish(makeError("invalid_argument", msg))
        return
      }
      let endMs: Int64
      switch PhoneValidation.parseTimeArg(args, key: "end", timeZone: tz) {
      case .value(let ms):
        endMs = ms
      case .absent:
        endMs = startMs + 3_600_000
      case .invalid(let msg):
        finish(makeError("invalid_argument", msg))
        return
      }
      if endMs < startMs {
        finish(makeError("invalid_argument", "'end' must not be before 'start'."))
        return
      }
      let allDay = PhoneValidation.isLiteralTrue(args["all_day"])
      let locationStr = (args["location"] as? String).map { String($0.prefix(300)) }
      let descriptionStr = (args["description"] as? String).map { String($0.prefix(2000)) }
      let detail: [String: Any] = ["start_ms": startMs]
      device.calendarCreate(
        title: title,
        startMs: startMs,
        endMs: endMs,
        allDay: allDay,
        location: locationStr,
        description: descriptionStr,
        timeoutMs: boundedTimeoutMs
      ) { res in
        var extra: [String: Any] = ["needs_user_confirmation": true]
        if res.data["note"] == nil {
          extra["note"] = "Calendar sheet presented with the event pre-filled; the user chooses Add or Cancel."
        }
        finishDevice(res, extra: extra, detail: detail)
      }

    case .contactsSearch:
      let query = (args["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !query.isEmpty, query.count <= 100 else {
        finish(makeError("invalid_argument", "'query' is required (max 100 chars)."))
        return
      }
      let limit = PhoneValidation.optionalIntArg(args, key: "limit", defaultValue: 10, min: 1, max: 25)
      let detail: [String: Any] = ["query_length": query.count]
      device.contactsSearch(query: query, limit: limit) { res in
        finishDevice(res, detail: detail)
      }

    case .smsDraft:
      let rawTo = (args["to"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let body = args["body"] as? String ?? ""
      guard let recipients = PhoneValidation.parseRecipients(rawTo) else {
        finish(makeError("invalid_argument", "'to' must be phone numbers (digits, spaces, +, -, parentheses)."))
        return
      }
      guard body.count <= 2000 else {
        finish(makeError("invalid_argument", "'body' max 2000 chars."))
        return
      }
      let detail: [String: Any] = ["recipients": recipients.count, "body_length": body.count]
      device.smsDraft(recipients: recipients, body: body, timeoutMs: boundedTimeoutMs) { res in
        var extra: [String: Any] = [:]
        if res.data["sent"] == nil { extra["sent"] = false }
        if res.data["note"] == nil {
          extra["note"] = "Messages sheet opened with a draft; the user must press Send."
        }
        finishDevice(res, extra: extra, detail: detail)
      }

    case .callDraft:
      let number = (args["number"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard let url = PhoneValidation.telUrl(forNumber: number) else {
        finish(makeError("invalid_argument", "'number' must be a phone number."))
        return
      }
      device.callDraft(url: url) { res in
        finishDevice(
          res,
          extra: [
            "calling": false,
            "note": "Dialer confirmation opened with the number; the user must tap Call.",
          ]
        )
      }

    case .location:
      device.location(timeoutMs: boundedTimeoutMs) { res in
        let precision = res.data["precision"] as? String ?? ""
        finishDevice(res, detail: precision.isEmpty ? [:] : ["precision": precision])
      }

    case .clipboardRead:
      device.clipboardRead { res in
        let hasText = (res.data["text"] as? String) != nil
        finishDevice(res, detail: ["has_text": hasText])
      }

    case .clipboardWrite:
      let text = args["text"] as? String ?? ""
      guard !text.isEmpty, text.count <= 10_000 else {
        finish(makeError("invalid_argument", "'text' must be 1-10000 characters."))
        return
      }
      let detail: [String: Any] = ["text_length": text.count]
      device.clipboardWrite(text: text) { res in
        finishDevice(res, detail: detail)
      }

    case .alarm, .screenRead, .screenshot, .tap, .type, .swipe, .scroll, .navigate, .notificationsRead:
      finish(makeError("phone_unavailable", "Not available on iPhone."))
    }
  }

  // MARK: Helpers

  private func toolStatus() -> [String: Any] {
    let s = store.load()
    let enabled = PhoneCategory.iosSupportedOrder
      .filter { s.categoryEnabled($0) }
      .map(\.rawValue)
    return [
      "ok": true,
      "platform": "ios",
      "os_version": device.osVersionString,
      "master_enabled": s.masterEnabled,
      "enabled_categories": enabled,
      "supported_categories": PhoneCategory.iosSupportedOrder.map(\.rawValue),
      "permissions": device.permissions().toMap(),
      "accessibility_connected": false,
      "notification_listener_connected": false,
      "sdk_int": 0,
      "foreground_package": NSNull(),
    ]
  }

  private func settingsReport() -> [String: Any] {
    let s = store.load()
    var req: [String: Bool] = [:]
    for t in PhoneTool.allCases {
      req[t.toolName] = s.requiresApproval(t)
    }
    return [
      "ok": true,
      "settings": s.toMap(),
      "requires_approval": req,
    ]
  }

  private func makeError(_ code: String, _ message: String) -> [String: Any] {
    [
      "ok": false,
      "error": code,
      "message": message,
    ]
  }

  private func record(
    tool: PhoneTool,
    result: [String: Any],
    targetPackage: String?,
    detail: [String: Any]
  ) {
    guard let audit else { return }
    let allowed = PhoneValidation.isLiteralTrue(result["ok"])
    let resultCode = allowed ? "ok" : ((result["error"] as? String) ?? "error")
    audit.append([
      "ts": clock(),
      "tool": tool.toolName,
      "category": tool.category?.rawValue ?? NSNull(),
      "state_changing": tool.stateChanging,
      "allowed": allowed,
      "result": resultCode,
      "target_package": targetPackage ?? NSNull(),
      "detail": detail,
    ])
  }

  private func recordUnknown(method: String, result: [String: Any]) {
    guard let audit else { return }
    audit.append([
      "ts": clock(),
      "tool": String(method.prefix(64)),
      "category": NSNull(),
      "state_changing": false,
      "allowed": false,
      "result": (result["error"] as? String) ?? "unknown_method",
      "target_package": NSNull(),
      "detail": [:],
    ])
  }
}
