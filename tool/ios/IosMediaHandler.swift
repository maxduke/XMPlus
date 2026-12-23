final class IosMediaHandler: NSObject {
  private static let channelName = "teikengstudio.xmplus/media"
  private static let maxCoverBytes = 5 * 1024 * 1024

  private let workQueue = DispatchQueue(
    label: "teikengstudio.xmplus.media",
    qos: .utility,
    attributes: .concurrent
  )

  init(messenger: FlutterBinaryMessenger) {
    super.init()
    let channel = FlutterMethodChannel(
      name: Self.channelName,
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let respond: FlutterResult = { value in
      DispatchQueue.main.async {
        result(value)
      }
    }
    switch call.method {
    case "probe":
      guard let args = call.arguments as? [String: Any],
            let path = args["path"] as? String,
            Self.isValidPath(path) else {
        respond(FlutterError(code: "media_probe", message: "本机音频路径无效", details: nil))
        return
      }
      workQueue.async {
        do {
          respond(try self.probe(URL(fileURLWithPath: path)))
        } catch {
          respond(FlutterError(code: "media_probe", message: "无法识别本机音频", details: error.localizedDescription))
        }
      }

    case "exportM4a":
      guard let args = call.arguments as? [String: Any],
            let sourcePath = args["sourcePath"] as? String,
            Self.isValidPath(sourcePath),
            let targetPath = args["targetPath"] as? String,
            Self.isValidPath(targetPath),
            targetPath.lowercased().hasSuffix(".m4a"),
            let tags = args["tags"] as? [String: String] else {
        respond(FlutterError(code: "media_output", message: "音频处理路径无效", details: nil))
        return
      }
      let passthrough = (args["passthrough"] as? Bool) ?? false
      let coverPath = args["coverPath"] as? String
      if let coverPath, !coverPath.isEmpty, !Self.isValidPath(coverPath) {
        respond(FlutterError(code: "media_output", message: "封面路径无效", details: nil))
        return
      }
      workQueue.async {
        self.exportM4a(
          source: URL(fileURLWithPath: sourcePath),
          output: URL(fileURLWithPath: targetPath),
          tags: tags,
          passthrough: passthrough,
          coverPath: coverPath,
          respond: respond
        )
      }

    default:
      respond(FlutterMethodNotImplemented)
    }
  }

  private static func isValidPath(_ path: String) -> Bool {
    return path.hasPrefix("/") && !path.contains("\0")
  }

  private func probe(_ url: URL) throws -> [String: Any] {
    var audio: AudioFileID?
    guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &audio) == noErr,
          let audio else {
      throw CocoaError(.fileReadCorruptFile)
    }
    defer {
      AudioFileClose(audio)
    }

    var info = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout.size(ofValue: info))
    guard AudioFileGetProperty(audio, kAudioFilePropertyDataFormat, &size, &info) == noErr,
          info.mSampleRate > 0,
          info.mChannelsPerFrame > 0 else {
      throw CocoaError(.fileReadCorruptFile)
    }

    var fileType: AudioFileTypeID = 0
    size = UInt32(MemoryLayout.size(ofValue: fileType))
    guard AudioFileGetProperty(audio, kAudioFilePropertyFileFormat, &size, &fileType) == noErr else {
      throw CocoaError(.fileReadCorruptFile)
    }

    var duration = 0.0
    size = UInt32(MemoryLayout.size(ofValue: duration))
    let gotDuration = AudioFileGetProperty(
      audio,
      kAudioFilePropertyEstimatedDuration,
      &size,
      &duration
    ) == noErr
    if !gotDuration || !duration.isFinite || duration <= 0 {
      let asset = AVURLAsset(url: url)
      let fallback = asset.duration.seconds
      if fallback.isFinite && fallback > 0 {
        duration = fallback
      }
    }
    guard duration.isFinite && duration > 0 else {
      throw CocoaError(.fileReadCorruptFile)
    }

    let ext: String
    switch fileType {
    case kAudioFileMP3Type:
      ext = "mp3"
    case kAudioFileM4AType, kAudioFileMPEG4Type:
      ext = "m4a"
    case kAudioFileAAC_ADTSType:
      ext = "aac"
    case kAudioFileFLACType:
      ext = "flac"
    case kAudioFileWAVEType:
      ext = "wav"
    default:
      throw CocoaError(.fileReadUnknown)
    }

    return [
      "extension": ext,
      "format": [
        "format_name": ext,
        "duration": String(duration),
      ],
      "streams": [
        [
          "codec_type": "audio",
          "codec_name": ext,
          "sample_rate": String(info.mSampleRate),
          "channels": Int(info.mChannelsPerFrame),
        ],
      ],
    ]
  }

  private func buildMetadata(
    tags: [String: String],
    coverPath: String?
  ) -> (items: [AVMetadataItem], hasCover: Bool) {
    let mapping: [String: AVMetadataIdentifier] = [
      "title": .commonIdentifierTitle,
      "album": .commonIdentifierAlbumName,
      "artist": .commonIdentifierArtist,
      "album_artist": .iTunesMetadataAlbumArtist,
      "description": .commonIdentifierDescription,
      "genre": .iTunesMetadataUserGenre,
      "comment": .iTunesMetadataUserComment,
      "date": .iTunesMetadataReleaseDate,
    ]
    var items: [AVMetadataItem] = []
    var hasCover = false
    for (key, value) in tags {
      guard let identifier = mapping[key], !value.isEmpty else {
        continue
      }
      let item = AVMutableMetadataItem()
      item.identifier = identifier
      item.value = value as NSString
      items.append(item)
    }

    if let coverPath,
       !coverPath.isEmpty,
       let raw = try? Data(contentsOf: URL(fileURLWithPath: coverPath)),
       !raw.isEmpty,
       raw.count <= Self.maxCoverBytes {
      let bytes = [UInt8](raw.prefix(8))
      let artwork: (Data, String)?
      if bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
        artwork = (raw, kCMMetadataBaseDataType_JPEG as String)
      } else if bytes.count >= 4 &&
                  bytes[0] == 0x89 &&
                  bytes[1] == 0x50 &&
                  bytes[2] == 0x4E &&
                  bytes[3] == 0x47 {
        artwork = (raw, kCMMetadataBaseDataType_PNG as String)
      } else if let image = UIImage(data: raw),
                let jpeg = image.jpegData(compressionQuality: 0.9),
                jpeg.count <= Self.maxCoverBytes {
        artwork = (jpeg, kCMMetadataBaseDataType_JPEG as String)
      } else {
        artwork = nil
      }
      if let (data, dataType) = artwork {
        let item = AVMutableMetadataItem()
        item.keySpace = .iTunes
        item.key = AVMetadataKey.iTunesMetadataKeyCoverArt.rawValue as NSString
        item.dataType = dataType
        item.value = data as NSData
        items.append(item)
        hasCover = true
      }
    }
    return (items, hasCover)
  }

  private func hasArtwork(at url: URL) -> Bool {
    let asset = AVURLAsset(url: url)
    let items = asset.metadata(forFormat: .iTunesMetadata)
    return items.contains { item in
      item.identifier == .iTunesMetadataCoverArt ||
        item.commonKey == .commonKeyArtwork
    }
  }

  private func runExport(
    asset: AVURLAsset,
    output: URL,
    preset: String,
    metadata: [AVMetadataItem],
    completion: @escaping (Bool, Error?) -> Void
  ) {
    try? FileManager.default.removeItem(at: output)
    guard let session = AVAssetExportSession(asset: asset, presetName: preset),
          session.supportedFileTypes.contains(.m4a) else {
      completion(false, nil)
      return
    }
    session.outputFileType = .m4a
    session.outputURL = output
    if !metadata.isEmpty {
      session.metadata = metadata
    }
    session.exportAsynchronously {
      if session.status == .completed {
        completion(true, nil)
      } else {
        try? FileManager.default.removeItem(at: output)
        completion(false, session.error)
      }
    }
  }

  private func exportM4a(
    source: URL,
    output: URL,
    tags: [String: String],
    passthrough: Bool,
    coverPath: String?,
    respond: @escaping FlutterResult
  ) {
    let asset = AVURLAsset(url: source)
    let built = buildMetadata(tags: tags, coverPath: coverPath)
    let metadata = built.items
    let hasCover = built.hasCover
    if passthrough {
      runExport(
        asset: asset,
        output: output,
        preset: AVAssetExportPresetPassthrough,
        metadata: metadata
      ) { ok, _ in
        if ok && (!hasCover || self.hasArtwork(at: output)) {
          respond(nil)
          return
        }
        self.runExport(
          asset: asset,
          output: output,
          preset: AVAssetExportPresetAppleM4A,
          metadata: metadata
        ) { fallbackOk, error in
          if fallbackOk {
            respond(nil)
          } else {
            respond(
              FlutterError(
                code: "media_encode",
                message: "音频转码失败，已保留下载缓存",
                details: error?.localizedDescription
              )
            )
          }
        }
      }
    } else {
      runExport(
        asset: asset,
        output: output,
        preset: AVAssetExportPresetAppleM4A,
        metadata: metadata
      ) { ok, error in
        if ok {
          respond(nil)
        } else {
          respond(
            FlutterError(
              code: "media_encode",
              message: "音频转码失败，已保留下载缓存",
              details: error?.localizedDescription
            )
          )
        }
      }
    }
  }
}
