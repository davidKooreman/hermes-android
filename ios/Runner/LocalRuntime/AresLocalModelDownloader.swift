import CryptoKit
import Foundation

/// Resumable, SHA-256-verified GGUF downloader for iOS.
///
/// Stores models under `Application Support/local-models` and marks both the
/// directory and downloaded files `isExcludedFromBackup = true` so large
/// GGUFs are never synced to iCloud.
final class AresLocalModelDownloader: NSObject, URLSessionDataDelegate {
  let modelsDirectory: URL

  private let lock = NSLock()
  private let ioQueue = DispatchQueue(label: "com.hermesagent.ares.localmodel.dl", qos: .utility)
  private var session: URLSession!
  private var activeTask: URLSessionDataTask?
  private var activeModel: AresPinnedModel?
  private var activeHandle: FileHandle?
  private var activePartURL: URL?
  private var currentBytes: Int64 = 0
  private var state: AresDownloadSnapshot.State = .idle
  private var errorCode: String?
  private var errorMessage: String?
  private var pauseRequested = false
  private var cancelRequested = false
  private var lastEmitTime: TimeInterval = 0
  private var updateCallback: ((AresDownloadSnapshot) -> Void)?
  private var completionCallback: (([String: Any]) -> Void)?

  override init() {
    let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    self.modelsDirectory = appSupport.appendingPathComponent("local-models", isDirectory: true)
    super.init()
    Self.ensureExcludedDirectory(modelsDirectory)
    let cfg = URLSessionConfiguration.default
    cfg.waitsForConnectivity = false
    cfg.timeoutIntervalForRequest = 30
    cfg.timeoutIntervalForResource = 60 * 60
    self.session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
  }

  static func ensureExcludedDirectory(_ url: URL) {
    let fm = FileManager.default
    if !fm.fileExists(atPath: url.path) {
      try? fm.createDirectory(at: url, withIntermediateDirectories: true)
    }
    var mutableURL = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? mutableURL.setResourceValues(values)
  }

  static func excludeFromBackup(_ url: URL) {
    var mutableURL = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? mutableURL.setResourceValues(values)
  }

  func modelFile(for model: AresPinnedModel) -> URL {
    modelsDirectory.appendingPathComponent(model.filename, isDirectory: false)
  }

  func partFile(for model: AresPinnedModel) -> URL {
    modelsDirectory.appendingPathComponent("\(model.filename).part", isDirectory: false)
  }

  func verifiedMarker(for model: AresPinnedModel) -> URL {
    modelsDirectory.appendingPathComponent("\(model.filename).verified.sha256", isDirectory: false)
  }

  func isModelVerified(_ model: AresPinnedModel) -> Bool {
    let finalURL = modelFile(for: model)
    let markerURL = verifiedMarker(for: model)
    let fm = FileManager.default
    guard fm.fileExists(atPath: finalURL.path),
          fm.fileExists(atPath: markerURL.path),
          let attrs = try? fm.attributesOfItem(atPath: finalURL.path),
          let size = (attrs[.size] as? NSNumber)?.int64Value,
          size == model.expectedBytes,
          let mtime = attrs[.modificationDate] as? Date,
          let markerText = try? String(contentsOf: markerURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    else { return false }
    let parts = markerText.split(separator: ":")
    guard parts.count >= 2,
          parts[0].lowercased() == model.expectedSha256.lowercased(),
          Int64(parts[1]) == model.expectedBytes
    else { return false }
    if parts.count >= 3, let markerMs = Int64(parts[2]) {
      let actualMs = Int64((mtime.timeIntervalSince1970 * 1000.0).rounded())
      if abs(actualMs - markerMs) > 2000 { return false }
    }
    return true
  }

  /// Verify a pre-staged or imported GGUF that lacks a verified marker yet.
  func verifyInstalledModel(_ model: AresPinnedModel) -> Bool {
    if isModelVerified(model) { return true }
    let finalURL = modelFile(for: model)
    let fm = FileManager.default
    guard let attrs = try? fm.attributesOfItem(atPath: finalURL.path),
          let size = (attrs[.size] as? NSNumber)?.int64Value,
          size == model.expectedBytes
    else { return false }
    guard let digest = Self.sha256Hex(of: finalURL),
          digest.lowercased() == model.expectedSha256.lowercased()
    else { return false }
    Self.excludeFromBackup(finalURL)
    let mtimeMs = Int64((((attrs[.modificationDate] as? Date) ?? Date()).timeIntervalSince1970 * 1000.0).rounded())
    let marker = "\(model.expectedSha256.lowercased()):\(model.expectedBytes):\(mtimeMs)\n"
    try? marker.write(to: verifiedMarker(for: model), atomically: true, encoding: .utf8)
    Self.excludeFromBackup(verifiedMarker(for: model))
    return true
  }

  func snapshot(for model: AresPinnedModel) -> AresDownloadSnapshot {
    lock.lock()
    defer { lock.unlock() }
    if activeModel?.id == model.id && (state == .downloading || state == .verifying) {
      return AresDownloadSnapshot(
        state: state,
        downloadedBytes: currentBytes,
        totalBytes: model.expectedBytes,
        errorCode: errorCode,
        errorMessage: errorMessage
      )
    }
    if isModelVerified(model) {
      return AresDownloadSnapshot(
        state: .ready,
        downloadedBytes: model.expectedBytes,
        totalBytes: model.expectedBytes,
        errorCode: nil,
        errorMessage: nil
      )
    }
    let partURL = partFile(for: model)
    if let attrs = try? FileManager.default.attributesOfItem(atPath: partURL.path),
       let partSize = (attrs[.size] as? NSNumber)?.int64Value,
       partSize > 0 {
      return AresDownloadSnapshot(
        state: state == .error ? .error : .paused,
        downloadedBytes: partSize,
        totalBytes: model.expectedBytes,
        errorCode: errorCode,
        errorMessage: errorMessage
      )
    }
    if state == .error && activeModel?.id == model.id {
      return AresDownloadSnapshot(
        state: .error,
        downloadedBytes: currentBytes,
        totalBytes: model.expectedBytes,
        errorCode: errorCode,
        errorMessage: errorMessage
      )
    }
    return AresDownloadSnapshot(
      state: .idle,
      downloadedBytes: 0,
      totalBytes: model.expectedBytes,
      errorCode: nil,
      errorMessage: nil
    )
  }

  func startDownload(
    model: AresPinnedModel,
    onUpdate: @escaping (AresDownloadSnapshot) -> Void,
    completion: @escaping ([String: Any]) -> Void
  ) {
    ioQueue.async { [weak self] in
      guard let self else { return }
      Self.ensureExcludedDirectory(self.modelsDirectory)

      if self.isModelVerified(model) || self.verifyInstalledModel(model) {
        let snap = AresDownloadSnapshot(
          state: .ready, downloadedBytes: model.expectedBytes, totalBytes: model.expectedBytes,
          errorCode: nil, errorMessage: nil
        )
        onUpdate(snap)
        completion(["ok": true, "downloadState": "ready", "modelId": model.id])
        return
      }

      self.lock.lock()
      if self.activeTask != nil {
        self.lock.unlock()
        completion(["ok": false, "errorCode": "download_in_progress", "error": "A model download is already running."])
        return
      }

      guard let url = URL(string: model.downloadUrl) else {
        self.lock.unlock()
        completion(["ok": false, "errorCode": "invalid_url", "error": "Invalid pinned download URL."])
        return
      }

      let partURL = self.partFile(for: model)
      var existingBytes: Int64 = 0
      if let attrs = try? FileManager.default.attributesOfItem(atPath: partURL.path),
         let size = (attrs[.size] as? NSNumber)?.int64Value {
        if size > model.expectedBytes {
          try? FileManager.default.removeItem(at: partURL)
          existingBytes = 0
        } else {
          existingBytes = size
        }
      }

      self.activeModel = model
      self.activePartURL = partURL
      self.currentBytes = existingBytes
      self.state = .downloading
      self.errorCode = nil
      self.errorMessage = nil
      self.pauseRequested = false
      self.cancelRequested = false
      self.updateCallback = onUpdate
      self.completionCallback = completion
      self.lastEmitTime = 0

      var request = URLRequest(url: url)
      request.httpMethod = "GET"
      if existingBytes > 0 {
        request.setValue("bytes=\(existingBytes)-", forHTTPHeaderField: "Range")
      }
      let task = self.session.dataTask(with: request)
      self.activeTask = task
      let initialSnap = AresDownloadSnapshot(
        state: .downloading, downloadedBytes: existingBytes, totalBytes: model.expectedBytes,
        errorCode: nil, errorMessage: nil
      )
      self.lock.unlock()

      onUpdate(initialSnap)
      task.resume()
    }
  }

  func pauseDownload() -> AresDownloadSnapshot {
    lock.lock()
    pauseRequested = true
    let task = activeTask
    let model = activeModel ?? AresLocalRuntimeCatalog.qwen3_0_6bQ8
    let bytes = currentBytes
    if task != nil {
      state = .paused
    }
    lock.unlock()
    task?.cancel()
    return AresDownloadSnapshot(
      state: bytes > 0 ? .paused : .idle,
      downloadedBytes: bytes,
      totalBytes: model.expectedBytes,
      errorCode: nil,
      errorMessage: nil
    )
  }

  func cancelDownload() -> AresDownloadSnapshot {
    lock.lock()
    cancelRequested = true
    let task = activeTask
    let model = activeModel ?? AresLocalRuntimeCatalog.qwen3_0_6bQ8
    let partURL = activePartURL ?? partFile(for: model)
    state = .idle
    currentBytes = 0
    errorCode = nil
    errorMessage = nil
    lock.unlock()
    task?.cancel()
    try? FileManager.default.removeItem(at: partURL)
    return AresDownloadSnapshot(
      state: .idle,
      downloadedBytes: 0,
      totalBytes: model.expectedBytes,
      errorCode: nil,
      errorMessage: nil
    )
  }

  func deleteModel(_ model: AresPinnedModel) -> Bool {
    _ = cancelDownload()
    let fm = FileManager.default
    let urls = [modelFile(for: model), partFile(for: model), verifiedMarker(for: model)]
    var ok = true
    for url in urls where fm.fileExists(atPath: url.path) {
      do { try fm.removeItem(at: url) } catch { ok = false }
    }
    return ok
  }

  // MARK: - URLSessionDataDelegate

  func urlSession(
    _ session: URLSession,
    dataTask: URLSessionDataTask,
    didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    guard let http = response as? HTTPURLResponse else {
      completionHandler(.cancel)
      return
    }
    lock.lock()
    guard let partURL = activePartURL else {
      lock.unlock()
      completionHandler(.cancel)
      return
    }
    if http.statusCode == 200 {
      // Server ignored Range or fresh download: truncate part file.
      FileManager.default.createFile(atPath: partURL.path, contents: nil)
      Self.excludeFromBackup(partURL)
      currentBytes = 0
    } else if http.statusCode == 206 {
      if !FileManager.default.fileExists(atPath: partURL.path) {
        FileManager.default.createFile(atPath: partURL.path, contents: nil)
      }
      Self.excludeFromBackup(partURL)
    } else {
      errorCode = "http_\(http.statusCode)"
      errorMessage = "Model download returned HTTP \(http.statusCode)."
      lock.unlock()
      completionHandler(.cancel)
      return
    }
    do {
      let fh = try FileHandle(forWritingTo: partURL)
      try fh.seekToEnd()
      activeHandle = fh
    } catch {
      errorCode = "io_error"
      errorMessage = "Could not open model file for writing: \(error.localizedDescription)"
      lock.unlock()
      completionHandler(.cancel)
      return
    }
    lock.unlock()
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    lock.lock()
    guard let fh = activeHandle, let model = activeModel else {
      lock.unlock()
      return
    }
    do {
      try fh.write(contentsOf: data)
      currentBytes += Int64(data.count)
    } catch {
      errorCode = "io_error"
      errorMessage = "Write failed: \(error.localizedDescription)"
      let task = activeTask
      lock.unlock()
      task?.cancel()
      return
    }
    let now = Date().timeIntervalSince1970
    let shouldEmit = (now - lastEmitTime) >= 0.25 || currentBytes >= model.expectedBytes
    var snap: AresDownloadSnapshot?
    var cb: ((AresDownloadSnapshot) -> Void)?
    if shouldEmit {
      lastEmitTime = now
      snap = AresDownloadSnapshot(
        state: .downloading, downloadedBytes: currentBytes, totalBytes: model.expectedBytes,
        errorCode: nil, errorMessage: nil
      )
      cb = updateCallback
    }
    lock.unlock()
    if let snap, let cb { cb(snap) }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    lock.lock()
    try? activeHandle?.close()
    activeHandle = nil
    activeTask = nil
    let model = activeModel
    let partURL = activePartURL
    let wasPaused = pauseRequested
    let wasCancelled = cancelRequested
    let presetCode = errorCode
    let presetMsg = errorMessage
    let onUpdate = updateCallback
    let onComplete = completionCallback
    lock.unlock()

    guard let model, let partURL else { return }

    if wasCancelled {
      try? FileManager.default.removeItem(at: partURL)
      finish(
        state: .idle, bytes: 0, model: model, errCode: nil, errMsg: nil,
        reply: ["ok": false, "downloadState": "idle", "cancelled": true],
        onUpdate: onUpdate, onComplete: onComplete
      )
      return
    }
    if wasPaused {
      let bytes = (try? FileManager.default.attributesOfItem(atPath: partURL.path)[.size] as? NSNumber)?.int64Value ?? 0
      finish(
        state: .paused, bytes: bytes, model: model, errCode: nil, errMsg: nil,
        reply: ["ok": false, "downloadState": "paused", "downloadedBytes": bytes],
        onUpdate: onUpdate, onComplete: onComplete
      )
      return
    }
    if let error {
      let code = presetCode ?? "network_error"
      let msg = presetMsg ?? error.localizedDescription
      let bytes = (try? FileManager.default.attributesOfItem(atPath: partURL.path)[.size] as? NSNumber)?.int64Value ?? 0
      finish(
        state: .error, bytes: bytes, model: model, errCode: code, errMsg: msg,
        reply: ["ok": false, "downloadState": "error", "errorCode": code, "error": msg],
        onUpdate: onUpdate, onComplete: onComplete
      )
      return
    }

    // Verify byte length and SHA-256 on ioQueue.
    ioQueue.async { [weak self] in
      guard let self else { return }
      self.lock.lock()
      self.state = .verifying
      let verifyingSnap = AresDownloadSnapshot(
        state: .verifying, downloadedBytes: model.expectedBytes, totalBytes: model.expectedBytes,
        errorCode: nil, errorMessage: nil
      )
      self.lock.unlock()
      onUpdate?(verifyingSnap)

      let fm = FileManager.default
      let actualSize = (try? fm.attributesOfItem(atPath: partURL.path)[.size] as? NSNumber)?.int64Value ?? 0
      guard actualSize == model.expectedBytes else {
        try? fm.removeItem(at: partURL)
        self.finish(
          state: .error, bytes: 0, model: model,
          errCode: "size_mismatch",
          errMsg: "Downloaded size \(actualSize) does not match expected \(model.expectedBytes).",
          reply: ["ok": false, "downloadState": "error", "errorCode": "size_mismatch",
                  "error": "Downloaded size \(actualSize) does not match expected \(model.expectedBytes)."],
          onUpdate: onUpdate, onComplete: onComplete
        )
        return
      }
      guard let digest = Self.sha256Hex(of: partURL),
            digest.lowercased() == model.expectedSha256.lowercased()
      else {
        try? fm.removeItem(at: partURL)
        self.finish(
          state: .error, bytes: 0, model: model,
          errCode: "checksum_mismatch",
          errMsg: "Downloaded model SHA-256 did not match pinned checksum.",
          reply: ["ok": false, "downloadState": "error", "errorCode": "checksum_mismatch",
                  "error": "Downloaded model SHA-256 did not match pinned checksum."],
          onUpdate: onUpdate, onComplete: onComplete
        )
        return
      }
      let finalURL = self.modelFile(for: model)
      do {
        if fm.fileExists(atPath: finalURL.path) {
          try fm.removeItem(at: finalURL)
        }
        try fm.moveItem(at: partURL, to: finalURL)
        Self.excludeFromBackup(finalURL)
        let mtime = (try? fm.attributesOfItem(atPath: finalURL.path)[.modificationDate] as? Date) ?? Date()
        let mtimeMs = Int64((mtime.timeIntervalSince1970 * 1000.0).rounded())
        let marker = "\(model.expectedSha256.lowercased()):\(model.expectedBytes):\(mtimeMs)\n"
        try marker.write(to: self.verifiedMarker(for: model), atomically: true, encoding: .utf8)
        Self.excludeFromBackup(self.verifiedMarker(for: model))
        self.finish(
          state: .ready, bytes: model.expectedBytes, model: model, errCode: nil, errMsg: nil,
          reply: ["ok": true, "downloadState": "ready", "modelId": model.id],
          onUpdate: onUpdate, onComplete: onComplete
        )
      } catch {
        self.finish(
          state: .error, bytes: 0, model: model,
          errCode: "install_failed", errMsg: error.localizedDescription,
          reply: ["ok": false, "downloadState": "error", "errorCode": "install_failed",
                  "error": error.localizedDescription],
          onUpdate: onUpdate, onComplete: onComplete
        )
      }
    }
  }

  private func finish(
    state newState: AresDownloadSnapshot.State,
    bytes: Int64,
    model: AresPinnedModel,
    errCode: String?,
    errMsg: String?,
    reply: [String: Any],
    onUpdate: ((AresDownloadSnapshot) -> Void)?,
    onComplete: (([String: Any]) -> Void)?
  ) {
    lock.lock()
    self.state = newState
    self.currentBytes = bytes
    self.errorCode = errCode
    self.errorMessage = errMsg
    self.updateCallback = nil
    self.completionCallback = nil
    let snap = AresDownloadSnapshot(
      state: newState, downloadedBytes: bytes, totalBytes: model.expectedBytes,
      errorCode: errCode, errorMessage: errMsg
    )
    lock.unlock()
    onUpdate?(snap)
    onComplete?(reply)
  }

  static func sha256Hex(of url: URL) -> String? {
    guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? fh.close() }
    var hasher = SHA256()
    while true {
      let chunk: Data
      do {
        guard let data = try fh.read(upToCount: 1024 * 1024), !data.isEmpty else { break }
        chunk = data
      } catch {
        return nil
      }
      hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }
}
