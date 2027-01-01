import 'package:flutter/material.dart';
import '../../models/movie.dart';

/// Top floating warning banner shown when the active server is slow or missing content,
/// offering single-tap server switch and retry actions.
class PlayerFailoverBanner extends StatelessWidget {
  final int currentServerIndex;
  final int totalServers;
  final String? errorReason;
  final VoidCallback onSwitchNext;
  final VoidCallback onOpenServers;
  final VoidCallback onRetry;

  /// Finding 106: hides only the banner (playback untouched).
  final VoidCallback? onDismiss;

  const PlayerFailoverBanner({
    super.key,
    required this.currentServerIndex,
    required this.totalServers,
    this.errorReason,
    required this.onSwitchNext,
    required this.onOpenServers,
    required this.onRetry,
    this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xF0131720),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: const Color(0xFFE50914).withValues(alpha: 0.55),
          width: 1.0,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.65),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          const Icon(Icons.warning_amber_rounded, color: Colors.amber, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  // Finding 240: backup par "Backup Server",
                  // kabhi "Server 6" nahi.
                  errorReason ??
                      '${serverShortLabel(currentServerIndex)} slow / not responding',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  totalServers > 1
                      ? 'Tap Switch for ${serverShortLabel((currentServerIndex + 1) % totalServers)} or Retry'
                      : 'Tap Retry to reload stream',
                  style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 11),
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.refresh_rounded, color: Colors.white70, size: 20),
            tooltip: 'Retry Server',
            onPressed: onRetry,
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFE50914),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            onPressed: totalServers > 1 ? onSwitchNext : onOpenServers,
            child: const Text(
              'Switch',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
            ),
          ),
          if (onDismiss != null)
            IconButton(
              icon: const Icon(Icons.close_rounded,
                  color: Colors.white70, size: 18),
              tooltip: 'Dismiss',
              onPressed: onDismiss,
            ),
        ],
      ),
    );
  }
}

/// Full-screen error state shown when all mirrors fail or the stream URL is invalid/unavailable.
class PlayerUnavailableView extends StatelessWidget {
  final String movieTitle;
  final String reason;
  final bool hasServers;
  final VoidCallback onRetry;
  final VoidCallback onChooseServer;
  final VoidCallback onOpenProviders;
  final VoidCallback? onBack;

  const PlayerUnavailableView({
    super.key,
    required this.movieTitle,
    required this.reason,
    required this.hasServers,
    required this.onRetry,
    required this.onChooseServer,
    required this.onOpenProviders,
    this.onBack,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFF0A0C10),
      padding: const EdgeInsets.all(24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFFE50914).withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.videocam_off_rounded, color: Color(0xFFE50914), size: 42),
              ),
              const SizedBox(height: 16),
              const Text(
                'Movie Currently Unavailable',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                reason,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 13, height: 1.45),
              ),
              const SizedBox(height: 22),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  if (onBack != null)
                    OutlinedButton.icon(
                      onPressed: onBack,
                      icon: const Icon(Icons.arrow_back_rounded, size: 18),
                      label: const Text('Back'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Color(0xFF2B3244)),
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ElevatedButton.icon(
                    onPressed: onRetry,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Retry'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFE50914),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                  if (hasServers)
                    OutlinedButton.icon(
                      onPressed: onChooseServer,
                      icon: const Icon(Icons.dns_rounded, size: 18),
                      label: const Text('Choose Server'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Color(0xFF2B3244)),
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  OutlinedButton.icon(
                    onPressed: onOpenProviders,
                    icon: const Icon(Icons.storage_rounded, color: Color(0xFF34C759), size: 18),
                    label: const Text('Try Providers'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF34C759),
                      side: const BorderSide(color: Color(0xFF1F9D55)),
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
