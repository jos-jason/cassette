import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../sources/abs/abs_client.dart';
import '../../sources/abs/abs_downloads.dart';
import '../../sources/abs/abs_providers.dart';
import 'servers_screen.dart';

/// Says what went wrong with a server, with the way to put it right when
/// there is one: "Sign in" when the sign-in ran out or the password
/// changed, or [retry] (with its [retryLabel]) otherwise.
void showServerError(BuildContext context, WidgetRef ref, Object error,
    {String? serverId, String? doing, VoidCallback? retry, String retryLabel = 'Try again'}) {
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context);
  final message = error is AbsException ? error.message : 'Something went wrong ($error).';
  final server = serverId == null ? null : ref.read(absServersProvider).where((s) => s.id == serverId).firstOrNull;
  SnackBarAction? action;
  if (error is AbsAuthException && server != null) {
    action = SnackBarAction(
      label: 'Sign in',
      onPressed: () => navigator.push(MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => SignInScreen(replacing: server))),
    );
  } else if (retry != null && (error is AbsUnreachableException || error is AbsWaitingForWifi)) {
    action = SnackBarAction(label: retryLabel, onPressed: retry);
  }
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(SnackBar(
    content: Text(doing == null ? message : '$doing: $message'),
    action: action,
    duration: action == null ? const Duration(seconds: 4) : const Duration(seconds: 8),
  ));
}
