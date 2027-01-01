import 'legal_screen.dart';
import '../widgets/ads/publisher_ad_slot.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../models/movie.dart';
import '../services/settings_service.dart';
import '../services/update_service.dart';
import '../services/watch_history_service.dart';
import 'movie_detail_screen.dart';
import 'server_test_screen.dart';

/// Finding 110: history removal with an Undo snackbar, shared
/// by the profile top-3 list and the full Watch History screen.
Future<bool> confirmHistoryDelete(BuildContext context) async {
  if (!SettingsService().isParentalEnabled) return true;
  return ProfileTab.showVerifyPinDialog(context);
}

Future<void> removeHistoryWithUndo(BuildContext context, WatchEntry entry,
    {bool alreadyVerified = false}) async {
  // Finding 171: history delete is PIN-gated like settings.
  if (!alreadyVerified && SettingsService().isParentalEnabled) {
    final ok = await ProfileTab.showVerifyPinDialog(context);
    if (!ok || !context.mounted) return;
  }
  WatchHistoryService().remove(entry.key);
  ScaffoldMessenger.of(context).hideCurrentSnackBar();
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text('Removed "${entry.title}" from Watch History'),
      backgroundColor: const Color(0xFF131720),
      duration: const Duration(seconds: 4),
      action: SnackBarAction(
        label: 'Undo',
        textColor: const Color(0xFFE50914),
        onPressed: () => WatchHistoryService().restore(entry),
      ),
    ),
  );
}

/// Finding 278: corrupt stored history used to be a dead end
/// (empty list, Clear All disabled, saves blocked forever).
/// This PIN-gated reset removes the corrupt data + its backup
/// so history can start fresh without clearing all app data.
Future<void> confirmResetCorruptHistory(BuildContext context) async {
  if (SettingsService().isParentalEnabled) {
    final verified = await ProfileTab.showVerifyPinDialog(context);
    if (!verified || !context.mounted) return;
  }
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: const Color(0xFF131720),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: const Text('Reset watch history?',
          style: TextStyle(color: Colors.white, fontSize: 17)),
      content: const Text(
        'Saved watch history could not be read. Resetting removes '
        'the unreadable data so resume and Continue Watching work '
        'again. Downloads and settings are not affected.',
        style: TextStyle(color: Color(0xFF9EA3AE), fontSize: 13),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFE50914)),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Reset history',
              style: TextStyle(color: Colors.white)),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  final done = await WatchHistoryService().resetCorruptHistory();
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(done
          ? 'Watch history reset. Resume will work again.'
          : 'Could not reset watch history. Try again.'),
      backgroundColor: const Color(0xFF131720),
    ),
  );
}

class ProfileTab extends StatelessWidget {
  const ProfileTab({super.key});

  static const MethodChannel _networkChannel =
      MethodChannel('com.waiz.streammax/network');

  Future<void> _openCastSheet(BuildContext context) async {
    showModalBottomSheet(
      context: context,
      // Finding 81: landscape / large system font must scroll,
      // not overflow and clip the options.
      isScrollControlled: true,
      backgroundColor: const Color(0xFF131720),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(Icons.cast_connected_rounded, color: Color(0xFFE50914), size: 24),
                  SizedBox(width: 10),
                  Text(
                    'Cast to Smart TV',
                    style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              const Text(
                'Google Cast is available inside the player (cast icon) for direct streams. For embed servers, use Android Wireless Display / Screen Cast below.',
                style: TextStyle(color: Color(0xFFB0B7C3), fontSize: 13, height: 1.45),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  icon: const Icon(Icons.settings_input_antenna_rounded, color: Colors.white),
                  label: const Text(
                    'Open Android Cast Settings',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFE50914),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: () async {
                    Navigator.pop(ctx);
                    bool opened = false;
                    try {
                      opened = await _networkChannel.invokeMethod<bool>('openCastSettings') ?? false;
                    } catch (_) {}
                    if (!opened && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Please open Wireless Display / Cast from your phone Quick Settings.'),
                          backgroundColor: Color(0xFF131720),
                        ),
                      );
                    }
                  },
                ),
              ),
            ],
          ),
          ),
        ),
      ),
    );
  }

  Future<void> _openProtectedAction(BuildContext context, VoidCallback action) async {
    if (!SettingsService().isParentalEnabled) {
      action();
      return;
    }
    final ok = await showVerifyPinDialog(context);
    if (ok && context.mounted) {
      action();
    }
  }

  void _showQualitySelector(BuildContext context) {
    final current = SettingsService().defaultQuality;
    var busy = false; // Finding 122: double-tap guard.
    showModalBottomSheet(
      context: context,
      // Finding 81: see cast sheet.
      isScrollControlled: true,
      backgroundColor: const Color(0xFF131720),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Download Quality',
                style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              const Text(
                'Preferred resolution for downloads. Playback quality is chosen by each server.',
                style: TextStyle(color: Color(0xFF9EA3AE), fontSize: 12),
              ),
              const SizedBox(height: 14),
              ...SettingsService.qualityOptions.map((q) {
                final selected = q == current;
                return ListTile(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  tileColor: selected
                      ? const Color(0xFFE50914).withValues(alpha: 0.14)
                      : const Color(0xFF1A1F2C),
                  title: Text(
                    q == 'Auto'
                        ? 'Auto (Adaptive Bitrate)'
                        : q == '1080p'
                            ? '1080p Full HD'
                            : q == '720p'
                                ? '720p HD'
                                : '480p SD',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: selected ? FontWeight.bold : FontWeight.w500,
                      fontSize: 14,
                    ),
                  ),
                  trailing: selected
                      ? const Icon(Icons.check_circle_rounded, color: Color(0xFFE50914))
                      : const Icon(Icons.radio_button_unchecked, color: Colors.white30),
                  onTap: () async {
                    if (busy) return;
                    busy = true;
                    final saved =
                        await SettingsService().setDefaultQuality(q);
                    if (!saved && ctx.mounted) {
                      ScaffoldMessenger.of(ctx).showSnackBar(
                        const SnackBar(
                            content: Text('Could not save quality')),
                      );
                    }
                    if (ctx.mounted &&
                        (ModalRoute.of(ctx)?.isCurrent ?? false)) {
                      Navigator.pop(ctx);
                    }
                  },
                );
              }).expand((w) => [w, const SizedBox(height: 8)]),
            ],
          ),
          ),
        ),
      ),
    );
  }

  static Future<bool> showVerifyPinDialog(BuildContext context) async {
    final controller = TextEditingController();
    String? error;
    var busy = false; // Finding 122.
    bool? res;
    try {
      res = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF131720),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text('Enter Parental PIN', style: TextStyle(color: Colors.white, fontSize: 17)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: controller,
                keyboardType: TextInputType.number,
                obscureText: true,
                maxLength: 6,
                style: const TextStyle(color: Colors.white, letterSpacing: 4),
                decoration: InputDecoration(
                  hintText: '4-6 digit PIN',
                  hintStyle: const TextStyle(color: Colors.white38, letterSpacing: 0),
                  errorText: error,
                  filled: true,
                  fillColor: const Color(0xFF0A0C10),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFE50914)),
              onPressed: () async {
                if (busy) return;
                busy = true;
                try {
                // Finding 82: persisted lockout after repeated
                // wrong PINs; tell the user how long to wait
                // instead of letting them keep guessing.
                // Empty/short entry is a mistap, not a guess:
                // never let it burn the lockout budget.
                if (controller.text.trim().length < 4) {
                  setDialogState(() => error = 'Enter 4-6 digit PIN');
                  return;
                }
                final settings = SettingsService();
                var wait = await settings.pinLockoutRemaining();
                if (!ctx.mounted) return;
                if (wait > Duration.zero) {
                  setDialogState(() => error =
                      'Too many attempts. Try again in ${wait.inSeconds + 1}s');
                  return;
                }
                final valid =
                    await settings.verifyParentalPin(controller.text);
                if (!ctx.mounted) return;
                if (valid) {
                  if (ModalRoute.of(ctx)?.isCurrent ?? false) {
                    Navigator.pop(ctx, true);
                  }
                } else {
                  wait = await settings.pinLockoutRemaining();
                  if (!ctx.mounted) return;
                  setDialogState(() => error = wait > Duration.zero
                      ? 'Too many attempts. Try again in ${wait.inSeconds + 1}s'
                      : 'Incorrect PIN');
                }
                } finally {
                  busy = false;
                }
              },
              child: const Text('Verify', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
      );
    } finally {
      // Finding 70: dialog controllers must not leak.
      controller.dispose();
    }
    return res ?? false;
  }

  Future<void> _showParentalSheet(BuildContext context) async {
    final enabled = SettingsService().isParentalEnabled;
    if (!enabled) {
      final pinCtrl = TextEditingController();
      final confirmCtrl = TextEditingController();
      String? error;
      var busy = false; // Finding 122.
      try {
        await showDialog<void>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            backgroundColor: const Color(0xFF131720),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: const Text('Set Parental Control PIN', style: TextStyle(color: Colors.white, fontSize: 17)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Protects download and quality settings with a 4-6 digit PIN (stored hashed).',
                  style: TextStyle(color: Color(0xFF9EA3AE), fontSize: 12),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: pinCtrl,
                  keyboardType: TextInputType.number,
                  // Finding 109: digits only, no sign via paste.
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                  ],
                  obscureText: true,
                  maxLength: 6,
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    labelText: 'New PIN (4-6 digits)',
                    labelStyle: const TextStyle(color: Colors.white60),
                    filled: true,
                    fillColor: const Color(0xFF0A0C10),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: confirmCtrl,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                  ],
                  obscureText: true,
                  maxLength: 6,
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    labelText: 'Confirm PIN',
                    labelStyle: const TextStyle(color: Colors.white60),
                    errorText: error,
                    filled: true,
                    fillColor: const Color(0xFF0A0C10),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFE50914)),
                onPressed: () async {
                  if (busy) return;
                  busy = true;
                  try {
                  if (!RegExp(r'^\d{4,6}$').hasMatch(pinCtrl.text.trim())) {
                    setDialogState(() => error = 'Enter 4-6 digits only');
                    return;
                  }
                  if (pinCtrl.text.trim() != confirmCtrl.text.trim()) {
                    setDialogState(() => error = 'PINs do not match');
                    return;
                  }
                  final ok = await SettingsService().setParentalPin(pinCtrl.text);
                  if (!ctx.mounted) return;
                  if (ok) {
                    Navigator.pop(ctx);
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Parental Control PIN enabled.'),
                        backgroundColor: Color(0xFF131720),
                      ),
                    );
                  } else {
                    // Save was not confirmed (finding 58): never
                    // claim the PIN is on when it may not be stored.
                    setDialogState(
                      () => error = 'Could not save PIN, please try again',
                    );
                  }
                  } finally {
                    busy = false;
                  }
                },
                child: const Text('Enable PIN', style: TextStyle(color: Colors.white)),
              ),
            ],
          ),
        ),
        );
      } finally {
        // Finding 70: dialog controllers must not leak.
        pinCtrl.dispose();
        confirmCtrl.dispose();
      }
      return;
    }

    // Already enabled -> Verify PIN to disable or reset
    showModalBottomSheet(
      context: context,
      // Finding 81: see cast sheet.
      isScrollControlled: true,
      backgroundColor: const Color(0xFF131720),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Parental Control (Active)',
                style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 14),
              ListTile(
                leading: const Icon(Icons.lock_open_rounded, color: Color(0xFFE50914)),
                title: const Text('Disable Parental Control', style: TextStyle(color: Colors.white)),
                subtitle: const Text('Requires current PIN verification', style: TextStyle(color: Color(0xFF9EA3AE), fontSize: 12)),
                onTap: () async {
                  Navigator.pop(ctx);
                  final verified = await showVerifyPinDialog(context);
                  if (verified) {
                    final done =
                        await SettingsService().resetParentalPin();
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            done
                                ? 'Parental Control disabled.'
                                : 'Could not remove PIN, please try again',
                          ),
                          backgroundColor: const Color(0xFF131720),
                        ),
                      );
                    }
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.restart_alt_rounded, color: Colors.amber),
                title: const Text('Reset PIN', style: TextStyle(color: Colors.white)),
                subtitle: const Text('Requires current PIN verification', style: TextStyle(color: Color(0xFF9EA3AE), fontSize: 12)),
                onTap: () async {
                  Navigator.pop(ctx);
                  final verified = await showVerifyPinDialog(context);
                  if (!verified || !context.mounted) return;
                  final confirm = await showDialog<bool>(
                    context: context,
                    builder: (dCtx) => AlertDialog(
                      backgroundColor: const Color(0xFF131720),
                      title: const Text('Reset Parental PIN?', style: TextStyle(color: Colors.white)),
                      content: const Text(
                        'This will remove your current parental PIN lock.',
                        style: TextStyle(color: Color(0xFF9EA3AE), fontSize: 13),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(dCtx, false),
                          child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
                        ),
                        ElevatedButton(
                          style: ElevatedButton.styleFrom(backgroundColor: Colors.amber[800]),
                          onPressed: () => Navigator.pop(dCtx, true),
                          child: const Text('Reset', style: TextStyle(color: Colors.white)),
                        ),
                      ],
                    ),
                  );
                  if (confirm == true) {
                    final done =
                        await SettingsService().resetParentalPin();
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            done
                                ? 'Parental PIN has been reset.'
                                : 'Could not reset PIN, please try again',
                          ),
                          backgroundColor: const Color(0xFF131720),
                        ),
                      );
                    }
                  }
                },
              ),
            ],
          ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = SettingsService();
    return Scaffold(
      backgroundColor: const Color(0xFF0A0C10),
      appBar: AppBar(
        title: const Text('My Profile', style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: const Color(0xFF0A0C10),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const PublisherAdSlot(placement: 'profile'),
          ValueListenableBuilder<String>(
            valueListenable: settings.profileNameNotifier,
            builder: (context, name, _) =>
                ValueListenableBuilder<int>(
              valueListenable: settings.profileColorNotifier,
              builder: (context, color, __) => Column(
                children: [
                  Semantics(
                    // Finding 83: TalkBack must hear this is the
                    // edit-profile button, not just a letter/icon.
                    button: true,
                    label: 'Edit profile',
                    onTap: () => _openProtectedAction(
                        context, () => _showEditProfileDialog(context)),
                    child: ExcludeSemantics(
                      child: GestureDetector(
                    onTap: () => _openProtectedAction(
                        context, () => _showEditProfileDialog(context)),
                    child: Stack(
                      children: [
                        CircleAvatar(
                          radius: 40,
                          backgroundColor: Color(color),
                          // Finding 129: emoji/flag/symbol-first
                          // names get the person icon, never a
                          // broken surrogate glyph.
                          child: name.trim().isEmpty ||
                                  !RegExp(r'^[\p{L}\p{N}]', unicode: true)
                                      .hasMatch(name.trim())
                              ? const Icon(Icons.person,
                                  size: 48, color: Colors.white)
                              : Text(
                                  String.fromCharCode(
                                          name.trim().runes.first)
                                      .toUpperCase(),
                                  // Finding 81: fixed-radius circle;
                                  // a 2x system font would spill out.
                                  textScaler: const TextScaler.linear(1.0),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 36,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                        ),
                        const Positioned(
                          right: 0,
                          bottom: 0,
                          child: CircleAvatar(
                            radius: 13,
                            backgroundColor: Color(0xFF131720),
                            child: Icon(Icons.edit_rounded,
                                size: 14, color: Colors.white),
                          ),
                        ),
                      ],
                    ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    name.trim().isEmpty ? 'Tap to set your name' : name,
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 4),
          Center(
            // Finding 244: long-pressing the version is the only
            // way to unlock the hidden Server Test tile below
            // (session-only). Normal users never see it.
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onLongPress: () {
                if (ServerTestScreen.unlocked.value) return;
                ServerTestScreen.unlocked.value = true;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Server Test unlocked for this session'),
                    backgroundColor: Color(0xFF131720),
                  ),
                );
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: 12, vertical: 6),
                child: Text(
                  'App Version: v${UpdateService.currentVersion} (Code ${UpdateService.currentVersionCode})',
                  style: TextStyle(color: Colors.grey[500], fontSize: 12),
                ),
              ),
            ),
          ),
          const SizedBox(height: 28),
          _buildWatchHistorySection(context),
          _buildSettingTile(
            Icons.system_update_rounded,
            'Check for Updates',
            'Current version: v${UpdateService.currentVersion} (Tap to check)',
            onTap: () => UpdateService().checkUpdate(context, silent: false),
            iconColor: const Color(0xFF34C759),
          ),
          // Finding 244: hidden until unlocked (see version
          // long-press above); never shown to normal users.
          ValueListenableBuilder<bool>(
            valueListenable: ServerTestScreen.unlocked,
            builder: (context, unlocked, _) => unlocked
                ? _buildSettingTile(
                    Icons.speed_rounded,
                    'Server Test (TEST)',
                    'Naye servers phone par test karo',
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const ServerTestScreen(),
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          _buildSettingTile(
            Icons.cast_rounded,
            'Cast to Smart TV',
            'Player mein cast icon, ya Wireless Display',
            onTap: () => _openCastSheet(context),
          ),
          ValueListenableBuilder<String>(
            valueListenable: settings.defaultQualityNotifier,
            builder: (context, quality, _) => _buildSettingTile(
              Icons.high_quality_rounded,
              'Download Quality',
              quality == 'Auto'
                  ? 'Auto (Adaptive)'
                  : quality == '1080p'
                      ? '1080p Full HD'
                      : quality == '720p'
                          ? '720p HD'
                          : '480p SD',
              onTap: () => _openProtectedAction(context, () => _showQualitySelector(context)),
            ),
          ),
          ValueListenableBuilder<bool>(
            valueListenable: settings.wifiOnlyNotifier,
            builder: (context, wifiOnly, _) => Container(
              margin: const EdgeInsets.only(bottom: 12),
              decoration: BoxDecoration(
                color: const Color(0xFF131720),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFF202634)),
              ),
              child: SwitchListTile(
                secondary: const Icon(Icons.wifi_rounded, color: Color(0xFFE50914)),
                title: const Text(
                  'Download on Wi-Fi Only',
                  style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  wifiOnly ? 'Mobile data downloads blocked' : 'Downloads allowed on any network',
                  style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 12),
                ),
                activeThumbColor: const Color(0xFFE50914),
                value: wifiOnly,
                onChanged: (val) => _openProtectedAction(
                  context,
                  () async {
                    final saved =
                        await settings.setWifiOnlyDownload(val);
                    if (!saved && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                            content: Text('Could not save setting')),
                      );
                    }
                  },
                ),
              ),
            ),
          ),
          ValueListenableBuilder<bool>(
            valueListenable: settings.parentalEnabledNotifier,
            builder: (context, parentalOn, _) => _buildSettingTile(
              parentalOn ? Icons.lock_rounded : Icons.lock_outline_rounded,
              'Parental Control (PIN Lock)',
              parentalOn ? 'Enabled (PIN protected)' : 'Disabled — Tap to set PIN',
              iconColor: parentalOn ? const Color(0xFF34C759) : const Color(0xFFE50914),
              onTap: () => _showParentalSheet(context),
            ),
          ),
          _buildSettingTile(
            Icons.privacy_tip_rounded,
            'Privacy Policy',
            'How your data is used',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const LegalScreen(
                  title: 'Privacy Policy',
                  body: LegalScreen.privacyPolicy,
                ),
              ),
            ),
          ),
          _buildSettingTile(
            Icons.description_rounded,
            'Terms & Conditions',
            'Rules for using StreamMax',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const LegalScreen(
                  title: 'Terms & Conditions',
                  body: LegalScreen.terms,
                ),
              ),
            ),
          ),
          _buildSettingTile(
            Icons.info_outline_rounded,
            'About Us',
            'v${UpdateService.currentVersion} (Official Pro Edition)',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const LegalScreen(
                  title: 'About Us',
                  body: LegalScreen.aboutUs,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }


  Future<void> _showEditProfileDialog(BuildContext context) async {
    final settings = SettingsService();
    final nameCtrl = TextEditingController(text: settings.profileName);
    var selectedColor = settings.profileColor;
    var busy = false; // Finding 122.
    const colors = [
      0xFFE50914, 0xFF7B1FA2, 0xFF1976D2, 0xFF00897B,
      0xFFF57C00, 0xFFC2185B, 0xFF455A64, 0xFF6D4C41,
    ];
    // Finding 83: spoken names for the colour swatches.
    const colorNames = [
      'Red', 'Purple', 'Blue', 'Teal',
      'Orange', 'Pink', 'Blue grey', 'Brown',
    ];
    try {
      await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF131720),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text('Your Profile',
              style: TextStyle(color: Colors.white, fontSize: 17)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: nameCtrl,
                maxLength: 30,
                style: const TextStyle(color: Colors.white),
                decoration: InputDecoration(
                  labelText: 'Your name',
                  labelStyle: const TextStyle(color: Colors.white60),
                  filled: true,
                  fillColor: const Color(0xFF0A0C10),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
              ),
              const SizedBox(height: 6),
              const Text('Avatar color',
                  style: TextStyle(color: Colors.white60, fontSize: 12)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: colors.asMap().entries.map((entry) {
                  final c = entry.value;
                  final selected = selectedColor == c;
                  // Finding 83: label + selected state for
                  // TalkBack, and a 48dp hit area (the visible
                  // circle stays 36dp).
                  return Semantics(
                    button: true,
                    selected: selected,
                    label: 'Avatar colour ${colorNames[entry.key]}',
                    onTap: () =>
                        setDialogState(() => selectedColor = c),
                    child: ExcludeSemantics(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () =>
                            setDialogState(() => selectedColor = c),
                        child: SizedBox(
                          width: 48,
                          height: 48,
                          child: Center(
                            child: CircleAvatar(
                              radius: 18,
                              backgroundColor: Color(c),
                              child: selected
                                  ? const Icon(Icons.check_rounded,
                                      color: Colors.white, size: 18)
                                  : null,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child:
                  const Text('Cancel', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFE50914)),
              onPressed: () async {
                if (busy) return;
                busy = true;
                try {
                  final saved = await settings.setProfile(
                      nameCtrl.text, selectedColor);
                  if (!saved && ctx.mounted) {
                    ScaffoldMessenger.of(ctx).showSnackBar(
                      const SnackBar(
                          content: Text('Could not save profile')),
                    );
                    return;
                  }
                  if (ctx.mounted &&
                      (ModalRoute.of(ctx)?.isCurrent ?? false)) {
                    Navigator.pop(ctx);
                  }
                } finally {
                  busy = false;
                }
              },
              child:
                  const Text('Save', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
      );
    } finally {
      // Finding 70: dialog controllers must not leak.
      nameCtrl.dispose();
    }
  }

  // ── Watch History (local resume entries) ────────────────────────────
  Widget _buildWatchHistorySection(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: WatchHistoryService().revision,
      builder: (context, _, __) {
        return FutureBuilder<List<WatchEntry>>(
          future: WatchHistoryService().getAllFuture(),
          builder: (context, snapshot) {
            final entries = snapshot.data ?? const <WatchEntry>[];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Watch History',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    if (entries.isNotEmpty ||
                        WatchHistoryService().loadFailed)
                      TextButton(
                        onPressed: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const WatchHistoryScreen(),
                          ),
                        ),
                        child: const Text(
                          'See more',
                          style: TextStyle(
                              color: Color(0xFFE50914), fontSize: 12.5),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                if (entries.isEmpty && WatchHistoryService().loadFailed)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 16),
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: const Color(0xFF131720),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFF202634)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Watch history could not be read. Reset it '
                          'so resume works again.',
                          style: TextStyle(
                              color: Color(0xFF9EA3AE), fontSize: 12.5),
                        ),
                        const SizedBox(height: 8),
                        TextButton(
                          onPressed: () =>
                              confirmResetCorruptHistory(context),
                          child: const Text('Reset history',
                              style: TextStyle(
                                  color: Color(0xFFE50914),
                                  fontSize: 12.5)),
                        ),
                      ],
                    ),
                  )
                else if (entries.isEmpty)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 16),
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: const Color(0xFF131720),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFF202634)),
                    ),
                    child: const Text(
                      'Nothing watched yet. Movies and episodes you '
                      'start will appear here so you can resume them.',
                      style: TextStyle(
                          color: Color(0xFF9EA3AE), fontSize: 12.5),
                    ),
                  )
                else
                  ...entries.take(3).map((entry) => Dismissible(
                        key: ValueKey('history_${entry.key}'),
                        direction: DismissDirection.endToStart,
                        background: Container(
                          margin: const EdgeInsets.only(bottom: 10),
                          alignment: Alignment.centerRight,
                          padding: const EdgeInsets.only(right: 18),
                          decoration: BoxDecoration(
                            color: const Color(0xFFE50914),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: const Icon(Icons.delete_rounded,
                              color: Colors.white),
                        ),
                        confirmDismiss: (_) => confirmHistoryDelete(context),
                        onDismissed: (_) =>
                            removeHistoryWithUndo(context, entry,
                                alreadyVerified: true),
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 10),
                          decoration: BoxDecoration(
                            color: const Color(0xFF131720),
                            borderRadius: BorderRadius.circular(14),
                            border:
                                Border.all(color: const Color(0xFF202634)),
                          ),
                          child: ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 6),
                            leading: ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: entry.posterUrl != null &&
                                      entry.posterUrl!.isNotEmpty
                                  ? CachedNetworkImage(
                                      imageUrl: tmdbResizedUrl(
                                          entry.posterUrl!, 'w185'),
                                      memCacheWidth: 150,
                                      width: 42,
                                      height: 60,
                                      fit: BoxFit.cover,
                                      errorWidget: (_, __, ___) =>
                                          Container(
                                        width: 42,
                                        height: 60,
                                        color: const Color(0xFF1A1F2C),
                                        child: const Icon(
                                            Icons.movie_rounded,
                                            color: Colors.white24),
                                      ),
                                    )
                                  : Container(
                                      width: 42,
                                      height: 60,
                                      color: const Color(0xFF1A1F2C),
                                      child: const Icon(
                                          Icons.movie_rounded,
                                          color: Colors.white24),
                                    ),
                            ),
                            title: Text(
                              entry.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Column(
                                crossAxisAlignment:
                                    CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    [
                                      if (entry.episodeLabel.isNotEmpty)
                                        entry.episodeLabel,
                                      '${(entry.progress * 100).round()}% watched',
                                    ].join(' • '),
                                    style: const TextStyle(
                                        color: Color(0xFF9EA3AE),
                                        fontSize: 11.5),
                                  ),
                                  const SizedBox(height: 6),
                                  ClipRRect(
                                    borderRadius:
                                        BorderRadius.circular(4),
                                    child: LinearProgressIndicator(
                                      value: entry.progress,
                                      minHeight: 4,
                                      backgroundColor: Colors.white12,
                                      valueColor:
                                          const AlwaysStoppedAnimation<
                                                  Color>(
                                              Color(0xFFE50914)),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            trailing: IconButton(
                              icon: const Icon(Icons.close_rounded,
                                  color: Color(0xFF7E8695), size: 20),
                              tooltip: 'Remove from history',
                              // Finding 277: same PIN + Undo path as
                              // swipe / full-screen delete.
                              onPressed: () =>
                                  removeHistoryWithUndo(context, entry),
                            ),
                            onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => MovieDetailScreen(
                                    movie: entry.toMovie(),
                                    resumeEntry: entry),
                              ),
                            ),
                          ),
                        ),
                      )),
                const SizedBox(height: 8),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildSettingTile(
    IconData icon,
    String title,
    String subtitle, {
    VoidCallback? onTap,
    Color? iconColor,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: const Color(0xFF131720),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF202634)),
      ),
      child: ListTile(
        onTap: onTap,
        leading: Icon(icon, color: iconColor ?? const Color(0xFFE50914)),
        title: Text(title, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
        subtitle: Text(subtitle, style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 12)),
        trailing: const Icon(Icons.chevron_right, color: Color(0xFF7E8695)),
      ),
    );
  }
}

/// Full watch-history screen: every entry, clear-all, per-item remove.
/// The profile tab only previews the latest few and links here.
class WatchHistoryScreen extends StatelessWidget {
  const WatchHistoryScreen({super.key});

  Future<void> _confirmClear(BuildContext context) async {
    // Finding 171: clear-all is PIN-gated.
    if (SettingsService().isParentalEnabled) {
      final verified = await ProfileTab.showVerifyPinDialog(context);
      if (!verified || !context.mounted) return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF131720),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Clear watch history?',
            style: TextStyle(color: Colors.white, fontSize: 17)),
        content: const Text(
          'All resume entries will be removed. This cannot be undone.',
          style: TextStyle(color: Color(0xFF9EA3AE), fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFE50914)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear all',
                style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (ok == true) await WatchHistoryService().clearAll();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0A0C10),
      appBar: AppBar(
        title: const Text('Watch History',
            style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: const Color(0xFF0A0C10),
        actions: [
          ValueListenableBuilder<int>(
            valueListenable: WatchHistoryService().revision,
            builder: (context, _, __) =>
                FutureBuilder<List<WatchEntry>>(
              future: WatchHistoryService().getAllFuture(),
              builder: (context, snapshot) {
                // Finding 278: Clear all must stay reachable when
                // history is corrupt (entries read as empty).
                final has = (snapshot.data ?? const []).isNotEmpty ||
                    WatchHistoryService().loadFailed;
                return TextButton(
                  onPressed: has ? () => _confirmClear(context) : null,
                  child: Text(
                    'Clear all',
                    style: TextStyle(
                      color: has
                          ? const Color(0xFFE50914)
                          : Colors.white24,
                      fontSize: 13,
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
      body: ValueListenableBuilder<int>(
        valueListenable: WatchHistoryService().revision,
        builder: (context, _, __) => FutureBuilder<List<WatchEntry>>(
          future: WatchHistoryService().getAllFuture(),
          builder: (context, snapshot) {
            final entries = snapshot.data ?? const <WatchEntry>[];
            if (entries.isEmpty && WatchHistoryService().loadFailed) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        'Watch history could not be read. Reset it '
                        'so resume and Continue Watching work again.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            color: Color(0xFF9EA3AE), fontSize: 13),
                      ),
                      const SizedBox(height: 12),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFE50914)),
                        onPressed: () =>
                            confirmResetCorruptHistory(context),
                        child: const Text('Reset history',
                            style: TextStyle(color: Colors.white)),
                      ),
                    ],
                  ),
                ),
              );
            }
            if (entries.isEmpty) {
              return const Center(
                child: Padding(
                  padding: EdgeInsets.all(32),
                  child: Text(
                    'Nothing watched yet. Movies and episodes you '
                    'start will appear here so you can resume them.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Color(0xFF9EA3AE), fontSize: 13),
                  ),
                ),
              );
            }
            return ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: entries.length,
              itemBuilder: (context, i) {
                final entry = entries[i];
                return Dismissible(
                  key: ValueKey('history_full_${entry.key}'),
                  direction: DismissDirection.endToStart,
                  background: Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    alignment: Alignment.centerRight,
                    padding: const EdgeInsets.only(right: 18),
                    decoration: BoxDecoration(
                      color: const Color(0xFFE50914),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(Icons.delete_rounded,
                        color: Colors.white),
                  ),
                  confirmDismiss: (_) => confirmHistoryDelete(context),
                        onDismissed: (_) =>
                      removeHistoryWithUndo(context, entry,
                          alreadyVerified: true),
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF131720),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFF202634)),
                    ),
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                      leading: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: entry.posterUrl != null &&
                                entry.posterUrl!.isNotEmpty
                            ? CachedNetworkImage(
                                imageUrl: tmdbResizedUrl(
                                    entry.posterUrl!, 'w185'),
                                memCacheWidth: 150,
                                width: 42,
                                height: 60,
                                fit: BoxFit.cover,
                                errorWidget: (_, __, ___) => Container(
                                  width: 42,
                                  height: 60,
                                  color: const Color(0xFF1A1F2C),
                                  child: const Icon(Icons.movie_rounded,
                                      color: Colors.white24),
                                ),
                              )
                            : Container(
                                width: 42,
                                height: 60,
                                color: const Color(0xFF1A1F2C),
                                child: const Icon(Icons.movie_rounded,
                                    color: Colors.white24),
                              ),
                      ),
                      title: Text(
                        entry.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              [
                                if (entry.episodeLabel.isNotEmpty)
                                  entry.episodeLabel,
                                '${(entry.progress * 100).round()}% watched',
                              ].join(' • '),
                              style: const TextStyle(
                                  color: Color(0xFF9EA3AE), fontSize: 11.5),
                            ),
                            const SizedBox(height: 6),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: LinearProgressIndicator(
                                value: entry.progress,
                                minHeight: 4,
                                backgroundColor: Colors.white12,
                                valueColor:
                                    const AlwaysStoppedAnimation<Color>(
                                        Color(0xFFE50914)),
                              ),
                            ),
                          ],
                        ),
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.close_rounded,
                            color: Color(0xFF7E8695), size: 20),
                        tooltip: 'Remove from history',
                        onPressed: () =>
                            removeHistoryWithUndo(context, entry),
                      ),
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) =>
                              MovieDetailScreen(
                                  movie: entry.toMovie(),
                                  resumeEntry: entry),
                        ),
                      ),
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}
