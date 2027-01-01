// Checks whether a title exists on the HD Hindi (play4u) server,
// so the website only shows the HD Hindi button when it will play.
export default async function handler(req, res) {
  res.setHeader("Access-Control-Allow-Origin", "*");
  const { imdb, type, season, episode } = req.query;
  if (!imdb || !/^tt\d+$/.test(imdb)) {
    return res.status(400).json({ ok: false, error: "bad imdb" });
  }
  const ss = String(season || 1).padStart(2, "0");
  const ee = String(episode || 1).padStart(2, "0");
  const url = type === "tv"
    ? `https://play4u.org/series/${imdb}/s-${ss}/ep-${ee}`
    : `https://play4u.org/${imdb}`;
  try {
    const r = await fetch(url, {
      headers: { "User-Agent": "Mozilla/5.0" },
      redirect: "follow"
    });
    const text = await r.text();
    const available = r.status === 200 && !/video not found/i.test(text);
    return res.status(200).json({ ok: true, available });
  } catch (e) {
    return res.status(200).json({ ok: false, available: null });
  }
}
