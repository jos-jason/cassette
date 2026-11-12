// Prints the metadata AVFoundation finds in audio files, as JSON lines.
//
// The reference for the Dart metadata reader (plan, spike S3). Reports the
// same common keys the SwiftUI app's `LibraryManager.extractMetadata` uses
// (artwork, type→genre, artist→author, albumName→title), plus a few more
// the new app wants, and every raw metadata identifier for diagnosis.
//
// Usage: swift tool/avfoundation_metadata.swift FILE...

import AVFoundation
import CryptoKit
import Foundation

struct Art: Encodable { let bytes: Int; let sha256: String }
struct Result: Encodable {
    let file: String
    let common: [String: String]
    let artwork: Art?
    let identifiers: [String]
}

let keys: [AVMetadataKey: String] = [
    .commonKeyTitle: "title",
    .commonKeyArtist: "artist",
    .commonKeyAlbumName: "album",
    .commonKeyType: "genre",
    .commonKeyCreator: "creator",
    .commonKeyAuthor: "author",
    .commonKeyDescription: "description",
    .commonKeyPublisher: "publisher",
    .commonKeyCreationDate: "date",
]

func metadata(of url: URL) async -> Result {
    let asset = AVURLAsset(url: url)
    let items = (try? await asset.load(.metadata)) ?? []
    var common: [String: String] = [:]
    var artwork: Art?
    for item in items {
        guard let key = item.commonKey else { continue }
        if key == .commonKeyArtwork, let data = try? await item.load(.dataValue) {
            // Same rule as the Swift app: the last artwork item wins.
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            artwork = Art(bytes: data.count, sha256: hash)
        } else if let name = keys[key], let value = try? await item.load(.stringValue), !value.isEmpty {
            // Same rule as the Swift app: the last non-empty value wins.
            common[name] = value
        }
    }
    let ids = items.compactMap { $0.identifier?.rawValue }
    return Result(file: url.path, common: common, artwork: artwork, identifiers: ids)
}

let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
for path in CommandLine.arguments.dropFirst() {
    let result = await metadata(of: URL(fileURLWithPath: path))
    print(String(data: try! encoder.encode(result), encoding: .utf8)!)
}
