import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/settings_service.dart';
import '../services/update_service.dart';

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
          const Center(
            child: CircleAvatar(
              radius: 40,
              backgroundColor: Color(0xFFE50914),
              child: Icon(Icons.person, size: 48, color: Colors.white),
            ),
          ),
          const SizedBox(height: 12),
          const Center(
            child: Text(
              'Guest User (Guest Mode Active)',
              style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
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
            Icons.info_outline_rounded,
            'About StreamMax',
            'v${UpdateService.currentVersion} (Official Pro Edition)',
            onTap: () {
              showAboutDialog(
                context: context,
                applicationName: 'StreamMax',
                applicationVersion: 'v${UpdateService.currentVersion}',
                applicationLegalese: 'StreamMax Media Player',
              );
            },
          ),
        ],
      ),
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
        borderRadius: BorderRadius.circular(12),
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
