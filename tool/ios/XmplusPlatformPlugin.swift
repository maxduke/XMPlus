final class XmplusPlatformPlugin: NSObject, FlutterPlugin {
  private static let channelName = "teikengstudio.xmplus/platform"
  private static let hashChannelName = "teikengstudio.xmplus/hash"

  private var audioHandler: IosAudioHandler?
  private var mediaHandler: IosMediaHandler?

  private let hashLock = NSLock()
  private var hashJobs: [String: Bool] = [:]
  private let hashQueue: OperationQueue = {
    let queue = OperationQueue()
    queue.name = "teikengstudio.xmplus.hash"
    queue.qualityOfService = .userInitiated
    queue.maxConcurrentOperationCount = 2
    return queue
  }()

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger()
    )
    let instance = XmplusPlatformPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)

    let hashChannel = FlutterMethodChannel(
      name: hashChannelName,
      binaryMessenger: registrar.messenger()
    )
    hashChannel.setMethodCallHandler { call, result in
      instance.handleHash(call, result: result)
    }

    instance.audioHandler = IosAudioHandler(messenger: registrar.messenger())
    instance.mediaHandler = IosMediaHandler(messenger: registrar.messenger())
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "availableBytes":
      guard let args = call.arguments as? [String: Any],
            let path = args["path"] as? String,
            !path.isEmpty else {
        result(FlutterError(code: "invalid_args", message: "缺少路径参数", details: nil))
        return
      }
      handleAvailableBytes(path: path, result: result)
    case "excludeFromBackup":
      guard let args = call.arguments as? [String: Any],
            let path = args["path"] as? String,
            !path.isEmpty else {
        result(FlutterError(code: "invalid_args", message: "缺少路径参数", details: nil))
        return
      }
      handleExcludeFromBackup(path: path, result: result)
    case "openAudioFile":
      guard let args = call.arguments as? [String: Any],
            let path = args["path"] as? String,
            !path.isEmpty else {
        result(FlutterError(code: "invalid_args", message: "缺少文件路径", details: nil))
        return
      }
      handleOpenAudioFile(path: path, result: result)
    case "exportLogSnapshot":
      guard let args = call.arguments as? [String: Any],
            let sourcePath = args["sourcePath"] as? String,
            let lengthNumber = args["length"] as? NSNumber,
            let fileName = args["fileName"] as? String else {
        result(FlutterError(code: "invalid_args", message: "导出日志参数无效", details: nil))
        return
      }
      let tailPath = args["tailPath"] as? String
      let warningPrefix = (args["warningPrefix"] as? String) ?? ""
      handleExportLogSnapshot(
        sourcePath: sourcePath,
        length: lengthNumber.int64Value,
        tailPath: tailPath,
        fileName: fileName,
        warningPrefix: warningPrefix,
        result: result
      )
    case "setIdleTimerDisabled":
      let args = call.arguments as? [String: Any]
      let disabled = (args?["disabled"] as? Bool) ?? false
      DispatchQueue.main.async {
        UIApplication.shared.isIdleTimerDisabled = disabled
        result(nil)
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func handleAvailableBytes(path: String, result: @escaping FlutterResult) {
    let fm = FileManager.default
    var candidate = URL(fileURLWithPath: path)
    while !fm.fileExists(atPath: candidate.path) && candidate.path != "/" {
      let parent = candidate.deletingLastPathComponent()
      if parent.path == candidate.path { break }
      candidate = parent
    }
    do {
      let values = try candidate.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
      if let bytes = values.volumeAvailableCapacityForImportantUsage {
        result(NSNumber(value: bytes))
        return
      }
    } catch {
      // Fallback to FileManager attributes below.
    }
    do {
      let attrs = try fm.attributesOfFileSystem(forPath: candidate.path)
      if let free = attrs[.systemFreeSize] as? NSNumber {
        result(free)
        return
      }
    } catch {
      result(FlutterError(code: "disk_space_unavailable", message: error.localizedDescription, details: nil))
      return
    }
    result(FlutterError(code: "disk_space_unavailable", message: "无法查询可用空间", details: nil))
  }

  private func handleExcludeFromBackup(path: String, result: @escaping FlutterResult) {
    var url = URL(fileURLWithPath: path)
    do {
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try url.setResourceValues(values)
      result(true)
    } catch {
      result(FlutterError(code: "backup_exclude_failed", message: error.localizedDescription, details: nil))
    }
  }

  private func handleOpenAudioFile(path: String, result: @escaping FlutterResult) {
    guard FileManager.default.fileExists(atPath: path) else {
      result(FlutterError(code: "file_missing", message: "音频文件不存在", details: nil))
      return
    }
    let fileURL = URL(fileURLWithPath: path)
    DispatchQueue.main.async {
      guard let presenter = Self.topViewController() else {
        result(FlutterError(code: "no_presenter", message: "当前无法打开分享界面", details: nil))
        return
      }
      let controller = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
      if let popover = controller.popoverPresentationController {
        popover.sourceView = presenter.view
        popover.sourceRect = CGRect(
          x: presenter.view.bounds.midX,
          y: presenter.view.bounds.midY,
          width: 1,
          height: 1
        )
        popover.permittedArrowDirections = []
      }
      presenter.present(controller, animated: true) {
        result(nil)
      }
    }
  }

  private func handleExportLogSnapshot(
    sourcePath: String,
    length: Int64,
    tailPath: String?,
    fileName: String,
    warningPrefix: String,
    result: @escaping FlutterResult
  ) {
    let validName = fileName.range(
      of: "^XMPlus-[A-Za-z0-9_-]+\\.log$",
      options: .regularExpression
    ) != nil
    guard validName, length >= 0 else {
      result(FlutterError(code: "invalid_args", message: "日志文件名或长度无效", details: nil))
      return
    }

    DispatchQueue.global(qos: .userInitiated).async {
      let fm = FileManager.default
      let tempDir = fm.temporaryDirectory.appendingPathComponent(
        "xmplus-log-export-\(UUID().uuidString)",
        isDirectory: true
      )
      let destURL = tempDir.appendingPathComponent(fileName)
      do {
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        fm.createFile(atPath: destURL.path, contents: nil)
        let output = try FileHandle(forWritingTo: destURL)
        defer { try? output.close() }

        if !warningPrefix.isEmpty, let data = warningPrefix.data(using: .utf8) {
          try Self.writeAll(data, to: output)
        }
        try Self.copyPrefix(fromPath: sourcePath, limit: length, to: output)
        if let tailPath, !tailPath.isEmpty {
          try Self.copyPrefix(fromPath: tailPath, limit: Int64.max, to: output)
        }
      } catch {
        try? fm.removeItem(at: tempDir)
        DispatchQueue.main.async {
          result(FlutterError(code: "log_export_failed", message: error.localizedDescription, details: nil))
        }
        return
      }

      DispatchQueue.main.async {
        guard let presenter = Self.topViewController() else {
          try? fm.removeItem(at: tempDir)
          result(FlutterError(code: "no_presenter", message: "当前无法打开分享界面", details: nil))
          return
        }
        let controller = UIActivityViewController(activityItems: [destURL], applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
          popover.sourceView = presenter.view
          popover.sourceRect = CGRect(
            x: presenter.view.bounds.midX,
            y: presenter.view.bounds.midY,
            width: 1,
            height: 1
          )
          popover.permittedArrowDirections = []
        }
        var replied = false
        controller.completionWithItemsHandler = { _, completed, _, activityError in
          try? fm.removeItem(at: tempDir)
          guard !replied else { return }
          replied = true
          if let activityError, !completed {
            result(FlutterError(code: "log_export_failed", message: activityError.localizedDescription, details: nil))
          } else {
            result(completed ? destURL.absoluteString : nil)
          }
        }
        presenter.present(controller, animated: true)
      }
    }
  }

  private func isHashCancelled(_ id: String) -> Bool {
    hashLock.lock()
    defer { hashLock.unlock() }
    return hashJobs[id] ?? true
  }

  private func handleHash(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let args = call.arguments as? [String: Any],
          let id = args["id"] as? String else {
      result(FlutterError(code: "media_hash", message: "Missing hash job ID", details: nil))
      return
    }
    if call.method == "cancel" {
      hashLock.lock()
      if hashJobs[id] != nil {
        hashJobs[id] = true
      }
      hashLock.unlock()
      result(nil)
      return
    }
    guard call.method == "file" || call.method == "bytes" else {
      result(FlutterMethodNotImplemented)
      return
    }

    hashLock.lock()
    hashJobs[id] = false
    hashLock.unlock()

    let method = call.method
    let path = args["path"] as? String
    let typedBytes = args["bytes"] as? FlutterStandardTypedData

    hashQueue.addOperation { [weak self] in
      guard let self else {
        DispatchQueue.main.async {
          result(FlutterError(code: "media_hash", message: "Hash cancelled", details: nil))
        }
        return
      }
      defer {
        self.hashLock.lock()
        self.hashJobs.removeValue(forKey: id)
        self.hashLock.unlock()
      }
      let finishError: (String) -> Void = { message in
        DispatchQueue.main.async {
          result(FlutterError(code: "media_hash", message: message, details: nil))
        }
      }
      do {
        if self.isHashCancelled(id) {
          finishError("Hash cancelled")
          return
        }
        if method == "file" {
          guard let path, path.hasPrefix("/") else {
            finishError("Hash source must be a file")
            return
          }
          var isDir: ObjCBool = false
          guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir),
                !isDir.boolValue else {
            finishError("Hash source must be a file")
            return
          }
          let input = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
          defer { try? input.close() }
          var hasher = SHA256()
          let chunkSize = 64 * 1024
          var cancelled = false
          while true {
            if self.isHashCancelled(id) {
              cancelled = true
              break
            }
            let chunk: Data? = try autoreleasepool {
              try input.read(upToCount: chunkSize)
            }
            guard let data = chunk, !data.isEmpty else {
              break
            }
            hasher.update(data: data)
          }
          if cancelled || self.isHashCancelled(id) {
            finishError("Hash cancelled")
            return
          }
          let digest = hasher.finalize()
          let value = digest.map { String(format: "%02x", $0) }.joined()
          DispatchQueue.main.async {
            result(value)
          }
        } else {
          guard let typedBytes else {
            finishError("Missing hash bytes")
            return
          }
          let data = typedBytes.data
          guard data.count <= 1024 * 1024 else {
            finishError("Hash block exceeds one MiB")
            return
          }
          if self.isHashCancelled(id) {
            finishError("Hash cancelled")
            return
          }
          let digest = SHA256.hash(data: data)
          let value = digest.map { String(format: "%02x", $0) }.joined()
          DispatchQueue.main.async {
            result(value)
          }
        }
      } catch {
        finishError(error.localizedDescription)
      }
    }
  }

  private static func writeAll(_ data: Data, to handle: FileHandle) throws {
    if #available(iOS 13.4, *) {
      try handle.write(contentsOf: data)
    } else {
      handle.write(data)
    }
  }

  private static func copyPrefix(fromPath path: String, limit: Int64, to output: FileHandle) throws {
    guard limit > 0 else { return }
    let input = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
    defer { try? input.close() }
    var remaining = limit
    let chunkSize = 64 * 1024
    while remaining > 0 {
      let toRead = Int(min(Int64(chunkSize), remaining))
      let data: Data
      if #available(iOS 13.4, *) {
        data = try input.read(upToCount: toRead) ?? Data()
      } else {
        data = input.readData(ofLength: toRead)
      }
      if data.isEmpty { break }
      try writeAll(data, to: output)
      remaining -= Int64(data.count)
    }
  }

  private static func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let windows = scenes.flatMap { $0.windows }
    let keyWindow = windows.first(where: { $0.isKeyWindow }) ?? windows.first
    var current = keyWindow?.rootViewController
    while let presented = current?.presentedViewController {
      current = presented
    }
    return current
  }
}
