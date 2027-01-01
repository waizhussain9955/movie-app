import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

void showVolumeBrightnessSheet({
  required BuildContext context,
  required double initialVolume,
  required double initialBrightness,
  required ValueChanged<double> onVolumeChanged,
  required ValueChanged<double> onBrightnessChanged,
  ValueListenable<double>? volumeListenable,
}) {
  var vol = initialVolume;
  var _draggingVolume = false;
  var bright = initialBrightness;

  showModalBottomSheet(
    context: context,
    backgroundColor: const Color(0xFF131720),
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) {
      return AnimatedBuilder(
        animation: volumeListenable ?? ValueNotifier<double>(initialVolume),
        builder: (ctx, _) => StatefulBuilder(
        builder: (context, setModalState) {
          // Finding 136: hardware buttons / quantized native
          // volume sync the sheet while it is open.
          if (volumeListenable != null &&
              (volumeListenable.value - vol).abs() > 0.001 &&
              !_draggingVolume) {
            vol = volumeListenable.value;
          }
          final volPct = (vol * 100).round();
          final brightPct = (bright * 100).round();

          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: const Color(0xFF2B3244),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Player Controls',
                    style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Icon(
                            vol <= 0.01
                                ? Icons.volume_off_rounded
                                : (vol < 0.5 ? Icons.volume_down_rounded : Icons.volume_up_rounded),
                            color: const Color(0xFFE50914),
                            size: 24,
                          ),
                          const SizedBox(width: 10),
                          const Text(
                            'Device Volume',
                            style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                      _PctBadge(text: '$volPct%', color: const Color(0xFFE50914)),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      activeTrackColor: const Color(0xFFE50914),
                      inactiveTrackColor: const Color(0xFF2B3244),
                      thumbColor: Colors.white,
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10),
                      trackHeight: 6,
                    ),
                    child: Slider(
                      value: vol,
                      min: 0.0,
                      max: 1.0,
                      divisions: 100,
                      onChangeStart: (_) => _draggingVolume = true,
                      onChangeEnd: (_) => _draggingVolume = false,
                      onChanged: (v) {
                        setModalState(() => vol = v);
                        onVolumeChanged(v);
                      },
                    ),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [0.0, 0.25, 0.5, 0.75, 1.0].map((v) {
                      final isSel = (vol - v).abs() < 0.011;
                      return _PresetPill(
                        label: v == 0.0 ? 'Mute' : '${(v * 100).round()}%',
                        selected: isSel,
                        activeColor: const Color(0xFFE50914),
                        selectedTextColor: Colors.white,
                        onTap: () {
                          setModalState(() => vol = v);
                          onVolumeChanged(v);
                        },
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 24),
                  const Divider(color: Color(0xFF202634), height: 1),
                  const SizedBox(height: 20),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Icon(
                            bright <= 0.35
                                ? Icons.brightness_low_rounded
                                : (bright < 0.75 ? Icons.brightness_medium_rounded : Icons.brightness_high_rounded),
                            color: const Color(0xFFFFB300),
                            size: 24,
                          ),
                          const SizedBox(width: 10),
                          const Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Movie Screen Brightness',
                                style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600),
                              ),
                              Text(
                                'Movie display only • Mobile brightness unchanged',
                                style: TextStyle(color: Color(0xFF8E95A5), fontSize: 11),
                              ),
                            ],
                          ),
                        ],
                      ),
                      _PctBadge(text: '$brightPct%', color: const Color(0xFFFFB300)),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      activeTrackColor: const Color(0xFFFFB300),
                      inactiveTrackColor: const Color(0xFF2B3244),
                      thumbColor: Colors.white,
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10),
                      trackHeight: 6,
                    ),
                    child: Slider(
                      value: bright,
                      min: 0.15,
                      max: 1.0,
                      divisions: 85,
                      onChanged: (v) {
                        setModalState(() => bright = v);
                        onBrightnessChanged(v);
                      },
                    ),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [0.25, 0.5, 0.75, 1.0].map((v) {
                      final isSel = (bright - v).abs() < 0.011;
                      return _PresetPill(
                        label: '${(v * 100).round()}%',
                        selected: isSel,
                        activeColor: const Color(0xFFFFB300),
                        selectedTextColor: Colors.black,
                        onTap: () {
                          setModalState(() => bright = v);
                          onBrightnessChanged(v);
                        },
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 14),
                ],
              ),
            ),
          );
        },
        ),
      );
    },
  );
}

class _PctBadge extends StatelessWidget {
  final String text;
  final Color color;
  const _PctBadge({required this.text, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.2),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color, width: 0.8),
      ),
      child: Text(
        text,
        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
      ),
    );
  }
}

class _PresetPill extends StatelessWidget {
  final String label;
  final bool selected;
  final Color activeColor;
  final Color selectedTextColor;
  final VoidCallback onTap;

  const _PresetPill({
    required this.label,
    required this.selected,
    required this.activeColor,
    required this.selectedTextColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? activeColor : const Color(0xFF1B202B),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: selected ? activeColor : const Color(0xFF2B3244)),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? selectedTextColor : const Color(0xFF9EA3AE),
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.bold : FontWeight.normal,
          ),
        ),
      ),
    );
  }
}
