import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../models/movie.dart';

void showServerSelectionSheet({
  required BuildContext context,
  required List<StreamServer> servers,
  required int selectedIndex,
  required ValueChanged<int> onSelectServer,

  /// Finding 92: the player already capped this list (best 5 +
  /// selected + GOT Hindi pin). Capping again here dropped the
  /// play4u.org pin, so an already-capped list is shown as-is.
  bool alreadyCapped = false,
  int visibleCap = 10,

  /// Finding 133: live visible-selection; auto-fallback behind
  /// an open sheet updates the check-mark instead of leaving it
  /// on the failed server.
  ValueListenable<int>? selectedListenable,

  /// Smart playback state per row position:
  /// Working / Slow / Failed / Unverified. Working means
  /// actual video progress was observed; a poster or embed
  /// page loading is never Working.
  Map<int, String> stateLabels = const {},

  /// Row positions with a verified Hindi source.
  Set<int> hindiFlagIndices = const {},

  /// Sab se neeche 'Auto Switching' button. Null ho to button
  /// nahi dikhta. Ye dabane par hi app khud server check
  /// karke chalne wala lagati hai; warna kabhi khud nahi badalti.
  VoidCallback? onAutoSwitching,
}) {
  final effectiveListenable =
      selectedListenable ?? ValueNotifier<int>(selectedIndex);
  // Visible cap: takreeban 10 servers (Abdul plan), plus selected
  // Hindi Watch pin beyond the cap. Returned index is the
  // original pool index, not the capped-list position.
  final visibleIndices = alreadyCapped
      ? <int>[for (var i = 0; i < servers.length; i++) i]
      : <int>[
          for (var i = 0; i < servers.length && i < visibleCap; i++) i,
        ];
  if (!alreadyCapped) {
    // Finding 240: backup selected ya Hindi pin extra row mein
    // aaye; aakhri slot (Server 5) badalna use sheet se ghayab
    // kar deta tha. Dono extra hon to dono dikhein, ek dusre
    // ko na kaate.
    for (var i = visibleCap; i < servers.length; i++) {
      final s = servers[i];
      if ((i == selectedIndex || isHindiWatchServer(s)) &&
          !visibleIndices.contains(i)) {
        visibleIndices.add(i);
      }
    }
  }
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF131720),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) {
      return ValueListenableBuilder<int>(
        valueListenable: effectiveListenable,
        builder: (ctx, liveSelected, _) => Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(ctx).size.height * 0.85,
        ),
        child: SafeArea(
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
                    const Icon(Icons.dns_rounded, color: Color(0xFFE50914), size: 22),
                    const SizedBox(width: 10),
                    const Text(
                      'Choose Server',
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
                const SizedBox(height: 4),
                Flexible(
                  child: SingleChildScrollView(
                    physics: const BouncingScrollPhysics(),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ...visibleIndices.map((idx) {
                          final s = servers[idx];
                          final visiblePos =
                              visibleIndices.indexOf(idx);
                          // Finding 240: liveSelected visible
                          // position bhi ho sakta hai (player,
                          // alreadyCapped) aur pool index bhi
                          // (seedha caller); backup row par dono
                          // mein se jo match kare wahi selected.
                          // Extra row (visiblePos >= 5) Server 5
                          // ke baad aati hai, us ki jagah nahi
                          // leti, aur label "Backup Server" hai
                          // (circle mein "B") — "Server 6" kabhi
                          // nahi (Abdul rule: numbering 1-5).
                          final isSelected = idx == liveSelected ||
                              visiblePos == liveSelected;
                          return Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? const Color(0xFFE50914).withValues(alpha: 0.15)
                                  : const Color(0xFF1A1F2C),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: isSelected
                                    ? const Color(0xFFE50914)
                                    : const Color(0xFF202634),
                              ),
                            ),
                            child: ListTile(
                              dense: true,
                              leading: CircleAvatar(
                                radius: 12,
                                backgroundColor: isSelected
                                    ? const Color(0xFFE50914)
                                    : const Color(0xFF2B3244),
                                child: Text(
                                  visiblePos >= visibleCap
                                      ? 'B'
                                      : '${visiblePos + 1}',
                                  style: TextStyle(
                                    color: isSelected
                                        ? Colors.white
                                        : const Color(0xFF9EA3AE),
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              title: Text(
                                // Finding 98/240: visible position
                                // matches the circle; extra row
                                // "Backup Server (...)" hai.
                                // Hindi flag sirf verified Hindi
                                // source par (actual Hindi playback
                                // ya known Hindi-only server).
                                (hindiFlagIndices.contains(idx)
                                        ? '🇮🇳 '
                                        : '') +
                                    serverDisplayName(s, visiblePos,
                                        visibleCap: visibleCap),
                                style: TextStyle(
                                  color: isSelected
                                      ? Colors.white
                                      : const Color(0xFFD0D4DC),
                                  fontWeight: isSelected
                                      ? FontWeight.bold
                                      : FontWeight.w500,
                                  fontSize: 13,
                                ),
                              ),
                              subtitle: Text(
                                stateLabels[idx] != null
                                    ? '${stateLabels[idx]} • Quality: ${s.quality}'
                                    : (s.status != 'active'
                                        ? s.status
                                        : 'Unverified • Quality: ${s.quality}'),
                                style: const TextStyle(
                                  color: Color(0xFF9EA3AE),
                                  fontSize: 10.5,
                                ),
                              ),
                              trailing: isSelected
                                  ? const Icon(Icons.check_circle_rounded,
                                      color: Color(0xFFE50914), size: 18)
                                  : null,
                              onTap: () {
                                Navigator.pop(ctx);
                                // Finding 107: tapping the
                                // already-selected server only
                                // closes the sheet; it must not
                                // reload the playing stream.
                                if (!isSelected) onSelectServer(idx);
                              },
                            ),
                          );
                        }),
                        if (onAutoSwitching != null) ...[
                          const SizedBox(height: 6),
                          Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            decoration: BoxDecoration(
                              color: const Color(0xFFE50914)
                                  .withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                  color: const Color(0xFFE50914)),
                            ),
                            child: ListTile(
                              dense: true,
                              leading: const CircleAvatar(
                                radius: 12,
                                backgroundColor: Color(0xFFE50914),
                                child: Icon(Icons.autorenew_rounded,
                                    color: Colors.white, size: 14),
                              ),
                              title: const Text(
                                'Auto Switching',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                ),
                              ),
                              subtitle: const Text(
                                'App khud server check karke chalne '
                                'wala lagayegi',
                                style: TextStyle(
                                    color: Color(0xFF9EA3AE),
                                    fontSize: 10.5),
                              ),
                              onTap: () {
                                Navigator.pop(ctx);
                                onAutoSwitching();
                              },
                            ),
                          ),
                        ],
                        const SizedBox(height: 6),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1A1F2C),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: const Color(0xFF2B3244)),
                          ),
                          child: const Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.info_outline_rounded, color: Colors.amber, size: 18),
                              SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'Switch server anytime if one is unavailable or slow for this title.',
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
        ),
        ),
      );
    },
  );
}
