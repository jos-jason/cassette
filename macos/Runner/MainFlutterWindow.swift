import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    CassetteFiles.register(messenger: flutterViewController.engine.binaryMessenger)
    SiriBridge.register(messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }
}

/// Security-scoped bookmarks for "link in place" (D1). The sandbox only
/// lets the app read a file the user picked until the app quits; a
/// bookmark saved now gets that access back on later launches, and also
/// follows the file if it's moved or renamed.
enum CassetteFiles {
  /// Files currently being accessed, so each is started only once.
  private static var accessing = Set<String>()

  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "cassette/files", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "createBookmark":
        guard let path = args["path"] as? String else { return result(argsError) }
        do {
          // Linked audio is only read; the sync folder is written too.
          let writable = args["writable"] as? Bool ?? false
          let data = try URL(fileURLWithPath: path).bookmarkData(
            options: writable ? [.withSecurityScope] : [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil, relativeTo: nil)
          result(data.base64EncodedString())
        } catch {
          result(FlutterError(code: "bookmark", message: error.localizedDescription, details: nil))
        }
      case "resolveBookmark":
        guard let b64 = args["bookmark"] as? String, let data = Data(base64Encoded: b64) else { return result(argsError) }
        do {
          var stale = false
          let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope],
                            relativeTo: nil, bookmarkDataIsStale: &stale)
          var ok = accessing.contains(url.path)
          if !ok {
            ok = url.startAccessingSecurityScopedResource()
            if ok { accessing.insert(url.path) }
          }
          // A stale bookmark still worked but should be saved again.
          var fresh: String? = nil
          if stale, ok {
            let writable = args["writable"] as? Bool ?? false
            fresh = try? url.bookmarkData(options: writable ? [.withSecurityScope] : [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                          includingResourceValuesForKeys: nil, relativeTo: nil).base64EncodedString()
          }
          result(["path": url.path, "accessible": ok, "bookmark": fresh as Any])
        } catch {
          result(FlutterError(code: "resolve", message: error.localizedDescription, details: nil))
        }
      case "setAppIcon":
        // The Dock only, while running; Finder keeps the built-in icon.
        let png = (call.arguments as? [String: Any])?["png"] as? FlutterStandardTypedData
        NSApplication.shared.applicationIconImage = png.flatMap { NSImage(data: $0.data) }
        result(nil)
      case "pickExports":
        // One panel for files and folders: with both allowed, a `.casset`
        // folder package (which Finder treats as a single item) can be
        // chosen, and so can a `.cassette` or `.zip` file. The originals
        // are returned, not copies; the sandbox lets the app read them
        // until it quits.
        DispatchQueue.main.async {
          let panel = NSOpenPanel()
          panel.title = "Choose a Cassette export"
          panel.message = "Choose a .cassette or .zip file, or a .casset folder from the old app."
          panel.canChooseFiles = true
          panel.canChooseDirectories = true
          panel.allowsMultipleSelection = true
          panel.treatsFilePackagesAsDirectories = false
          panel.begin { response in
            result(response == .OK ? panel.urls.map { $0.path } : [String]())
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static let argsError = FlutterError(code: "args", message: "missing argument", details: nil)
}
