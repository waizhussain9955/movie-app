# StreamMax Security (2027-01-02)
Token: apps POST /token (package+install id) -> 1h HMAC token, secret sirf Cloudflare TOKEN_SECRET env mein. REQUIRE_TOKEN=1 tab lagao jab token wala build live ho, warna purani app band hogi. Website Origin gate (9771.help), browser mein token nahi.
Config KV se: KV key 'config' mein servers.json rakho, Worker pehle wahi dega. CONFIG_SOURCE=kv lagane se GitHub fallback band, app phir bhi Worker se chalegi. Ads/data isi config se backend se jata hai, app update nahi.
Obfuscation: release minify+shrink ON. Build: flutter build apk --release --obfuscate --split-debug-info=build/debug-info (debug-info private rakho).
Repos private (Abdul): GitHub repo > Settings > Danger Zone > Change visibility > Private. Pehle KV config + token test, phir private, warna config band ho sakti hai. Nayi public repo sirf APK release + version.json.
Hadd: package name/install id secret nahi, token chori ho to 1h mein expire, secret badal kar sab token band. App phone par hai, 100% chhupana mumkin nahi.
