"use strict";

/* StreamMax Web — same catalogue and servers as the mobile / TV app. */
const TMDB = "https://api.themoviedb.org/3";
const API_KEY = "15d2ea6d0dc1d476efbca3eba2b9bbfb";
const IMG = "https://image.tmdb.org/t/p/w780";
const IMG_BIG = "https://image.tmdb.org/t/p/original";
/* MovieBox direct server ka darmiyani address (Cloudflare Worker).
   Worker deploy honay ke baad us ka URL yahan lagega. */
const MOVIEBOX_PROXY = "";

/* Backend Phase 5 (2026-12-29): the website reads the same
   servers.json as the mobile and TV apps, so one edit on GitHub
   (enable/disable, dead/slow, order, new embed) reaches every
   client. Built-in defaults below mirror the shipped lineup, so
   the site works offline and before the fetch lands. A failed or
   invalid fetch keeps the last good copy (cached up to 7 days) or
   the defaults; it never empties the server list. Real server
   names stay hidden: buttons only show "Server 1 HD" .. "Server
   5 HD" first and "HD Hindi Server 1" .. 5 last. */
const SERVER_CONFIG_URLS = [
  "../servers.json",
  "https://raw.githubusercontent.com/waizhussain9955/testing-app/main/servers.json",
  "https://cdn.jsdelivr.net/gh/waizhussain9955/testing-app@main/servers.json"
];
const SERVER_CONFIG_DEFAULTS = {
  version: 3,
  servers: [
  {"id": "bingeapi", "kind": "embed", "enabled": true, "status": "alive", "orderEnglish": 10, "orderHindi": 200, "movieUrlTemplate": "https://bingeapi.st/embed/movie/{tmdb}", "tvUrlTemplate": "https://bingeapi.st/embed/tv/{tmdb}/{season}/{episode}"},
  {"id": "play4u", "kind": "embed", "enabled": true, "status": "alive", "orderEnglish": 200, "orderHindi": 10, "movieUrlTemplate": "https://play4u.org/{imdb}", "tvUrlTemplate": "https://play4u.org/series/{imdb}/s-{season2}/ep-{episode2}"},
  {"id": "streamflix", "kind": "embed", "enabled": true, "status": "alive", "orderEnglish": 20, "orderHindi": 210, "movieUrlTemplate": "https://embed.streamflix.one/embed/movie/{tmdb}", "tvUrlTemplate": "https://embed.streamflix.one/embed/tv/{tmdb}/{season}/{episode}"},
  {"id": "vumeto", "kind": "embed", "enabled": true, "status": "alive", "orderEnglish": 210, "orderHindi": 20, "movieUrlTemplate": "https://player.vumeto.live/embed/movie/{tmdb}", "tvUrlTemplate": "https://player.vumeto.live/embed/tv/{tmdb}/{season}/{episode}"},
  {"id": "vidlink", "kind": "embed", "enabled": true, "status": "alive", "orderEnglish": 30, "orderHindi": 220, "movieUrlTemplate": "https://vidlink.pro/movie/{tmdb}?primaryColor=e50914", "tvUrlTemplate": "https://vidlink.pro/tv/{tmdb}/{season}/{episode}?primaryColor=e50914"},
  {"id": "vidrift", "kind": "embed", "enabled": true, "status": "alive", "orderEnglish": 220, "orderHindi": 30, "movieUrlTemplate": "https://embed.vidrift.net/embed/movie/{tmdb}"},
  {"id": "ollyembed", "kind": "embed", "enabled": true, "status": "alive", "orderEnglish": 230, "orderHindi": 40, "movieUrlTemplate": "https://ollyembed.pages.dev/movie/{tmdb}?server=06", "tvUrlTemplate": "https://ollyembed.pages.dev/tv/{tmdb}/{season}/{episode}?server=06"},
  {"id": "xpass", "kind": "embed", "enabled": true, "status": "alive", "orderEnglish": 40, "orderHindi": 230, "movieUrlTemplate": "https://play.xpass.top/e/movie/{tmdb}", "tvUrlTemplate": "https://play.xpass.top/e/tv/{tmdb}/{season}/{episode}"},
  {"id": "beamcube", "kind": "embed", "enabled": true, "status": "alive", "orderEnglish": 50, "orderHindi": 240, "movieUrlTemplate": "https://embed.beamcube.top/embed/movie/{tmdb}", "tvUrlTemplate": "https://embed.beamcube.top/embed/tv/{tmdb}/{season}/{episode}"},
  {"id": "vidsrc-pk", "kind": "embed", "enabled": true, "status": "alive", "orderEnglish": 240, "orderHindi": 50, "movieUrlTemplate": "https://embed.vidsrc.pk/movies/{tmdb}", "tvUrlTemplate": "https://embed.vidsrc.pk/tv/{tmdb}/{season}/{episode}"},
  {"id": "flaxmovies", "kind": "embed", "enabled": true, "status": "alive", "orderEnglish": 250, "orderHindi": 60, "movieUrlTemplate": "https://flaxmovies.xyz/embed/movie/{tmdb}", "tvUrlTemplate": "https://flaxmovies.xyz/embed/tv/{tmdb}/{season}/{episode}"},
  {"id": "vidfast", "kind": "embed", "enabled": true, "status": "alive", "orderEnglish": 60, "orderHindi": 250, "movieUrlTemplate": "https://player.vidfast.vc/movie/{tmdb}", "tvUrlTemplate": "https://player.vidfast.vc/tv/{tmdb}/{season}/{episode}"},
  {"id": "apiplayer", "kind": "embed", "enabled": true, "status": "alive", "orderEnglish": 260, "orderHindi": 70, "movieUrlTemplate": "https://apiplayer.ru/embed/movie/{tmdb}", "tvUrlTemplate": "https://apiplayer.ru/embed/tv/{tmdb}/{season}/{episode}"},
  {"id": "hexa", "kind": "embed", "enabled": true, "status": "alive", "orderEnglish": 70, "orderHindi": 260, "movieUrlTemplate": "https://hexa.su/watch/movie/{tmdb}", "tvUrlTemplate": "https://hexa.su/watch/tv/{tmdb}/{season}/{episode}"},
  {"id": "cinemaos", "kind": "embed", "enabled": true, "status": "alive", "orderEnglish": 80, "orderHindi": 270, "movieUrlTemplate": "https://cinemaos.tech/player/{tmdb}", "tvUrlTemplate": "https://cinemaos.tech/player/{tmdb}/{season}/{episode}"},
  {"id": "nxsha", "kind": "embed", "enabled": true, "status": "alive", "orderEnglish": 270, "orderHindi": 80, "movieUrlTemplate": "https://web.nxsha.app/embed/movie/{tmdb}", "tvUrlTemplate": "https://web.nxsha.app/embed/tv/{tmdb}/{season}/{episode}"},
  {"id": "vidmeth", "kind": "embed", "enabled": true, "status": "alive", "orderEnglish": 90, "orderHindi": 280, "movieUrlTemplate": "https://vidmeth.pro/embed/movie/{tmdb}", "tvUrlTemplate": "https://vidmeth.pro/embed/tv/{tmdb}/{season}/{episode}"},
  {"id": "zxcstream", "kind": "embed", "enabled": true, "status": "alive", "orderEnglish": 280, "orderHindi": 90, "movieUrlTemplate": "https://zxcstream.cc/player/movie/{tmdb}", "tvUrlTemplate": "https://zxcstream.cc/player/tv/{tmdb}/{season}/{episode}"},
  {"id": "vidly", "kind": "embed", "enabled": true, "status": "alive", "orderEnglish": 100, "orderHindi": 290, "movieUrlTemplate": "https://vidly.pro/movie/{tmdb}", "tvUrlTemplate": "https://vidly.pro/tv/{tmdb}/{season}/{episode}"}
  ]
};
let serverConfig = parseServerConfig(SERVER_CONFIG_DEFAULTS) ||
  { version: 3, servers: [] };

function parseServerConfig(data) {
  if (!data || !Array.isArray(data.servers) || !data.servers.length) return null;
  const version = typeof data.version === "number" ? data.version : 1;
  if (version < SERVER_CONFIG_DEFAULTS.version) return null;
  const fallbackById = {};
  SERVER_CONFIG_DEFAULTS.servers.forEach(s => { fallbackById[s.id] = s; });
  const seen = new Set();
  const entries = [];
  for (const item of data.servers) {
    if (!item || typeof item !== "object") continue;
    const id = typeof item.id === "string" ? item.id.trim() : "";
    if (!id || seen.has(id)) continue;
    seen.add(id);
    const fallback = fallbackById[id] || null;
    const kind = typeof item.kind === "string" ? item.kind.trim() : "embed";
    // Provider resolvers exist only in the mobile app.
    if (kind !== "embed") continue;
    const movieUrlTemplate = typeof item.movieUrlTemplate === "string"
      ? item.movieUrlTemplate : (fallback && fallback.movieUrlTemplate) || null;
    const tvUrlTemplate = typeof item.tvUrlTemplate === "string"
      ? item.tvUrlTemplate : (fallback && fallback.tvUrlTemplate) || null;
    if (!movieUrlTemplate && !tvUrlTemplate) continue;
    const order = (key) => typeof item[key] === "number"
      ? item[key] : (fallback ? fallback[key] : 500);
    const statusRaw = (typeof item.status === "string"
      ? item.status : (fallback && fallback.status) || "alive").trim().toLowerCase();
    entries.push({
      id,
      enabled: typeof item.enabled === "boolean"
        ? item.enabled : (fallback ? fallback.enabled !== false : true),
      status: ["alive", "slow", "dead"].includes(statusRaw) ? statusRaw : "alive",
      orderEnglish: order("orderEnglish"),
      orderHindi: order("orderHindi"),
      consecutiveFailures: typeof item.consecutiveFailures === "number" ? item.consecutiveFailures : 0,
      consecutiveSlow: typeof item.consecutiveSlow === "number" ? item.consecutiveSlow : 0,
      lastLatencyMs: typeof item.lastLatencyMs === "number" ? item.lastLatencyMs : 0,
      movieUrlTemplate,
      tvUrlTemplate
    });
  }

  // Generic 5 backend slots (same as mobile/TV): disabled,
  // empty or invalid slots are skipped, existing servers stay.
  const slotSeen = new Set();
  for (const item of Array.isArray(data.slots) ? data.slots : []) {
    try {
      if (!item || typeof item !== "object") continue;
      const n = Number(item.slot);
      if (!Number.isInteger(n) || n < 1 || n > 5 || slotSeen.has(n)) continue;
      slotSeen.add(n);
      if (item.enabled !== true) continue;
      const idType = String(item.idType || "tmdb").toLowerCase() === "imdb" ? "imdb" : "tmdb";
      const valid = (t, tv) => {
        if (typeof t !== "string" || !t.trim()) return false;
        if (!t.includes(idType === "imdb" ? "{imdb}" : "{tmdb}")) return false;
        if (tv && !(t.includes("{season}") || t.includes("{season2}"))) return false;
        if (tv && !(t.includes("{episode}") || t.includes("{episode2}"))) return false;
        const probe = t.replaceAll("{tmdb}", "1").replaceAll("{imdb}", "tt0000001")
          .replaceAll("{season2}", "01").replaceAll("{episode2}", "01")
          .replaceAll("{season}", "1").replaceAll("{episode}", "1");
        if (probe.includes("{") || probe.includes("}")) return false;
        try { const u = new URL(probe);
          return (u.protocol === "https:" || u.protocol === "http:") && u.hostname.includes(".");
        } catch (e) { return false; }
      };
      const movie = valid(item.movieUrlTemplate, false) ? item.movieUrlTemplate.trim() : null;
      const tv = valid(item.tvUrlTemplate, true) ? item.tvUrlTemplate.trim() : null;
      if (!movie && !tv) continue;
      const lang = String(item.language || "english").toLowerCase();
      const hindi = lang === "hindi" || lang === "both" || item.hindiSupport === true;
      const english = lang === "english" || lang === "both";
      const order = Math.min(99, Math.max(1,
        typeof item.displayOrder === "number" ? item.displayOrder : n));
      const id = "slot-" + n;
      if (seen.has(id)) continue;
      seen.add(id);
      entries.push({ id, enabled: true, status: "alive",
        orderEnglish: english ? order : 200 + order,
        orderHindi: hindi ? order : 200 + order,
        consecutiveFailures: 0, consecutiveSlow: 0, lastLatencyMs: 0,
        movieUrlTemplate: movie, tvUrlTemplate: tv });
    } catch (e) { continue; }
  }
  if (!entries.length) return null;
  // A config that hides every server it lists is invalid; checked
  // before backfill so a hide-all edit cannot resurrect defaults.
  if (!entries.some(e => e.enabled && e.status !== "dead")) return null;
  // Backfill omitted known ids: a partial file must not silently
  // delete servers. Hiding one takes enabled=false / status=dead.
  const present = new Set(entries.map(e => e.id));
  SERVER_CONFIG_DEFAULTS.servers.forEach(s => {
    if (!present.has(s.id)) entries.push(Object.assign({}, s));
  });
  const backend = data.backend && typeof data.backend === "object" ? data.backend : {};
  return { version, servers: entries, slots: Array.isArray(data.slots) ? data.slots : [], ads: parseWebAds(data.ads),
    workersUrl: typeof backend.workersUrl === "string" && /^https:\/\//.test(backend.workersUrl.trim()) ? backend.workersUrl.trim().replace(/\/$/, "") : "",
    mirrorConfigUrl: typeof backend.mirrorConfigUrl === "string" && /^https:\/\//.test(backend.mirrorConfigUrl.trim()) ? backend.mirrorConfigUrl.trim() : "" };
}

/* Backend ads control for the website (2026-12-30): servers.json
   ads.web. Default OFF with no ids: nothing is injected and the
   page looks exactly as before. Abdul adds an AdSense client +
   slot (or an https banner scriptUrl) in the backend and flips
   enabled=true; a page refresh picks it up, no site update. */
function parseWebAds(rawAds) {
  const off = { enabled: false, banner: true, adsenseClient: "",
    adsenseSlot: "", scriptUrl: "", scheduleEnabled: false,
    scheduleAdTimesMinutes: [20, 70], scheduleMaxAdsPerSession: 2 };
  try {
    const web = rawAds && typeof rawAds === "object" ? rawAds.web : null;
    if (!web || typeof web !== "object") return off;
    const client = typeof web.adsenseClient === "string"
      ? web.adsenseClient.trim() : "";
    const slot = typeof web.adsenseSlot === "string"
      ? web.adsenseSlot.trim() : "";
    let scriptUrl = typeof web.scriptUrl === "string"
      ? web.scriptUrl.trim() : "";
    try {
      if (scriptUrl && new URL(scriptUrl).protocol !== "https:") {
        scriptUrl = "";
      }
    } catch (e) { scriptUrl = ""; }
    const mobile = rawAds && typeof rawAds === "object" ? rawAds.mobile : null;
    const schedule = (web.schedule && typeof web.schedule === "object")
      ? web.schedule
      : (mobile && typeof mobile === "object" ? mobile.schedule : null);
    let times = [];
    if (schedule && Array.isArray(schedule.adTimesMinutes)) {
      for (const v of schedule.adTimesMinutes) {
        const m = Math.min(1440, Math.max(1, Math.round(Number(v))));
        if (Number.isFinite(m) && !times.includes(m)) times.push(m);
      }
      times.sort((a, b) => a - b);
    }
    if (!times.length) times = [20, 70];
    const rawMax = schedule ? Number(schedule.maxAdsPerSession) : NaN;
    return {
      scheduleEnabled: !!(schedule && schedule.enabled === true),
      scheduleAdTimesMinutes: times,
      scheduleMaxAdsPerSession: Number.isFinite(rawMax)
        ? Math.min(times.length, Math.max(0, Math.round(rawMax))) : times.length,
      enabled: web.enabled === true,
      banner: web.banner !== false,
      adsenseClient: /^ca-pub-\d+$/.test(client) ? client : "",
      adsenseSlot: /^\d+$/.test(slot) ? slot : "",
      scriptUrl
    };
  } catch (e) { return off; }
}

let webAdsApplied = false;
let webAdsScheduleStarted = false;
function applyWebAds() {
  const ads0 = serverConfig.ads;
  if (ads0 && ads0.scheduleEnabled && ads0.enabled && ads0.banner &&
      ((ads0.adsenseClient && ads0.adsenseSlot) || ads0.scriptUrl)) {
    if (webAdsScheduleStarted) return;
    webAdsScheduleStarted = true;
    // Scheduled banner windows (e.g. 20 and 70 minutes, max 2):
    // banner appears at each due time for 5 minutes, then hides.
    // Schedule ships disabled, so nothing changes until enabled.
    ads0.scheduleAdTimesMinutes
      .slice(0, ads0.scheduleMaxAdsPerSession)
      .forEach(minutes => {
        setTimeout(() => {
          webAdsApplied = false;
          showWebAdBanner();
          setTimeout(() => {
            const box = document.getElementById("webAdBanner");
            if (box) box.hidden = true;
          }, 5 * 60 * 1000);
        }, minutes * 60 * 1000);
      });
    return;
  }
  showWebAdBanner();
}
function showWebAdBanner() {
  if (webAdsApplied) return;
  const ads = serverConfig.ads;
  const box = document.getElementById("webAdBanner");
  if (!box || !ads || !ads.enabled || !ads.banner) return;
  const hasAdsense = ads.adsenseClient && ads.adsenseSlot;
  if (!hasAdsense && !ads.scriptUrl) return;
  webAdsApplied = true;
  box.hidden = false;
  if (hasAdsense) {
    const script = document.createElement("script");
    script.async = true;
    script.src = "https://pagead2.googlesyndication.com/pagead/js/" +
      "adsbygoogle.js?client=" + encodeURIComponent(ads.adsenseClient);
    script.crossOrigin = "anonymous";
    document.head.appendChild(script);
    const ins = document.createElement("ins");
    ins.className = "adsbygoogle";
    ins.style.display = "block";
    ins.dataset.adClient = ads.adsenseClient;
    ins.dataset.adSlot = ads.adsenseSlot;
    ins.dataset.adFormat = "auto";
    ins.dataset.fullWidthResponsive = "true";
    box.appendChild(ins);
    (window.adsbygoogle = window.adsbygoogle || []).push({});
  } else {
    const script = document.createElement("script");
    script.async = true;
    script.src = ads.scriptUrl;
    box.appendChild(script);
  }
}

function buildServerUrl(entry, item) {
  const template = item.type === "tv" ? entry.tvUrlTemplate : entry.movieUrlTemplate;
  if (!template) return null;
  if (template.includes("{imdb}") && !state.imdbId) return null;
  const s = state.season, e = state.episode;
  const url = template
    .replaceAll("{tmdb}", String(item.id))
    .replaceAll("{imdb}", state.imdbId || "")
    .replaceAll("{season2}", String(s).padStart(2, "0"))
    .replaceAll("{episode2}", String(e).padStart(2, "0"))
    .replaceAll("{season}", String(s))
    .replaceAll("{episode}", String(e));
  if (url.includes("{") || url.includes("}")) return null;
  try {
    const parsed = new URL(url);
    if (parsed.protocol !== "http:" && parsed.protocol !== "https:") return null;
    if (!parsed.hostname) return null;
  } catch (err) { return null; }
  return url;
}

/* Best five buildable servers for one language, in config order.
   Backups fill a slot when a higher server has no template for
   this title type, so five working buttons still show. */
/* Local web failure memory: a server whose player never loads on
   this browser is demoted (+25, order gap is 10) for 6 hours, so a
   dead server cannot stay Server 1 here either. A successful load
   clears it. Kept separate from mobile/TV scores. */
function webServerFailures() {
  try {
    const raw = JSON.parse(localStorage.getItem("sm_web_server_failures_v1") || "{}");
    const now = Date.now(); let changed = false;
    for (const id of Object.keys(raw)) {
      if (!raw[id] || now - raw[id] > 6 * 60 * 60 * 1000) { delete raw[id]; changed = true; }
    }
    if (changed) localStorage.setItem("sm_web_server_failures_v1", JSON.stringify(raw));
    return raw;
  } catch (e) { return {}; }
}
function markWebServer(id, ok) {
  if (!id) return;
  try {
    const raw = webServerFailures();
    if (ok) delete raw[id]; else raw[id] = Date.now();
    localStorage.setItem("sm_web_server_failures_v1", JSON.stringify(raw));
  } catch (e) {}
}
function serverRank(entry, hindi, failures) {
  /* Health demote like mobile: slow/failing servers drop behind
     the next server instead of staying Server 1. */
  return (hindi ? entry.orderHindi : entry.orderEnglish)
    + (entry.status === "slow" ? 15 : 0)
    + Math.min(30, (entry.consecutiveFailures || 0) * 15)
    + Math.min(10, (entry.consecutiveSlow || 0) * 5)
    + (entry.lastLatencyMs > 3000 ? 5 : 0)
    + (failures[entry.id] ? 25 : 0);
}
function topServers(hindi, item) {
  const failures = webServerFailures();
  const visible = serverConfig.servers
    .filter(e => e.enabled && e.status !== "dead")
    .sort((a, b) => {
      const ka = serverRank(a, hindi, failures);
      const kb = serverRank(b, hindi, failures);
      return ka !== kb ? ka - kb : a.id.localeCompare(b.id);
    });
  const out = [];
  for (const entry of visible) {
    if (out.length >= 5) break;
    const url = buildServerUrl(entry, item);
    if (!url) continue;
    const n = out.length + 1;
    out.push([hindi ? "HD Hindi Server " + n : "Server " + n + " HD", url, entry.id, hindi]);
  }
  return out;
}

async function loadServerConfig() {
  try {
    const cached = localStorage.getItem("sm_servers_config_v1");
    const savedAt = Number(localStorage.getItem("sm_servers_config_at_v1") || 0);
    const age = Date.now() - savedAt;
    if (cached && savedAt && age >= 0 && age <= 7 * 24 * 60 * 60 * 1000) {
      const parsed = parseServerConfig(JSON.parse(cached));
      if (parsed) serverConfig = parsed;
    }
  } catch (e) { /* defaults stay */ }
  const urls = [];
  // Website: Origin gate on Worker (9771.help only). No token in
  // browser code — anything shipped to a browser is public.
  if (serverConfig.workersUrl) urls.push(serverConfig.workersUrl + "/config");
  urls.push(...SERVER_CONFIG_URLS);
  if (serverConfig.mirrorConfigUrl) urls.push(serverConfig.mirrorConfigUrl);
  for (const url of [...new Set(urls)]) {
    try {
      const ctrl = new AbortController();
      const timer = setTimeout(() => ctrl.abort(), 4000);
      const res = await fetch(url, { signal: ctrl.signal });
      clearTimeout(timer);
      if (!res.ok) continue;
      const text = await res.text();
      const parsed = parseServerConfig(JSON.parse(text));
      if (!parsed || parsed.version < serverConfig.version) continue;
      serverConfig = parsed;
      try {
        localStorage.setItem("sm_servers_config_v1", text);
        localStorage.setItem("sm_servers_config_at_v1", String(Date.now()));
      } catch (e) {}
      break;
    } catch (e) { /* try the next address, then keep defaults */ }
  }
  applyWebAds();
  if (state.details) renderServerButtons();
}


const $ = (s, el) => (el || document).querySelector(s);
const $$ = (s, el) => Array.from((el || document).querySelectorAll(s));

const ICONS = {
  flame: '<svg viewBox="0 0 24 24"><path d="M13.5 1.5s.8 3.2-.9 5.6C11 9.4 9 10.6 9 13a4.5 4.5 0 0 0 9 0c0-1.2-.5-2.3-1.2-3.3-.3 1-1 1.8-2 2.2.6-2.8-.3-6.9-1.3-10.4ZM12 22.5A7.5 7.5 0 0 1 4.5 15c0-3.4 2-5.4 3.7-7.2C9.8 6.2 11 4.6 11.3 2c2.9 2.3 4.2 5.4 4 8.4.8-.6 1.4-1.4 1.8-2.4 1.6 1.8 2.4 4.1 2.4 7A7.5 7.5 0 0 1 12 22.5Z"/></svg>',
  tv: '<svg viewBox="0 0 24 24"><path d="M4 5h16a1 1 0 0 1 1 1v11a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1Zm5 13.5h6V20H9v-1.5Z"/></svg>',
  movie: '<svg viewBox="0 0 24 24"><path d="M4 4h16a1 1 0 0 1 1 1v14a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V5a1 1 0 0 1 1-1Zm3 2v3h2V6H7Zm0 5v3h2v-3H7Zm0 5v2h2v-2H7Zm10-10v3h2V6h-2Zm0 5v3h2v-3h-2Zm0 5v2h2v-2h-2Z"/></svg>',
  heart: '<svg viewBox="0 0 24 24"><path d="M12 21s-7.5-4.6-9.7-9A5.4 5.4 0 0 1 12 6.2 5.4 5.4 0 0 1 21.7 12C19.5 16.4 12 21 12 21Z"/></svg>',
  play: '<svg viewBox="0 0 24 24"><path d="M7 4.5v15l13-7.5-13-7.5Z"/></svg>',
  arrow: '<svg viewBox="0 0 24 24"><path d="M5 11h11.2l-4.6-4.6L13 5l7 7-7 7-1.4-1.4L16.2 13H5v-2Z"/></svg>',
  chevL: '<svg viewBox="0 0 24 24"><path d="M15.5 4.5 8 12l7.5 7.5 1.8-1.8L11.6 12l5.7-5.7-1.8-1.8Z"/></svg>',
  chevR: '<svg viewBox="0 0 24 24"><path d="m8.5 4.5 7.5 7.5-7.5 7.5-1.8-1.8L12.4 12 6.7 6.3l1.8-1.8Z"/></svg>',
  plus: '<svg viewBox="0 0 24 24" width="17" height="17"><path d="M11 5h2v6h6v2h-6v6h-2v-6H5v-2h6V5Z"/></svg>',
  check: '<svg viewBox="0 0 24 24" width="17" height="17"><path d="m9.5 16.2-4.2-4.2-1.4 1.4 5.6 5.6 12-12-1.4-1.4z"/></svg>',
  back: '<svg viewBox="0 0 24 24"><path d="M19 11H7.8l4.6-4.6L11 5l-7 7 7 7 1.4-1.4L7.8 13H19v-2Z"/></svg>'
};

/* Sections — same endpoints the app uses */
const SECTIONS = {
  trending: { title: "Trending Now", sub: "Most watched movies this week", type: "movie", path: "/trending/movie/week" },
  series:   { title: "TV Shows", sub: "Trending series and shows", type: "tv", path: "/trending/tv/week" },
  movies:   { title: "Movies", sub: "Trending and popular movies", type: "movie", path: "/movie/popular" },
  hindi:    { title: "Hindi Movies", sub: "Bollywood and Hindi original movies", type: "movie", path: "/discover/movie?with_original_language=hi&sort_by=popularity.desc" },
  korean:   { title: "Korean Drama", sub: "Top rated Korean drama series", type: "tv", path: "/discover/tv?with_original_language=ko&with_genres=18&sort_by=vote_average.desc&vote_count.gte=100" },
  cartoon:  { title: "Cartoon", sub: "Cartoon and anime series", type: "tv", path: "/discover/tv?with_genres=16&sort_by=vote_average.desc&vote_count.gte=200" },
  recent:   { title: "Recently Added", sub: "New movies in cinemas now", type: "movie", path: "/movie/now_playing" },
  topRated: { title: "Top Rated Movies", sub: "Highest rated movies", type: "movie", path: "/movie/top_rated" },
  action:   { title: "Action & Thriller", sub: "Action and thriller movies", type: "movie", path: "/discover/movie?with_genres=28,53&sort_by=popularity.desc" },
  pakistani:{ title: "Pakistani Dramas", sub: "Urdu drama serials", type: "tv", path: "/discover/tv?with_original_language=ur&with_origin_country=PK&with_genres=18&sort_by=popularity.desc" }
};

const HOME_ROWS = [
  ["trending", ICONS.flame],
  ["series", ICONS.tv],
  ["hindi", ICONS.movie],
  ["recent", ICONS.movie],
  ["korean", ICONS.heart],
  ["cartoon", ICONS.tv],
  ["topRated", ICONS.movie],
  ["action", ICONS.flame],
  ["pakistani", ICONS.tv]
];

const state = {
  view: "home",
  heroItems: [],
  heroIndex: 0,
  heroTimer: null,
  grid: { key: null, page: 1, query: "" },
  details: null,
  season: 1,
  episode: 1,
  server: 0,
  imdbId: null,
  hindiAvailable: null,
  movieBox: null
};

/* ---------- helpers ---------- */
function esc(s) {
  return String(s == null ? "" : s).replace(/[&<>"']/g, c => ({
    "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
  }[c]));
}
function toast(msg) {
  const t = $("#toast");
  t.textContent = msg;
  t.classList.add("show");
  clearTimeout(t._timer);
  t._timer = setTimeout(() => t.classList.remove("show"), 1800);
}
async function api(path, page) {
  const sep = path.includes("?") ? "&" : "?";
  const url = TMDB + path + sep + "api_key=" + API_KEY + (page ? "&page=" + page : "");
  const res = await fetch(url);
  if (!res.ok) throw new Error("HTTP " + res.status);
  return res.json();
}
function isReleased(raw) {
  const d = raw.release_date || raw.first_air_date || "";
  return !d || d <= new Date().toISOString().slice(0, 10);
}
function normalize(raw, type) {
  return {
    id: raw.id,
    type: raw.media_type === "tv" || raw.media_type === "movie" ? raw.media_type : type,
    title: raw.title || raw.name || "Untitled",
    overview: raw.overview || "",
    rating: raw.vote_average || 0,
    votes: raw.vote_count || 0,
    year: (raw.release_date || raw.first_air_date || "").slice(0, 4),
    date: raw.release_date || raw.first_air_date || "",
    poster: raw.poster_path ? IMG + raw.poster_path : "",
    backdrop: raw.backdrop_path ? IMG + raw.backdrop_path : (raw.poster_path ? IMG + raw.poster_path : ""),
    backdropBig: raw.backdrop_path ? IMG_BIG + raw.backdrop_path : (raw.poster_path ? IMG_BIG + raw.poster_path : "")
  };
}
function store(key) {
  try { return JSON.parse(localStorage.getItem(key) || "[]"); } catch (e) { return []; }
}
function saveStore(key, list) {
  try { localStorage.setItem(key, JSON.stringify(list.slice(0, 100))); } catch (e) {}
}
function inList(item) {
  return store("sm_mylist").some(x => x.id === item.id && x.type === item.type);
}
function toggleList(item) {
  let list = store("sm_mylist");
  if (inList(item)) {
    list = list.filter(x => !(x.id === item.id && x.type === item.type));
    toast("Removed from My List");
  } else {
    list.unshift(item);
    toast("Added to My List");
  }
  saveStore("sm_mylist", list);
  return inList(item);
}
function addHistory(item) {
  let list = store("sm_history").filter(x => !(x.id === item.id && x.type === item.type));
  list.unshift(item);
  saveStore("sm_history", list);
}

/* ---------- cards ---------- */
function cardHTML(item) {
  const img = item.backdrop || item.poster;
  return '<button class="card" data-open="' + item.type + ":" + item.id + '" aria-label="' + esc(item.title) + '">' +
    (img ? '<img loading="lazy" src="' + esc(img) + '" alt="">' : "") +
    '<span class="card-info">' +
      '<span class="card-title">' + esc(item.title) + "</span>" +
      '<span class="card-meta">' + (item.rating ? '<span class="star">&#9733;</span> ' + item.rating.toFixed(1) : "") +
      (item.year ? "<span>" + esc(item.year) + "</span>" : "") +
      '<span class="hd-tag">HD</span></span>' +
    "</span>" +
    '<span class="card-play">' + ICONS.play + "</span>" +
  "</button>";
}
function bindCards(root) {
  $$("[data-open]", root).forEach(el => {
    el.addEventListener("click", () => {
      const parts = el.dataset.open.split(":");
      openDetails(parts[0], Number(parts[1]));
    });
  });
}

/* ---------- hero ---------- */
function renderHero() {
  const hero = $("#hero");
  const item = state.heroItems[state.heroIndex];
  if (!item) return;
  const listed = inList(item);
  hero.innerHTML =
    '<div class="hero-bg"><img src="' + esc(item.backdropBig) + '" alt=""></div>' +
    '<div class="hero-content">' +
      '<span class="hero-badge">FEATURED</span>' +
      '<h1 class="hero-title' + (item.title.length > 26 ? " long" : "") + '">' + esc(item.title) + "</h1>" +
      '<div class="hero-meta"><span class="star">&#9733; ' + item.rating.toFixed(1) + "</span>" +
      (item.year ? "<span>" + esc(item.year) + "</span>" : "") +
      '<span class="hd-tag">HD</span><span>' + (item.type === "tv" ? "TV Show" : "Movie") + "</span></div>" +
      '<p class="hero-overview">' + esc(item.overview) + "</p>" +
      '<div class="hero-actions">' +
        '<button class="btn-watch" id="heroWatch">' + ICONS.play + " Watch Now</button>" +
        '<button class="btn-list' + (listed ? " in-list" : "") + '" id="heroList">' +
          (listed ? ICONS.check + " In My List" : ICONS.plus + " Add to List") + "</button>" +
      "</div>" +
    "</div>" +
    '<button class="hero-arrow prev" id="heroPrev" aria-label="Previous">' + ICONS.chevL + "</button>" +
    '<button class="hero-arrow next" id="heroNext" aria-label="Next">' + ICONS.chevR + "</button>" +
    '<div class="hero-dots">' + state.heroItems.map((_, i) =>
      '<button class="hero-dot' + (i === state.heroIndex ? " active" : "") + '" data-dot="' + i + '" aria-label="Slide ' + (i + 1) + '"></button>'
    ).join("") + "</div>";

  const nextItem = state.heroItems[(state.heroIndex + 1) % state.heroItems.length];
  if (nextItem) { const pre = new Image(); pre.src = nextItem.backdropBig; }
  $("#heroWatch").addEventListener("click", () => openDetails(item.type, item.id, true));
  $("#heroList").addEventListener("click", () => { toggleList(item); renderHero(); });
  $("#heroPrev").addEventListener("click", () => stepHero(-1, true));
  $("#heroNext").addEventListener("click", () => stepHero(1, true));
  $$("[data-dot]", hero).forEach(d => d.addEventListener("click", () => {
    state.heroIndex = Number(d.dataset.dot); renderHero(); restartHeroTimer();
  }));
}
function stepHero(dir, manual) {
  const n = state.heroItems.length;
  if (!n) return;
  state.heroIndex = (state.heroIndex + dir + n) % n;
  renderHero();
  clearInterval(state.heroTimer);
  if (manual) {
    state.heroTimer = setTimeout(restartHeroTimer, 15000);
  } else {
    restartHeroTimer();
  }
}
function restartHeroTimer() {
  clearInterval(state.heroTimer);
  state.heroTimer = setInterval(() => {
    if (state.view === "home" && !document.hidden) stepHero(1);
  }, 6000);
}

/* ---------- home ---------- */
async function loadHome() {
  const rowsEl = $("#rows");
  rowsEl.innerHTML = HOME_ROWS.map(([key, icon]) =>
    '<section class="row" id="row-' + key + '">' +
      '<div class="row-head"><h2 class="row-title"><span class="row-icon">' + icon + "</span>" +
      esc(SECTIONS[key].title) + "</h2>" +
      '<button class="see-all" data-seeall="' + key + '">See All ' + ICONS.arrow + "</button></div>" +
      '<div class="row-scroll">' + '<div class="skeleton"></div>'.repeat(5) + "</div>" +
    "</section>"
  ).join("");
  $$("[data-seeall]", rowsEl).forEach(b =>
    b.addEventListener("click", () => showGrid(b.dataset.seeall)));

  const results = await Promise.allSettled(HOME_ROWS.map(([key]) => {
    const s = SECTIONS[key];
    return api(s.path, 1).then(d =>
      (d.results || []).filter(r => (r.poster_path || r.backdrop_path) && isReleased(r)).map(r => normalize(r, s.type)));
  }));

  HOME_ROWS.forEach(([key], i) => {
    const row = $("#row-" + key);
    if (!row) return;
    const items = results[i].status === "fulfilled" ? results[i].value : [];
    if (!items.length) { row.remove(); return; }
    $(".row-scroll", row).innerHTML = items.slice(0, 15).map(cardHTML).join("");
    bindCards(row);
    if (key === "trending" && !state.heroItems.length) {
      const cutoff = new Date(Date.now() - 45 * 864e5).toISOString().slice(0, 10);
      state.heroItems = items.filter(x => x.backdropBig && x.overview && x.votes >= 500 && x.date && x.date <= cutoff).slice(0, 5);
      state.heroIndex = 0;
      renderHero();
      restartHeroTimer();
    }
  });

  if (!rowsEl.children.length) {
    rowsEl.innerHTML = '<div class="grid-empty">Could not load content. Check your internet and refresh the page.</div>';
    $("#hero").innerHTML = '<div class="hero-loading">StreamMax</div>';
  }
}

/* ---------- grid views ---------- */
function setView(view) {
  state.view = view;
  $("#homeView").hidden = view !== "home";
  $("#gridView").hidden = view !== "grid";
  $("#detailsView").hidden = view !== "details";
  $$("[data-nav]").forEach(el => {
    el.classList.toggle("active", el.dataset.nav === view ||
      (view === "grid" && el.dataset.nav === state.grid.key));
  });
  window.scrollTo({ top: 0 });
}
function showHome() { $("#searchInput").value = ""; setView("home"); }

async function showGrid(key) {
  const s = SECTIONS[key];
  state.grid = { key, page: 1, query: "" };
  setView("grid");
  $("#gridTitle").textContent = s.title;
  $("#gridSub").textContent = s.sub;
  $("#gridEmpty").hidden = true;
  $("#grid").innerHTML = '<div class="skeleton"></div>'.repeat(10);
  $("#loadMore").hidden = true;
  try {
    const d = await api(s.path, 1);
    const items = (d.results || []).filter(r => (r.poster_path || r.backdrop_path) && isReleased(r)).map(r => normalize(r, s.type));
    $("#grid").innerHTML = items.map(cardHTML).join("");
    bindCards($("#grid"));
    $("#loadMore").hidden = !(d.total_pages > 1);
  } catch (e) {
    $("#grid").innerHTML = "";
    showGridEmpty("Could not load content. Check your internet and try again.");
  }
}
function showGridEmpty(msg) {
  const el = $("#gridEmpty");
  el.innerHTML = msg;
  el.hidden = false;
}
function showStoredList(kind) {
  state.grid = { key: kind, page: 1, query: "" };
  setView("grid");
  const isList = kind === "mylist";
  $("#gridTitle").textContent = isList ? "My List" : "Watch History";
  $("#gridSub").textContent = isList
    ? "Your saved movies and shows, in this browser"
    : "What you watched here, saved in this browser";
  $("#loadMore").hidden = true;
  const items = store(isList ? "sm_mylist" : "sm_history");
  $("#grid").innerHTML = items.map(cardHTML).join("");
  bindCards($("#grid"));
  if (!items.length) {
    showGridEmpty(isList
      ? "Your list is empty.<br>Tap <b>Add to List</b> on any movie and it will appear here."
      : "No history yet.<br>Movies and shows you play here will appear here.");
  } else {
    $("#gridEmpty").hidden = true;
  }
}
async function showSearch(query) {
  state.grid = { key: "search", page: 1, query };
  setView("grid");
  $("#gridTitle").textContent = "Search";
  $("#gridSub").textContent = 'Results for "' + query + '"';
  $("#gridEmpty").hidden = true;
  $("#grid").innerHTML = '<div class="skeleton"></div>'.repeat(10);
  $("#loadMore").hidden = true;
  try {
    const d = await api("/search/multi?query=" + encodeURIComponent(query) + "&include_adult=false", 1);
    const items = (d.results || [])
      .filter(r => (r.media_type === "movie" || r.media_type === "tv") && (r.poster_path || r.backdrop_path) && isReleased(r) && (r.vote_count || 0) >= 100 && !(r.genre_ids || []).includes(99))
      .map(r => normalize(r, r.media_type));
    $("#grid").innerHTML = items.map(cardHTML).join("");
    bindCards($("#grid"));
    if (!items.length) showGridEmpty("Nothing found. Check the name and search again.");
    $("#loadMore").hidden = !(d.total_pages > 1);
  } catch (e) {
    $("#grid").innerHTML = "";
    showGridEmpty("Search failed. Check your internet and try again.");
  }
}
async function loadMore() {
  const scrollY = window.scrollY;
  const g = state.grid;
  g.page += 1;
  const btn = $("#loadMore");
  btn.disabled = true;
  btn.textContent = "Loading...";
  try {
    let items = [], total = 1;
    if (g.key === "search") {
      const d = await api("/search/multi?query=" + encodeURIComponent(g.query) + "&include_adult=false", g.page);
      total = d.total_pages || 1;
      items = (d.results || [])
        .filter(r => (r.media_type === "movie" || r.media_type === "tv") && (r.poster_path || r.backdrop_path) && isReleased(r) && (r.vote_count || 0) >= 100 && !(r.genre_ids || []).includes(99))
        .map(r => normalize(r, r.media_type));
    } else {
      const s = SECTIONS[g.key];
      const d = await api(s.path, g.page);
      total = d.total_pages || 1;
      items = (d.results || []).filter(r => (r.poster_path || r.backdrop_path) && isReleased(r)).map(r => normalize(r, s.type));
    }
    $("#grid").insertAdjacentHTML("beforeend", items.map(cardHTML).join(""));
    bindCards($("#grid"));
    btn.hidden = g.page >= total;
  } catch (e) {
    toast("Could not load more content");
  }
  btn.disabled = false;
  btn.textContent = "Load More";
  window.scrollTo({ top: scrollY });
}

/* ---------- details & player ---------- */
// Manual servers for specific titles (TMDB id -> [label, link]).
// These are not catalog servers; they only appear on these titles,
// after the English servers and before the HD Hindi group.
const MANUAL_SERVERS = {
  4251: ["HD Hindi (Full)", "https://turboembed.com/qa3y"],
  657644: ["HD Hindi 1080p", "https://moviebox01.com/movies/minnal-murali-hindi-6p7hqRyZiT7?id=6623782241665698472&type=/movie/detail&detailSe=&detailEp=&lang=en"]
};
/* English Server 1-5 first, HD Hindi Server 1-5 last, both from
   the shared servers.json ranking. The Hindi group only appears
   when Hindi is confirmed available for this title, so a title
   with no Hindi version shows the English servers only. */
function serverList(item) {
  const list = topServers(false, item);
  if (item.type !== "tv" && MANUAL_SERVERS[item.id]) {
    list.push(MANUAL_SERVERS[item.id]);
  }
  if (state.imdbId && state.hindiAvailable === true) {
    list.push(...topServers(true, item));
  }
  return list;
}
function playServer(index) {
  const item = state.details;
  if (!item) return;
  const servers = serverList(item);
  if (!servers.length) {
    toast("No server is available for this title yet.");
    return;
  }
  state.server = Math.max(0, Math.min(index, servers.length - 1));
  const frame = $("#playerFrame");
  const src = servers[state.server][1];
  // sandbox: ads ke popup block. Sirf un players par jo is ke sath chalte hain;
  // baqi players sandbox dekh kar mana kar dete hain, un ke ads andar se roke jate hain.
  const sandbox = ""; // sab players sandbox pakar lete hain, is liye shield hi raasta hai
  const refPolicy = src.includes("play4u.org") ? "no-referrer" : "origin";
  const crop = src.includes("moviebox01.com") ? ' class="crop-moviebox"' : "";
  frame.innerHTML = '<iframe' + crop + ' src="' + esc(src) +
    '" allowfullscreen allow="autoplay; encrypted-media; picture-in-picture" referrerpolicy="' + refPolicy + '"' +
    sandbox + "></iframe>";
  if (src.includes("turboembed.com") || src.includes("hdstream4u.com") || src.includes("moviebox01.com")) {
    // Shield: pehla click pardah kha jata hai, ghalti se ad nahi khulta.
    // User ko pehle bata diya jata hai ke ad khule to band kar de.
    const shield = document.createElement("button");
    shield.className = "player-shield";
    shield.innerHTML = "<span class=\"shield-play\">\u25B6</span>" +
      "<span>Click to play</span>" +
      "<small>If an ad opens, close it and come back. The movie will play here.</small>";
    shield.addEventListener("click", () => shield.remove());
    frame.appendChild(shield);
  }
  const iframe = frame.querySelector("iframe");
  if (iframe) {
    let loaded = false, retried = false;
    const serverId = servers[state.server][2];
    const serverHindi = servers[state.server][3];
    iframe.addEventListener("load", () => { loaded = true; markWebServer(serverId, true); });
    setTimeout(() => {
      if (!loaded && !retried && frame.contains(iframe)) {
        retried = true;
        iframe.src = src; // sust server ko ek aur mauqa
        setTimeout(() => {
          if (!loaded && frame.contains(iframe)) {
            /* Player never loaded: demote this server on this
               browser and move to the next server in the same
               language group, so the user is not stuck. */
            markWebServer(serverId, false);
            const fresh = serverList(item);
            const next = fresh.findIndex(sv => sv[3] === serverHindi && sv[2] !== serverId);
            renderServerButtons();
            if (next >= 0) { toast("Server did not load, switching to the next server."); playServer(next); }
          }
        }, 12000);
      }
    }, 12000);
  }
  $$(".server-btn").forEach((b, i) => b.classList.toggle("active", i === state.server));
  addHistory(item);
  frame.scrollIntoView({ behavior: "smooth", block: "center" });
}
function playMovieBox() {
  const item = state.details;
  const mb = state.movieBox;
  if (!item || !mb || !mb.streams.length) return;
  const pick = mb.streams.find(x => x.quality === "720") ||
    mb.streams.find(x => x.quality === "1080") || mb.streams[0];
  const frame = $("#playerFrame");
  frame.innerHTML = '<video controls autoplay playsinline style="position:absolute;inset:0;width:100%;height:100%;background:#000" src="' +
    esc(pick.url) + '"></video>';
  $$(".server-btn").forEach(b => b.classList.toggle("active", b.dataset.server === "moviebox"));
  addHistory(item);
  frame.scrollIntoView({ behavior: "smooth", block: "center" });
}
async function resolveMovieBox(item) {
  state.movieBox = null;
  if (!MOVIEBOX_PROXY) return;
  try {
    const qs = new URLSearchParams({
      title: item.title, year: item.year || "", type: item.type,
      season: state.season, episode: state.episode
    });
    const res = await fetch(MOVIEBOX_PROXY + "/resolve?" + qs.toString());
    const data = await res.json();
    if (data.ok && data.streams && data.streams.length &&
        state.details && state.details.id === item.id) {
      state.movieBox = data;
      renderServerButtons();
    }
  } catch (e) { /* MovieBox na mile to baqi servers hain */ }
}
async function checkHindiAvailable(item) {
  state.hindiAvailable = null;
  if (!state.imdbId) return;
  const cacheKey = "sm_hindi_" + state.imdbId + "_" + item.type + "_" + state.season + "_" + state.episode;
  try {
    const cached = localStorage.getItem(cacheKey);
    if (cached !== null) {
      state.hindiAvailable = cached === "1";
      renderServerButtons();
      return;
    }
  } catch (e) {}
  try {
    const qs = new URLSearchParams({ imdb: state.imdbId, type: item.type, season: state.season, episode: state.episode });
    const res = await fetch("https://streammax-moviebox.vercel.app/api/check?" + qs.toString());
    const data = await res.json();
    if (state.details && state.details.id === item.id && data.ok) {
      state.hindiAvailable = data.available === true;
      try { localStorage.setItem(cacheKey, state.hindiAvailable ? "1" : "0"); } catch (e) {}
      renderServerButtons();
    }
  } catch (e) { /* check na ho to HD Hindi button nahi dikhega */ }
}
function renderServerButtons() {
  const item = state.details;
  if (!item || !$("#serverRow")) return;
  const servers = serverList(item);
  if (state.server >= servers.length) state.server = Math.max(0, servers.length - 1);
  const mbBtn = state.movieBox
    ? '<button class="server-btn" data-server="moviebox">Direct HD (MovieBox)</button>' : "";
  $("#serverRow").innerHTML = mbBtn + servers.map((s, i) =>
    '<button class="server-btn' + (i === state.server ? " active" : "") + '" data-server="' + i + '">' + esc(s[0]) + "</button>"
  ).join("");
  $$("[data-server]").forEach(b => b.addEventListener("click", () =>
    b.dataset.server === "moviebox" ? playMovieBox() : playServer(Number(b.dataset.server))));
}
async function loadEpisodes() {
  const item = state.details;
  const sel = $("#episodeSelect");
  if (!item || item.type !== "tv" || !sel) return;
  sel.innerHTML = "<option>Loading...</option>";
  try {
    const d = await api("/tv/" + item.id + "/season/" + state.season);
    const eps = d.episodes || [];
    sel.innerHTML = eps.map(ep =>
      '<option value="' + ep.episode_number + '"' + (ep.episode_number === state.episode ? " selected" : "") + ">" +
      "Episode " + ep.episode_number + (ep.name ? " — " + esc(ep.name) : "") + "</option>"
    ).join("") || '<option value="1">Episode 1</option>';
    if (!eps.some(ep => ep.episode_number === state.episode)) state.episode = 1;
  } catch (e) {
    sel.innerHTML = '<option value="1">Episode 1</option>';
  }
}
async function openDetails(type, id, autoplay) {
  setView("details");
  const view = $("#detailsView");
  view.innerHTML = '<div class="hero-loading" style="min-height:340px">Loading...</div>';
  state.imdbId = null;
  state.season = 1;
  state.episode = 1;
  state.server = 0;
  try {
    const d = await api("/" + type + "/" + id + "?append_to_response=credits,external_ids,recommendations");
    const item = normalize(d, type);
    item.overview = d.overview || item.overview;
    state.details = item;
    state.imdbId = (d.external_ids && d.external_ids.imdb_id) || d.imdb_id || null;
    const genres = (d.genres || []).map(g => g.name).join(", ");
    const cast = ((d.credits && d.credits.cast) || []).slice(0, 6).map(c => c.name).join(", ");
    const runtime = type === "movie" && d.runtime
      ? Math.floor(d.runtime / 60) + "h " + (d.runtime % 60) + "m" : "";
    const seasons = (d.seasons || []).filter(s => s.season_number > 0);
    const similar = ((d.recommendations && d.recommendations.results) || [])
      .filter(r => (r.poster_path || r.backdrop_path) && isReleased(r)).slice(0, 10).map(r => normalize(r, type));
    const listed = inList(item);

    view.innerHTML =
      '<div class="details-hero">' +
        '<div class="hero-bg"><img src="' + esc(item.backdropBig) + '" alt=""></div>' +
        '<div class="details-content">' +
          '<button class="back-btn" id="backBtn">' + ICONS.back + " Back</button>" +
          (item.poster ? '<img class="details-poster" src="' + esc(item.poster) + '" alt="">' : "") +
          '<h1 class="details-title">' + esc(item.title) + "</h1>" +
          '<div class="details-meta"><span class="star">&#9733; ' + item.rating.toFixed(1) + "</span>" +
          (item.year ? "<span>" + esc(item.year) + "</span>" : "") +
          (runtime ? "<span>" + runtime + "</span>" : "") +
          '<span class="hd-tag">HD</span>' +
          (genres ? "<span>" + esc(genres) + "</span>" : "") + "</div>" +
          '<p class="details-overview">' + esc(item.overview || "No description available for this title yet.") + "</p>" +
          (cast ? '<p class="details-cast"><b>Cast:</b> ' + esc(cast) + "</p>" : "") +
          '<div class="hero-actions">' +
            '<button class="btn-watch" id="detailsWatch">' + ICONS.play + " Watch Now</button>" +
            '<button class="btn-list' + (listed ? " in-list" : "") + '" id="detailsList">' +
              (listed ? ICONS.check + " In My List" : ICONS.plus + " Add to List") + "</button>" +
          "</div>" +
        "</div>" +
      "</div>" +
      (type === "tv" ?
        '<div class="episode-controls">' +
          '<label>Season<select id="seasonSelect">' +
            (seasons.length ? seasons.map(s =>
              '<option value="' + s.season_number + '">Season ' + s.season_number + "</option>").join("")
              : '<option value="1">Season 1</option>') +
          "</select></label>" +
          '<label>Episode<select id="episodeSelect"><option value="1">Episode 1</option></select></label>' +
        "</div>" : "") +
      '<div class="player-wrap">' +
        '<div class="player-frame" id="playerFrame">' +
          '<div class="player-placeholder"><div><span class="big-play">' + ICONS.play + '</span>' +
          "<h3>" + esc(item.title) + "</h3>Pick a server below and the video will play here.</div></div>" +
        "</div>" +
        '<div class="server-row" id="serverRow"></div>' +
        '<p class="server-note">If one server does not work, try another. ' +
        "HD Hindi servers appear last when Hindi is available for this title.</p>" +
      "</div>" +
      (similar.length ?
        '<section class="row"><div class="row-head"><h2 class="row-title"><span class="row-icon">' +
        ICONS.movie + "</span>More Like This</h2></div>" +
        '<div class="row-scroll">' + similar.map(cardHTML).join("") + "</div></section>" : "");

    renderServerButtons();
    checkHindiAvailable(item);
    resolveMovieBox(item);
    bindCards(view);
    $("#backBtn").addEventListener("click", () => history.back());
    $("#detailsWatch").addEventListener("click", () => playServer(0));
    $("#detailsList").addEventListener("click", ev => {
      const now = toggleList(item);
      ev.currentTarget.classList.toggle("in-list", now);
      ev.currentTarget.innerHTML = now ? ICONS.check + " In My List" : ICONS.plus + " Add to List";
    });
    if (type === "tv") {
      loadEpisodes();
      $("#seasonSelect").addEventListener("change", ev => {
        state.season = Number(ev.target.value);
        state.episode = 1;
        loadEpisodes();
        renderServerButtons();
        checkHindiAvailable(item);
        resolveMovieBox(item);
      });
      $("#episodeSelect").addEventListener("change", ev => {
        state.episode = Number(ev.target.value);
        renderServerButtons();
        checkHindiAvailable(item);
        resolveMovieBox(item);
      });
    }
    history.pushState({ view: "details", type, id }, "", "#" + type + "/" + id);
    if (autoplay) playServer(0);
  } catch (e) {
    view.innerHTML = '<div class="grid-empty" style="margin-top:30px">This title could not be loaded.' +
      '<br><button class="load-more" onclick="history.back()">Go back</button></div>';
  }
}

/* ---------- navigation ---------- */
function navigate(key) {
  if (key === "home") { history.pushState({ view: "home" }, "", "#"); showHome(); }
  else if (key === "mylist" || key === "history") {
    history.pushState({ view: key }, "", "#" + key);
    showStoredList(key);
  } else if (SECTIONS[key]) {
    history.pushState({ view: key }, "", "#" + key);
    showGrid(key);
  }
}
$$("[data-nav]").forEach(el => el.addEventListener("click", ev => {
  ev.preventDefault();
  $("#searchInput").value = "";
  navigate(el.dataset.nav);
}));
$("#loadMore").addEventListener("click", loadMore);

let searchTimer = null;
$("#searchInput").addEventListener("input", ev => {
  clearTimeout(searchTimer);
  const q = ev.target.value.trim();
  if (q.length < 2) return;
  searchTimer = setTimeout(() => {
    history.pushState({ view: "search", q }, "", "#search/" + encodeURIComponent(q));
    showSearch(q);
  }, 450);
});
$("#hero").addEventListener("mouseenter", () => clearInterval(state.heroTimer));
$("#hero").addEventListener("mouseleave", restartHeroTimer);

window.addEventListener("popstate", () => route());
function route() {
  const hash = location.hash.replace(/^#/, "");
  if (!hash) { showHome(); return; }
  const parts = hash.split("/");
  if ((parts[0] === "movie" || parts[0] === "tv") && parts[1]) {
    openDetails(parts[0], Number(parts[1]));
  } else if (parts[0] === "search" && parts[1]) {
    showSearch(decodeURIComponent(parts.slice(1).join("/")));
  } else if (parts[0] === "mylist" || parts[0] === "history") {
    showStoredList(parts[0]);
  } else if (SECTIONS[parts[0]]) {
    showGrid(parts[0]);
  } else {
    showHome();
  }
}

loadServerConfig();
loadHome().then(route);
