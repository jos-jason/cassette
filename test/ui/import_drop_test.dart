import 'package:cassette/ui/library/import_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Sends what desktop_drop's native side sends while files are dragged.
Future<void> native(WidgetTester tester, String method, Object? arguments) async {
  const channel = MethodChannel('desktop_drop');
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(channel.name, channel.codec.encodeMethodCall(MethodCall(method, arguments)), (_) {});
  await tester.pump();
}

void main() {
  late List<List<String>> drops;

  Future<void> pumpTarget(WidgetTester tester, {Future<void> Function()? work}) async {
    drops = [];
    await tester.pumpWidget(
      MaterialApp(
        home: ImportDropTarget(
          enabled: true,
          onDrop: (paths) async {
            drops.add(paths);
            await work?.call();
          },
          child: const Scaffold(body: Text('library')),
        ),
      ),
    );
  }

  testWidgets('dragging over shows what will happen; dropping hands over the paths', (tester) async {
    await pumpTarget(tester);
    expect(find.text('Drop to add audiobooks'), findsNothing);

    await native(tester, 'entered', [200.0, 200.0]);
    await native(tester, 'updated', [210.0, 210.0]);
    expect(find.text('Drop to add audiobooks'), findsOneWidget);
    expect(find.text('library'), findsOneWidget, reason: 'the library stays underneath');

    await native(tester, 'performOperation', ['/books/Dune.m4b', '/books/Series']);
    expect(find.text('Drop to add audiobooks'), findsNothing);
    expect(drops, [
      ['/books/Dune.m4b', '/books/Series'],
    ]);
  });

  testWidgets('dragging away hides the message and adds nothing', (tester) async {
    await pumpTarget(tester);
    await native(tester, 'entered', [200.0, 200.0]);
    await native(tester, 'exited', null);
    expect(find.text('Drop to add audiobooks'), findsNothing);
    expect(drops, isEmpty);
  });

  testWidgets('a second drop while one is being added is ignored', (tester) async {
    var finishFirst = false;
    await pumpTarget(
      tester,
      work: () async {
        while (!finishFirst) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      },
    );
    await native(tester, 'entered', [200.0, 200.0]);
    await native(tester, 'performOperation', ['/books/a.m4b']);
    await native(tester, 'entered', [200.0, 200.0]);
    await native(tester, 'performOperation', ['/books/b.m4b']);
    expect(drops, [
      ['/books/a.m4b'],
    ]);
    finishFirst = true;
    await tester.pump(const Duration(milliseconds: 20));

    // Once it's done, the next drop goes through.
    await native(tester, 'entered', [200.0, 200.0]);
    await native(tester, 'performOperation', ['/books/c.m4b']);
    expect(drops.last, ['/books/c.m4b']);
  });
}
