# Cassette (cross-platform)

The Flutter version of Cassette, the audiobook player, for iOS, Android,
macOS, Windows and Linux. The full plan, decisions and phases are in
`CROSS_PLATFORM_PLAN.md` in the SwiftUI repo (`../Cassette`).

## Status

Phase 1 (foundation): domain models, SQLite database with sync columns,
hybrid logical clock, file fingerprints, settings, and a placeholder
library screen. No importing or playback yet.

## Layout

```
lib/
  domain/        models, sorting, auto collections (pure Dart)
  data/          drift database, repository, settings
  media/         fingerprints; chapter + metadata parsers next
  playback/      player (Phase 3)
  sync/engine/   hybrid logical clock; sync engine (Phase 6)
  ui/            screens and the cassette painters (Phase 4)
  platform/      native channels (Siri, desktop extras)
server/          PocketBase setup (Phase 7)
tool/test.sh     test runner (see below)
```

## Working on it

```bash
flutter pub get
dart run build_runner build   # after changing lib/data/database.dart
flutter analyze
tool/test.sh                  # instead of `flutter test`
flutter run -d macos
```

`tool/test.sh` exists because `flutter test` fails when the project path
contains an apostrophe (as in `jj's files`). It runs the tests from a
mirrored copy in that case. Builds and `flutter run` are unaffected.

## Notes

- Bundle ID is `Babymechanical.cassette`, different from the SwiftUI app's
  `Babymechanical.Casset`, so both can be installed side by side during
  development. Phase 5 decides whether to switch to the old ID for
  in-place migration.
- Settings keys match the SwiftUI app's `UserDefaults` keys where one
  existed, to make migration simpler.
