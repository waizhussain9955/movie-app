// Vercel serverless wrapper — asal logic streammax_web/moviebox-worker.js mein hai.
// Website is ko /api/moviebox?title=...&year=...&type=movie se call karegi.
import worker from "../streammax_web/moviebox-worker.js";

export default async function handler(req, res) {
  const url = new URL(req.url, "https://" + (req.headers.host || "localhost"));
  // /api/moviebox ko worker ke /resolve par bhejo
  url.pathname = "/resolve";
  const request = new Request(url.toString(), {
    method: req.method,
    headers: req.headers
  });
  const response = await worker.fetch(request);
  res.status(response.status);
  response.headers.forEach((value, key) => res.setHeader(key, value));
  res.send(await response.text());
}
