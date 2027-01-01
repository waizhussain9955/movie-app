/// Abdul 2026-12-31: series/drama mein jo server select ho,
/// episode 2, 3, 4 bhi usi server se shuru hon. Wo server
/// us episode par na mile ya fail ho jaye to ranked backup
/// chalega; selected server agli episode par dobara pehle
/// try hoga jab tak user khud doosra server select na kare.
class EpisodeServerLogic {
  EpisodeServerLogic._();

  /// Index of [preferredConfigId] in the resolved pool, or 0
  /// (best ranked backup) when it is absent for this episode.
  static int startIndex(
    List<String?> poolConfigIds,
    String? preferredConfigId,
  ) {
    if (poolConfigIds.isEmpty) return 0;
    final preferred = preferredConfigId?.trim();
    if (preferred == null || preferred.isEmpty) return 0;
    final index = poolConfigIds.indexWhere((id) => id == preferred);
    return index >= 0 ? index : 0;
  }

  /// A manually selected series server is tried first on every
  /// episode, but a failure still falls through to backup
  /// instead of stranding the user on an error screen. Movie
  /// manual-pin behaviour is unchanged.
  static bool shouldFallbackDespitePin({
    required bool userPinned,
    required bool isTv,
  }) => userPinned && isTv;
}
