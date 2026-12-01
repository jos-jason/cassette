import 'package:flutter/material.dart';

/// The Swift app's own icon and the one SF Symbol with no close match.

/// SF Symbols' `books.vertical`: two upright books and one leaning.
class BooksIcon extends StatelessWidget {
  const BooksIcon({super.key, this.size, this.color});
  final double? size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    final s = size ?? theme.size ?? 24;
    return SizedBox.square(dimension: s, child: CustomPaint(painter: _BooksPainter(color ?? theme.color ?? Colors.black)));
  }
}

class _BooksPainter extends CustomPainter {
  _BooksPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeJoin = StrokeJoin.round
      ..color = color;
    void book(Rect r) {
      canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(1.2)), line);
      canvas.drawLine(Offset(r.left, r.top + 3.5), Offset(r.right, r.top + 3.5), line);
      canvas.drawLine(Offset(r.left, r.bottom - 3.5), Offset(r.right, r.bottom - 3.5), line);
    }

    book(const Rect.fromLTRB(2, 3, 7, 21));
    book(const Rect.fromLTRB(8.5, 5, 13.5, 21));
    canvas
      ..save()
      ..translate(15, 6.2)
      ..rotate(-0.27);
    book(const Rect.fromLTRB(0, 0, 4.5, 15.4));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BooksPainter old) => old.color != color;
}

/// The Swift app's QuillInkwellIcon, path for path (drawn on a 24 grid).
class QuillIcon extends StatelessWidget {
  const QuillIcon({super.key, this.size = 22, this.color});
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) => Semantics(
        child: SizedBox.square(
          dimension: size,
          child: CustomPaint(painter: _QuillPainter(color ?? IconTheme.of(context).color ?? Colors.black)),
        ),
      );
}

class _QuillPainter extends CustomPainter {
  _QuillPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    final fill = Paint()..color = color;
    final feather = Path()
      ..moveTo(6, 22)
      ..cubicTo(4, 21, 3, 19.5, 3, 18)
      ..cubicTo(3, 14, 5, 10, 8, 8)
      ..cubicTo(10, 6, 14, 3, 18, 2)
      ..cubicTo(20, 1.5, 21, 1, 22, 1)
      ..cubicTo(20, 3, 17, 6, 15, 10)
      ..cubicTo(13, 13, 11.5, 15.5, 11, 18)
      ..cubicTo(10.5, 20, 8, 21, 6, 22);
    final spine = Path()
      ..moveTo(7, 20)
      ..cubicTo(8, 16, 10, 12, 12, 10)
      ..cubicTo(14, 8, 16.5, 5, 19, 3);
    final nib = Path()
      ..moveTo(6, 22)
      ..lineTo(4, 24)
      ..lineTo(5.5, 23)
      ..lineTo(6, 22)
      ..moveTo(5.5, 22.5)
      ..lineTo(6, 20);
    canvas
      ..drawPath(feather, fill)
      ..drawPath(
        spine,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..strokeCap = StrokeCap.round
          ..color = Colors.white.withValues(alpha: 0.9),
      )
      ..drawPath(nib, fill)
      ..drawOval(const Rect.fromLTWH(5.5, 20.5, 1, 1.2), Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(_QuillPainter old) => old.color != color;
}
