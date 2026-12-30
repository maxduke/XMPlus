final class IosAudioHandler: NSObject, FlutterStreamHandler {
  private static let methodChannelName = "teikengstudio.xmplus/audio"
  private static let eventChannelName = "teikengstudio.xmplus/audio-events"

  private var player = AVPlayer()
  private var volumeLevel: Float = 1
  private var needsRebuild = false
  private var eventSink: FlutterEventSink?
  private var observations = [NSKeyValueObservation]()
  private var itemObservations = [NSKeyValueObservation]()
  private var notifications = [NSObjectProtocol]()
  private var itemNotifications = [NSObjectProtocol]()
  private var timeToken: Any?
  private var epoch = 0
  private var speed: Float = 1
  private var wantsPlayback = false
  private var interrupted = false
  private var completed = false
  private var startPosition: Double?
  private var pendingSeekPosition: Double?
  private var motion = 0
  private var seeking = false
  private var itemFailed = false
  private var loadingTimeout: DispatchWorkItem?
  private var interruptionRetry: DispatchWorkItem?
  private var ownsSession = false

  init(messenger: FlutterBinaryMessenger) {
    super.init()
    let methodChannel = FlutterMethodChannel(
      name: Self.methodChannelName,
      binaryMessenger: messenger
    )
    methodChannel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.handle(call, result: result)
    }
    let eventChannel = FlutterEventChannel(
      name: Self.eventChannelName,
      binaryMessenger: messenger
    )
    eventChannel.setStreamHandler(self)

    attachPlayerObservers()

    let center = NotificationCenter.default
    notifications.append(
      center.addObserver(
        forName: AVAudioSession.mediaServicesWereResetNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        guard let self else {
          return
        }
        self.ownsSession = false
        self.interruptionRetry?.cancel()
        self.interruptionRetry = nil
        self.interrupted = false
        let hadItem = self.player.currentItem != nil
        self.reset(deactivate: false)
        self.rebuildPlayer()
        if hadItem {
          self.emit(error: "系统音频服务已重置，请重试", detail: "mediaServicesWereReset")
        }
      }
    )
    notifications.append(
      center.addObserver(
        forName: AVAudioSession.interruptionNotification,
        object: nil,
        queue: .main
      ) { [weak self] notice in
        self?.handleInterruption(notice)
      }
    )
    notifications.append(
      center.addObserver(
        forName: AVAudioSession.routeChangeNotification,
        object: nil,
        queue: .main
      ) { [weak self] notice in
        guard let reason = notice.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else {
          return
        }
        self?.interruptionRetry?.cancel()
        self?.interruptionRetry = nil
        self?.pause(deactivate: true)
      }
    )
  }

  deinit {
    loadingTimeout?.cancel()
    interruptionRetry?.cancel()
    if let timeToken {
      player.removeTimeObserver(timeToken)
    }
    for token in itemNotifications {
      NotificationCenter.default.removeObserver(token)
    }
    for token in notifications {
      NotificationCenter.default.removeObserver(token)
    }
  }

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    eventSink = events
    emit()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    eventSink = nil
    return nil
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "open":
      guard let args = call.arguments as? [String: Any],
            let address = args["uri"] as? String,
            let url = URL(string: address),
            Self.isLocal(url),
            let id = args["epoch"] as? Int,
            let position = (args["start"] as? NSNumber)?.doubleValue,
            position.isFinite,
            position >= 0 else {
        result(FlutterError(code: "bad_source", message: "音频来源无效", details: nil))
        return
      }
      open(url, epoch: id, position: position)
      emit()
      result(nil)

    case "play":
      interruptionRetry?.cancel()
      interruptionRetry = nil
      interrupted = false
      wantsPlayback = true
      if !activateSession() {
        wantsPlayback = false
        player.pause()
        releaseSession()
        emit()
        result("focusDenied")
        return
      }
      startIfReady()
      emit()
      result("started")

    case "pause":
      let retainFocus = (call.arguments as? Bool) == true
      interruptionRetry?.cancel()
      interruptionRetry = nil
      pause(deactivate: !retainFocus)
      result(nil)

    case "stop":
      let retainFocus = (call.arguments as? Bool) == true
      interruptionRetry?.cancel()
      interruptionRetry = nil
      reset(deactivate: !retainFocus)
      emit()
      result(nil)

    case "seek":
      guard let value = (call.arguments as? NSNumber)?.doubleValue,
            value.isFinite,
            value >= 0 else {
        result(FlutterError(code: "bad_position", message: "无效播放位置", details: nil))
        return
      }
      if let item = player.currentItem, item.status == .readyToPlay {
        seek(value, item: item)
      } else {
        startPosition = value
        pendingSeekPosition = value
      }
      emit()
      result(nil)

    case "rate":
      guard let value = (call.arguments as? NSNumber)?.doubleValue,
            value.isFinite,
            (0.5...3.0).contains(value) else {
        result(FlutterError(code: "bad_rate", message: "无效播放倍速", details: nil))
        return
      }
      speed = Float(value)
      let shouldApply = player.timeControlStatus == .playing ||
        (wantsPlayback && !interrupted && !seeking && startPosition == nil &&
          !itemFailed && !completed && player.currentItem?.status == .readyToPlay)
      if shouldApply {
        player.playImmediately(atRate: speed)
      }
      result(nil)

    case "volume":
      guard let value = (call.arguments as? NSNumber)?.doubleValue,
            value.isFinite,
            (0.0...1.0).contains(value) else {
        result(FlutterError(code: "bad_volume", message: "无效音量", details: nil))
        return
      }
      volumeLevel = Float(value)
      player.volume = volumeLevel
      result(nil)

    case "close":
      loadingTimeout?.cancel()
      loadingTimeout = nil
      interruptionRetry?.cancel()
      interruptionRetry = nil
      reset(deactivate: true)
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func isLocal(_ url: URL) -> Bool {
    guard url.user == nil,
          url.password == nil,
          url.query == nil,
          url.fragment == nil else {
      return false
    }
    return (url.isFileURL && (url.host ?? "").isEmpty) ||
      (url.scheme == "http" && url.host == "127.0.0.1" && url.port != nil)
  }

  private func open(_ url: URL, epoch: Int, position: Double) {
    // Keep audio session active across episode transitions so locked-screen
    // background playback continues seamlessly to the next track.
    reset(deactivate: false)
    if needsRebuild || player.status == .failed {
      rebuildPlayer()
    }
    self.epoch = epoch
    startPosition = position > 0 ? position : nil
    pendingSeekPosition = startPosition
    let item = AVPlayerItem(url: url)
    player.replaceCurrentItem(with: item)
    itemObservations = [
      item.observe(\.status, options: [.initial, .new]) { [weak self, weak item] _, _ in
        DispatchQueue.main.async {
          if let item {
            self?.ready(item)
          }
        }
      },
      item.observe(\.duration, options: [.new]) { [weak self, weak item] _, _ in
        DispatchQueue.main.async {
          if let item {
            self?.ready(item)
          }
        }
      },
      item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self, weak item] _, _ in
        DispatchQueue.main.async {
          guard let self, let item, self.player.currentItem === item else {
            return
          }
          if item.isPlaybackLikelyToKeepUp {
            self.startIfReady()
            self.emit()
          }
        }
      },
    ]
    itemNotifications.append(
      NotificationCenter.default.addObserver(
        forName: .AVPlayerItemPlaybackStalled,
        object: item,
        queue: .main
      ) { [weak self, weak item] _ in
        guard let self, let item, self.player.currentItem === item else {
          return
        }
        self.emit()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self, weak item] in
          guard let self, let item, self.player.currentItem === item else {
            return
          }
          if item.isPlaybackLikelyToKeepUp {
            self.startIfReady()
          }
        }
      }
    )
    itemNotifications.append(
      NotificationCenter.default.addObserver(
        forName: .AVPlayerItemDidPlayToEndTime,
        object: item,
        queue: .main
      ) { [weak self, weak item] _ in
        guard let self, let item, self.player.currentItem === item else {
          return
        }
        self.completed = true
        self.wantsPlayback = false
        self.pendingSeekPosition = nil
        self.emit()
      }
    )
    itemNotifications.append(
      NotificationCenter.default.addObserver(
        forName: .AVPlayerItemFailedToPlayToEndTime,
        object: item,
        queue: .main
      ) { [weak self, weak item] notice in
        guard let self, let item, self.player.currentItem === item else {
          return
        }
        let err = notice.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
        self.fail("音频读取中断，请重试", detail: self.describeError(item: item, overrideError: err))
      }
    )
    let timeout = DispatchWorkItem { [weak self, weak item] in
      guard let self, let item, self.player.currentItem === item else {
        return
      }
      self.fail("载入音频超时，请重试", detail: self.describeError(item: item))
    }
    loadingTimeout = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 35, execute: timeout)
  }

  private func ready(_ item: AVPlayerItem) {
    guard player.currentItem === item, !itemFailed else {
      return
    }
    if item.status == .failed {
      fail("载入音频失败", detail: describeError(item: item))
      return
    }
    guard item.status == .readyToPlay else {
      return
    }
    loadingTimeout?.cancel()
    loadingTimeout = nil
    if let start = startPosition {
      startPosition = nil
      seek(start, item: item)
    } else {
      startIfReady()
    }
    emit()
  }

  private func seek(_ seconds: Double, item: AVPlayerItem) {
    completed = false
    seeking = true
    pendingSeekPosition = seconds
    motion += 1
    let revision = motion
    player.pause()
    let target = CMTime(seconds: seconds, preferredTimescale: 600)
    player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item] _ in
      DispatchQueue.main.async {
        guard let self,
              let item,
              self.player.currentItem === item,
              self.motion == revision else {
          return
        }
        self.seeking = false
        self.pendingSeekPosition = nil
        self.startIfReady()
        self.emit()
      }
    }
  }

  private func activateSession() -> Bool {
    do {
      let session = AVAudioSession.sharedInstance()
      if !ownsSession {
        try session.setCategory(.playback, mode: .spokenAudio)
      }
      try session.setActive(true)
      ownsSession = true
      return true
    } catch {
      return false
    }
  }

  private func startIfReady() {
    guard wantsPlayback,
          !interrupted,
          !completed,
          !seeking,
          startPosition == nil,
          !itemFailed,
          loadingTimeout == nil,
          player.currentItem?.status == .readyToPlay else {
      return
    }
    if !ownsSession && !activateSession() {
      wantsPlayback = false
      player.pause()
      releaseSession()
      emit()
      return
    }
    if player.rate != speed {
      player.playImmediately(atRate: speed)
    }
  }

  private func attachPlayerObservers() {
    observations.append(
      player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
        DispatchQueue.main.async {
          self?.emit()
        }
      }
    )
    timeToken = player.addPeriodicTimeObserver(
      forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
      queue: .main
    ) { [weak self] _ in
      self?.emit()
    }
  }

  private func rebuildPlayer() {
    observations.removeAll()
    if let timeToken {
      player.removeTimeObserver(timeToken)
      self.timeToken = nil
    }
    player.replaceCurrentItem(with: nil)
    player = AVPlayer()
    player.volume = volumeLevel
    needsRebuild = false
    attachPlayerObservers()
  }

  private func describeError(item: AVPlayerItem?, overrideError: Error? = nil) -> String {
    var parts = [String]()
    if let err = (overrideError ?? item?.error ?? player.error) as NSError? {
      parts.append("\(err.domain)(\(err.code)): \(err.localizedDescription)")
      if let underlying = err.userInfo[NSUnderlyingErrorKey] as? NSError {
        parts.append("underlying=\(underlying.domain)(\(underlying.code)): \(underlying.localizedDescription)")
      }
    }
    if let event = item?.errorLog()?.events.last {
      let comment = event.errorComment ?? ""
      parts.append("log=\(event.errorDomain)(\(event.errorStatusCode)) \(comment)".trimmingCharacters(in: .whitespaces))
    }
    if parts.isEmpty {
      let itemStatus = item?.status.rawValue ?? -1
      let waiting = player.reasonForWaitingToPlay?.rawValue ?? "none"
      parts.append("playerStatus=\(player.status.rawValue) itemStatus=\(itemStatus) waiting=\(waiting)")
    }
    return parts.joined(separator: "; ")
  }

  private func pause(deactivate: Bool, error: String? = nil, detail: String? = nil) {
    wantsPlayback = false
    player.pause()
    if deactivate {
      releaseSession()
    }
    emit(error: error, detail: detail)
  }

  private func releaseSession() {
    guard ownsSession else {
      return
    }
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    ownsSession = false
  }

  private func reset(deactivate: Bool = true) {
    wantsPlayback = false
    player.pause()
    loadingTimeout?.cancel()
    loadingTimeout = nil
    itemObservations.removeAll()
    for token in itemNotifications {
      NotificationCenter.default.removeObserver(token)
    }
    itemNotifications.removeAll()
    player.replaceCurrentItem(with: nil)
    completed = false
    seeking = false
    itemFailed = false
    startPosition = nil
    pendingSeekPosition = nil
    motion += 1
    if deactivate {
      releaseSession()
    }
  }

  private func handleInterruption(_ notice: Notification) {
    guard let typeValue = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else {
      return
    }
    switch typeValue {
    case AVAudioSession.InterruptionType.began.rawValue:
      interruptionRetry?.cancel()
      interruptionRetry = nil
      interrupted = true
      ownsSession = false
      if #available(iOS 17, *),
         let reasonValue = notice.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt,
         reasonValue == AVAudioSession.InterruptionReason.routeDisconnected.rawValue {
        wantsPlayback = false
      }
      player.pause()
      emit()

    case AVAudioSession.InterruptionType.ended.rawValue:
      guard interrupted else {
        return
      }
      interrupted = false
      let optionValue = notice.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
      let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionValue).contains(.shouldResume)
      if !shouldResume {
        wantsPlayback = false
        emit()
        return
      }
      if wantsPlayback {
        if activateSession() {
          startIfReady()
          emit()
        } else {
          let retry = DispatchWorkItem { [weak self] in
            guard let self else {
              return
            }
            self.interruptionRetry = nil
            guard self.wantsPlayback, !self.interrupted else {
              return
            }
            if self.activateSession() {
              self.startIfReady()
            } else {
              self.wantsPlayback = false
              self.player.pause()
              self.releaseSession()
            }
            self.emit()
          }
          interruptionRetry = retry
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: retry)
        }
      } else {
        emit()
      }

    default:
      return
    }
  }

  private func fail(_ message: String, detail: String? = nil) {
    guard !itemFailed else {
      return
    }
    itemFailed = true
    needsRebuild = true
    loadingTimeout?.cancel()
    loadingTimeout = nil
    pendingSeekPosition = nil
    pause(deactivate: true, error: message, detail: detail)
  }

  private func seconds(_ time: CMTime) -> Double {
    let value = time.seconds
    return value.isFinite && value >= 0 ? value : 0
  }

  private func emit(error: String? = nil, detail: String? = nil) {
    guard let eventSink else {
      return
    }
    let playing = !seeking && !interrupted && !itemFailed && !completed &&
      player.timeControlStatus == .playing && player.rate > 0
    let buffering = wantsPlayback && !interrupted && !playing && !itemFailed && !completed
    let duration = seconds(player.currentItem?.duration ?? .zero)
    let reportedPosition: Double
    if completed && duration > 0 {
      reportedPosition = duration
    } else {
      reportedPosition = pendingSeekPosition ?? startPosition ?? seconds(player.currentTime())
    }
    var state: [String: Any] = [
      "epoch": epoch,
      "playing": playing,
      "buffering": buffering,
      "completed": completed,
      "position": reportedPosition,
      "duration": duration,
    ]
    if let error {
      state["error"] = error
      if let detail {
        state["errorDetail"] = detail
      }
    }
    eventSink(state)
  }
}
