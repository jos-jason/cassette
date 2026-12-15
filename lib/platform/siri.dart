import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../data/library_repository.dart';
import '../domain/models.dart';
import '../playback/playback_controller.dart';

/// Siri and the Shortcuts app (iPhone, iPad, Mac). The actions themselves
/// are App Intents in Swift (ios/Runner/SiriShortcuts.swift, shared with
/// the Mac); this gives them the list of books to choose from and carries
/// out what they ask.
///
/// The Swift side holds a "play" or "resume" that arrives before [start]
/// (Siri opening a closed app) and hands it over then.
class SiriBridge {
  SiriBridge({required this.controller, required this.repo, this.channel = const MethodChannel('cassette/siri')});

  final PlaybackController controller;
  final LibraryRepository repo;
  final MethodChannel channel;

  StreamSubscription<List<Book>>? _books;
  String? _sent;
  Future<void> _last = Future.value();

  /// Call once the last book is back in the player, so "resume" finds it.
  Future<void> start() async {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'command') await _queue(call.arguments);
      return null;
    });
    _books = repo.watchBooks().listen((books) => unawaited(_publish(books)));
    final waiting = await channel.invokeMethod<Object?>('ready');
    if (waiting != null) await _queue(waiting);
  }

  Future<void> dispose() async {
    channel.setMethodCallHandler(null);
    await _books?.cancel();
  }

  /// Books that can be played here: their audio is on this device, or
  /// they stream from a server. Most recent first, which is also what
  /// Siri suggests.
  static List<Book> playable(List<Book> books) =>
      books.where((b) => b.audioStatus == AudioStatus.local || b.isFromServer).toList()
        ..sort((a, b) => b.lastInteracted.compareTo(a.lastInteracted));

  Future<void> _publish(List<Book> books) async {
    final list = jsonEncode([
      for (final b in playable(books)) {'id': b.id, 'title': b.title, 'author': b.author},
    ]);
    // Playing a book touches the library often; only a changed list matters.
    if (list == _sent) return;
    _sent = list;
    await channel.invokeMethod<void>('setBooks', {'books': list});
  }

  /// One command at a time, in the order asked: "resume" and then "skip"
  /// must not overtake each other.
  Future<void> _queue(Object? command) => _last = _last.then((_) => _run(command)).catchError((Object e) {
    // A book whose audio has gone, or a server that can't be reached:
    // the app shows that when the book is opened by hand.
  });

  Future<void> _run(Object? command) async {
    if (command is! Map) return;
    final seconds = command['seconds'];
    switch (command['action']) {
      case 'play':
        final book = await _find(command['id'] as String?);
        if (book != null) await controller.open(book);
      case 'resume':
        await _resume();
      case 'pause':
        if (controller.isPlaying) await controller.togglePlay();
      case 'skipForward':
        seconds is int ? await controller.skipBy(Duration(seconds: seconds)) : await controller.skipForward();
      case 'skipBackward':
        seconds is int ? await controller.skipBy(Duration(seconds: -seconds)) : await controller.skipBackward();
    }
  }

  /// Siri writes IDs in capitals; books made here have them in lower case.
  Future<Book?> _find(String? id) async {
    if (id == null) return null;
    final wanted = id.toLowerCase();
    return (await repo.watchBooks().first).where((b) => b.id.toLowerCase() == wanted).firstOrNull;
  }

  /// The book in the player, or else the most recent one that was started.
  Future<void> _resume() async {
    if (controller.currentBook != null) {
      if (!controller.isPlaying) await controller.togglePlay();
      return;
    }
    for (final book in playable(await repo.watchBooks().first)) {
      final progress = await repo.getProgress(book.id);
      if (progress != null && progress.position > Duration.zero) return controller.open(book);
    }
  }
}
