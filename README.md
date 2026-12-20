# Cassette

An audiobook player that looks like a cassette tape, for iPhone, iPad, Mac,
Android, Windows and Linux. One codebase, written in Flutter.

Your books stay yours: Cassette plays files you already have (M4B, M4A,
MP3), keeps your place, bookmarks and notes, and can keep your devices in
step without a company's server in the middle.

> **Status: beta in preparation.** It runs on iOS, macOS and Android and has
> been checked mostly on simulators and a Mac. Windows and Linux build but
> are untested. There are no download links yet; see
> [Getting it](#getting-it).

## What it does

- **Library:** add files or whole folders (as one book or many), with
  covers and chapters read from the files. Sort, search, series, collections.
- **Player:** speed, skip length, sleep timer, chapters, bookmarks with
  colors and notes (exportable), lock screen and media key controls.
- **The cassette:** a drawn cassette with turning reels, on the player and
  in the library, in light and dark.
- **Siri and Shortcuts** on iPhone, iPad and Mac, and a native menu bar on
  the Mac.
- **Audiobookshelf:** stream or download books from your
  [Audiobookshelf](https://www.audiobookshelf.org) servers.
- **Sync, your choice:** through a folder (Dropbox, iCloud Drive,
  Syncthing), or through a [Cassette server](server/README.md), which is
  PocketBase with a few extras and also carries your audio.
- **Box art:** make a cassette-box picture for a book with an image maker
  you choose: Gemini with your own key, your Cassette server, or an image
  server of your own. Nothing is generated unless you ask.
- **Private:** no accounts with us, no tracking, no ads. The app talks only
  to servers you set up.

## Getting it

Builds are not published yet. Until they are you can build it yourself (below).
When there are releases they will be on this page's **Releases** tab.

## Running your own server

Sync between devices is optional. If you want it, see
[server/README.md](server/README.md): one `docker compose up` gets you a
server with HTTPS.

## Building it

You need [Flutter](https://docs.flutter.dev/get-started/install) (stable).

```bash
flutter pub get
dart run build_runner build   # after changing lib/data/database.dart
flutter analyze
tool/test.sh                  # instead of `flutter test`
flutter run -d macos          # or ios, android, windows, linux
```

`tool/test.sh` exists because `flutter test` fails when the project path
contains an apostrophe. It runs the tests from a mirrored copy in that case.
Builds and `flutter run` are unaffected.

Linux needs `libmpv-dev` and GTK 3 (`ninja-build libgtk-3-dev libmpv-dev libsecret-1-dev`).

## Layout

```
lib/
  domain/        models, sorting, auto collections (pure Dart)
  data/          drift database, repository, settings
  library/       importing, exporting, chapter and metadata parsing
  playback/      the player and its controller
  sources/       Audiobookshelf
  sync/          the sync engine, folder and PocketBase backends
  art/           box art makers
  platform/      Siri, Mac menu bar, native channels
  diagnostics/   the log, bug reports, update check
  ui/            screens and the cassette painters
server/          PocketBase migrations and hooks, Docker setup
test/            tests, including a sync convergence test
```

## Bugs and help

In the app: **+ menu, Help and updates, Send bug report**. It makes a text
file with the app and system versions and recent error messages, with
addresses, sign-ins, file names and titles taken out. Read it, then attach it
to an issue here.

## Licence

[MIT](LICENSE).
