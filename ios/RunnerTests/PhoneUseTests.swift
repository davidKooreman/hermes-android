import Foundation
import XCTest
@testable import Runner

final class PhoneUseTests: XCTestCase {
  private var tempDir: URL!
  private var suiteName: String!
  private var defaults: UserDefaults!
  private var store: PhoneUseSettingsStore!
  private var audit: PhoneAuditLog!
  private var fakeDevice: FakePhoneDevice!
  private var nowMs: Int64 = 1_765_000_000_000

  override func setUp() {
    super.setUp()
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("PhoneUseTests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

    suiteName = "com.hermesagent.ares.phone_use.tests.\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suiteName)!
    store = PhoneUseSettingsStore(defaults: defaults, key: "settings")
    audit = PhoneAuditLog(fileURL: tempDir.appendingPathComponent("audit.jsonl"), maxEntries: 500)
    fakeDevice = FakePhoneDevice()
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
    try? FileManager.default.removeItem(at: tempDir)
    super.tearDown()
  }

  private func makeEngine() -> PhoneUseEngine {
    PhoneUseEngine(
      store: store,
      audit: audit,
      device: fakeDevice,
      clock: { self.nowMs },
      timeZone: { TimeZone(secondsFromGMT: 0)! }
    )
  }

  private func runSync(
    _ engine: PhoneUseEngine,
    method: String,
    args: [String: Any]? = nil,
    timeoutMs: Int = 5_000
  ) -> [String: Any] {
    let exp = expectation(description: "execute \(method)")
    var output: [String: Any] = [:]
    engine.execute(method: method, args: args, timeoutMs: timeoutMs) { result in
      output = result
      exp.fulfill()
    }
    wait(for: [exp], timeout: 2.0)
    return output
  }

  private func enableAllSupported(_ engine: PhoneUseEngine) {
    let cats = Dictionary(uniqueKeysWithValues: PhoneCategory.iosSupportedOrder.map { ($0.rawValue, true) })
    _ = engine.saveSettings([
      "master_enabled": true,
      "categories": cats,
      "allow_without_asking": [:],
    ])
  }

  // MARK: - Settings & Strict Parsing

  func testSettingsFailClosedOnMalformedOrCoercedValues() {
    XCTAssertEqual(PhoneUseSettings.fromJson(nil), PhoneUseSettings())
    XCTAssertEqual(PhoneUseSettings.fromJson(""), PhoneUseSettings())
    XCTAssertEqual(PhoneUseSettings.fromJson("{not json"), PhoneUseSettings())

    // Strings ("true") and numbers (1) must NOT enable anything.
    let coerced = PhoneUseSettings.fromMap([
      "master_enabled": 1,
      "categories": [
        "apps": "true",
        "calendar": 1,
        "contacts": true,
      ],
      "allow_without_asking": [
        "apps": "yes",
        "contacts": 1,
      ],
    ])
    XCTAssertFalse(coerced.masterEnabled)
    XCTAssertEqual(coerced.enabled, [.contacts])
    XCTAssertTrue(coerced.allowWithoutAsking.isEmpty)
  }

  func testSettingsStoreRoundTrip() {
    XCTAssertEqual(store.load(), PhoneUseSettings())

    let expected = PhoneUseSettings(
      masterEnabled: true,
      enabled: [.apps, .calendar, .clipboard],
      allowWithoutAsking: [.clipboard]
    )
    store.save(expected)
    XCTAssertEqual(store.load(), expected)
  }

  // MARK: - Policy

  func testPolicyEnforcesMasterUnavailableAndCategoryOrder() {
    let off = PhoneUseSettings(masterEnabled: false, enabled: [.apps, .alarms])
    XCTAssertTrue(PhonePolicy.decide(tool: .status, settings: off).allowed)
    XCTAssertEqual(PhonePolicy.decide(tool: .openUrl, settings: off).code, "phone_use_disabled")
    XCTAssertEqual(PhonePolicy.decide(tool: .alarm, settings: off).code, "phone_use_disabled")

    let masterOnOnly = PhoneUseSettings(masterEnabled: true, enabled: [])
    XCTAssertEqual(PhonePolicy.decide(tool: .openUrl, settings: masterOnOnly).code, "category_disabled")
    let alarmDecision = PhonePolicy.decide(tool: .alarm, settings: masterOnOnly)
    XCTAssertFalse(alarmDecision.allowed)
    XCTAssertEqual(alarmDecision.code, "phone_unavailable")
    XCTAssertEqual(alarmDecision.message, "Not available on iPhone.")

    let enabledApps = PhoneUseSettings(masterEnabled: true, enabled: [.apps])
    XCTAssertTrue(PhonePolicy.decide(tool: .openUrl, settings: enabledApps).allowed)
    XCTAssertEqual(PhonePolicy.decide(tool: .calendarRead, settings: enabledApps).code, "category_disabled")
  }

  // MARK: - Validation

  func testValidateHttpUrl() {
    let ok = PhoneValidation.validateHttpUrl("  https://example.com/path?q=1  ")
    XCTAssertNotNil(ok)
    XCTAssertEqual(ok?.host, "example.com")
    XCTAssertEqual(ok?.normalized, "https://example.com/path?q=1")

    XCTAssertNotNil(PhoneValidation.validateHttpUrl("http://localhost:8080"))

    XCTAssertNil(PhoneValidation.validateHttpUrl("javascript:alert(1)"))
    XCTAssertNil(PhoneValidation.validateHttpUrl("file:///etc/passwd"))
    XCTAssertNil(PhoneValidation.validateHttpUrl("tel:123456"))
    XCTAssertNil(PhoneValidation.validateHttpUrl("maps://"))
    XCTAssertNil(PhoneValidation.validateHttpUrl("https://"))
    XCTAssertNil(PhoneValidation.validateHttpUrl("https://bad host.com"))
    XCTAssertNil(PhoneValidation.validateHttpUrl("https://example.com/\nfoo"))
  }

  func testValidateAppScheme() {
    XCTAssertEqual(PhoneValidation.validateAppScheme("maps:")?.scheme, "maps")
    XCTAssertEqual(PhoneValidation.validateAppScheme("music://")?.scheme, "music")
    XCTAssertEqual(PhoneValidation.validateAppScheme("X-Apple-ReminderKit:")?.scheme, "x-apple-reminderkit")
    XCTAssertEqual(PhoneValidation.validateAppScheme("shortcuts:")?.scheme, "shortcuts")

    // Reject non-schemes, payloads, web schemes, and Ares's own scheme.
    XCTAssertNil(PhoneValidation.validateAppScheme("Maps"))
    XCTAssertNil(PhoneValidation.validateAppScheme("com.apple.Maps"))
    XCTAssertNil(PhoneValidation.validateAppScheme("http://"))
    XCTAssertNil(PhoneValidation.validateAppScheme("https:"))
    XCTAssertNil(PhoneValidation.validateAppScheme("file://"))
    XCTAssertNil(PhoneValidation.validateAppScheme("javascript:"))
    XCTAssertNil(PhoneValidation.validateAppScheme("hermes:"))
    XCTAssertNil(PhoneValidation.validateAppScheme("hermes://"))
    XCTAssertNil(PhoneValidation.validateAppScheme("tel:911"))
    XCTAssertNil(PhoneValidation.validateAppScheme("shortcuts://run-shortcut?name=Evil"))
    XCTAssertNil(PhoneValidation.validateAppScheme("maps:q=coffee"))
  }

  func testPhoneNumberValidation() {
    XCTAssertTrue(PhoneValidation.isValidPhoneNumber("+1 (555) 123-4567"))
    XCTAssertTrue(PhoneValidation.isValidPhoneNumber("0412 345 678"))
    XCTAssertTrue(PhoneValidation.isValidPhoneNumber("555.1234"))

    XCTAssertFalse(PhoneValidation.isValidPhoneNumber(""))
    XCTAssertFalse(PhoneValidation.isValidPhoneNumber("   "))
    XCTAssertFalse(PhoneValidation.isValidPhoneNumber("*#06#"))
    XCTAssertFalse(PhoneValidation.isValidPhoneNumber("call-mom"))
    XCTAssertFalse(PhoneValidation.isValidPhoneNumber(String(repeating: "1", count: 41)))

    XCTAssertEqual(PhoneValidation.parseRecipients("+1 555-0100, 555-0199"), ["+1 555-0100", "555-0199"])
    XCTAssertEqual(PhoneValidation.parseRecipients(""), [])
    XCTAssertNil(PhoneValidation.parseRecipients("+1 555-0100, *#21#"))
  }

  func testCoarseLocationRounding() {
    XCTAssertEqual(PhoneValidation.roundCoarseCoordinate(-33.8688), -33.87, accuracy: 0.0001)
    XCTAssertEqual(PhoneValidation.roundCoarseCoordinate(151.2093), 151.21, accuracy: 0.0001)

    let coarse = PhoneValidation.formatLocation(
      latitude: -33.8688,
      longitude: 151.2093,
      accuracyM: 12.0,
      timeMs: 1_765_000_000_000,
      nowMs: 1_765_000_005_000,
      fine: false
    )
    XCTAssertEqual(coarse["latitude"] as? Double ?? 0, -33.87, accuracy: 0.0001)
    XCTAssertEqual(coarse["longitude"] as? Double ?? 0, 151.21, accuracy: 0.0001)
    XCTAssertEqual(coarse["accuracy_m"] as? Double ?? 0, 1000.0, accuracy: 0.0001)
    XCTAssertEqual(coarse["precision"] as? String, "coarse")
    XCTAssertEqual(coarse["age_s"] as? Int64, 5)

    let fine = PhoneValidation.formatLocation(
      latitude: -33.8688,
      longitude: 151.2093,
      accuracyM: 12.0,
      timeMs: 1_765_000_000_000,
      nowMs: 1_765_000_005_000,
      fine: true
    )
    XCTAssertEqual(fine["latitude"] as? Double ?? 0, -33.8688, accuracy: 0.00001)
    XCTAssertEqual(fine["accuracy_m"] as? Double ?? 0, 12.0, accuracy: 0.0001)
    XCTAssertEqual(fine["precision"] as? String, "fine")
  }

  func testTimeArgParsing() {
    let utc = TimeZone(secondsFromGMT: 0)!
    XCTAssertEqual(PhoneValidation.parseTimeArg([:], key: "start", timeZone: utc), .absent)
    XCTAssertEqual(
      PhoneValidation.parseTimeArg(["start_ms": 1_700_000_000_000], key: "start", timeZone: utc),
      .value(1_700_000_000_000)
    )
    if case .value(let ms) = PhoneValidation.parseTimeArg(["start_local": "2026-12-08T09:30"], key: "start", timeZone: utc) {
      let d = Date(timeIntervalSince1970: Double(ms) / 1000.0)
      var cal = Calendar(identifier: .gregorian)
      cal.timeZone = utc
      let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: d)
      XCTAssertEqual(c.year, 2026)
      XCTAssertEqual(c.month, 12)
      XCTAssertEqual(c.day, 8)
      XCTAssertEqual(c.hour, 9)
      XCTAssertEqual(c.minute, 30)
    } else {
      XCTFail("Expected valid parsed local time")
    }
    if case .invalid = PhoneValidation.parseTimeArg(["start_local": "2026-02-30T09:30"], key: "start", timeZone: utc) {
      // expected
    } else {
      XCTFail("Expected Feb 30 to be rejected")
    }
  }

  // MARK: - Audit Cap & Privacy

  func testAuditCompactionAndClear() {
    let smallAudit = PhoneAuditLog(fileURL: tempDir.appendingPathComponent("small.jsonl"), maxEntries: 5)
    for i in 1...12 {
      smallAudit.append(["ts": i, "tool": "t\(i)", "allowed": true, "result": "ok"])
    }
    // 11th append triggers compaction to 5 (7..11), 12th appends -> 6 entries (7..12).
    let newestFirst = smallAudit.readNewestFirst(limit: 50)
    XCTAssertEqual(newestFirst.count, 6)
    XCTAssertEqual(newestFirst.first?["ts"] as? Int, 12)
    XCTAssertEqual(newestFirst.last?["ts"] as? Int, 7)

    smallAudit.clear()
    XCTAssertTrue(smallAudit.readNewestFirst(limit: 50).isEmpty)
  }

  // MARK: - Engine Status & Unavailable Tools

  func testGetStatusAndSaveSettings() {
    let engine = makeEngine()
    let initial = engine.getStatus()
    XCTAssertEqual(initial["supported"] as? Bool, true)
    XCTAssertEqual(initial["accessibilityEnabled"] as? Bool, false)
    XCTAssertEqual(initial["notificationAccessEnabled"] as? Bool, false)
    XCTAssertEqual(initial["screenshotSupported"] as? Bool, false)
    XCTAssertEqual(
      initial["supported_categories"] as? [String],
      ["apps", "calendar", "contacts", "messaging", "location", "clipboard"]
    )

    let updated = engine.saveSettings([
      "master_enabled": true,
      "categories": ["apps": true, "clipboard": true],
      "allow_without_asking": ["clipboard": true],
    ])
    let settingsMap = updated["settings"] as? [String: Any]
    XCTAssertEqual(settingsMap?["master_enabled"] as? Bool, true)

    let log = engine.readAudit(limit: 10)
    XCTAssertEqual(log.count, 1)
    XCTAssertEqual(log.first?["tool"] as? String, "settings")
  }

  func testUnavailableToolsReturnPhoneUnavailableOnIOS() {
    let engine = makeEngine()
    enableAllSupported(engine)

    let unavailable = [
      "alarm", "screen_read", "screenshot", "tap", "type",
      "swipe", "scroll", "navigate", "notifications_read",
    ]
    for wire in unavailable {
      let res = runSync(engine, method: wire, args: [:])
      XCTAssertEqual(res["ok"] as? Bool, false, "Expected failure for \(wire)")
      XCTAssertEqual(res["error"] as? String, "phone_unavailable", "Wrong code for \(wire)")
      XCTAssertEqual(res["message"] as? String, "Not available on iPhone.", "Wrong message for \(wire)")
    }
  }

  func testUnknownToolFailsClosedAndAudits() {
    let engine = makeEngine()
    enableAllSupported(engine)
    let res = runSync(engine, method: "launch_missiles", args: [:])
    XCTAssertEqual(res["ok"] as? Bool, false)
    XCTAssertEqual(res["error"] as? String, "unknown_method")
    XCTAssertEqual(engine.readAudit(limit: 5).first?["result"] as? String, "unknown_method")
  }

  // MARK: - Engine Supported Tools

  func testSupportedToolsAndAuditPrivacy() {
    let engine = makeEngine()
    enableAllSupported(engine)

    // status
    let st = runSync(engine, method: "status")
    XCTAssertEqual(st["ok"] as? Bool, true)
    XCTAssertEqual(st["platform"] as? String, "ios")
    XCTAssertEqual(st["master_enabled"] as? Bool, true)

    // open_url
    let urlOk = runSync(engine, method: "open_url", args: ["url": "https://example.com/secret?token=abc"])
    XCTAssertEqual(urlOk["ok"] as? Bool, true)
    let urlBad = runSync(engine, method: "open_url", args: ["url": "javascript:alert(1)"])
    XCTAssertEqual(urlBad["error"] as? String, "invalid_argument")

    // open_app
    let appOk = runSync(engine, method: "open_app", args: ["app": "maps:"])
    XCTAssertEqual(appOk["ok"] as? Bool, true)
    XCTAssertEqual(appOk["scheme"] as? String, "maps")

    fakeDevice.canOpenSchemes = []
    let appMissing = runSync(engine, method: "open_app", args: ["app": "maps:"])
    XCTAssertEqual(appMissing["ok"] as? Bool, false)
    XCTAssertEqual(appMissing["error"] as? String, "app_not_found")

    let appPlainName = runSync(engine, method: "open_app", args: ["app": "Maps"])
    XCTAssertEqual(appPlainName["error"] as? String, "invalid_argument")

    // calendar_read
    let calRead = runSync(engine, method: "calendar_read", args: ["days_ahead": 3, "limit": 5])
    XCTAssertEqual(calRead["ok"] as? Bool, true)
    XCTAssertEqual((calRead["events"] as? [[String: Any]])?.count, 1)

    // calendar_create
    let calCreate = runSync(engine, method: "calendar_create", args: [
      "title": "Dentist",
      "start_local": "2026-12-09T10:00",
      "location": "Clinic",
    ])
    XCTAssertEqual(calCreate["ok"] as? Bool, true)
    XCTAssertEqual(calCreate["saved"] as? Bool, true)
    XCTAssertEqual(calCreate["needs_user_confirmation"] as? Bool, true)

    // contacts_search
    let contacts = runSync(engine, method: "contacts_search", args: ["query": "TOP_SECRET_CONTACT_QUERY"])
    XCTAssertEqual(contacts["ok"] as? Bool, true)
    XCTAssertEqual((contacts["contacts"] as? [[String: Any]])?.count, 1)

    // sms_draft
    let sms = runSync(engine, method: "sms_draft", args: [
      "to": "+1 555-0100",
      "body": "TOP_SECRET_SMS_BODY",
    ])
    XCTAssertEqual(sms["ok"] as? Bool, true)
    XCTAssertEqual(sms["sent"] as? Bool, false)
    XCTAssertEqual(sms["cancelled"] as? Bool, true)

    // call_draft
    let call = runSync(engine, method: "call_draft", args: ["number": "+1 555-0100"])
    XCTAssertEqual(call["ok"] as? Bool, true)
    XCTAssertEqual(call["calling"] as? Bool, false)

    // location
    let loc = runSync(engine, method: "location")
    XCTAssertEqual(loc["ok"] as? Bool, true)
    XCTAssertEqual(loc["precision"] as? String, "coarse")

    // clipboard_write & clipboard_read
    let clipWrite = runSync(engine, method: "clipboard_write", args: ["text": "TOP_SECRET_CLIPBOARD"])
    XCTAssertEqual(clipWrite["ok"] as? Bool, true)
    XCTAssertEqual(clipWrite["length"] as? Int, "TOP_SECRET_CLIPBOARD".count)

    let clipRead = runSync(engine, method: "clipboard_read")
    XCTAssertEqual(clipRead["ok"] as? Bool, true)
    XCTAssertEqual(clipRead["text"] as? String, "TOP_SECRET_CLIPBOARD")

    // Verify audit file NEVER contains secrets (SMS body, clipboard text, contact query, URL token).
    let auditFile = tempDir.appendingPathComponent("audit.jsonl")
    let rawAudit = (try? String(contentsOf: auditFile, encoding: .utf8)) ?? ""
    XCTAssertFalse(rawAudit.contains("TOP_SECRET_CONTACT_QUERY"))
    XCTAssertFalse(rawAudit.contains("TOP_SECRET_SMS_BODY"))
    XCTAssertFalse(rawAudit.contains("TOP_SECRET_CLIPBOARD"))
    XCTAssertFalse(rawAudit.contains("token=abc"))
  }

  func testPermissionDeniedReturnsAndroidErrorShape() {
    let engine = makeEngine()
    enableAllSupported(engine)
    fakeDevice.denyPermissions = true

    for wire in ["calendar_read", "contacts_search", "location"] {
      let args: [String: Any] = wire == "contacts_search" ? ["query": "Alice"] : [:]
      let res = runSync(engine, method: wire, args: args)
      XCTAssertEqual(res["ok"] as? Bool, false)
      XCTAssertEqual(res["error"] as? String, "permission_missing")
    }
  }
}

// MARK: - Fake Device

private final class FakePhoneDevice: PhoneDeviceProtocol {
  var bundleIdentifier: String = "com.hermesagent.ares"
  var osVersionString: String = "18.0.0"
  var canOpenSchemes: Set<String> = ["maps", "music", "shortcuts"]
  var denyPermissions: Bool = false
  var clipboard: String?

  func permissions() -> PhonePermissions {
    if denyPermissions {
      return PhonePermissions(calendar: false, contacts: false, location: false, locationFine: false)
    }
    return PhonePermissions(calendar: true, contacts: true, location: true, locationFine: false)
  }

  func requestPermission(group: String, completion: @escaping (Bool) -> Void) {
    completion(!denyPermissions && ["calendar", "contacts", "location"].contains(group))
  }

  func openAppSettings(completion: @escaping (Bool) -> Void) {
    completion(true)
  }

  func openUrl(_ url: URL, completion: @escaping (PhoneDeviceResult) -> Void) {
    completion(.ok())
  }

  func openAppScheme(_ url: URL, scheme: String, completion: @escaping (PhoneDeviceResult) -> Void) {
    if canOpenSchemes.contains(scheme) {
      completion(.ok())
    } else {
      completion(.fail("app_not_found", "Cannot open \(scheme):"))
    }
  }

  func calendarEvents(fromMs: Int64, toMs: Int64, limit: Int, completion: @escaping (PhoneDeviceResult) -> Void) {
    if denyPermissions {
      completion(.fail("permission_missing", "Calendar permission not granted."))
      return
    }
    completion(.ok([
      "events": [
        [
          "title": "Standup",
          "start_ms": fromMs + 1000,
          "end_ms": fromMs + 3_601_000,
          "all_day": false,
          "location": "Room A",
          "calendar": "Work",
        ],
      ],
      "from_ms": fromMs,
      "to_ms": toMs,
    ]))
  }

  func calendarCreate(
    title: String,
    startMs: Int64,
    endMs: Int64,
    allDay: Bool,
    location: String?,
    description: String?,
    timeoutMs: Int,
    completion: @escaping (PhoneDeviceResult) -> Void
  ) {
    completion(.ok([
      "saved": true,
      "cancelled": false,
      "action": "saved",
    ]))
  }

  func contactsSearch(query: String, limit: Int, completion: @escaping (PhoneDeviceResult) -> Void) {
    if denyPermissions {
      completion(.fail("permission_missing", "Contacts permission not granted."))
      return
    }
    completion(.ok([
      "contacts": [
        [
          "name": "Alice Example",
          "phones": ["+1 555-0100"],
          "emails": ["alice@example.com"],
        ],
      ],
    ]))
  }

  func smsDraft(recipients: [String], body: String, timeoutMs: Int, completion: @escaping (PhoneDeviceResult) -> Void) {
    completion(.ok([
      "sent": false,
      "cancelled": true,
      "action": "cancelled",
    ]))
  }

  func callDraft(url: URL, completion: @escaping (PhoneDeviceResult) -> Void) {
    completion(.ok())
  }

  func location(timeoutMs: Int, completion: @escaping (PhoneDeviceResult) -> Void) {
    if denyPermissions {
      completion(.fail("permission_missing", "Location permission not granted."))
      return
    }
    completion(.ok(PhoneValidation.formatLocation(
      latitude: -33.8688,
      longitude: 151.2093,
      accuracyM: 25.0,
      timeMs: 1_765_000_000_000,
      nowMs: 1_765_000_001_000,
      fine: false
    )))
  }

  func clipboardRead(completion: @escaping (PhoneDeviceResult) -> Void) {
    if let text = clipboard {
      completion(.ok(["text": text, "length": text.count]))
    } else {
      completion(.ok(["text": NSNull()]))
    }
  }

  func clipboardWrite(text: String, completion: @escaping (PhoneDeviceResult) -> Void) {
    clipboard = text
    completion(.ok(["length": text.count]))
  }
}
