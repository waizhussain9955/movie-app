import 'package:flutter/material.dart';

/// Privacy Policy / Terms & Conditions, shown from My Profile.
class LegalScreen extends StatelessWidget {
  final String title;
  final String body;
  const LegalScreen({super.key, required this.title, required this.body});

  static const String privacyPolicy = '''
Last updated: 29 December 2026

Welcome to StreamMax. Your privacy matters to us. This Privacy Policy explains what information the app uses, how it is used, and the choices you have. By using StreamMax, you agree to this policy.

1. Information stored on your device
StreamMax is designed to keep your personal data on your own phone. The following information is stored only on your device and is never sent to us:
• Your profile name and avatar colour
• Your watch history and Continue Watching list
• Movies and episodes you download for offline viewing
• Your app settings, such as video quality, Wi-Fi-only downloads, and parental control PIN
• A crash log, saved only on this device if the app closes unexpectedly, to help diagnose problems

We do not have access to this information. If you delete the app, this data is deleted with it.

2. Anonymous usage statistics
To understand how the app is used and fix problems, StreamMax sends anonymous, aggregate usage statistics, such as the app version, which screens are opened, and that a search, playback or download happened (for a search, only how long the search text was). These statistics do not include your name, profile, watch history, the titles you watch or download, or the words you search for, and they are not tied to a persistent user ID. Because they are anonymous and aggregate, statistics already sent cannot be recalled or deleted for one phone when the app is uninstalled; uninstalling stops any further statistics.

3. Information we do not collect
StreamMax does not ask you to create an account. We do not collect your name, email address, phone number, contacts, photos, or location. We do not sell any personal information to anyone.

4. Third-party streaming sources
StreamMax is a media player and browser. Movies and series are streamed from third-party sources that we do not own or control. When you play a title, your device connects directly to that source, and the source may see standard technical information such as your IP address and device type, and may use cookies under its own privacy policy. We recommend reviewing the privacy policies of those sources. We are not responsible for their data practices.

5. Posters and movie information
Movie posters, titles, ratings, and descriptions are provided by public movie databases. Loading a poster connects your device to that database's image servers, which may log standard technical requests.

6. Downloads
Downloaded titles are saved in the app's private storage on your device. They are not uploaded anywhere. You can delete any download at any time from the Downloads screen.

7. Notifications
If you allow notifications, the app may notify you about new content and download progress. Delivering notifications uses a device notification token and topic subscriptions handled by the notification service; the token identifies the app installation for delivery only and is not linked to your profile or watch history. You can turn notifications off at any time in your phone's settings.

8. Children's privacy
StreamMax is not directed at children under 13, and we do not knowingly collect information from children. Parents can use the built-in Parental Control PIN to protect app settings.

9. Data security
Your personal data listed in section 1 stays on your device, so its security depends on your device's own protection, such as your screen lock. Keep your phone secure and only install the app from trusted sources.

10. Your choices
You are in control: clear your watch history from My Profile, delete downloads, change or remove your profile name, turn off notifications in your phone's settings, and uninstall the app to remove all locally stored data and stop anonymous usage statistics.

11. Changes to this policy
We may update this Privacy Policy from time to time. The updated version will be available inside the app, and continued use of StreamMax means you accept the changes.

12. Contact us
If you have any questions about this Privacy Policy, please contact the developer through the app's store listing.
''';

  static const String terms = '''
Last updated: 19 December 2026

Welcome to StreamMax. Please read these Terms & Conditions carefully. By downloading or using StreamMax, you agree to these terms. If you do not agree, please do not use the app.

1. About StreamMax
StreamMax is a media player and content browser that helps you discover and watch movies and TV series. StreamMax does not host, upload, store, or own any movies, series, or other media on its own servers. All content is provided by independent third-party sources.

2. Your responsibilities
You agree to use StreamMax only for lawful, personal, and non-commercial purposes. You are responsible for complying with the laws of your country, including copyright law, when you stream or download content. You must not use the app to infringe the rights of others.

3. Third-party content
Content availability, quality, language options (including Hindi dubbed titles), and download options depend entirely on third-party sources. Titles may be added, changed, or removed by those sources at any time without notice. We do not guarantee that any specific title, server, or quality will always be available.

4. Downloads and offline viewing
The download feature is provided for your personal offline viewing only. You must not copy, share, sell, upload, or redistribute downloaded content. Downloaded files remain the property of their respective rights holders.

5. Copyright
All movie and series titles, posters, and artwork belong to their respective owners. If you are a rights holder and believe content available through a third-party source infringes your rights, please contact that source directly, as StreamMax does not host the content and cannot remove it from the source.

6. Acceptable use
You agree not to: misuse or attempt to break the app; use the app for any illegal activity; attempt to access other users' data; or interfere with the app's normal operation.

7. Availability and changes
We may update, improve, or change features of StreamMax at any time. Some features may require an internet connection, and streaming quality depends on your connection speed and device.

8. Disclaimer
StreamMax is provided "as is" and "as available", without warranties of any kind, express or implied. We do not warrant that the app will always be uninterrupted, error-free, or that streams will always work.

9. Limitation of liability
To the maximum extent permitted by law, the developer of StreamMax is not liable for any indirect, incidental, or consequential damages arising from your use of the app or from third-party content and services.

10. Changes to these terms
We may update these Terms & Conditions from time to time. The latest version will always be available inside the app. Continued use of StreamMax after changes means you accept the updated terms.

11. Contact
For questions about these terms, please contact the developer through the app's store listing.
''';

  static const String aboutUs = '''
Welcome to StreamMax — your all-in-one destination for movies and TV series.

StreamMax brings together trending movies, popular TV series, Pakistani dramas, Bollywood and Hollywood blockbusters, anime, and Hindi dubbed titles in one simple, fast app. Whether you want the latest release, a complete series season, or a family favourite, StreamMax helps you find it and start watching in seconds.

What you can do with StreamMax:

• Watch in HD — stream movies and episodes in high quality with multiple servers, so if one server is slow you can switch to another instantly.
• Hindi dubbed content — enjoy popular movies and series with Hindi audio, including full Hindi seasons of your favourite shows.
• Download for offline — save movies and episodes to your phone and watch them anywhere, even without internet.
• Continue Watching — pick up exactly where you left off; StreamMax remembers your position in every title.
• Watch History — your latest 50 watched titles (finished titles are removed automatically); clear it anytime from My Profile.
• Cast to TV — send your movie to a Smart TV and enjoy it on the big screen.
• Fast search — find any movie, series, or episode in seconds.
• Personal profile — set your name and avatar colour to make the app your own.
• Parental Control — protect app settings with a PIN.
• Smart player — volume and brightness controls, resume playback, and a screen that stays on while you watch.

Why StreamMax?
We built StreamMax to be simple, lightweight, and easy to use on any phone. No complicated menus — just open the app, choose what to watch, and press play. New titles, servers, and features are added regularly based on what our users ask for.

Thank you for choosing StreamMax. Sit back, relax, and enjoy the show!
''';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0A0C10),
      appBar: AppBar(
        title: Text(title,
            style: const TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: const Color(0xFF0A0C10),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(18),
        child: Text(
          body,
          style: const TextStyle(
              color: Color(0xFFC7CCD6), fontSize: 13.5, height: 1.55),
        ),
      ),
    );
  }
}
