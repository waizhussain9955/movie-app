# StreamMax TV

Android TV / Google TV app. Separate from the mobile app (`streammax_app/`) — mobile code is not touched by TV work.

Build: `flutter build apk --release`

Roadmap: Android TV + Google TV first; Fire TV and Samsung Tizen later. Website after TV app.

Note: `android/app/src/main/res/mipmap/ic_launcher` and
`res/drawable/tv_banner` are binary logo assets kept in the local
checkout; they must be present locally to build (the manifest
references them). The AdMob App ID in AndroidManifest is Google's
test ID; replace it with the real TV App ID in one build before
enabling TV ads or releasing.
