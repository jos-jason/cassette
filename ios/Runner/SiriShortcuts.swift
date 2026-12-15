// Siri and the Shortcuts app, on iPhone, iPad and Mac (this file is in
// both Runner projects). The actions are App Intents; playing is done by
// Dart (lib/platform/siri.dart), which also gives the list of books.
//
// The type and parameter names are the Swift app's, so that shortcuts
// made with it keep working after this app replaces it.

import AppIntents
import Foundation

#if os(iOS)
  import Flutter
#else
  import FlutterMacOS
#endif

/// Between the intents and Dart.
@MainActor
enum SiriBridge {
  static let booksKey = "cassette_siri_books"

  private static var channel: FlutterMethodChannel?
  private static var ready = false

  /// Asked before Dart was listening, while the app was opening.
  private static var waiting: (command: [String: Any], since: Date)?

  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "cassette/siri", binaryMessenger: messenger)
    self.channel = channel
    ready = false
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "setBooks":
        let json = (call.arguments as? [String: Any])?["books"] as? String
        UserDefaults.standard.set(json, forKey: booksKey)
        if #available(iOS 16.0, macOS 13.0, *) { AudiobookShortcuts.updateAppShortcutParameters() }
        result(nil)
      case "ready":
        ready = true
        // Only if it was asked just now: nothing should start playing
        // because of something said long ago.
        let held = waiting.flatMap { Date().timeIntervalSince($0.since) < 60 ? $0.command : nil }
        waiting = nil
        result(held)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// Carries out [command] in Dart, returning when it's done. With
  /// [keep] it waits for an app that is still opening; without, an app
  /// that isn't running has nothing to pause or skip.
  static func run(_ command: [String: Any], keep: Bool = false) async {
    guard ready, let channel else {
      if keep { waiting = (command, Date()) }
      return
    }
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      channel.invokeMethod("command", arguments: command) { _ in done.resume() }
    }
  }
}

// MARK: - Books

@available(iOS 16.0, macOS 13.0, *)
struct BookEntity: AppEntity {
  static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Audiobook")
  static var defaultQuery = BookEntityQuery()

  var id: UUID
  var title: String
  var author: String

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(title)", subtitle: author.isEmpty ? nil : "\(author)")
  }
}

@available(iOS 16.0, macOS 13.0, *)
struct BookEntityQuery: EntityStringQuery {
  func entities(for identifiers: [UUID]) async throws -> [BookEntity] {
    books().filter { identifiers.contains($0.id) }
  }

  /// Siri knows by name the books suggested here.
  func suggestedEntities() async throws -> [BookEntity] {
    Array(books().prefix(50))
  }

  func entities(matching string: String) async throws -> [BookEntity] {
    if string.isEmpty { return books() }
    return books().filter {
      $0.title.localizedCaseInsensitiveContains(string) || $0.author.localizedCaseInsensitiveContains(string)
    }
  }

  /// As Dart last listed them, most recent first.
  private func books() -> [BookEntity] {
    guard let data = UserDefaults.standard.string(forKey: "cassette_siri_books")?.data(using: .utf8),
          let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: String]]
    else { return [] }
    return list.compactMap { book in
      guard let id = book["id"].flatMap(UUID.init(uuidString:)), let title = book["title"] else { return nil }
      return BookEntity(id: id, title: title, author: book["author"] ?? "")
    }
  }
}

// MARK: - Actions

@available(iOS 16.0, macOS 13.0, *)
struct PlayAudiobookIntent: AudioPlaybackIntent {
  static var title: LocalizedStringResource = "Play Audiobook"
  static var description = IntentDescription("Plays a specific audiobook from your library")
  static var openAppWhenRun: Bool = true

  @Parameter(title: "Book", description: "The audiobook to play")
  var book: BookEntity

  static var parameterSummary: some ParameterSummary {
    Summary("Play \(\.$book)")
  }

  func perform() async throws -> some IntentResult {
    await SiriBridge.run(["action": "play", "id": book.id.uuidString], keep: true)
    return .result()
  }
}

@available(iOS 16.0, macOS 13.0, *)
struct ResumeAudiobookIntent: AudioPlaybackIntent {
  static var title: LocalizedStringResource = "Resume Audiobook"
  static var description = IntentDescription("Resumes playback of your current audiobook")
  static var openAppWhenRun: Bool = true

  func perform() async throws -> some IntentResult {
    await SiriBridge.run(["action": "resume"], keep: true)
    return .result()
  }
}

@available(iOS 16.0, macOS 13.0, *)
struct PauseAudiobookIntent: AudioPlaybackIntent {
  static var title: LocalizedStringResource = "Pause Audiobook"
  static var description = IntentDescription("Pauses your audiobook")
  static var openAppWhenRun: Bool = false

  func perform() async throws -> some IntentResult {
    await SiriBridge.run(["action": "pause"])
    return .result()
  }
}

@available(iOS 16.0, macOS 13.0, *)
struct SkipForwardIntent: AudioPlaybackIntent {
  static var title: LocalizedStringResource = "Skip Forward in Audiobook"
  static var description = IntentDescription("Skips forward in your audiobook")
  static var openAppWhenRun: Bool = false

  /// Left empty, the app's own skip length.
  @Parameter(title: "Seconds")
  var seconds: Int?

  func perform() async throws -> some IntentResult {
    var command: [String: Any] = ["action": "skipForward"]
    if let seconds { command["seconds"] = seconds }
    await SiriBridge.run(command)
    return .result()
  }
}

@available(iOS 16.0, macOS 13.0, *)
struct SkipBackwardIntent: AudioPlaybackIntent {
  static var title: LocalizedStringResource = "Skip Backward in Audiobook"
  static var description = IntentDescription("Skips backward in your audiobook")
  static var openAppWhenRun: Bool = false

  /// Left empty, the app's own skip length.
  @Parameter(title: "Seconds")
  var seconds: Int?

  func perform() async throws -> some IntentResult {
    var command: [String: Any] = ["action": "skipBackward"]
    if let seconds { command["seconds"] = seconds }
    await SiriBridge.run(command)
    return .result()
  }
}

// MARK: - What Siri listens for

@available(iOS 16.0, macOS 13.0, *)
struct AudiobookShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: ResumeAudiobookIntent(),
      phrases: [
        "Resume my audiobook in \(.applicationName)",
        "Continue my audiobook in \(.applicationName)",
        "Play my audiobook in \(.applicationName)",
      ],
      shortTitle: "Resume Audiobook",
      systemImageName: "book.fill"
    )
    AppShortcut(
      intent: PauseAudiobookIntent(),
      phrases: [
        "Pause my audiobook in \(.applicationName)",
        "Stop my audiobook in \(.applicationName)",
      ],
      shortTitle: "Pause Audiobook",
      systemImageName: "pause.fill"
    )
    AppShortcut(
      intent: SkipForwardIntent(),
      phrases: [
        "Skip forward in \(.applicationName)",
        "Skip ahead in \(.applicationName)",
      ],
      shortTitle: "Skip Forward",
      systemImageName: "goforward.30"
    )
    AppShortcut(
      intent: SkipBackwardIntent(),
      phrases: [
        "Skip back in \(.applicationName)",
        "Go back in \(.applicationName)",
      ],
      shortTitle: "Skip Back",
      systemImageName: "gobackward.30"
    )
    AppShortcut(
      intent: PlayAudiobookIntent(),
      phrases: [
        "Play \(\.$book) in \(.applicationName)",
        "Listen to \(\.$book) in \(.applicationName)",
        "Read \(\.$book) in \(.applicationName)",
      ],
      shortTitle: "Play Audiobook",
      systemImageName: "play.fill"
    )
  }
}
