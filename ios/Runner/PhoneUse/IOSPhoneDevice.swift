import Contacts
import CoreLocation
import EventKit
import EventKitUI
import Foundation
import MessageUI
import UIKit

/// Real iOS implementation of `PhoneDeviceProtocol` using UIKit, EventKit,
/// EventKitUI, Contacts, CoreLocation, and MessageUI.
///
/// All UI presentation and UIKit/CoreLocation calls run on the main thread;
/// Contacts and EventKit reads run on a utility queue.
final class IOSPhoneDevice: NSObject, PhoneDeviceProtocol {
  private let ioQueue = DispatchQueue(label: "com.hermesagent.ares.phone_use.io", qos: .userInitiated)

  /// Active UI/location helpers retained until their system sheet or callback finishes.
  private var activeCoordinators: [UUID: AnyObject] = [:]

  var bundleIdentifier: String {
    Bundle.main.bundleIdentifier ?? "com.hermesagent.ares"
  }

  var osVersionString: String {
    let v = ProcessInfo.processInfo.operatingSystemVersion
    return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
  }

  // MARK: - Permissions

  private func isCalendarGranted() -> Bool {
    let status = EKEventStore.authorizationStatus(for: .event)
    if #available(iOS 17.0, *) {
      return status == .fullAccess
    } else {
      return status == .authorized
    }
  }

  private func isContactsGranted() -> Bool {
    let status = CNContactStore.authorizationStatus(for: .contacts)
    if #available(iOS 18.0, *) {
      return status == .authorized || status == .limited
    } else {
      return status == .authorized
    }
  }

  private func locationPermissionState() -> (granted: Bool, fine: Bool) {
    syncOnMain {
      let manager = CLLocationManager()
      let status = manager.authorizationStatus
      let granted = status == .authorizedWhenInUse || status == .authorizedAlways
      let fine = granted && manager.accuracyAuthorization == .fullAccuracy
      return (granted, fine)
    }
  }

  func permissions() -> PhonePermissions {
    let loc = locationPermissionState()
    return PhonePermissions(
      calendar: isCalendarGranted(),
      contacts: isContactsGranted(),
      location: loc.granted,
      locationFine: loc.fine
    )
  }

  func requestPermission(group: String, completion: @escaping (Bool) -> Void) {
    switch group {
    case "calendar":
      requestCalendarPermission(completion: completion)
    case "contacts":
      requestContactsPermission(completion: completion)
    case "location":
      requestLocationPermission(completion: completion)
    default:
      completion(false)
    }
  }

  private func requestCalendarPermission(completion: @escaping (Bool) -> Void) {
    if isCalendarGranted() {
      completion(true)
      return
    }
    let status = EKEventStore.authorizationStatus(for: .event)
    switch status {
    case .notDetermined:
      let store = EKEventStore()
      if #available(iOS 17.0, *) {
        store.requestFullAccessToEvents { granted, _ in
          completion(granted)
        }
      } else {
        store.requestAccess(to: .event) { granted, _ in
          completion(granted)
        }
      }
    case .restricted:
      completion(false)
    default:
      // Previously denied or write-only: iOS will not re-prompt; send user to App Settings.
      openAppSettings { _ in completion(false) }
    }
  }

  private func requestContactsPermission(completion: @escaping (Bool) -> Void) {
    if isContactsGranted() {
      completion(true)
      return
    }
    let status = CNContactStore.authorizationStatus(for: .contacts)
    switch status {
    case .notDetermined:
      let store = CNContactStore()
      store.requestAccess(for: .contacts) { [weak self] granted, _ in
        completion(granted || (self?.isContactsGranted() ?? false))
      }
    case .restricted:
      completion(false)
    default:
      openAppSettings { _ in completion(false) }
    }
  }

  private func requestLocationPermission(completion: @escaping (Bool) -> Void) {
    DispatchQueue.main.async { [weak self] in
      guard let self else {
        completion(false)
        return
      }
      let manager = CLLocationManager()
      let status = manager.authorizationStatus
      switch status {
      case .authorizedWhenInUse, .authorizedAlways:
        completion(true)
      case .notDetermined:
        let token = UUID()
        let requester = LocationAuthorizationRequester { [weak self] granted in
          self?.activeCoordinators.removeValue(forKey: token)
          completion(granted)
        }
        self.activeCoordinators[token] = requester
        requester.start()
      case .restricted:
        completion(false)
      default:
        self.openAppSettings { _ in completion(false) }
      }
    }
  }

  func openAppSettings(completion: @escaping (Bool) -> Void) {
    DispatchQueue.main.async {
      guard let url = URL(string: UIApplication.openSettingsURLString) else {
        completion(false)
        return
      }
      UIApplication.shared.open(url, options: [:]) { ok in
        completion(ok)
      }
    }
  }

  // MARK: - Apps & URLs

  func openUrl(_ url: URL, completion: @escaping (PhoneDeviceResult) -> Void) {
    DispatchQueue.main.async {
      UIApplication.shared.open(url, options: [:]) { success in
        if success {
          completion(.ok())
        } else {
          completion(.fail("no_app_for_intent", "iOS could not open that URL."))
        }
      }
    }
  }

  func openAppScheme(_ url: URL, scheme: String, completion: @escaping (PhoneDeviceResult) -> Void) {
    DispatchQueue.main.async {
      guard UIApplication.shared.canOpenURL(url) else {
        completion(.fail(
          "app_not_found",
          "Cannot open URL scheme '\(scheme):'. Either no installed app handles it or the scheme is not declared in Info.plist."
        ))
        return
      }
      UIApplication.shared.open(url, options: [:]) { success in
        if success {
          completion(.ok())
        } else {
          completion(.fail("action_failed", "iOS could not open '\(scheme):'."))
        }
      }
    }
  }

  // MARK: - Calendar

  func calendarEvents(
    fromMs: Int64,
    toMs: Int64,
    limit: Int,
    completion: @escaping (PhoneDeviceResult) -> Void
  ) {
    ioQueue.async { [weak self] in
      guard let self else {
        completion(.fail("internal_error", "Device unavailable."))
        return
      }
      guard self.isCalendarGranted() else {
        completion(.fail(
          "permission_missing",
          "Calendar permission not granted. Grant it in Ares → Settings → Phone use."
        ))
        return
      }
      let store = EKEventStore()
      let startDate = Date(timeIntervalSince1970: Double(fromMs) / 1000.0)
      let endDate = Date(timeIntervalSince1970: Double(toMs) / 1000.0)
      let predicate = store.predicateForEvents(withStart: startDate, end: endDate, calendars: nil)
      let sorted = store.events(matching: predicate)
        .sorted { $0.startDate < $1.startDate }
        .prefix(limit)

      let mapped: [[String: Any]] = sorted.map { event in
        let start = Int64((event.startDate.timeIntervalSince1970 * 1000.0).rounded())
        let end = Int64((event.endDate.timeIntervalSince1970 * 1000.0).rounded())
        return [
          "title": String((event.title ?? "").prefix(200)),
          "start_ms": start,
          "end_ms": end,
          "all_day": event.isAllDay,
          "location": String((event.location ?? "").prefix(200)),
          "calendar": event.calendar?.title ?? "",
        ]
      }
      completion(.ok([
        "events": mapped,
        "from_ms": fromMs,
        "to_ms": toMs,
      ]))
    }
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
    DispatchQueue.main.async { [weak self] in
      guard let self else {
        completion(.fail("internal_error", "Device unavailable."))
        return
      }
      let status = EKEventStore.authorizationStatus(for: .event)
      if status == .restricted {
        completion(.fail(
          "permission_missing",
          "Calendar access is restricted on this device."
        ))
        return
      }
      if #unavailable(iOS 17.0) {
        if status != .authorized {
          completion(.fail(
            "permission_missing",
            "Calendar permission not granted. Grant it in Ares → Settings → Phone use."
          ))
          return
        }
      }
      guard let presenter = self.topViewController() else {
        completion(.fail("no_view_controller", "Ares is not visible to present the Calendar sheet."))
        return
      }
      if presenter is EKEventEditViewController || presenter is MFMessageComposeViewController {
        completion(.fail("busy", "Another compose sheet is already open."))
        return
      }

      let store = EKEventStore()
      let event = EKEvent(eventStore: store)
      event.title = title
      event.startDate = Date(timeIntervalSince1970: Double(startMs) / 1000.0)
      event.endDate = Date(timeIntervalSince1970: Double(endMs) / 1000.0)
      event.isAllDay = allDay
      if let location, !location.isEmpty { event.location = location }
      if let description, !description.isEmpty { event.notes = description }
      if self.isCalendarGranted(), let defaultCal = store.defaultCalendarForNewEvents {
        event.calendar = defaultCal
      }

      let controller = EKEventEditViewController()
      controller.eventStore = store
      controller.event = event

      let token = UUID()
      let coordinator = CalendarEditCoordinator(
        timeoutMs: timeoutMs,
        onResult: completion,
        onDismissed: { [weak self] in
          self?.activeCoordinators.removeValue(forKey: token)
        }
      )
      self.activeCoordinators[token] = coordinator
      controller.editViewDelegate = coordinator
      controller.presentationController?.delegate = coordinator

      presenter.present(controller, animated: true) {
        coordinator.startTimeout()
      }
    }
  }

  // MARK: - Contacts

  func contactsSearch(
    query: String,
    limit: Int,
    completion: @escaping (PhoneDeviceResult) -> Void
  ) {
    ioQueue.async { [weak self] in
      guard let self else {
        completion(.fail("internal_error", "Device unavailable."))
        return
      }
      guard self.isContactsGranted() else {
        completion(.fail(
          "permission_missing",
          "Contacts permission not granted. Grant it in Ares → Settings → Phone use."
        ))
        return
      }

      let store = CNContactStore()
      let keys: [CNKeyDescriptor] = [
        CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
        CNContactGivenNameKey as CNKeyDescriptor,
        CNContactFamilyNameKey as CNKeyDescriptor,
        CNContactMiddleNameKey as CNKeyDescriptor,
        CNContactNicknameKey as CNKeyDescriptor,
        CNContactOrganizationNameKey as CNKeyDescriptor,
        CNContactPhoneNumbersKey as CNKeyDescriptor,
        CNContactEmailAddressesKey as CNKeyDescriptor,
      ]
      let request = CNContactFetchRequest(keysToFetch: keys)
      let lowerQuery = query.lowercased()
      let queryDigits = query.filter { $0.isASCII && $0.isNumber }

      var results: [[String: Any]] = []
      do {
        try store.enumerateContacts(with: request) { contact, stop in
          if results.count >= limit {
            stop.pointee = true
            return
          }
          let formattedName = (CNContactFormatter.string(from: contact, style: .fullName) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
          let phones = contact.phoneNumbers.map { $0.value.stringValue }
          let emails = contact.emailAddresses.map { $0.value as String }
          let displayName = !formattedName.isEmpty
            ? formattedName
            : (!contact.organizationName.isEmpty
              ? contact.organizationName
              : (phones.first ?? emails.first ?? ""))
          guard !displayName.isEmpty else { return }

          let nameMatch = displayName.lowercased().contains(lowerQuery)
            || contact.nickname.lowercased().contains(lowerQuery)
            || contact.organizationName.lowercased().contains(lowerQuery)
          let phoneMatch = phones.contains { phone in
            if phone.lowercased().contains(lowerQuery) { return true }
            if queryDigits.count >= 3 {
              let digits = phone.filter { $0.isASCII && $0.isNumber }
              if digits.contains(queryDigits) { return true }
            }
            return false
          }
          let emailMatch = emails.contains { $0.lowercased().contains(lowerQuery) }

          if nameMatch || phoneMatch || emailMatch {
            results.append([
              "name": displayName,
              "phones": phones,
              "emails": emails,
            ])
            if results.count >= limit {
              stop.pointee = true
            }
          }
        }
        completion(.ok(["contacts": results]))
      } catch {
        completion(.fail("contacts_error", "Could not search contacts: \(error.localizedDescription)"))
      }
    }
  }

  // MARK: - Messaging (Drafts Only)

  func smsDraft(
    recipients: [String],
    body: String,
    timeoutMs: Int,
    completion: @escaping (PhoneDeviceResult) -> Void
  ) {
    DispatchQueue.main.async { [weak self] in
      guard let self else {
        completion(.fail("internal_error", "Device unavailable."))
        return
      }
      guard MFMessageComposeViewController.canSendText() else {
        completion(.fail(
          "no_app_for_intent",
          "Messages is not available to compose SMS on this device."
        ))
        return
      }
      guard let presenter = self.topViewController() else {
        completion(.fail("no_view_controller", "Ares is not visible to present the Messages sheet."))
        return
      }
      if presenter is EKEventEditViewController || presenter is MFMessageComposeViewController {
        completion(.fail("busy", "Another compose sheet is already open."))
        return
      }

      let controller = MFMessageComposeViewController()
      if !recipients.isEmpty { controller.recipients = recipients }
      if !body.isEmpty { controller.body = body }

      let token = UUID()
      let coordinator = MessageComposeCoordinator(
        timeoutMs: timeoutMs,
        onResult: completion,
        onDismissed: { [weak self] in
          self?.activeCoordinators.removeValue(forKey: token)
        }
      )
      self.activeCoordinators[token] = coordinator
      controller.messageComposeDelegate = coordinator
      controller.presentationController?.delegate = coordinator

      presenter.present(controller, animated: true) {
        coordinator.startTimeout()
      }
    }
  }

  func callDraft(url: URL, completion: @escaping (PhoneDeviceResult) -> Void) {
    DispatchQueue.main.async {
      guard UIApplication.shared.canOpenURL(url) else {
        completion(.fail("no_app_for_intent", "This device cannot place phone calls."))
        return
      }
      UIApplication.shared.open(url, options: [:]) { success in
        if success {
          completion(.ok())
        } else {
          completion(.fail("action_failed", "iOS could not open the dialer for this number."))
        }
      }
    }
  }

  // MARK: - Location

  func location(timeoutMs: Int, completion: @escaping (PhoneDeviceResult) -> Void) {
    DispatchQueue.main.async { [weak self] in
      guard let self else {
        completion(.fail("internal_error", "Device unavailable."))
        return
      }
      let perm = self.locationPermissionState()
      guard perm.granted else {
        completion(.fail(
          "permission_missing",
          "Location permission not granted. Grant it in Ares → Settings → Phone use."
        ))
        return
      }

      let token = UUID()
      let requester = OneShotLocationRequester(
        fine: perm.fine,
        timeoutMs: min(max(timeoutMs, 1_000), 15_000)
      ) { [weak self] result in
        self?.activeCoordinators.removeValue(forKey: token)
        completion(result)
      }
      self.activeCoordinators[token] = requester
      requester.start()
    }
  }

  // MARK: - Clipboard

  func clipboardRead(completion: @escaping (PhoneDeviceResult) -> Void) {
    DispatchQueue.main.async {
      if let text = UIPasteboard.general.string {
        completion(.ok([
          "text": String(text.prefix(10_000)),
          "length": text.count,
        ]))
      } else {
        completion(.ok([
          "text": NSNull(),
          "note": "Clipboard is empty, does not contain text, or paste permission was declined.",
        ]))
      }
    }
  }

  func clipboardWrite(text: String, completion: @escaping (PhoneDeviceResult) -> Void) {
    DispatchQueue.main.async {
      UIPasteboard.general.string = text
      completion(.ok(["length": text.count]))
    }
  }

  // MARK: - Main-thread / ViewController helpers

  private func syncOnMain<T>(_ block: () -> T) -> T {
    if Thread.isMainThread {
      return block()
    }
    return DispatchQueue.main.sync(execute: block)
  }

  private func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
    let activeScene = scenes.first(where: { $0.activationState == .foregroundActive })
      ?? scenes.first(where: { $0.activationState == .foregroundInactive })
      ?? scenes.first
    let root = activeScene?.windows.first(where: \.isKeyWindow)?.rootViewController
      ?? activeScene?.windows.first?.rootViewController
    var current = root
    while let presented = current?.presentedViewController, !presented.isBeingDismissed {
      current = presented
    }
    return current
  }
}

// MARK: - Modal Sheet & Location Coordinators

private final class CalendarEditCoordinator: NSObject,
  EKEventEditViewDelegate,
  UIAdaptivePresentationControllerDelegate
{
  private let timeoutMs: Int
  private var onResult: ((PhoneDeviceResult) -> Void)?
  private var onDismissed: (() -> Void)?
  private var timeoutWork: DispatchWorkItem?

  init(
    timeoutMs: Int,
    onResult: @escaping (PhoneDeviceResult) -> Void,
    onDismissed: @escaping () -> Void
  ) {
    self.timeoutMs = timeoutMs
    self.onResult = onResult
    self.onDismissed = onDismissed
  }

  func startTimeout() {
    let work = DispatchWorkItem { [weak self] in
      self?.deliver(.fail(
        "timeout",
        "Timed out waiting for the user to finish with the Calendar sheet."
      ))
    }
    timeoutWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(timeoutMs), execute: work)
  }

  func eventEditViewController(
    _ controller: EKEventEditViewController,
    didCompleteWith action: EKEventEditViewAction
  ) {
    controller.dismiss(animated: true) { [weak self] in
      guard let self else { return }
      switch action {
      case .saved:
        self.deliver(.ok([
          "saved": true,
          "cancelled": false,
          "action": "saved",
          "needs_user_confirmation": true,
          "note": "User saved the event in the Calendar sheet.",
        ]))
      case .canceled:
        self.deliver(.ok([
          "saved": false,
          "cancelled": true,
          "action": "cancelled",
          "needs_user_confirmation": true,
          "note": "User cancelled adding the event.",
        ]))
      case .deleted:
        self.deliver(.ok([
          "saved": false,
          "cancelled": true,
          "action": "deleted",
          "needs_user_confirmation": true,
          "note": "Event was deleted.",
        ]))
      @unknown default:
        self.deliver(.ok([
          "saved": false,
          "cancelled": true,
          "action": "cancelled",
          "needs_user_confirmation": true,
        ]))
      }
      self.finishLifecycle()
    }
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    deliver(.ok([
      "saved": false,
      "cancelled": true,
      "action": "cancelled",
      "needs_user_confirmation": true,
      "note": "User dismissed the Calendar sheet.",
    ]))
    finishLifecycle()
  }

  private func deliver(_ result: PhoneDeviceResult) {
    timeoutWork?.cancel()
    timeoutWork = nil
    guard let callback = onResult else { return }
    onResult = nil
    callback(result)
  }

  private func finishLifecycle() {
    timeoutWork?.cancel()
    timeoutWork = nil
    let cleanup = onDismissed
    onDismissed = nil
    cleanup?()
  }
}

private final class MessageComposeCoordinator: NSObject,
  MFMessageComposeViewControllerDelegate,
  UIAdaptivePresentationControllerDelegate
{
  private let timeoutMs: Int
  private var onResult: ((PhoneDeviceResult) -> Void)?
  private var onDismissed: (() -> Void)?
  private var timeoutWork: DispatchWorkItem?

  init(
    timeoutMs: Int,
    onResult: @escaping (PhoneDeviceResult) -> Void,
    onDismissed: @escaping () -> Void
  ) {
    self.timeoutMs = timeoutMs
    self.onResult = onResult
    self.onDismissed = onDismissed
  }

  func startTimeout() {
    let work = DispatchWorkItem { [weak self] in
      self?.deliver(.fail(
        "timeout",
        "Timed out waiting for the user to finish with the Messages sheet."
      ))
    }
    timeoutWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(timeoutMs), execute: work)
  }

  func messageComposeViewController(
    _ controller: MFMessageComposeViewController,
    didFinishWith result: MessageComposeResult
  ) {
    controller.dismiss(animated: true) { [weak self] in
      guard let self else { return }
      switch result {
      case .sent:
        self.deliver(.ok([
          "sent": true,
          "cancelled": false,
          "action": "sent",
          "note": "User sent the message from the Messages sheet.",
        ]))
      case .cancelled:
        self.deliver(.ok([
          "sent": false,
          "cancelled": true,
          "action": "cancelled",
          "note": "User cancelled the SMS draft.",
        ]))
      case .failed:
        self.deliver(.fail("action_failed", "Messages could not send the draft."))
      @unknown default:
        self.deliver(.ok([
          "sent": false,
          "cancelled": true,
          "action": "cancelled",
        ]))
      }
      self.finishLifecycle()
    }
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    deliver(.ok([
      "sent": false,
      "cancelled": true,
      "action": "cancelled",
      "note": "User dismissed the Messages sheet.",
    ]))
    finishLifecycle()
  }

  private func deliver(_ result: PhoneDeviceResult) {
    timeoutWork?.cancel()
    timeoutWork = nil
    guard let callback = onResult else { return }
    onResult = nil
    callback(result)
  }

  private func finishLifecycle() {
    timeoutWork?.cancel()
    timeoutWork = nil
    let cleanup = onDismissed
    onDismissed = nil
    cleanup?()
  }
}

private final class LocationAuthorizationRequester: NSObject, CLLocationManagerDelegate {
  private let manager = CLLocationManager()
  private var completion: ((Bool) -> Void)?
  private var timeoutWork: DispatchWorkItem?

  init(completion: @escaping (Bool) -> Void) {
    self.completion = completion
    super.init()
    manager.delegate = self
  }

  func start() {
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      let status = self.manager.authorizationStatus
      self.finish(status == .authorizedWhenInUse || status == .authorizedAlways)
    }
    timeoutWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(60), execute: work)
    // Only when-in-use is ever requested (never Always).
    manager.requestWhenInUseAuthorization()
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    let status = manager.authorizationStatus
    guard status != .notDetermined else { return }
    finish(status == .authorizedWhenInUse || status == .authorizedAlways)
  }

  private func finish(_ granted: Bool) {
    timeoutWork?.cancel()
    timeoutWork = nil
    manager.delegate = nil
    guard let cb = completion else { return }
    completion = nil
    cb(granted)
  }
}

private final class OneShotLocationRequester: NSObject, CLLocationManagerDelegate {
  private let manager = CLLocationManager()
  private let fine: Bool
  private let timeoutMs: Int
  private var completion: ((PhoneDeviceResult) -> Void)?
  private var timeoutWork: DispatchWorkItem?

  init(fine: Bool, timeoutMs: Int, completion: @escaping (PhoneDeviceResult) -> Void) {
    self.fine = fine
    self.timeoutMs = timeoutMs
    self.completion = completion
    super.init()
    manager.delegate = self
    manager.desiredAccuracy = fine ? kCLLocationAccuracyNearestTenMeters : kCLLocationAccuracyKilometer
  }

  func start() {
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      if let cached = self.usableCachedLocation() {
        self.finishWithLocation(cached)
      } else {
        self.finish(.fail("location_unavailable", "Timed out waiting for a location fix."))
      }
    }
    timeoutWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(timeoutMs), execute: work)
    manager.requestLocation()
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard let loc = locations.last else { return }
    finishWithLocation(loc)
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    if let clErr = error as? CLError, clErr.code == .denied {
      finish(.fail(
        "permission_missing",
        "Location permission not granted. Grant it in Ares → Settings → Phone use."
      ))
      return
    }
    if let cached = usableCachedLocation() {
      finishWithLocation(cached)
      return
    }
    finish(.fail("location_unavailable", "Could not determine the current location."))
  }

  private func usableCachedLocation() -> CLLocation? {
    guard let loc = manager.location,
          loc.horizontalAccuracy >= 0,
          Date().timeIntervalSince(loc.timestamp) < 300
    else { return nil }
    return loc
  }

  private func finishWithLocation(_ loc: CLLocation) {
    let isFine = fine && manager.accuracyAuthorization == .fullAccuracy
    let nowMs = Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
    let timeMs = Int64((loc.timestamp.timeIntervalSince1970 * 1000.0).rounded())
    let data = PhoneValidation.formatLocation(
      latitude: loc.coordinate.latitude,
      longitude: loc.coordinate.longitude,
      accuracyM: loc.horizontalAccuracy,
      timeMs: timeMs,
      nowMs: nowMs,
      fine: isFine
    )
    finish(.ok(data))
  }

  private func finish(_ result: PhoneDeviceResult) {
    timeoutWork?.cancel()
    timeoutWork = nil
    manager.delegate = nil
    guard let cb = completion else { return }
    completion = nil
    cb(result)
  }
}
