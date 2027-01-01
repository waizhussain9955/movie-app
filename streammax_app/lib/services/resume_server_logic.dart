/// Abdul 2026-12-31: Resume reopens on the server that was
/// actually playing last time (saved in watch history).
///
/// Timing rule he asked for:
/// - First resume attempt on that server: give it 20 seconds
///   to start playing before auto-changing server.
/// - If it still did not play and he backs out and comes in
///   again (second attempt): only 10 seconds, then the player
///   auto-changes to the next server.
/// - Any other (non-resume) server keeps a short watchdog.
///
/// Abdul 2026-12-31 (later): server change was taking too
/// long overall, AND the switch fired just as the video was
/// about to play ("jaisi video chalne wali hoti hai server
/// change ho jata hai") — users will not wait. So the
/// watchdog is progress-aware now, not a blind clock:
///
/// - No load progress at all (no video metadata, nothing
///   buffered): switch EARLY — normal 7s, first resume 12s,
///   second resume 8s. A dead server no longer eats the
///   full cap while the user stares at a spinner.
/// - Real load progress (metadata/duration known, buffering
///   started = level 1; canplay / seconds buffered ahead =
///   level 2, near-play) pushes the deadline out, but only
///   up to the outer cap: normal 12s, first resume 20s,
///   second resume 10s. The 20/10 resume rule stays the cap.
/// - At the deadline, if the video is provably near-play
///   (readyState canplay or data buffered ahead), ONE 4s
///   grace is granted instead of switching at the exact
///   moment playback was about to start. Grace is once per
///   load, so a stalled buffer still switches right after.
///
/// Pure logic, no Flutter imports, so tool tests can pin the
/// numbers down.
class ResumeServerLogic {
  ResumeServerLogic._();

  /// Outer caps while load progress keeps arriving.
  static const int normalWatchdogSeconds = 12;
  static const int firstResumeWatchdogSeconds = 20;
  static const int secondResumeWatchdogSeconds = 10;

  /// Switch this early when the load shows NO progress at
  /// all: the server is dead, waiting longer only loses the
  /// user. The proven last-played server gets more patience
  /// on its first resume attempt than a fresh server.
  static const int normalNoProgressSeconds = 7;
  static const int firstResumeNoProgressSeconds = 12;
  static const int secondResumeNoProgressSeconds = 8;

  /// Cross-origin iframe embeds hide their buffering from
  /// the monitor: container-ready alone earns at least the
  /// old 9s, so an invisible-but-loading embed is not cut
  /// earlier than before this change.
  static const int containerReadyMinSeconds = 9;

  /// One-time grace at the deadline when the video is
  /// near-play (buffered / canplay) instead of switching
  /// at the moment it was about to start.
  static const int nearPlayGraceSeconds = 4;

  /// A visible video element (poster + controls on screen,
  /// screenshot Server 3 2026-12-31) is alive evidence even
  /// before metadata/buffering is readable: on slow 4G the
  /// metadata can take longer than the normal 12s cap, and
  /// switching then is exactly "chalne wali thi, server
  /// change ho gaya". Such a load earns an 18s cap. The
  /// second-resume 10s rule Abdul set is unchanged.
  static const int videoReadyCapSeconds = 18;
  static const int aliveGraceSeconds = 6;

  static int capForVideoReady({
    required bool isResumeServer,
    required int resumeAttempt,
  }) {
    final cap = watchdogSeconds(
        isResumeServer: isResumeServer, resumeAttempt: resumeAttempt);
    if (isResumeServer && resumeAttempt > 1) return cap;
    return cap > videoReadyCapSeconds ? cap : videoReadyCapSeconds;
  }

  /// Load-progress levels reported by the player monitor.
  static const int progressNone = 0;
  static const int progressLoading = 1;
  static const int progressNearPlay = 2;

  /// Attempt number for the next resume open, from the saved
  /// consecutive-failure streak. 0 fails -> attempt 1.
  static int attemptFromFails(int fails) => fails < 0 ? 1 : fails + 1;

  /// Outer watchdog cap for a load. [isResumeServer] is true
  /// only while the loading server is the saved last-played
  /// server for this title/episode; once fallback moves to
  /// another server the normal timing applies again.
  static int watchdogSeconds({
    required bool isResumeServer,
    required int resumeAttempt,
  }) {
    if (!isResumeServer) return normalWatchdogSeconds;
    return resumeAttempt <= 1
        ? firstResumeWatchdogSeconds
        : secondResumeWatchdogSeconds;
  }

  /// Deadline when the load shows no progress at all.
  static int noProgressSeconds({
    required bool isResumeServer,
    required int resumeAttempt,
  }) {
    if (!isResumeServer) return normalNoProgressSeconds;
    return resumeAttempt <= 1
        ? firstResumeNoProgressSeconds
        : secondResumeNoProgressSeconds;
  }

  /// How far a progress report pushes the deadline, counted
  /// from the moment the report arrives. Near-play progress
  /// (buffered ahead) earns more patience than metadata.
  static int progressExtensionSeconds(int level) {
    if (level >= progressNearPlay) return 5;
    if (level >= progressLoading) return 3;
    return 0;
  }

  /// New deadline (seconds from load start) after a progress
  /// report at [elapsedSeconds]. Never moves the deadline
  /// backwards and never past the outer [capSeconds]; the
  /// near-play grace past the cap is decided separately at
  /// expiry, once, by the player.
  static double extendedDeadlineSeconds({
    required double currentDeadlineSeconds,
    required double elapsedSeconds,
    required int level,
    required int capSeconds,
  }) {
    final candidate = elapsedSeconds + progressExtensionSeconds(level);
    if (candidate <= currentDeadlineSeconds) {
      return currentDeadlineSeconds;
    }
    final cap = capSeconds.toDouble();
    return candidate > cap ? cap : candidate;
  }
}
