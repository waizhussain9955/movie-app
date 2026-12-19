import 'package:flutter/material.dart';

/// The original StreamMax logo (from MDPI-01.svg): red angular "S"
/// on a white rounded square. Drawn with the exact vector path from
/// the source SVG (48x48 viewBox) so it stays crisp at any size.
class StreamMaxLogo extends StatelessWidget {
  final double size;
  const StreamMaxLogo({super.key, this.size = 34});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _StreamMaxLogoPainter()),
    );
  }
}

class _StreamMaxLogoPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 48.0;

    // White rounded-square background.
    final bg = Paint()..color = Colors.white;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(0, 0, size.width, size.height),
        Radius.circular(11.49 * s),
      ),
      bg,
    );

    // Red "S" mark — exact path from MDPI-01.svg.
    final p = Path()
      ..moveTo(27.97 * s, 6.05 * s)
      ..lineTo(7.25 * s, 13.09 * s)
      ..cubicTo(5.81 * s, 13.58 * s, 5.66 * s, 15.57 * s, 7.02 * s, 16.26 * s)
      ..lineTo(26.20 * s, 26.07 * s)
      ..cubicTo(27.45 * s, 26.71 * s, 27.32 * s, 28.54 * s, 25.98 * s, 28.99 * s)
      ..lineTo(6.87 * s, 35.43 * s)
      ..lineTo(19.75 * s, 41.95 * s)
      ..lineTo(40.85 * s, 34.66 * s)
      ..cubicTo(42.18 * s, 34.20 * s, 42.30 * s, 32.37 * s, 41.04 * s, 31.73 * s)
      ..lineTo(21.79 * s, 22.07 * s)
      ..cubicTo(20.42 * s, 21.38 * s, 20.56 * s, 19.38 * s, 22.02 * s, 18.90 * s)
      ..lineTo(41.05 * s, 12.57 * s)
      ..close();
    canvas.drawPath(p, Paint()..color = const Color(0xFFC10000));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
