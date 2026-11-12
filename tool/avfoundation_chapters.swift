// Prints the chapters AVFoundation finds in audio files, as JSON lines.
//
// This is the reference for the Dart chapter parser (plan, spike S2): it
// uses the same calls as the SwiftUI app's `AudioPlayerManager.loadChapters`,
// so its output is "what the current app shows".
//
// Usage: swift tool/avfoundation_chapters.swift FILE...
// Output, one line per file:
//   {"file": "...", "duration": 1234.5, "chapters": [{"title": "...", "start": 0.0}, ...]}

import AVFoundation
import Foundation

struct Chapter: Encodable { let title: String; let start: Double }
struct Result: Encodable { let file: String; let duration: Double; let chapters: [Chapter]; let error: String? }

func chapters(of url: URL) async -> Result {
    let asset = AVURLAsset(url: url)
    let duration = (try? await asset.load(.duration).seconds) ?? 0
    guard let locales = try? await asset.load(.availableChapterLocales), !locales.isEmpty else {
        return Result(file: url.path, duration: duration, chapters: [], error: nil)
    }
    var found: [Chapter] = []
    for locale in locales {
        guard let groups = try? await asset.loadChapterMetadataGroups(
            withTitleLocale: locale,
            containingItemsWithCommonKeys: [.commonKeyTitle]
        ) else { continue }
        for group in groups {
            let title = (try? await group.items.first?.load(.stringValue)) ?? "Chapter"
            found.append(Chapter(title: title ?? "Chapter", start: group.timeRange.start.seconds))
        }
        break
    }
    return Result(file: url.path, duration: duration,
                  chapters: found.sorted { $0.start < $1.start }, error: nil)
}

let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
for path in CommandLine.arguments.dropFirst() {
    let result = await chapters(of: URL(fileURLWithPath: path))
    print(String(data: try! encoder.encode(result), encoding: .utf8)!)
}
