// TurboEmbed player ko apne domain se serve karo taake ads ke popup
// page ke andar hi ruk jayein aur player ko sandbox ka pata na chale.
// Istemal: /api/turbo?code=qa3y
export default async function handler(req, res) {
  const code = String(req.query.code || "").replace(/[^a-zA-Z0-9_-]/g, "");
  if (!code) { res.status(400).send("code missing"); return; }
  try {
    const upstream = await fetch("https://turboembed.com/" + code, {
      headers: {
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
        "Referer": "https://turboembed.com/"
      }
    });
    let html = await upstream.text();
    // Assets aur images asal domain se load hon
    html = html.replace(/(src|href)="\/(?!\/)/g, '$1="https://turboembed.com/');
    // Ads blocker: popup khulna band, top page par redirect band.
    // Ye script player ki script se pehle chalti hai.
    const blocker = `<script>
      (function () {
        var noop = function () { return null; };
        try { window.open = noop; } catch (e) {}
        try { Object.defineProperty(window, "open", { value: noop, writable: false }); } catch (e) {}
        document.addEventListener("click", function (ev) {
          var a = ev.target && ev.target.closest ? ev.target.closest("a") : null;
          if (a && (a.target === "_blank" || a.target === "_top" || a.target === "_parent")) {
            ev.preventDefault(); ev.stopPropagation();
          }
        }, true);
      })();
    <\/script>`;
    html = html.replace(/<script[^>]*src="https:\/\/turboembed\.com\/assets\//, blocker + "$&");
    if (!html.includes("window.open = noop")) {
      html = html.replace("</head>", blocker + "</head>");
    }
    res.setHeader("Content-Type", "text/html; charset=utf-8");
    res.setHeader("Cache-Control", "no-store");
    res.status(200).send(html);
  } catch (e) {
    res.status(502).send("player load nahi ho saka");
  }
}
