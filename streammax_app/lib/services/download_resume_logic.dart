/// Pure resume decisions for direct downloads (Abdul 2026-12-31:
/// download hone wala hota hai, phir toot kar Try Again bol deta
/// hai — aik bar lag jaye to toote nahi).
///
/// Rules encoded here, all language/quality neutral (the caller
/// keeps item.isHindiAudio + preferredQuality locked on every
/// retry, so Hindi kabhi English mein aur English kabhi Hindi
/// mein khud nahi badalta):
///  * A partial file that is short of the expected total is
///    RESUMED from its actual on-disk bytes, never deleted.
///  * Auto-retry budget is about CONSECUTIVE no-progress
///    failures: a session that moved real bytes resets it, so a
///    download that keeps advancing cannot exhaust retries.
///  * A fresh signed URL for the same file may resume the old
///    .part when identity verifies (ETag, or exact total size).

enum DlPartVerdict {
  /// On-disk bytes are the whole file: finalize.
  complete,

  /// Short of the total: keep the .part and resume same source.
  resumeSameSource,

  /// More bytes than the announced total, or nothing usable:
  /// cannot trust the splice.
  unusable,
}

DlPartVerdict dlPartVerdict({
  required int actualBytes,
  required int expectedTotalBytes,
  required int receivedBytes,
  required bool writeFailed,
}) {
  if (writeFailed || actualBytes <= 0) return DlPartVerdict.unusable;
  if (expectedTotalBytes > 0) {
    if (actualBytes == expectedTotalBytes) return DlPartVerdict.complete;
    if (actualBytes < expectedTotalBytes) {
      return DlPartVerdict.resumeSameSource;
    }
    // Server sent more than it announced but every received byte
    // is on disk: the announced total was wrong, file is whole.
    return receivedBytes == actualBytes
        ? DlPartVerdict.complete
        : DlPartVerdict.unusable;
  }
  // Unknown total: a clean stream end with all bytes on disk is
  // complete; a short disk copy resumes.
  return actualBytes == receivedBytes
      ? DlPartVerdict.complete
      : DlPartVerdict.resumeSameSource;
}

/// Bytes a session must move before its failure stops counting
/// against the consecutive-failure budget.
const int dlProgressResetBytes = 1024 * 1024;

/// True when this session advanced enough that the next failure
/// starts a fresh auto-retry budget instead of exhausting it.
bool dlSessionMadeProgress(int bytesThisSession) =>
    bytesThisSession >= dlProgressResetBytes;

/// Whether a 206 response may append to an existing .part.
/// [sameUrl] is the stored source; a different (fresh signed)
/// URL must prove identity by ETag match, or by exact total
/// size match when no ETag was stored. A total-size mismatch
/// always rejects (different encode/quality splice risk).
bool dlResumeIdentityOk({
  required bool sameUrl,
  required String? storedEtag,
  required String? responseEtag,
  required int storedTotalBytes,
  required int responseTotalBytes,
}) {
  if (storedTotalBytes > 0 &&
      responseTotalBytes > 0 &&
      storedTotalBytes != responseTotalBytes) {
    return false;
  }
  if (sameUrl) {
    // Same URL but a changed ETag means the entity was replaced.
    if (storedEtag != null &&
        storedEtag.isNotEmpty &&
        responseEtag != null &&
        responseEtag.isNotEmpty &&
        storedEtag != responseEtag) {
      return false;
    }
    return true;
  }
  if (storedEtag != null &&
      storedEtag.isNotEmpty &&
      responseEtag != null &&
      responseEtag.isNotEmpty) {
    return storedEtag == responseEtag;
  }
  // No ETag to compare: exact total size is the identity proof.
  return storedTotalBytes > 0 &&
      responseTotalBytes > 0 &&
      storedTotalBytes == responseTotalBytes;
}

/// Parse the total from a 416 `Content-Range: bytes */1234`.
int dlRangeNotSatisfiableTotal(String? contentRange) {
  if (contentRange == null) return 0;
  final m = RegExp(r'\*/(\d+)\s*$').firstMatch(contentRange.trim());
  return m == null ? 0 : int.tryParse(m.group(1)!) ?? 0;
}
