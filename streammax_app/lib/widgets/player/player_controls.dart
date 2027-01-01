import 'package:flutter/material.dart';

class PlayerLandscapeBar extends StatelessWidget {
  final String title;
  final String serverLabel;
  /// Finding 98/240: position in the VISIBLE (capped) server
  /// list, the same label the server sheet and banner show.
  /// Extra/backup position (>= 5) par chip "Backup Server" hai,
  /// kabhi Mirror/Server 6 nahi (numbering sirf 1-5).
  final int selectedServerIndex;
  final bool isOfflineMode;
  final bool showAudioButton;
  final bool isHindiAudio;
  final bool showEpisodesButton;
  final int? currentEpisodeNumber;
  final double volumeLevel;
  final double movieBrightness;
  final bool controlsVisible;
  final VoidCallback onMinimize;
  final VoidCallback onAudioTap;
  final VoidCallback onEpisodesTap;
  final VoidCallback onVolumeBrightnessTap;
  final VoidCallback onServerTap;
  final VoidCallback? onDownloadTap;

  const PlayerLandscapeBar({
    super.key,
    required this.title,
    required this.serverLabel,
    required this.selectedServerIndex,
    required this.isOfflineMode,
    required this.showAudioButton,
    required this.isHindiAudio,
    required this.showEpisodesButton,
    this.currentEpisodeNumber,
    required this.volumeLevel,
    required this.movieBrightness,
    required this.controlsVisible,
    required this.onMinimize,
    required this.onAudioTap,
    required this.onEpisodesTap,
    required this.onVolumeBrightnessTap,
    required this.onServerTap,
    this.onDownloadTap,
  });

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: AnimatedOpacity(
        opacity: controlsVisible ? 1.0 : 0.0,
        duration: const Duration(milliseconds: 250),
        child: IgnorePointer(
          ignoring: !controlsVisible,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.black.withValues(alpha: 0.85),
                  Colors.transparent,
                ],
              ),
            ),
            child: SafeArea(
              bottom: false,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  // Finding 130: narrow width / large font ->
                  // icon-only chips so the bar never overflows.
                  final compact = constraints.maxWidth < 760 ||
                      MediaQuery.textScalerOf(context).scale(14) > 19;
                  String lab(String s) => compact ? '' : s;
                  return Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                    tooltip: 'Minimize to Portrait',
                    onPressed: onMinimize,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            shadows: [Shadow(color: Colors.black, blurRadius: 4)],
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          serverLabel,
                          style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 11),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  if (!isOfflineMode && showAudioButton) ...[
                    _ChipButton(
                      onTap: onAudioTap,
                      highlighted: isHindiAudio,
                      icon: Icons.volume_up,
                      iconColor: isHindiAudio ? const Color(0xFFE50914) : Colors.amber,
                      label: lab(isHindiAudio ? 'Hindi' : 'English'),
                    ),
                    const SizedBox(width: 8),
                  ],
                  if (showEpisodesButton) ...[
                    _ChipButton(
                      onTap: onEpisodesTap,
                      icon: Icons.video_library_rounded,
                      label: lab(currentEpisodeNumber != null ? 'Ep $currentEpisodeNumber' : 'Episodes'),
                    ),
                    const SizedBox(width: 8),
                  ],
                  _ChipButton(
                    onTap: onVolumeBrightnessTap,
                    icon: volumeLevel <= 0.01
                        ? Icons.volume_off_rounded
                        : (volumeLevel < 0.5 ? Icons.volume_down_rounded : Icons.volume_up_rounded),
                    label: lab('${(volumeLevel * 100).round()}%'),
                  ),
                  const SizedBox(width: 8),
                  _ChipButton(
                    onTap: onVolumeBrightnessTap,
                    icon: Icons.brightness_6_rounded,
                    iconColor: const Color(0xFFFFB300),
                    label: lab('${(movieBrightness * 100).round()}%'),
                  ),
                  const SizedBox(width: 8),
                  if (!isOfflineMode) ...[
                    _ChipButton(
                      onTap: onServerTap,
                      icon: Icons.dns_rounded,
                      label: lab(selectedServerIndex >= 5
                          ? 'Backup Server'
                          : 'Mirror ${selectedServerIndex + 1}'),
                      trailingIcon: Icons.arrow_drop_down,
                    ),
                    const SizedBox(width: 8),
                  ],
                  if (!isOfflineMode && onDownloadTap != null) ...[
                    _ChipButton(
                      onTap: onDownloadTap!,
                      icon: Icons.file_download_outlined,
                      iconColor: const Color(0xFF34C759),
                      label: lab('Download'),
                    ),
                    const SizedBox(width: 8),
                  ],
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Colors.white38),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    icon: const Icon(Icons.fullscreen_exit_rounded, size: 18),
                    label: compact ? const SizedBox.shrink() : const Text('Minimize', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                    onPressed: onMinimize,
                  ),
                ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ChipButton extends StatelessWidget {
  final VoidCallback onTap;
  final IconData icon;
  final Color? iconColor;
  final String label;
  final IconData? trailingIcon;
  final bool highlighted;

  const _ChipButton({
    required this.onTap,
    required this.icon,
    this.iconColor,
    required this.label,
    this.trailingIcon,
    this.highlighted = false,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: highlighted
              ? const Color(0xFFE50914).withValues(alpha: 0.3)
              : const Color(0xFF131720),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: highlighted ? const Color(0xFFE50914) : const Color(0xFF202634),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: iconColor ?? Colors.white70, size: 14),
            if (label.isNotEmpty) ...[
              const SizedBox(width: 5),
              Text(
                label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
            if (trailingIcon != null) ...[
              Icon(trailingIcon, color: Colors.white54, size: 16),
            ],
          ],
        ),
      ),
    );
  }
}
