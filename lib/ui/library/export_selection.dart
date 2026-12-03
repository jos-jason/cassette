import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models.dart';
import '../common/ios_widgets.dart';
import '../theme.dart';
import 'import_flow.dart';

/// "Select Books to Export", as in the Swift app: tick the books, then
/// Export (N). Select All ticks or clears them all.
class ExportSelectionScreen extends ConsumerStatefulWidget {
  const ExportSelectionScreen({super.key, required this.books});

  final List<Book> books;

  @override
  ConsumerState<ExportSelectionScreen> createState() => _ExportSelectionScreenState();
}

class _ExportSelectionScreenState extends ConsumerState<ExportSelectionScreen> {
  final _picked = <String>{};

  @override
  Widget build(BuildContext context) {
    final c = CassettePalette.of(context);
    final theme = Theme.of(context);
    final books = widget.books;
    final all = _picked.length == books.length;
    return Scaffold(
      backgroundColor: c.grouped,
      body: SafeArea(
        child: Column(
          children: [
            SheetHeader(
              'Select Books to Export',
              leading: TextButton(
                style: TextButton.styleFrom(alignment: Alignment.centerLeft),
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              trailing: Builder(
                builder: (buttonContext) => TextButton(
                  style: TextButton.styleFrom(alignment: Alignment.centerRight),
                  onPressed: _picked.isEmpty
                      ? null
                      : () async {
                          // iPad and macOS anchor the share sheet to the button.
                          final box = buttonContext.findRenderObject() as RenderBox?;
                          await exportBooks(
                            context,
                            ref,
                            [for (final b in books) if (_picked.contains(b.id)) b],
                            shareOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
                          );
                          if (context.mounted) Navigator.pop(context);
                        },
                  child: Text('Export (${_picked.length})'),
                ),
              ),
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.only(top: 8, bottom: 16),
                itemCount: books.length,
                itemBuilder: (context, i) {
                  final book = books[i];
                  final on = _picked.contains(book.id);
                  return GroupedRow(
                    first: i == 0,
                    last: i == books.length - 1,
                    indent: 56,
                    child: InkWell(
                      onTap: () => setState(() => on ? _picked.remove(book.id) : _picked.add(book.id)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                        child: Row(
                          children: [
                            Icon(on ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.circle, color: on ? c.label : c.secondary),
                            const SizedBox(width: 16),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(book.title, style: theme.textTheme.titleMedium),
                                  if (book.author.isNotEmpty)
                                    Text(book.author, style: theme.textTheme.bodyMedium?.copyWith(color: c.secondary)),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: TextButton(
                onPressed: () => setState(() {
                  if (all) {
                    _picked.clear();
                  } else {
                    _picked.addAll(books.map((b) => b.id));
                  }
                }),
                child: const Text('Select All'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
