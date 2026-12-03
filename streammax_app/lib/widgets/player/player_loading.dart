import 'package:flutter/material.dart';

class PlayerLoadingView extends StatelessWidget {
  final bool isOfflineMode;
  final String? serverName;

  const PlayerLoadingView({
    super.key,
    required this.isOfflineMode,
    this.serverName,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.black,
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const CircularProgressIndicator(color: Color(0xFFE50914)),
            const SizedBox(height: 16),
            Text(
              isOfflineMode
                  ? 'Loading local offline video...'
                  : 'Connecting to ${serverName ?? 'High-Speed Stream Mirror'}...',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }
}
