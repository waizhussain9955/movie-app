import 'package:flutter/material.dart';
import '../../models/movie.dart';
import '../../services/ads_service.dart';

/// Bottom sheet for choosing which server a download comes from.
///
/// [servers] are the title's servers (generated for the exact
/// season/episode being downloaded). [currentServerIndex] marks the server
/// currently playing in the player (-1 when downloading from outside the
/// player, e.g. the detail screen).
///
/// [onSelectServer] receives the picked server and its index, or null / -1
/// for "Auto" — the old MovieBox / providers fallback. The sheet is already
/// popped when the callback runs.
Future<void> showDownloadServerSheet({
  required BuildContext context,
  required List<StreamServer> servers,
  int currentServerIndex = -1,
  int visibleCap = 3,
  required void Function(StreamServer? server, int index) onSelectServer,
  String? extraRowTitle,
  String? extraRowSubtitle,
  VoidCallback? onExtraRowTap,

  /// In the player, tapping the playing Watch-only server downloads the
  /// live stream being watched (captured HLS), instead of diverting to
  /// the Hindi list. Outside the player there is no live stream to
  /// capture, so the tap opens the Hindi list instead.
  bool watchOnlyDownloadsDirectly = false,

  /// Outside the player: tapping the Watch-only server runs this
  /// (detail screen opens the Hindi player and auto-downloads).
  VoidCallback? onWatchOnlyTap,
}) {
  // Visible cap: best 5 only, plus the playing server and any
  // Hindi Watch server beyond the cap. The index handed back is
  // the original pool index.
  final visibleIndices = <int>[
    for (var i = 0; i < servers.length && i < visibleCap; i++) i,
  ];
  for (var i = visibleCap; i < servers.length; i++) {
    final s = servers[i];
    // Finding 99: shared Hindi Watch check (configId hdhub4u /
    // play4u or any watch host incl. hdplay4u.net, playdrive.vip,
    // hdstream4u.com), same helper as the player.
    if (i == currentServerIndex || isHindiWatchServer(s)) {
      visibleIndices.add(i);
    }
  }
  return showModalBottomSheet(
    context: context,
    backgroundColor: const Color(0xFF131720),
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) {
      return SafeArea(
        child: Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.8,
          ),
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
                  const Icon(Icons.file_download_outlined,
                      color: Color(0xFFE50914), size: 22),
                  const SizedBox(width: 10),
                  const Text(
                    'Download from Server',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon:
                        const Icon(Icons.close, color: Color(0xFF9EA3AE), size: 20),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const Divider(color: Color(0xFF202634), height: 16),
              Flexible(
                child: SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _DownloadServerRow(
                        title: 'Auto (Best Source)',
                        subtitle:
                            'MovieBox / providers se direct file dhoondhega — jo pehle mile',
                        icon: Icons.bolt_rounded,
                        iconColor: Colors.amber,
                        isPlaying: false,
                        onTap: () {
                          Navigator.pop(ctx);
                          AdsService.instance.showRewardedThen(
                              () => onSelectServer(null, -1));
                        },
                      ),
                      if (extraRowTitle != null && onExtraRowTap != null)
                        _DownloadServerRow(
                          title: extraRowTitle,
                          subtitle: extraRowSubtitle ?? '',
                          icon: Icons.translate_rounded,
                          iconColor: const Color(0xFF34C759),
                          isPlaying: false,
                          onTap: () {
                            Navigator.pop(ctx);
                            onExtraRowTap();
                          },
                        ),
                      ...visibleIndices.map((idx) {
                        final s = servers[idx];
                        final isPlaying = idx == currentServerIndex;
                        // Finding 99: a .net / playdrive /
                        // hdstream4u watch page is watch-only
                        // too; without this its page URL went
                        // straight to the download resolver.
                        final isWatchOnly = isHindiWatchServer(s);
                        return _DownloadServerRow(
                          // Finding 98/240: visible position, not
                          // pool number; extra row "Backup
                          // Server (...)", kabhi "Server 6" nahi.
                          title: serverDisplayName(
                              s, visibleIndices.indexOf(idx),
                              visibleCap: visibleCap),
                          subtitle: isWatchOnly
                              ? (watchOnlyDownloadsDirectly
                                  ? 'Tap karo — yehi Hindi episode direct download hoga (video + audio)'
                                  : (onWatchOnlyTap != null
                                      ? 'Tap karo — Hindi episode direct download hoga (video + audio)'
                                      : (onExtraRowTap != null
                                          ? 'Hindi Watch server — tap karne par Hindi seasons ki list khulegi'
                                          : 'Sirf streaming hai — is server se download nahi hoga, Auto ya dusra server chuno')))
                              : s.status != 'active' ? s.status : 'Quality: ${s.quality}',
                          icon: Icons.dns_rounded,
                          iconColor: isPlaying
                              ? const Color(0xFFE50914)
                              : const Color(0xFF9EA3AE),
                          isPlaying: isPlaying,
                          onTap: () {
                            Navigator.pop(ctx);
                            // Watch-only provider pages have no direct
                            // file; send the user to the Hindi download
                            // list instead of a dead-end error.
                            if (isWatchOnly &&
                                !watchOnlyDownloadsDirectly &&
                                onWatchOnlyTap != null) {
                              AdsService.instance
                                  .showRewardedThen(onWatchOnlyTap!);
                            } else if (isWatchOnly &&
                                !watchOnlyDownloadsDirectly &&
                                onExtraRowTap != null) {
                              onExtraRowTap();
                            } else {
                              AdsService.instance.showRewardedThen(
                                  () => onSelectServer(s, idx));
                            }
                          },
                        );
                      }),
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1A1F2C),
                          borderRadius: BorderRadius.circular(10),
                          border:
                              Border.all(color: const Color(0xFF2B3244)),
                        ),
                        child: const Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.info_outline_rounded,
                                color: Colors.amber, size: 18),
                            SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Embed servers (VidLink, VidSrc, AutoEmbed...) aksar sirf streaming dete hain — un se direct file nahi milti to download fail hoga, koi aur server try karein. HLS streams offline playlist ke tor par save hote hain.',
                                style: TextStyle(
                                  color: Color(0xFF9EA3AE),
                                  fontSize: 11.5,
                                  height: 1.4,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _DownloadServerRow extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final Color iconColor;
  final bool isPlaying;
  final VoidCallback onTap;

  const _DownloadServerRow({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.iconColor,
    required this.isPlaying,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: isPlaying
            ? const Color(0xFFE50914).withValues(alpha: 0.15)
            : const Color(0xFF1A1F2C),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isPlaying ? const Color(0xFFE50914) : const Color(0xFF202634),
        ),
      ),
      child: ListTile(
        dense: true,
        leading: Icon(icon, color: iconColor, size: 20),
        title: Text(
          title,
          style: TextStyle(
            color: isPlaying ? Colors.white : const Color(0xFFD0D4DC),
            fontWeight: isPlaying ? FontWeight.bold : FontWeight.w500,
            fontSize: 13,
          ),
        ),
        subtitle: Text(
          subtitle,
          style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 10.5),
        ),
        trailing: isPlaying
            ? Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: const Color(0xFFE50914),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Text(
                  'PLAYING NOW',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 9.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              )
            : const Icon(Icons.file_download_outlined,
                color: Colors.white54, size: 20),
        onTap: onTap,
      ),
    );
  }
}

/// Download options sheet (Abdul 2026-12-30): language + quality
/// choose karo, phir download. Details page ke Download button se
/// khulti hai. Returns null if user cancels.
Future<({bool hindi, String quality})?> showDownloadOptionsSheet({
  required BuildContext context,
  required bool initialHindi,
  required bool hindiAvailable,
  String initialQuality = 'Auto',
}) {
  var hindi = initialHindi && hindiAvailable;
  var quality = initialQuality;
  const qualities = ['Auto', '1080p', '720p', '480p'];
  const qualityHint = {
    'Auto': 'Best available quality khud choose hogi',
    '1080p': 'Full HD — zyada size, best picture',
    '720p': 'HD — darmiyana size',
    '480p': 'Chhota size — slow net / kam storage',
  };
  return showModalBottomSheet<({bool hindi, String quality})>(
    context: context,
    backgroundColor: const Color(0xFF131720),
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) {
      return StatefulBuilder(
        builder: (ctx, setSheetState) {
          Widget choiceRow({
            required String title,
            required String subtitle,
            required bool selected,
            required bool enabled,
            required VoidCallback onTap,
          }) {
            return Container(
              margin: const EdgeInsets.only(bottom: 8),
              decoration: BoxDecoration(
                color: selected
                    ? const Color(0xFFE50914).withValues(alpha: 0.15)
                    : const Color(0xFF1A1F2C),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: selected
                      ? const Color(0xFFE50914)
                      : const Color(0xFF202634),
                ),
              ),
              child: ListTile(
                dense: true,
                enabled: enabled,
                leading: Icon(
                  selected
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_unchecked_rounded,
                  color: selected
                      ? const Color(0xFFE50914)
                      : const Color(0xFF9EA3AE),
                  size: 20,
                ),
                title: Text(
                  title,
                  style: TextStyle(
                    color: enabled ? Colors.white : const Color(0xFF5A6070),
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
                subtitle: Text(
                  subtitle,
                  style: const TextStyle(
                      color: Color(0xFF9EA3AE), fontSize: 10.5),
                ),
                onTap: enabled ? onTap : null,
              ),
            );
          }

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
                  const Row(
                    children: [
                      Icon(Icons.file_download_outlined,
                          color: Color(0xFFE50914), size: 22),
                      SizedBox(width: 10),
                      Text(
                        'Download Options',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    'Audio Language',
                    style: TextStyle(
                      color: Color(0xFF9EA3AE),
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  choiceRow(
                    title: 'Hindi Dubbed',
                    subtitle: hindiAvailable
                        ? 'Hindi audio ke sath download hoga'
                        : 'Sorry, Hindi dubbed not available',
                    selected: hindi,
                    enabled: hindiAvailable,
                    onTap: () => setSheetState(() => hindi = true),
                  ),
                  choiceRow(
                    title: 'English Audio',
                    subtitle: 'English audio ke sath download hoga',
                    selected: !hindi,
                    enabled: true,
                    onTap: () => setSheetState(() => hindi = false),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Quality',
                    style: TextStyle(
                      color: Color(0xFF9EA3AE),
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ...qualities.map(
                    (q) => choiceRow(
                      title: q,
                      subtitle: qualityHint[q]!,
                      selected: quality == q,
                      enabled: true,
                      onTap: () => setSheetState(() => quality = q),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      icon: const Icon(Icons.file_download_outlined, size: 20),
                      label: Text(
                        'Download — ${hindi ? 'Hindi' : 'English'} • $quality',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFE50914),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 15),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: () => Navigator.pop(
                          ctx, (hindi: hindi, quality: quality)),
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Download My Downloads mein save hoga, phir offline chalega. Jo quality server par available hogi, us ke sab se qareeb wali milegi.',
                    style: TextStyle(color: Color(0xFF9EA3AE), fontSize: 11),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );
}
