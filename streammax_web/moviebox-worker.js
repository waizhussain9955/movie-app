// StreamMax MovieBox proxy — Cloudflare Worker
// Browser se MovieBox API direct call block hoti hai (CORS nahi hai),
// ye chhota sa worker darmiyan mein khara hokar app wala hi tareeqa
// istemal karke direct MP4 stream ka link website ko deta hai.
//
// Deploy: Cloudflare dashboard -> Workers & Pages -> Create -> Worker
// naam: streammax-moviebox -> ye pura code paste karo -> Deploy.
// Phir jo URL mile (https://streammax-moviebox.<account>.workers.dev)
// wo Muse ko bhej do, website mein laga diya jayega.

const API = "https://h5-api.aoneroom.com/wefeed-h5api-bff";
const ALLOWED_ORIGINS = [
  "https://waizhussain9955.github.io",
  "https://9771.help",
  "https://www.9771.help"
];

let cachedToken = null;
let tokenAt = 0;

const BASE_HEADERS = {
  "Origin": "https://movie-box.co",
  "Referer": "https://movie-box.co/",
  "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
  "Accept": "application/json, text/plain, */*"
};

function corsHeaders(request) {
  const origin = request.headers.get("Origin") || "";
  const allowed = ALLOWED_ORIGINS.includes(origin) ? origin : ALLOWED_ORIGINS[0];
  return {
    "Access-Control-Allow-Origin": allowed,
    "Access-Control-Allow-Methods": "GET, OPTIONS",
    "Access-Control-Allow-Headers": "Content-Type",
    "Vary": "Origin"
  };
}
function json(request, data, status) {
  return new Response(JSON.stringify(data), {
    status: status || 200,
    headers: { "Content-Type": "application/json", ...corsHeaders(request) }
  });
}

async function authHeaders() {
  if (!cachedToken || Date.now() - tokenAt > 20 * 60 * 1000) {
    try {
      const res = await fetch(API + "/subject/everyone-search", { headers: BASE_HEADERS });
      const xUser = res.headers.get("x-user");
      lastDebug.token = { status: res.status, hasXUser: !!xUser };
      if (xUser) {
        const parsed = JSON.parse(xUser);
        if (parsed.token) {
          cachedToken = parsed.token;
          tokenAt = Date.now();
        }
      }
    } catch (e) { /* token ke baghair bhi try karo */ }
  }
  return {
    ...BASE_HEADERS,
    ...(cachedToken ? { "Authorization": "Bearer " + cachedToken } : {}),
    "Content-Type": "application/json",
    "X-Client-Info": JSON.stringify({ timezone: "Asia/Karachi" }),
    "X-No-High-Risk-Restrict": "0",
    "X-Request-Lang": "en"
  };
}

function normalizeTitle(raw) {
  return String(raw || "").toLowerCase()
    .replace(/[^\w\s]/g, " ").replace(/\s+/g, " ").trim();
}
const NOISE = ["lyric video", "video song", "full song", "official trailer",
  "official teaser", "teaser", "trailer", "jukebox", "bgm", "promo"];

function rankItems(items, title, year, isTv) {
  const query = normalizeTitle(title);
  const words = query.split(" ").filter(Boolean);
  const targetYear = year ? parseInt(String(year).slice(0, 4), 10) : null;
  const scored = [];
  for (const item of items) {
    const candTitle = String(item.title || "");
    const candLower = candTitle.toLowerCase();
    if (NOISE.some(k => candLower.includes(k)) && !query.includes("song")) continue;
    const candNoTag = normalizeTitle(candTitle.replace(/\[[^\]]*\]/g, " "));
    const cand = normalizeTitle(candTitle);
    if (!cand) continue;
    const candWords = new Set(cand.split(" "));
    let matches = 0;
    for (const w of words) if (candWords.has(w) || cand.includes(w)) matches++;
    const minNeeded = words.length <= 2 ? words.length : Math.ceil(words.length * 0.65);
    if (matches < minNeeded) continue;
    let score = matches * 20;
    if (cand === query || candNoTag === query) score += 80;
    else if (cand.startsWith(query) || candNoTag.startsWith(query)) score += 50;
    if (candLower.includes("hindi") || candLower.includes("[hi]")) score += 45;
    const candYear = item.releaseDate ? parseInt(String(item.releaseDate).slice(0, 4), 10) : null;
    if (targetYear && candYear) {
      if (candYear === targetYear) score += 50;
      else if (Math.abs(candYear - targetYear) <= 1) score += 20;
      else score -= 15;
    }
    if ((isTv && item.subjectType === 2) || (!isTv && item.subjectType === 1)) score += 15;
    scored.push({ item, score });
  }
  return scored.sort((a, b) => b.score - a.score).map(x => x.item);
}

let lastDebug = {};
async function searchKeyword(keyword, headers) {
  try {
    const res = await fetch(API + "/subject/search", {
      method: "POST",
      headers,
      body: JSON.stringify({ keyword, page: 1, perPage: 10, subjectType: 0 })
    });
    const text = await res.text();
    let data = {};
    try { data = JSON.parse(text); } catch (e) {}
    const items = (data.data && data.data.items) || [];
    lastDebug.search = { keyword, status: res.status, code: data.code, message: data.message, count: items.length, sample: text.slice(0, 200) };
    return items;
  } catch (e) {
    lastDebug.search = { keyword, error: String(e && e.message || e) };
    return [];
  }
}

async function fetchStreams(subjectId, detailPath, headers, isTv, season, episode) {
  const url = API + "/subject/play?subjectId=" + encodeURIComponent(subjectId) +
    (isTv ? "&se=" + season + "&ep=" + episode : "") +
    "&detailPath=" + encodeURIComponent(detailPath) + "&streamSignType=1";
  const referer = "https://movie-box.co/movies/" + detailPath + "?id=" + subjectId +
    "&type=/movie/detail" + (isTv ? "&detailSe=" + season + "&detailEp=" + episode + "&lang=hi" : "");
  const res = await fetch(url, { headers: { ...headers, "Referer": referer } });
  if (!res.ok) return [];
  const data = await res.json();
  const streams = (data.data && data.data.streams) || [];
  return streams
    .filter(s => s && typeof s.url === "string" && s.url.startsWith("http") && !s.vipLocked &&
      (s.url.toLowerCase().includes(".mp4") || String(s.format || "").toUpperCase() === "MP4"))
    .map(s => ({
      quality: String(s.resolutions || s.resolution || "") || "HD",
      url: s.url,
      size: s.size || null
    }))
    .sort((a, b) => (parseInt(b.quality, 10) || 0) - (parseInt(a.quality, 10) || 0));
}

async function resolve(params) {
  const title = params.get("title") || "";
  const year = params.get("year") || "";
  const isTv = params.get("type") === "tv";
  const season = parseInt(params.get("season") || "1", 10) || 1;
  const episode = parseInt(params.get("episode") || "1", 10) || 1;
  if (!title) return { ok: false, error: "title missing" };

  const headers = await authHeaders();
  const clean = title.split("(")[0].split(":")[0].trim();
  const batches = await Promise.all([
    searchKeyword(clean, headers),
    clean.toLowerCase().includes("hindi") ? [] : searchKeyword(clean + " Hindi", headers)
  ]);
  const seen = new Set();
  const combined = [];
  for (const batch of batches) for (const item of batch) {
    const sid = String(item.subjectId || "");
    if (sid && !seen.has(sid)) { seen.add(sid); combined.push(item); }
  }
  const ranked = rankItems(combined, title, year, isTv);
  lastDebug.combined = combined.length;
  lastDebug.ranked = ranked.length;
  lastDebug.titles = combined.slice(0, 5).map(i => i.title);
  for (const item of ranked.slice(0, 3)) {
    let subjectId = String(item.subjectId || "");
    let detailPath = String(item.detailPath || "");
    if (!subjectId || !detailPath) continue;
    // Hindi dub alag subject ho to wo le lo (app wala hi tareeqa)
    try {
      const detRes = await fetch(API + "/detail?detailPath=" + encodeURIComponent(detailPath), { headers });
      if (detRes.ok) {
        const det = await detRes.json();
        const dubs = (det.data && det.data.subject && det.data.subject.dubs) || [];
        for (const d of dubs) {
          const code = String(d.lanCode || "").toLowerCase().trim();
          const name = String(d.lanName || "").toLowerCase();
          if (code === "hi" || code === "ur" || name.includes("hindi") || name.includes("urdu")) {
            subjectId = String(d.subjectId || subjectId);
            detailPath = String(d.detailPath || detailPath);
            break;
          }
        }
      }
    } catch (e) { /* original subject se try karo */ }
    const streams = await fetchStreams(subjectId, detailPath, headers, isTv, season, episode);
    lastDebug.streams = streams.length;
    if (streams.length) {
      return { ok: true, matchedTitle: item.title || title, streams };
    }
  }
  return { ok: false, error: "not found", debug: lastDebug };
}

export default {
  async fetch(request) {
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: corsHeaders(request) });
    }
    const url = new URL(request.url);
    if (url.pathname === "/resolve") {
      try {
        return json(request, await resolve(url.searchParams));
      } catch (e) {
        return json(request, { ok: false, error: String(e && e.message || e) }, 500);
      }
    }
    return json(request, { ok: true, service: "streammax-moviebox" });
  }
};
