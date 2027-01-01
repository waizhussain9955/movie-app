import 'package:flutter/material.dart';
import '../../models/movie.dart';
import '../../services/api_service.dart';
import '../../services/download_service.dart';
import '../../services/player/stream_resolver_service.dart';
import 'download_server_sheet.dart';

void showEpisodeSelectionSheet({
  required BuildContext context,
  required Movie movie,
  required int movieId,
  required int seasonNumber,
  required List<Episode>? initialEpisodes,
  required int? currentEpisodeNumber,
  required ValueChanged<List<Episode>> onEpisodesLoaded,
  required ValueChanged<Episode> onSelectEpisode,
  // The player's already-resolved servers for the CURRENT episode, with
  // the playing server's index. Rows for other episodes regenerate their
  // own server list (server URLs embed the episode number).
  List<StreamServer>? servers,
  int? currentServerIndex,
  bool isHindiAudio = false,
  // Tapping the HD Hindi (Play4u) row in an episode's download sheet:
  // the player switches to that episode on the Hindi server and
  // auto-downloads the live stream. Without this the row dead-ended
  // in the server resolver, which has no file for a watch page.
  void Function(Episode episode)? onHindiDownloadEpisode,
}) {
  List<Episode>? episodes = initialEpisodes;
  bool isLoading = false;
  bool hasAttempted = false;
  // Finding 104: guard against double-tapping an episode
  // download while its servers are still resolving.
  bool resolvingDownload = false;

  showModalBottomSheet(
    context: context,
    backgroundColor: const Color(0xFF131720),
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) {
      return StatefulBuilder(
        builder: (modalCtx, setModalState) {
          void startLoad() {
            if (isLoading) return;
            isLoading = true;
            hasAttempted = true;
            ApiService.getSeasonEpisodes(movieId, seasonNumber).then((eps) {
              episodes = eps;
              isLoading = false;
              if (eps.isNotEmpty) onEpisodesLoaded(eps);
              if (modalCtx.mounted) setModalState(() {});
            }).catchError((_) {
              isLoading = false;
              if (modalCtx.mounted) setModalState(() {});
            });
          }

          if (!hasAttempted && (episodes == null || episodes!.isEmpty)) {
            startLoad();
          }

          final eps = episodes ?? [];

          return SafeArea(
            child: Container(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.75,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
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
                      const Icon(Icons.video_library_rounded, color: Color(0xFFE50914), size: 22),
                      const SizedBox(width: 10),
                      Text(
                        'Season $seasonNumber Episodes (${eps.length})',
                        style: const TextStyle(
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
                  if (isLoading && eps.isEmpty)
                    const Expanded(
                      child: Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            CircularProgressIndicator(color: Color(0xFFE50914)),
                            SizedBox(height: 14),
                            Text('Loading episodes...', style: TextStyle(color: Colors.white70, fontSize: 13)),
                          ],
                        ),
                      ),
                    )
                  else if (eps.isEmpty)
                    Expanded(
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text(
                              'No episodes found for this season',
                              style: TextStyle(
                                  color: Color(0xFF9EA3AE), fontSize: 13),
                            ),
                            const SizedBox(height: 12),
                            TextButton.icon(
                              onPressed: () {
                                startLoad();
                                setModalState(() {});
                              },
                              icon: const Icon(Icons.refresh_rounded, size: 16),
                              label: const Text('Retry'),
                            ),
                          ],
                        ),
                      ),
                    )
                  else
                    Expanded(
                      child: ListView.separated(
                        itemCount: eps.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, idx) {
                          final ep = eps[idx];
                          final isCurrent = ep.episodeNumber == currentEpisodeNumber;
                          return Container(
                            decoration: BoxDecoration(
                              color: isCurrent
                                  ? const Color(0xFFE50914).withValues(alpha: 0.15)
                                  : const Color(0xFF1A1F2C),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: isCurrent
                                    ? const Color(0xFFE50914)
                                    : const Color(0xFF202634),
                              ),
                            ),
                            child: ListTile(
                              dense: true,
                              leading: CircleAvatar(
                                radius: 13,
                                backgroundColor: isCurrent
                                    ? const Color(0xFFE50914)
                                    : const Color(0xFF2B3244),
                                child: Text(
                                  '${ep.episodeNumber}',
                                  style: TextStyle(
                                    color: isCurrent
                                        ? Colors.white
                                        : const Color(0xFF9EA3AE),
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              title: Text(
                                ep.name,
                                style: TextStyle(
                                  color: isCurrent
                                      ? Colors.white
                                      : const Color(0xFFD0D4DC),
                                  fontWeight: isCurrent
                                      ? FontWeight.bold
                                      : FontWeight.w500,
                                  fontSize: 13,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                ep.overview.isNotEmpty
                                    ? ep.overview
                                    : 'Episode ${ep.episodeNumber}',
                                style: const TextStyle(
                                  color: Color(0xFF9EA3AE),
                                  fontSize: 10.5,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  ValueListenableBuilder<List<DownloadItem>>(
                                    valueListenable: DownloadService()
                                        .downloadsNotifier,
                                    builder: (context, downloads, _) {
                                      final epDownload = downloads
                                          .where((d) =>
                                              d.movie.id == movie.id &&
                                              d.seasonNumber ==
                                                  seasonNumber &&
                                              d.episodeNumber ==
                                                  ep.episodeNumber)
                                          .firstOrNull;
                                      if (epDownload != null &&
                                          epDownload.isCompleted) {
                                        return const Icon(
                                          Icons.check_circle_rounded,
                                          color: Color(0xFF34C759),
                                          size: 20,
                                        );
                                      }
                                      if (epDownload != null &&
                                          epDownload.isActive) {
                                        return const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Color(0xFFE50914),
                                          ),
                                        );
                                      }
                                      return IconButton(
                                        icon: const Icon(
                                          Icons.file_download_outlined,
                                          color: Colors.white70,
                                          size: 20,
                                        ),
                                        tooltip: 'Download episode',
                                        onPressed: () async {
                                          if (resolvingDownload) return;
                                          final isCurrentRow =
                                              ep.episodeNumber ==
                                                  currentEpisodeNumber;
                                          // Finding 104: another
                                          // episode's servers must be
                                          // resolved exactly like
                                          // playback (HD Hindi
                                          // availability, HDHub4u /
                                          // MovieBox / NetMirror,
                                          // failure-memory + title
                                          // honesty filter). Raw
                                          // generateServers() hid the
                                          // Hindi rows and brought
                                          // dead servers back.
                                          List<StreamServer> displayServers;
                                          if (isCurrentRow &&
                                              servers != null &&
                                              servers.isNotEmpty) {
                                            displayServers = servers!;
                                          } else {
                                            resolvingDownload = true;
                                            final messenger =
                                                ScaffoldMessenger.of(ctx);
                                            messenger.showSnackBar(
                                              const SnackBar(
                                                content: Text(
                                                    'Checking servers for this episode...'),
                                                backgroundColor:
                                                    Color(0xFF131720),
                                                duration:
                                                    Duration(seconds: 2),
                                              ),
                                            );
                                            try {
                                              final resolved =
                                                  await StreamResolverService
                                                      .resolveServers(
                                                movie,
                                                isTv: true,
                                                season: seasonNumber,
                                                episode: ep.episodeNumber,
                                                isHindiAudio: isHindiAudio,
                                              );
                                              displayServers =
                                                  resolved.servers;
                                            } catch (_) {
                                              displayServers = const [];
                                            } finally {
                                              resolvingDownload = false;
                                            }
                                            if (!ctx.mounted) return;
                                            messenger.hideCurrentSnackBar();
                                            if (displayServers.isEmpty) {
                                              messenger.showSnackBar(
                                                const SnackBar(
                                                  content: Text(
                                                      'Is episode ke liye koi server nahi mila.'),
                                                  backgroundColor:
                                                      Color(0xFFE50914),
                                                  duration:
                                                      Duration(seconds: 3),
                                                ),
                                              );
                                              return;
                                            }
                                          }
                                          final playingIndex =
                                              (isCurrentRow && servers != null)
                                                  ? (currentServerIndex ?? -1)
                                                  : -1;
                                          await showDownloadServerSheet(
                                            context: ctx,
                                            servers: displayServers,
                                            currentServerIndex: playingIndex,
                                            onWatchOnlyTap:
                                                onHindiDownloadEpisode == null
                                                    ? null
                                                    : () =>
                                                        onHindiDownloadEpisode(
                                                            ep),
                                            onSelectServer:
                                                (server, index) async {
                                              final messenger =
                                                  ScaffoldMessenger.of(ctx);
                                              final result = server == null
                                                  ? await DownloadService()
                                                      .startDownload(
                                                      movie,
                                                      season: seasonNumber,
                                                      episode:
                                                          ep.episodeNumber,
                                                      episodeTitle:
                                                          'S$seasonNumber E${ep.episodeNumber}: ${ep.name}',
                                                      isHindiAudio:
                                                          isHindiAudio,
                                                    )
                                                  : await DownloadService()
                                                      .startDownloadFromServer(
                                                      movie,
                                                      server,
                                                      season: seasonNumber,
                                                      episode:
                                                          ep.episodeNumber,
                                                      episodeTitle:
                                                          'S$seasonNumber E${ep.episodeNumber}: ${ep.name}',
                                                      isHindiAudio:
                                                          isHindiAudio,
                                                    );
                                              if (modalCtx.mounted) {
                                                messenger.showSnackBar(
                                                  SnackBar(
                                                    content: Text(
                                                        result.message),
                                                    backgroundColor:
                                                        result.isOk
                                                            ? const Color(
                                                                0xFF131720)
                                                            : const Color(
                                                                0xFFE50914),
                                                    duration: const Duration(
                                                        seconds: 4),
                                                  ),
                                                );
                                              }
                                            },
                                          );
                                        },
                                      );
                                    },
                                  ),
                                  const SizedBox(width: 2),
                                  if (isCurrent)
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFE50914),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: const Text(
                                        'PLAYING',
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontSize: 9.5,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    )
                                  else
                                    const Icon(Icons.play_circle_outline,
                                        color: Colors.white54, size: 20),
                                ],
                              ),
                              onTap: () {
                                Navigator.pop(ctx);
                                // Finding 107: tapping the
                                // currently-playing episode only
                                // closes the sheet.
                                if (!isCurrent) onSelectEpisode(ep);
                              },
                            ),
                          );
                        },
                      ),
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
