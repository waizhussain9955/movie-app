import 'legal_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../services/settings_service.dart';
import '../services/update_service.dart';
import '../services/watch_history_service.dart';
import 'movie_detail_screen.dart';

class ProfileTab extends StatelessWidget {
  const ProfileTab({super.key});

  static const MethodChannel _networkChannel =
      MethodChannel('com.waiz.streammax/network');

  Future<void> _openCastSheet(BuildContext context) async {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF131720),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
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
                'Native Google Cast SDK media routing is not bundled in this APK. You can stream smoothly on your Smart TV using Android Wireless Display / Screen Cast.',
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
    );
  }

  Future<void> _openProtectedAction(BuildContext context, VoidCallback action) async {
    if (!SettingsService().isParentalEnabled) {
      action();
      return;
    }
    final ok = await _showVerifyPinDialog(context);
    if (ok && context.mounted) {
      action();
    }
  }

  void _showQualitySelector(BuildContext context) {
    final current = SettingsService().defaultQuality;
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF131720),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Default Video Quality',
                style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              const Text(
                'Preferred playback resolution applied to compatible streams.',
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
                    q == 'Auto' ? 'Auto (Adaptive Bitrate)' : '$q HD',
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
                    await SettingsService().setDefaultQuality(q);
                    if (ctx.mounted) Navigator.pop(ctx);
                  },
                );
              }).expand((w) => [w, const SizedBox(height: 8)]),
            ],
          ),
        ),
      ),
    );
  }

  Future<bool> _showVerifyPinDialog(BuildContext context) async {
    final controller = TextEditingController();
    String? error;
    final res = await showDialog<bool>(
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
                final valid = await SettingsService().verifyParentalPin(controller.text);
                if (!ctx.mounted) return;
                if (valid) {
                  Navigator.pop(ctx, true);
                } else {
                  setDialogState(() => error = 'Incorrect PIN');
                }
              },
              child: const Text('Verify', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );
    return res ?? false;
  }

  Future<void> _showParentalSheet(BuildContext context) async {
    final enabled = SettingsService().isParentalEnabled;
    if (!enabled) {
      final pinCtrl = TextEditingController();
      final confirmCtrl = TextEditingController();
      String? error;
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
                  if (pinCtrl.text.trim().length < 4) {
                    setDialogState(() => error = 'Enter at least 4 digits');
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
                    setDialogState(() => error = 'Digits only (4-6 digits)');
                  }
                },
                child: const Text('Enable PIN', style: TextStyle(color: Colors.white)),
              ),
            ],
          ),
        ),
      );
      return;
    }

    // Already enabled -> Verify PIN to disable or reset
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF131720),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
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
                  final verified = await _showVerifyPinDialog(context);
                  if (verified) {
                    await SettingsService().resetParentalPin();
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Parental Control disabled.'),
                          backgroundColor: Color(0xFF131720),
                        ),
                      );
                    }
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.restart_alt_rounded, color: Colors.amber),
                title: const Text('Reset PIN', style: TextStyle(color: Colors.white)),
                subtitle: const Text('Clears existing PIN after confirmation', style: TextStyle(color: Color(0xFF9EA3AE), fontSize: 12)),
                onTap: () async {
                  Navigator.pop(ctx);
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
                    await SettingsService().resetParentalPin();
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Parental PIN has been reset.'),
                          backgroundColor: Color(0xFF131720),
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
          ValueListenableBuilder<String>(
            valueListenable: settings.profileNameNotifier,
            builder: (context, name, _) =>
                ValueListenableBuilder<int>(
              valueListenable: settings.profileColorNotifier,
              builder: (context, color, __) => Column(
                children: [
                  GestureDetector(
                    onTap: () => _showEditProfileDialog(context),
                    child: Stack(
                      children: [
                        CircleAvatar(
                          radius: 40,
                          backgroundColor: Color(color),
                          child: name.trim().isEmpty
                              ? const Icon(Icons.person,
                                  size: 48, color: Colors.white)
                              : Text(
                                  name.trim()[0].toUpperCase(),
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
            child: Text(
              'App Version: v${UpdateService.currentVersion} (Code ${UpdateService.currentVersionCode})',
              style: TextStyle(color: Colors.grey[500], fontSize: 12),
            ),
          ),
          const SizedBox(height: 28),
          _buildWatchHistorySection(context),
          _buildSettingTile(
            Icons.system_update_rounded,
            'Check for Updates',
            'Current version: v${UpdateService.currentVersion} (Tap to check)',
            onTap: () => UpdateService().checkUpdate(context, silent: false),
            iconColor: const Color(0xFF00E676),
          ),
          _buildSettingTile(
            Icons.cast_rounded,
            'Cast to Smart TV',
            'Open Wireless Display / Android Screen Cast',
            onTap: () => _openCastSheet(context),
          ),
          ValueListenableBuilder<String>(
            valueListenable: settings.defaultQualityNotifier,
            builder: (context, quality, _) => _buildSettingTile(
              Icons.high_quality_rounded,
              'Default Video Quality',
              quality == 'Auto' ? 'Auto (Adaptive)' : '$quality Full HD',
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
                  () => settings.setWifiOnlyDownload(val),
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
              iconColor: parentalOn ? const Color(0xFF00E676) : const Color(0xFFE50914),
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
    const colors = [
      0xFFE50914, 0xFF7B1FA2, 0xFF1976D2, 0xFF00897B,
      0xFFF57C00, 0xFFC2185B, 0xFF455A64, 0xFF6D4C41,
    ];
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
                children: colors
                    .map((c) => GestureDetector(
                          onTap: () =>
                              setDialogState(() => selectedColor = c),
                          child: CircleAvatar(
                            radius: 18,
                            backgroundColor: Color(c),
                            child: selectedColor == c
                                ? const Icon(Icons.check_rounded,
                                    color: Colors.white, size: 18)
                                : null,
                          ),
                        ))
                    .toList(),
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
                await settings.setProfile(nameCtrl.text, selectedColor);
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child:
                  const Text('Save', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );
  }

  // ── Watch History (local resume entries) ────────────────────────────
  Widget _buildWatchHistorySection(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: WatchHistoryService().revision,
      builder: (context, _, __) {
        return FutureBuilder<List<WatchEntry>>(
          future: WatchHistoryService().getAll(),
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
                    if (entries.isNotEmpty)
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
                if (entries.isEmpty)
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
                        onDismissed: (_) =>
                            WatchHistoryService().remove(entry.key),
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
                                      imageUrl: entry.posterUrl!,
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
                              onPressed: () => WatchHistoryService()
                                  .remove(entry.key),
                            ),
                            onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => MovieDetailScreen(
                                    movie: entry.toMovie()),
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
              future: WatchHistoryService().getAll(),
              builder: (context, snapshot) {
                final has = (snapshot.data ?? const []).isNotEmpty;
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
          future: WatchHistoryService().getAll(),
          builder: (context, snapshot) {
            final entries = snapshot.data ?? const <WatchEntry>[];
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
                  onDismissed: (_) =>
                      WatchHistoryService().remove(entry.key),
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
                                imageUrl: entry.posterUrl!,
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
                        onPressed: () =>
                            WatchHistoryService().remove(entry.key),
                      ),
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) =>
                              MovieDetailScreen(movie: entry.toMovie()),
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
