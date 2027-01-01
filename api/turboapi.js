// TurboEmbed player ki API calls ko proxy karo aur jawab mein se
// ads wale hisse nikaal do, taake player ads chalaye hi na.
function stripAds(value) {
  if (Array.isArray(value)) return value.map(stripAds);
  if (value && typeof value === "object") {
    const out = {};
    for (const [k, v] of Object.entries(value)) {
      const key = k.toLowerCase();
      if (key === "yar") { continue; }
      if (key.startsWith("ads") || key === "direct_link" || key === "vast" || key === "ad_url") {
        out[k] = Array.isArray(v) ? [] : (v && typeof v === "object" ? { status: 0 } : v);
        continue;
      }
      out[k] = stripAds(v);
    }
    return out;
  }
  return value;
}

export default async function handler(req, res) {
  const endpoint = String(req.query.endpoint || "").replace(/[^a-zA-Z0-9/_-]/g, "");
  if (!endpoint) { res.status(400).json({ ok: false }); return; }
  const params = new URLSearchParams();
  for (const [k, v] of Object.entries(req.query)) {
    if (k !== "endpoint") params.set(k, String(v));
  }
  const url = "https://turboembed.com/api/" + endpoint +
    (params.toString() ? "?" + params.toString() : "");
  try {
    const upstream = await fetch(url, {
      method: req.method,
      headers: {
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
        "Referer": "https://turboembed.com/",
        "Origin": "https://turboembed.com",
        "Content-Type": req.headers["content-type"] || "application/json"
      },
      body: req.method === "POST"
        ? (typeof req.body === "string" ? req.body : JSON.stringify(req.body || {}))
        : undefined
    });
    const text = await upstream.text();
    let body = text;
    try { body = JSON.stringify(stripAds(JSON.parse(text))); } catch (e) { /* JSON nahi to waisa hi */ }
    res.setHeader("Content-Type", upstream.headers.get("content-type") || "application/json");
    res.setHeader("Cache-Control", "no-store");
    res.status(upstream.status).send(body);
  } catch (e) {
    res.status(502).json({ ok: false, error: "proxy fail" });
  }
}
