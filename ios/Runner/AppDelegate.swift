import Flutter
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "CassetteFiles") {
      CassetteFiles.register(messenger: registrar.messenger())
    }
  }
}

/// File-system calls Dart can't make (lib/platform/native_files.dart).
enum CassetteFiles {
  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "cassette/files", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "excludeFromBackup":
        // Copied audiobooks can be gigabytes; they shouldn't fill the
        // user's iCloud backup. Excluding the folder covers its contents.
        guard let path = (call.arguments as? [String: Any])?["path"] as? String else {
          result(FlutterError(code: "args", message: "path missing", details: nil))
          return
        }
        var url = URL(fileURLWithPath: path, isDirectory: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
          try url.setResourceValues(values)
          result(nil)
        } catch {
          result(FlutterError(code: "exclude", message: error.localizedDescription, details: nil))
        }
      case "pickExports":
        ExportPicker.present(result: result)
      case "legacyLibrary":
        result(LegacyLibrary.read())
      case "copyLegacyFile":
        guard let args = call.arguments as? [String: Any], let from = args["from"] as? String, let to = args["to"] as? String else {
          result(FlutterError(code: "args", message: "from or to missing", details: nil))
          return
        }
        LegacyLibrary.copy(from: from, to: to, result: result)
      case "finishLegacyLibrary":
        LegacyLibrary.finish(archive: (call.arguments as? [String: Any])?["archive"] as? Bool ?? false)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}

/// Chooses Cassette exports: this app's `.cassette` zips, plain zips, and
/// the Swift app's `.casset` folder packages, which file_picker can't
/// offer (it only asks for types that are plain data). Picks are copied
/// into the app's temporary folder, so they stay readable.
final class ExportPicker: NSObject, UIDocumentPickerDelegate {
  private static var current: ExportPicker?
  private let result: FlutterResult

  private init(result: @escaping FlutterResult) {
    self.result = result
  }

  static func present(result: @escaping FlutterResult) {
    guard current == nil else {
      result(FlutterError(code: "busy", message: "A picker is already open", details: nil))
      return
    }
    let types: [UTType] = [
      UTType(exportedAs: "Babymechanical.cassette.export", conformingTo: .zip),
      UTType(importedAs: "com.casset.book-export", conformingTo: .package),
      .zip,
    ]
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
    picker.allowsMultipleSelection = true
    let delegate = ExportPicker(result: result)
    picker.delegate = delegate
    current = delegate
    guard let root = UIApplication.shared.connectedScenes
      .compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController }).first
    else {
      current = nil
      result(FlutterError(code: "window", message: "No window to show the picker in", details: nil))
      return
    }
    var top = root
    while let presented = top.presentedViewController { top = presented }
    top.present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    finish(urls.map(\.path))
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finish([])
  }

  private func finish(_ paths: [String]) {
    result(paths)
    ExportPicker.current = nil
  }
}

/// The Swift app's library, found when this app is installed over it as
/// an update (same bundle ID, so the same container and UserDefaults).
/// Dart does the converting (lib/library/legacy/); this only reads what
/// Dart can't: UserDefaults, and the old app's file bookmarks, which only
/// this bundle ID can resolve.
enum LegacyLibrary {
  static let libraryKey = "casset_library"
  static let groupsKey = "casset_groups"
  static let settingKeys = [
    "casset_sort_preference", "appAppearance", "skipDuration", "playbackSpeed", "cassetteMode",
    "showCoverOnCassette", "showChapterTicker", "useSimpleLibrary", "colorIntensity",
  ]

  /// Files outside the container, open for reading until [finish].
  private static var accessed: [URL] = []

  /// Nil when there's no old library (a fresh install, or already
  /// brought in). Otherwise the raw JSON, plus where each book's audio is.
  static func read() -> [String: Any]? {
    let defaults = UserDefaults.standard
    guard let data = defaults.data(forKey: libraryKey), let json = String(data: data, encoding: .utf8) else { return nil }
    finish(archive: false)
    let fm = FileManager.default
    let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    var audio: [String: Any] = [:]
    if let books = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
      for book in books {
        guard let id = book["id"] as? String, let encoded = book["bookmarkData"] as? String,
              let bookmark = Data(base64Encoded: encoded) else { continue }
        audio[id] = locate(bookmark, docs: docs)
      }
    }
    var settings: [String: Any] = [:]
    for key in settingKeys {
      if let value = defaults.object(forKey: key) { settings[key] = value }
    }
    var out: [String: Any] = ["library": json, "documents": docs.path, "audio": audio, "settings": settings]
    if let groups = defaults.data(forKey: groupsKey).flatMap({ String(data: $0, encoding: .utf8) }) { out["groups"] = groups }
    let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    if let pending = try? String(contentsOf: support.appendingPathComponent("pending_playback_position.json"), encoding: .utf8) {
      out["pending"] = pending
    }
    if let free = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
      .volumeAvailableCapacityForImportantUsage {
      out["freeBytes"] = Int(free)
    }
    return out
  }

  /// Where a book's audio is now. A file the old app copied into its
  /// Documents folder may have a bookmark to the container's old path
  /// (the path changes with updates), so it's also looked for by name.
  private static func locate(_ bookmark: Data, docs: URL) -> [String: Any] {
    let fm = FileManager.default
    var stale = false
    if let url = try? URL(resolvingBookmarkData: bookmark, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale) {
      let scoped = url.startAccessingSecurityScopedResource()
      if fm.fileExists(atPath: url.path) {
        if scoped { accessed.append(url) }
        return entry(url)
      }
      if scoped { url.stopAccessingSecurityScopedResource() }
    }
    // The path the bookmark was made with: for the old app's own copies
    // (`Documents/ImportedAudio/<id>.<ext>`), the same place under today's
    // Documents folder.
    let saved = URL.resourceValues(forKeys: [.nameKey, .pathKey], fromBookmarkData: bookmark)
    guard let name = saved?.name else { return [:] }
    var candidates: [URL] = []
    if let path = saved?.path, let range = path.range(of: "/Documents/") {
      candidates.append(docs.appendingPathComponent(String(path[range.upperBound...])))
    }
    candidates.append(docs.appendingPathComponent("ImportedAudio").appendingPathComponent(name))
    candidates.append(docs.appendingPathComponent(name))
    for url in candidates where fm.fileExists(atPath: url.path) {
      return entry(url)
    }
    return ["name": name]
  }

  private static func entry(_ url: URL) -> [String: Any] {
    let values = try? url.resourceValues(forKeys: [.fileSizeKey, .totalFileSizeKey])
    let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
    return [
      "path": url.path,
      "name": url.lastPathComponent,
      "size": values?.fileSize ?? values?.totalFileSize ?? 0,
      "inContainer": url.resolvingSymlinksInPath().path.hasPrefix(home),
    ]
  }

  /// Copies off the main thread. File coordination downloads a file that's
  /// only in iCloud Drive; inside the container the copy is an APFS clone,
  /// which is instant and takes no extra space.
  static func copy(from: String, to: String, result: @escaping FlutterResult) {
    DispatchQueue.global(qos: .userInitiated).async {
      let source = URL(fileURLWithPath: from), dest = URL(fileURLWithPath: to)
      var coordinationError: NSError?
      var copyError: Error?
      NSFileCoordinator().coordinate(readingItemAt: source, options: [.withoutChanges], error: &coordinationError) { url in
        do {
          if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
          try FileManager.default.copyItem(at: url, to: dest)
        } catch {
          copyError = error
        }
      }
      DispatchQueue.main.async {
        if let error = coordinationError ?? copyError {
          result(FlutterError(code: "copy", message: error.localizedDescription, details: nil))
        } else {
          result(nil)
        }
      }
    }
  }

  /// Closes the files, and with [archive] moves the old library aside
  /// (renamed, never deleted) so it isn't brought in again.
  static func finish(archive: Bool) {
    for url in accessed { url.stopAccessingSecurityScopedResource() }
    accessed = []
    guard archive else { return }
    let defaults = UserDefaults.standard
    for key in [libraryKey, groupsKey] {
      guard let value = defaults.object(forKey: key) else { continue }
      defaults.set(value, forKey: "legacy_backup_\(key)")
      defaults.removeObject(forKey: key)
    }
  }
}
