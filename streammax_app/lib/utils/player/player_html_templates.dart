/// HTML5 player templates for offline loopback files, HLS (.m3u8), and direct MP4 streams.
class PlayerHtmlTemplates {
  static String _escapeAttr(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');

  static String _escapeJs(String value) => value
      .replaceAll('\\', '\\\\')
      .replaceAll("'", "\\'")
      .replaceAll('\n', '')
      .replaceAll('\r', '');

  static String buildOfflinePlayerHtml({
    required String title,
    required String streamUrl,
  }) {
    final safeTitle = _escapeAttr(title);
    final safeUrl = _escapeAttr(streamUrl);
    return '''
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
  <title>$safeTitle (Offline)</title>
  <style>
    * { box-sizing: border-box; margin: 0; padding: 0; }
    body {
      margin: 0;
      background-color: #000;
      color: #fff;
      display: flex;
      align-items: center;
      justify-content: center;
      height: 100vh;
      overflow: hidden;
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
    }
    video {
      width: 100%;
      height: 100%;
      max-height: 100vh;
      object-fit: contain;
      outline: none;
    }
  </style>
</head>
<body>
  <video id="vPlayer" src="$safeUrl" controls autoplay playsinline></video>
  <script>
    window.addEventListener('DOMContentLoaded', function() {
      var v = document.getElementById('vPlayer');
      if (v) {
        v.addEventListener('playing', function() {
          if (window.StreamMaxBridge) window.StreamMaxBridge.postMessage('PLAYBACK_STARTED');
        });
        v.addEventListener('error', function() {
          if (window.StreamMaxBridge) window.StreamMaxBridge.postMessage('STREAM_ERROR:Offline media decode failed');
        });
        v.play().catch(function(){});
      }
    });
  </script>
</body>
</html>
''';
  }

  /// Offline player for a downloaded HLS folder: the loopback serves the
  /// local playlist + segments. Prefers hls.js when its CDN is reachable
  /// (multi-audio switching), otherwise falls back to the WebView's native
  /// HLS support — which is what makes it work fully offline.
  static String buildOfflineHlsPlayerHtml({
    required String title,
    required String streamUrl,
  }) {
    final safeTitle = _escapeAttr(title);
    final safeUrl = _escapeAttr(streamUrl);
    final safeJsUrl = _escapeJs(streamUrl);
    return '''
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
  <title>$safeTitle (Offline)</title>
  <script src="https://cdn.jsdelivr.net/npm/hls.js@1.5.8/dist/hls.min.js"></script>
  <style>
    * { box-sizing: border-box; margin: 0; padding: 0; }
    body {
      margin: 0;
      background-color: #000;
      color: #fff;
      display: flex;
      align-items: center;
      justify-content: center;
      height: 100vh;
      overflow: hidden;
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
    }
    video {
      width: 100%;
      height: 100%;
      max-height: 100vh;
      object-fit: contain;
      outline: none;
    }
  </style>
</head>
<body>
  <video id="vPlayer" controls autoplay playsinline></video>
  <script>
    var v = document.getElementById('vPlayer');
    var m3u8 = '$safeJsUrl';
    v.addEventListener('playing', function() {
      if (window.StreamMaxBridge) window.StreamMaxBridge.postMessage('PLAYBACK_STARTED');
    });
    v.addEventListener('error', function() {
      if (window.StreamMaxBridge) window.StreamMaxBridge.postMessage('STREAM_ERROR:Offline HLS decode failed');
    });
    function tryStartPlay() {
      var p = v.play();
      if (p !== undefined) p.catch(function(){});
    }
    if (window.Hls && Hls.isSupported()) {
      var hls = new Hls({
        enableWorker: true,
        lowLatencyMode: false,
        maxBufferLength: 30,
      });
      hls.loadSource(m3u8);
      hls.attachMedia(v);
      hls.on(Hls.Events.MANIFEST_PARSED, tryStartPlay);
      hls.on(Hls.Events.ERROR, function(evt, data) {
        if (data && data.fatal) {
          if (window.StreamMaxBridge) window.StreamMaxBridge.postMessage('STREAM_ERROR:Offline HLS playback failure');
        }
      });
    } else if (v.canPlayType('application/vnd.apple.mpegurl')) {
      v.src = m3u8;
      v.addEventListener('loadedmetadata', tryStartPlay);
    } else {
      if (window.StreamMaxBridge) window.StreamMaxBridge.postMessage('STREAM_ERROR:HLS unsupported in WebView');
    }
  </script>
</body>
</html>
''';
  }

  static String buildDirectMp4PlayerHtml({
    required String mp4Url,
    String label = 'Direct HD Stream',
  }) {
    final safeUrl = _escapeAttr(mp4Url);
    final safeLabel = _escapeAttr(label);
    return '''
<!DOCTYPE html>
<html>
<head>
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
  <meta name="referrer" content="origin">
  <style>
    * { box-sizing: border-box; margin: 0; padding: 0; }
    html, body {
      background: #000;
      color: #fff;
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
      overflow: hidden;
      width: 100vw;
      height: 100vh;
      display: flex;
      justify-content: center;
      align-items: center;
    }
    #videoContainer {
      position: relative;
      width: 100%;
      height: 100%;
      display: flex;
      align-items: center;
      justify-content: center;
      background: #000;
    }
    .video-wrapper {
      position: relative;
      width: 100%;
      max-width: 100%;
      aspect-ratio: 16 / 9;
      max-height: 100vh;
      display: flex;
      align-items: center;
      justify-content: center;
      background: #000;
    }
    video {
      width: 100%;
      height: 100%;
      object-fit: contain;
      background: #000;
      outline: none;
    }
    #playOverlay {
      position: absolute;
      top: 50%;
      left: 50%;
      transform: translate(-50%, -50%);
      width: 68px;
      height: 68px;
      border-radius: 50%;
      background: rgba(229, 9, 20, 0.95);
      box-shadow: 0 4px 25px rgba(229, 9, 20, 0.6), 0 0 0 3px rgba(255, 255, 255, 0.25);
      display: flex;
      align-items: center;
      justify-content: center;
      cursor: pointer;
      z-index: 50;
      transition: transform 0.18s ease, opacity 0.22s ease;
    }
    #playOverlay.hidden { opacity: 0; pointer-events: none; }
    .audio-pill {
      position: absolute; top: 14px; right: 14px;
      background: rgba(35, 134, 54, 0.92);
      color: white; border: 1px solid rgba(255,255,255,0.25);
      padding: 6px 14px; border-radius: 20px;
      font-size: 12px; font-weight: bold;
      display: flex; align-items: center; gap: 6px;
      z-index: 100;
    }
    #unmuteBtn {
      position: absolute; bottom: 65px; left: 50%; transform: translateX(-50%);
      background: rgba(229, 9, 20, 0.95); color: #fff;
      padding: 10px 20px; border-radius: 25px;
      font-size: 14px; font-weight: bold;
      cursor: pointer; z-index: 150;
      display: none;
    }
  </style>
</head>
<body>
  <div id="videoContainer">
    <div class="video-wrapper">
      <video id="videoPlayer" src="$safeUrl" controls autoplay playsinline controlsList="nodownload"></video>
      <div id="playOverlay" onclick="togglePlayPause()">
        <svg width="30" height="30" viewBox="0 0 24 24" fill="white" style="margin-left: 3px;">
          <path d="M8 5v14l11-7z"/>
        </svg>
      </div>
      <div class="audio-pill"><span>$safeLabel</span></div>
      <div id="unmuteBtn" onclick="unmuteAudio()">Tap to Unmute</div>
    </div>
  </div>
  <script>
    var video = document.getElementById('videoPlayer');
    var overlay = document.getElementById('playOverlay');
    var unmuteBtn = document.getElementById('unmuteBtn');

    function togglePlayPause() {
      if (video.paused) {
        video.muted = false;
        video.play().catch(function() {
          video.muted = true;
          video.play().catch(function(){});
        });
      } else {
        video.pause();
      }
    }

    function unmuteAudio() {
      video.muted = false;
      video.volume = 1.0;
      if (unmuteBtn) unmuteBtn.style.display = 'none';
    }

    video.addEventListener('playing', function() {
      overlay.classList.add('hidden');
      if (window.StreamMaxBridge) window.StreamMaxBridge.postMessage('PLAYBACK_STARTED');
    });
    video.addEventListener('pause', function() {
      overlay.classList.remove('hidden');
    });
    video.addEventListener('error', function() {
      if (window.StreamMaxBridge) window.StreamMaxBridge.postMessage('STREAM_ERROR:Direct MP4 stream unavailable');
    });

    video.addEventListener('loadedmetadata', function() {
      video.muted = false;
      video.volume = 1.0;
      var p = video.play();
      if (p !== undefined) {
        p.catch(function() {
          video.muted = true;
          video.play().catch(function(){});
          if (unmuteBtn) unmuteBtn.style.display = 'block';
        });
      }
    });

    window.addEventListener('click', unmuteAudio, { once: true });
    window.addEventListener('touchstart', unmuteAudio, { once: true });
  </script>
</body>
</html>
''';
  }

  static String buildHlsPlayerHtml({
    required String m3u8Url,
    required bool preferHindi,
    String referer = 'https://net52.cc/',
  }) {
    final safeUrl = _escapeJs(m3u8Url);
    final preferHindiStr = preferHindi ? 'true' : 'false';
    return '''
<!DOCTYPE html>
<html>
<head>
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
  <meta name="referrer" content="origin">
  <script src="https://cdn.jsdelivr.net/npm/hls.js@1.5.8/dist/hls.min.js"></script>
  <style>
    * { box-sizing: border-box; margin: 0; padding: 0; }
    html, body {
      background: #000;
      color: #fff;
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
      overflow: hidden;
      width: 100vw;
      height: 100vh;
      display: flex;
      justify-content: center;
      align-items: center;
    }
    #videoContainer {
      position: relative;
      width: 100%;
      height: 100%;
      display: flex;
      align-items: center;
      justify-content: center;
      background: #000;
    }
    .video-wrapper {
      position: relative;
      width: 100%;
      max-width: 100%;
      aspect-ratio: 16 / 9;
      max-height: 100vh;
      display: flex;
      align-items: center;
      justify-content: center;
      background: #000;
    }
    video {
      width: 100%;
      height: 100%;
      object-fit: contain;
      background: #000;
      outline: none;
    }
    #playOverlay {
      position: absolute;
      top: 50%;
      left: 50%;
      transform: translate(-50%, -50%);
      width: 68px;
      height: 68px;
      border-radius: 50%;
      background: rgba(229, 9, 20, 0.95);
      box-shadow: 0 4px 25px rgba(229, 9, 20, 0.6), 0 0 0 3px rgba(255, 255, 255, 0.25);
      display: flex;
      align-items: center;
      justify-content: center;
      cursor: pointer;
      z-index: 50;
      transition: transform 0.18s ease, opacity 0.22s ease;
    }
    #playOverlay.hidden { opacity: 0; pointer-events: none; }
    .audio-pill {
      position: absolute; top: 14px; right: 14px;
      background: rgba(229, 9, 20, 0.92);
      color: white; border: 1px solid rgba(255,255,255,0.25);
      padding: 6px 14px; border-radius: 20px;
      font-size: 12px; font-weight: bold;
      display: flex; align-items: center; gap: 6px;
      cursor: pointer; z-index: 100;
    }
    #audioModal {
      display: none; position: absolute; inset: 0;
      background: rgba(10,12,16,0.92); z-index: 200;
      flex-direction: column; align-items: center; justify-content: center;
      padding: 20px;
    }
    #audioModal.active { display: flex; }
    .modal-box {
      background: #131720; border: 1px solid #202634;
      border-radius: 16px; padding: 18px; max-width: 330px; width: 100%;
      max-height: 75vh; overflow-y: auto;
    }
    .modal-title { font-size: 16px; font-weight: bold; margin-bottom: 14px; display: flex; justify-content: space-between; align-items: center; }
    .track-item {
      padding: 11px 14px; border-radius: 10px; margin-bottom: 8px;
      background: #1a1f2c; font-size: 13.5px; cursor: pointer;
      display: flex; justify-content: space-between; align-items: center;
      border: 1px solid #202634;
    }
    .track-item.selected { background: rgba(229, 9, 20, 0.18); border-color: #e50914; font-weight: bold; }
    .toast {
      position: absolute; bottom: 50px; left: 50%; transform: translateX(-50%);
      background: rgba(19, 23, 32, 0.95); border: 1px solid #e50914; border-radius: 20px;
      padding: 8px 18px; font-size: 12.5px; color: #fff; z-index: 300; display: none;
    }
  </style>
</head>
<body>
  <div id="videoContainer">
    <div class="video-wrapper">
      <video id="videoPlayer" controls autoplay playsinline controlsList="nodownload"></video>
      <div id="playOverlay" onclick="togglePlayPause()">
        <svg width="30" height="30" viewBox="0 0 24 24" fill="white" style="margin-left: 3px;">
          <path d="M8 5v14l11-7z"/>
        </svg>
      </div>
    </div>
    <button class="audio-pill" onclick="openAudioModal()">
      <span>Audio: <span id="currentAudioName">Dual Audio</span></span>
    </button>
    <button id="unmuteOverlay" style="display:none; position:absolute; bottom:65px; left:50%; transform:translateX(-50%); background:rgba(229,9,20,0.95); color:white; border:none; padding:10px 22px; border-radius:24px; font-size:13px; font-weight:bold; cursor:pointer; z-index:150;" onclick="unmuteAudio()">
      Tap to Unmute
    </button>
    <div id="toast" class="toast"></div>
    <div id="audioModal">
      <div class="modal-box">
        <div class="modal-title">
          <span>Choose Audio Language</span>
          <span style="cursor:pointer;font-size:20px;color:#9ea3ae;" onclick="closeAudioModal()">&times;</span>
        </div>
        <div id="trackList">Loading tracks...</div>
      </div>
    </div>
  </div>
  <script>
    var video = document.getElementById('videoPlayer');
    var playOverlay = document.getElementById('playOverlay');
    var m3u8 = '$safeUrl';
    var preferHindi = $preferHindiStr;
    var hls = null;

    function togglePlayPause() {
      if (video.paused) {
        video.muted = false;
        video.play().catch(function() {
          video.muted = true;
          video.play().catch(function(){});
        });
      } else {
        video.pause();
      }
    }

    video.addEventListener('playing', function() {
      if (playOverlay) playOverlay.classList.add('hidden');
      if (window.StreamMaxBridge) window.StreamMaxBridge.postMessage('PLAYBACK_STARTED');
    });
    video.addEventListener('pause', function() {
      if (playOverlay) playOverlay.classList.remove('hidden');
    });
    video.addEventListener('error', function() {
      if (window.StreamMaxBridge) window.StreamMaxBridge.postMessage('STREAM_ERROR:HLS video element error');
    });

    function unmuteAudio() {
      video.muted = false;
      video.volume = 1.0;
      var btn = document.getElementById('unmuteOverlay');
      if (btn) btn.style.display = 'none';
    }

    window.addEventListener('click', unmuteAudio, { once: true });
    window.addEventListener('touchstart', unmuteAudio, { once: true });

    function showToast(msg) {
      var t = document.getElementById('toast');
      t.innerText = msg;
      t.style.display = 'block';
      setTimeout(function() { t.style.display = 'none'; }, 2600);
    }

    function openAudioModal() {
      document.getElementById('audioModal').classList.add('active');
      renderTracks();
    }
    function closeAudioModal() {
      document.getElementById('audioModal').classList.remove('active');
    }

    function renderTracks() {
      var container = document.getElementById('trackList');
      if (!hls || !hls.audioTracks || hls.audioTracks.length === 0) {
        container.innerHTML = '<div style="color:#9ea3ae;font-size:13px;">Single audio track active</div>';
        return;
      }
      var html = '';
      for (var i = 0; i < hls.audioTracks.length; i++) {
        var tr = hls.audioTracks[i];
        var label = tr.name || tr.lang || ('Audio ' + (i + 1));
        var selected = (i === hls.audioTrack) ? 'selected' : '';
        html += '<div class="track-item ' + selected + '" onclick="selectAudio(' + i + ')">' +
          '<span>' + label + '</span>' +
          (selected ? '<span style="color:#e50914;">Active</span>' : '') +
        '</div>';
      }
      container.innerHTML = html;
    }

    function selectAudio(idx) {
      if (!hls) return;
      hls.audioTrack = idx;
      var tr = hls.audioTracks[idx];
      var name = tr.name || tr.lang || ('Audio ' + (idx + 1));
      document.getElementById('currentAudioName').innerText = name;
      closeAudioModal();
      showToast('Switched to ' + name);
    }

    window.selectAudioByLang = function(prefix) {
      if (!hls || !hls.audioTracks) return;
      var p = (prefix || '').toLowerCase();
      for (var i = 0; i < hls.audioTracks.length; i++) {
        var n = ((hls.audioTracks[i].name || '') + ' ' + (hls.audioTracks[i].lang || '')).toLowerCase();
        if (n.includes(p)) {
          selectAudio(i);
          return;
        }
      }
    };

    function tryStartPlay() {
      video.muted = false;
      video.volume = 1.0;
      var p = video.play();
      if (p !== undefined) {
        p.catch(function() {
          video.muted = true;
          video.play().then(function() {
            var btn = document.getElementById('unmuteOverlay');
            if (btn) btn.style.display = 'block';
          }).catch(function(){});
        });
      }
    }

    if (window.Hls && Hls.isSupported()) {
      hls = new Hls({
        enableWorker: true,
        lowLatencyMode: false,
        maxBufferLength: 30,
      });
      hls.loadSource(m3u8);
      hls.attachMedia(video);
      hls.on(Hls.Events.MANIFEST_PARSED, function() {
        tryStartPlay();
      });
      hls.on(Hls.Events.AUDIO_TRACKS_UPDATED, function(evt, data) {
        var tracks = data.audioTracks || [];
        if (tracks.length > 0 && preferHindi) {
          for (var i = 0; i < tracks.length; i++) {
            var n = ((tracks[i].name || '') + ' ' + (tracks[i].lang || '')).toLowerCase();
            if (n.includes('hi') || n.includes('hindi')) {
              hls.audioTrack = i;
              document.getElementById('currentAudioName').innerText = tracks[i].name || 'Hindi';
              break;
            }
          }
        }
      });
      hls.on(Hls.Events.ERROR, function(evt, data) {
        if (data && data.fatal) {
          if (data.type === Hls.ErrorTypes.NETWORK_ERROR) {
            if (window.StreamMaxBridge) {
              window.StreamMaxBridge.postMessage('STREAM_ERROR:HLS network manifest failure');
            }
          } else if (data.type === Hls.ErrorTypes.MEDIA_ERROR) {
            hls.recoverMediaError();
          } else {
            if (window.StreamMaxBridge) {
              window.StreamMaxBridge.postMessage('STREAM_ERROR:HLS playback failure');
            }
          }
        }
      });
    } else if (video.canPlayType('application/vnd.apple.mpegurl')) {
      video.src = m3u8;
      video.addEventListener('loadedmetadata', tryStartPlay);
    } else {
      if (window.StreamMaxBridge) {
        window.StreamMaxBridge.postMessage('STREAM_ERROR:HLS unsupported in WebView');
      }
    }
  </script>
</body>
</html>
''';
  }
}
