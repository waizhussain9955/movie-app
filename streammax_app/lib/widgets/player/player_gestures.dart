import 'package:flutter/material.dart';

/// Left-side swipe for movie-only display brightness & right-side swipe for mobile media volume,
/// plus center HUD overlays.
class PlayerGestureLayer extends StatelessWidget {
  final double volumeLevel;
  final double movieBrightness;
  final bool showVolumeHud;
  final bool showBrightnessHud;
  final ValueChanged<double> onVolumeDelta;
  final ValueChanged<double> onBrightnessDelta;

  const PlayerGestureLayer({
    super.key,
    required this.volumeLevel,
    required this.movieBrightness,
    required this.showVolumeHud,
    required this.showBrightnessHud,
    required this.onVolumeDelta,
    required this.onBrightnessDelta,
  });

  @override
  Widget build(BuildContext context) {
    final halfWidth = MediaQuery.sizeOf(context).width * 0.45;
    return Stack(
      children: [
        // Left swipe -> Movie screen brightness
        Positioned.fill(
          child: Align(
            alignment: Alignment.centerLeft,
            child: SizedBox(
              width: halfWidth,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onVerticalDragUpdate: (details) =>
                    onBrightnessDelta(-details.delta.dy / 200.0),
              ),
            ),
          ),
        ),
        // Right swipe -> Real mobile media volume
        Positioned.fill(
          child: Align(
            alignment: Alignment.centerRight,
            child: SizedBox(
              width: halfWidth,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onVerticalDragUpdate: (details) =>
                    onVolumeDelta(-details.delta.dy / 200.0),
              ),
            ),
          ),
        ),
        if (showVolumeHud)
          Center(
            child: _HudPill(
              borderColor: const Color(0xFFE50914),
              icon: volumeLevel <= 0.01
                  ? Icons.volume_off_rounded
                  : (volumeLevel < 0.5
                      ? Icons.volume_down_rounded
                      : Icons.volume_up_rounded),
              iconColor: const Color(0xFFE50914),
              label: 'Volume: ${(volumeLevel * 100).round()}%',
            ),
          ),
        if (showBrightnessHud)
          Center(
            child: _HudPill(
              borderColor: const Color(0xFFFFB300),
              icon: movieBrightness <= 0.35
                  ? Icons.brightness_low_rounded
                  : (movieBrightness < 0.75
                      ? Icons.brightness_medium_rounded
                      : Icons.brightness_high_rounded),
              iconColor: const Color(0xFFFFB300),
              label: 'Brightness: ${(movieBrightness * 100).round()}%',
            ),
          ),
      ],
    );
  }
}

class _HudPill extends StatelessWidget {
  final Color borderColor;
  final IconData icon;
  final Color iconColor;
  final String label;

  const _HudPill({
    required this.borderColor,
    required this.icon,
    required this.iconColor,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor, width: 1.5),
        boxShadow: const [BoxShadow(color: Colors.black87, blurRadius: 12)],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: iconColor, size: 28),
          const SizedBox(width: 12),
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}
