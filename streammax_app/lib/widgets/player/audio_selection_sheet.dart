import 'package:flutter/material.dart';

void showAudioSelectionSheet({
  required BuildContext context,
  required bool isHindiAudio,
  required bool isNativeHindiMovie,
  required ValueChanged<bool> onChangeLanguage,
  required VoidCallback onSelectSpanish,
}) {
  showModalBottomSheet(
    context: context,
    backgroundColor: const Color(0xFF131720),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF2B3244),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Row(
                children: [
                  const Icon(Icons.multitrack_audio_rounded, color: Color(0xFFE50914), size: 22),
                  const SizedBox(width: 10),
                  const Text(
                    'Select Audio Language',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close, color: Color(0xFF9EA3AE), size: 20),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const Divider(color: Color(0xFF202634), height: 16),
              const SizedBox(height: 6),
              _AudioOptionTile(
                flag: '🇬🇧',
                title: 'English (Original Audio)',
                subtitle: 'Default original multi-channel audio',
                selected: !isHindiAudio,
                onTap: () {
                  Navigator.pop(ctx);
                  onChangeLanguage(false);
                },
              ),
              _AudioOptionTile(
                flag: '🇮🇳',
                title: isNativeHindiMovie
                    ? 'Hindi (Original Audio)'
                    : 'Hindi Dubbed (Dual Audio)',
                subtitle: 'Official Hindi audio track',
                selected: isHindiAudio,
                onTap: () {
                  Navigator.pop(ctx);
                  onChangeLanguage(true);
                },
              ),
              _AudioOptionTile(
                flag: '🇪🇸',
                title: 'Spanish (Original)',
                subtitle: 'Only if this server has a Spanish track',
                selected: false,
                onTap: () {
                  Navigator.pop(ctx);
                  onSelectSpanish();
                },
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _AudioOptionTile extends StatelessWidget {
  final String flag;
  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  const _AudioOptionTile({
    required this.flag,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: selected
            ? const Color(0xFFE50914).withValues(alpha: 0.15)
            : const Color(0xFF1A1F2C),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: selected ? const Color(0xFFE50914) : const Color(0xFF202634),
        ),
      ),
      child: ListTile(
        dense: true,
        leading: Text(flag, style: const TextStyle(fontSize: 22)),
        title: Text(
          title,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w600,
            fontSize: 13.5,
          ),
        ),
        subtitle: Text(
          subtitle,
          style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 11),
        ),
        trailing: selected
            ? const Icon(Icons.check_circle_rounded, color: Color(0xFFE50914), size: 20)
            : null,
        onTap: onTap,
      ),
    );
  }
}
