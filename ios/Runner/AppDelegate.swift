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
