/// Pure integrity checks for the in-app update APK download
/// (finding 48). Kept dependency-free so they can be unit-checked
/// from tool/update_integrity_test.dart without Flutter.
///
/// The update request never sends a Range header, so a 206 Partial
/// Content reply can only be a truncated package and must be
/// rejected, not saved as a complete APK.
bool isAcceptableUpdateStatus(int statusCode) => statusCode == 200;

/// Hosts an update APK may legitimately be downloaded from
/// (finding 52). version.json is a hand-edited file: a missing,
/// empty or mistyped `apk_url` must never be able to trap the user
/// in a non-dismissible force-update dialog whose Update button
/// can only fail.
const Set<String> kTrustedUpdateHosts = {
  'github.com',
  'raw.githubusercontent.com',
  'objects.githubusercontent.com',
  'release-assets.githubusercontent.com',
  '9771.help',
  // Finding 262: www/downloads copy-paste links must not
  // silently kill the update.
  'www.9771.help',
  'downloads.9771.help',
};

/// True only for a non-empty https URL on a trusted update host.
bool isValidUpdateApkUrl(String? url) {
  if (url == null || url.trim().isEmpty) return false;
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return false;
  return uri.scheme == 'https' &&
      kTrustedUpdateHosts.contains(uri.host.toLowerCase());
}

/// Soft int parse for version.json numbers: accepts int, double
/// (9.0) and numeric strings ("9") instead of throwing on a cast
/// and silently killing the whole update check (finding 52).
int? parseUpdateInt(Object? value) {
  if (value is int) return value;
  // Finding 261: Infinity/NaN toInt() throws and killed the
  // whole update check.
  if (value is num) return value.isFinite ? value.toInt() : null;
  if (value is String) {
    final asInt = int.tryParse(value.trim());
    if (asInt != null) return asInt;
    final asDouble = double.tryParse(value.trim());
    return (asDouble != null && asDouble.isFinite)
        ? asDouble.toInt()
        : null;
  }
  return null;
}

/// Soft double parse, same reasoning as [parseUpdateInt].
double? parseUpdateDouble(Object? value) {
  if (value is num) {
    final d = value.toDouble();
    return d.isFinite ? d : null;
  }
  if (value is String) {
    final d = double.tryParse(value.trim());
    return (d != null && d.isFinite) ? d : null;
  }
  return null;
}

/// Soft bool parse: accepts true/false and "true"/"false" strings.
bool parseUpdateBool(Object? value) {
  if (value is bool) return value;
  if (value is String) return value.trim().toLowerCase() == 'true';
  return false;
}

/// Soft changelog parse (finding 242): version.json is
/// hand-edited, and writing `changelog` as one string instead
/// of a list used to throw on the cast in AppUpdateInfo.fromJson
/// and silently kill the whole update check. Accept a list, a
/// single string, or newline/bullet-separated lines in a string;
/// anything else degrades to no changelog, never a throw.
List<String> parseUpdateChangelog(Object? value) {
  String clean(String line) {
    var text = line.trim();
    for (final bullet in const ['- ', '• ', '* ']) {
      if (text.startsWith(bullet)) {
        text = text.substring(bullet.length).trim();
        break;
      }
    }
    return text;
  }

  if (value is List) {
    return value
        .where((e) => e != null)
        .map((e) => clean(e.toString()))
        .where((e) => e.isNotEmpty)
        .toList();
  }
  if (value is String) {
    return value
        .split('\n')
        .map(clean)
        .where((e) => e.isNotEmpty)
        .toList();
  }
  return const [];
}

/// Whether the downloaded byte count can be trusted as complete.
///
/// - [expectedBytes]: exact size from version.json `file_size_bytes`
///   when present; must match exactly.
/// - [totalBytes]: Content-Length when the server sent one (> 0);
///   must match exactly.
/// - [fileSizeMb]: approximate size from version.json `file_size_mb`.
///   Only used as a floor when the server gave no Content-Length
///   (chunked reply whose stream may have been cut): the download
///   must reach at least 90% of it. It is approximate in practice
///   (56.1 vs a 56.3 MB APK), so it is never an exact check.
bool updateSizeAcceptable({
  required int receivedBytes,
  required int totalBytes,
  int? expectedBytes,
  double? fileSizeMb,
}) {
  if (receivedBytes <= 0) return false;
  if (expectedBytes != null && expectedBytes > 0) {
    return receivedBytes == expectedBytes;
  }
  if (totalBytes > 0) return receivedBytes == totalBytes;
  if (fileSizeMb != null && fileSizeMb.isFinite && fileSizeMb > 0) {
    final floorBytes = fileSizeMb * 1024 * 1024 * 0.9;
    return receivedBytes >= floorBytes;
  }
  // No size information at all: the ZIP structure check below is
  // the only guard, so do not reject on size alone.
  return true;
}

/// An APK is a ZIP: it must start with the local-file-header
/// signature PK\x03\x04 and end with an End Of Central Directory
/// record (PK\x05\x06) inside the last 64 KiB + 22 bytes. A stream
/// cut short loses the end record, so this catches truncated
/// downloads even when no Content-Length was sent.
///
/// [headBytes] is the first bytes of the file, [tailBytes] the last
/// bytes (up to 65557), [fileLength] the full size.
bool hasApkZipStructure({
  required List<int> headBytes,
  required List<int> tailBytes,
  required int fileLength,
}) {
  if (fileLength < 22) return false;
  if (headBytes.length < 4 ||
      headBytes[0] != 0x50 || // P
      headBytes[1] != 0x4B || // K
      headBytes[2] != 0x03 ||
      headBytes[3] != 0x04) {
    return false;
  }
  // Scan the tail backwards for the EOCD signature; the record is
  // 22 bytes plus an optional comment of up to 65535 bytes, and it
  // must end exactly at the end of the file.
  for (var i = tailBytes.length - 22; i >= 0; i--) {
    if (tailBytes[i] == 0x50 &&
        tailBytes[i + 1] == 0x4B &&
        tailBytes[i + 2] == 0x05 &&
        tailBytes[i + 3] == 0x06) {
      final commentLength = tailBytes[i + 20] | (tailBytes[i + 21] << 8);
      final recordEndFromTailStart = i + 22 + commentLength;
      if (recordEndFromTailStart == tailBytes.length) return true;
    }
  }
  return false;
}

/// Fixed on-disk name for a downloaded update APK (finding 84).
/// The remote `version_name` used to go straight into the file
/// name unsanitised (a slash or `..` in version.json could move
/// or break the write), and every version left its own ~56 MB
/// APK behind forever. One fixed name plus cleanup of the old
/// versioned names keeps at most one update APK on the phone.
const String kUpdateApkFileName = 'streammax_update.apk';

/// True for a file in the updates folder that is ours to delete:
/// the current fixed name or an old `StreamMax_v<version>.apk`.
/// Anything else in that folder is left alone.
bool isStaleUpdateApkName(String fileName) {
  final name = fileName.trim();
  if (name == kUpdateApkFileName) return true;
  return name.startsWith('StreamMax_v') && name.endsWith('.apk');
}
