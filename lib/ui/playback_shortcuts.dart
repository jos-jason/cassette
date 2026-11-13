import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Keyboard control of playback, anywhere in the app (desktops, and
/// tablets with a keyboard):
///
/// - Space: play / pause
/// - ← / →: skip back / forward (the skip setting); held, it repeats
/// - ⌘← / ⌘→ (Ctrl on Windows and Linux): previous / next chapter
///
/// Sits above the navigator (`MaterialApp.builder`), so it hears keys
/// that nothing on the page used: a focused slider's arrows win, and
/// typing in a text field and a focused button's Space are let through. With no book
/// loaded the keys pass on untouched.
class PlaybackShortcuts extends StatelessWidget {
  const PlaybackShortcuts({
    super.key,
    required this.isActive,
    required this.togglePlay,
    required this.skipBackward,
    required this.skipForward,
    required this.previousChapter,
    required this.nextChapter,
    required this.child,
  });

  /// Whether a book is loaded.
  final bool Function() isActive;
  final VoidCallback togglePlay, skipBackward, skipForward, previousChapter, nextChapter;
  final Widget child;

  /// ⌘ on Apple platforms, Ctrl elsewhere.
  static bool get _chapterModifier {
    final keys = HardwareKeyboard.instance;
    return switch (defaultTargetPlatform) {
      TargetPlatform.macOS || TargetPlatform.iOS => keys.isMetaPressed,
      _ => keys.isControlPressed,
    };
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent || !isActive() || _typing()) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    final key = event.logicalKey;
    // Shift, Alt and the other modifier are left for the system and text
    // selection.
    if (keys.isShiftPressed || keys.isAltPressed) return KeyEventResult.ignored;
    final chapter = _chapterModifier;
    final other = switch (defaultTargetPlatform) {
      TargetPlatform.macOS || TargetPlatform.iOS => keys.isControlPressed,
      _ => keys.isMetaPressed,
    };
    if (other) return KeyEventResult.ignored;

    VoidCallback? action;
    if (key == LogicalKeyboardKey.space && !chapter) {
      // A focused button or switch: Space presses it. (The app maps Space
      // to that above this widget, so it has to be let through here.)
      if (_canActivateFocused()) return KeyEventResult.ignored;
      // Held down, Space would toggle on and off; once per press.
      if (event is KeyRepeatEvent) return KeyEventResult.handled;
      action = togglePlay;
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      if (chapter && event is KeyRepeatEvent) return KeyEventResult.handled;
      action = chapter ? previousChapter : skipBackward;
    } else if (key == LogicalKeyboardKey.arrowRight) {
      if (chapter && event is KeyRepeatEvent) return KeyEventResult.handled;
      action = chapter ? nextChapter : skipForward;
    }
    if (action == null) return KeyEventResult.ignored;
    action();
    return KeyEventResult.handled;
  }

  /// A text field has the focus. Its keys reach the app's text editing
  /// shortcuts, which sit above this widget, so they're let through here.
  static bool _typing() {
    final context = FocusManager.instance.primaryFocus?.context;
    return context != null && (context.widget is EditableText || context.findAncestorWidgetOfExactType<EditableText>() != null);
  }

  static bool _canActivateFocused() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return false;
    final action = Actions.maybeFind<ActivateIntent>(context);
    return action != null && action.isEnabled(const ActivateIntent());
  }

  @override
  Widget build(BuildContext context) => Focus(
    // Takes no focus of its own; hears keys bubbling up from the page.
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: _onKey,
    child: child,
  );
}
