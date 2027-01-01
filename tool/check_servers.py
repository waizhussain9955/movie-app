#!/usr/bin/env python3
"""StreamMax server health check (Phase 2).

Reads servers.json, probes each enabled server once with a small ordinary
request, and updates status fields with anti-flap rules:

- A server is marked "dead" only after 2 consecutive failed runs.
- A successful run revives it immediately (failures reset to 0).
- "slow" needs 2 consecutive slow runs (> SLOW_MS). A slow server only
  returns to "alive" after 3 consecutive fast runs (< FAST_MS), so a
  server known to lag on a real phone (VidFast) is not promoted by one
  quick cloud response.
- Region / signature / token / bot-check / rate-limit answers are
  INCONCLUSIVE, never a failure: several providers block cloud IPs
  while working fine from Pakistan, so the previous status is kept.
- Placeholder words ("page not found" etc.) only count in the visible
  page text, never inside <script>/<style> code: some player pages
  (Nxsha, a Next.js app) embed a hidden not-found boundary in their
  page payload even when the player itself is fine.
- A transient 5xx (e.g. Cloudflare 520 origin error) is retried once
  after a short pause; only the second answer counts, so a one-off
  origin blip cannot fail a server, while a persistently broken
  origin still fails and is sided after 2 runs as before.
- Set "manualStatus": true on a server to pin its status by hand;
  the checker still reports it but never changes it.
- Disabled servers ("enabled": false) are skipped entirely.
- A visible browser-block page ("open in Chrome", "unsupported
  browser", ...) is a failure: that embed will never play in the
  app's WebView.
- Embed probes check the sample title identity (Avengers:
  Endgame movie, Game of Thrones S1E1 for the TV template): a
  page clearly naming a different title fails (wrong movie),
  a brand-only/JS-shell page is inconclusive on identity.
- Both the movie and TV templates are probed; the worse verdict
  wins, so a broken TV route cannot hide behind a working movie
  route.
- INCONCLUSIVE_RUNS_TO_SLOW (4) inconclusive runs in a row demote
  an "alive" server to "slow" (pushed back, not hidden): a server
  the checker can never confirm should not keep a top slot. A
  clear ok/fail resets the streak.

Stdlib only. Exit 0 even when servers fail (the workflow must not go
red because a provider is down); exit 2 only for a broken config.

Usage:
  python3 tool/check_servers.py [--config servers.json] [--dry-run]
"""

import argparse
import json
import re
import sys
import time
import urllib.error
import urllib.request
from datetime import date
from pathlib import Path

TIMEOUT_S = 10
SLOW_MS = 4000
FAST_MS = 1500
FAILURES_TO_DEAD = 2
SLOW_RUNS_TO_SLOW = 2
FAST_RUNS_TO_ALIVE = 3
INCONCLUSIVE_RUNS_TO_SLOW = 4
MAX_BODY_BYTES = 65536

BROWSER_UA = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
)

# Sample title known to exist on the embed/play4u servers.
SAMPLE = {
    "tmdb": "299534",        # Avengers: Endgame
    "imdb": "tt4154796",
    "season": "1",
    "episode": "1",
    "season2": "01",
    "episode2": "01",
}
# vidsrc-buzz only carries one Urdu title in the app; sample that one.
SAMPLE_OVERRIDES = {"vidsrc-buzz": {"tmdb": "233732"}}
SAMPLE_TITLE = "Avengers Endgame"
# TV template sample: a series every embed should carry.
TV_SAMPLE = {
    "tmdb": "1399",          # Game of Thrones
    "imdb": "tt0944947",
    "season": "1",
    "episode": "1",
    "season2": "01",
    "episode2": "01",
}
TV_SAMPLE_TITLE = "Game of Thrones"
TV_SAMPLE_OVERRIDES = {"vidsrc-buzz": {"tmdb": "233732"}}

# Answers that prove nothing about Pakistan: keep previous status.
INCONCLUSIVE_MARKERS = (
    "not available in current region",
    "service not available",
    "signature invalid",
    "miss token",
    "just a moment",
    "attention required",
    "captcha",
    "are you a robot",
    "access denied",
    "too many requests",
    "rate limit",
    "ratelimit",
)
INCONCLUSIVE_CODES = {401, 403, 407, 429, 441}

# Transient origin/edge errors: worth one retry before failing.
# 520-524 are Cloudflare origin errors; VidZee answered 520 on the
# first run and 200 an hour later. A dead origin fails the retry too,
# and still gets sided after 2 failed runs.
TRANSIENT_CODES = {502, 503, 504, 520, 521, 522, 523, 524}
RETRY_PAUSE_S = 5

# Visible page text meaning the embed refuses this browser.
BROWSER_BLOCK_MARKERS = (
    "open in chrome",
    "browser can't play",
    "browser cannot play",
    "can't play in this browser",
    "cannot play in this browser",
    "unsupported browser",
    "your browser is not supported",
    "use chrome",
    "switch to chrome",
    "playback not supported in this browser",
)

# A 200 that is really a dead/parked placeholder page.
PLACEHOLDER_MARKERS = (
    "domain is for sale",
    "this domain is parked",
    "parked domain",
    "example domain",
    "video not found",
    "content not found",
    "page not found",
)


class Result:
    def __init__(self, verdict, detail, latency_ms=None):
        self.verdict = verdict          # "ok" | "fail" | "inconclusive"
        self.detail = detail
        self.latency_ms = latency_ms


def http_probe(url, headers=None, data=None, method=None):
    """One bounded request. Returns (status, body_text, latency_ms).

    HTTP error statuses are returned, not raised. Network errors raise
    URLError/OSError for the caller to classify.
    """
    req = urllib.request.Request(
        url,
        data=data,
        method=method or ("POST" if data is not None else "GET"),
        headers={"User-Agent": BROWSER_UA, "Accept": "*/*", **(headers or {})},
    )
    start = time.monotonic()
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT_S) as resp:
            body = resp.read(MAX_BODY_BYTES)
            status = resp.status
    except urllib.error.HTTPError as e:
        body = e.read(MAX_BODY_BYTES) if e.fp else b""
        status = e.code
    latency = int((time.monotonic() - start) * 1000)
    return status, body.decode("utf-8", "replace"), latency


_SCRIPT_STYLE_RE = re.compile(
    r"<(script|style)\b[^>]*>.*?</\1>", re.IGNORECASE | re.DOTALL
)


def visible_text(body):
    """Page text with <script>/<style> payloads removed.

    Player pages built with frameworks like Next.js embed their whole
    component tree (including a hidden "PAGE NOT FOUND" boundary) in a
    script payload. That is code, not what a user sees, so placeholder
    detection must not read it.
    """
    return _SCRIPT_STYLE_RE.sub(" ", body)


_TITLE_FILLER = {
    "watch", "watching", "online", "free", "stream", "streaming",
    "player", "movie", "movies", "film", "full", "hd", "quality",
    "hindi", "dubbed", "dub", "english", "subtitle", "subtitles",
    "sub", "audio", "dual", "multi", "download", "youre", "you",
    "are", "almost", "ready", "now", "the", "a", "an",
    "nxsha", "vidlink", "vidzee", "vidsrc", "videasy", "smashy",
    "smashystream", "2embed", "multiembed", "play4u", "vidfast",
    "netmirror", "moviebox", "hdhub4u", "bingeapi", "streamflix",
    "xxiku", "embedmaster", "viduki", "vidcore", "vidup",
    "screenscape",
}


def _title_tokens(title):
    toks = []
    skip_next_number = False
    for tok in re.split(r"[^a-z0-9]+", title.lower().replace("'", "")):
        if not tok:
            continue
        if tok in ("season", "episode"):
            skip_next_number = True
            continue
        if re.fullmatch(r"[se]\d{1,2}", tok):
            continue
        if tok.isdigit() and 1900 <= int(tok) <= 2099:
            continue
        if skip_next_number and tok.isdigit():
            skip_next_number = False
            continue
        skip_next_number = False
        if tok not in _TITLE_FILLER:
            toks.append(tok)
    return set(toks)


def title_identity_verdict(body, expected_title):
    """'match' / 'mismatch' / 'inconclusive' for a sample page.

    Mirrors the app: stream-own names (JSON-LD "name",
    twitter:title, <video> title/aria-label/data-title) outvote
    page chrome (<title>/og:title/<h1>). A heading naming the
    right movie while the stream names another is a wrong-movie
    page (Inherit/Diary of Victoria, 2026-12-31), so the health
    bot fails it and the backend demotes/hides the server.
    Brand-only / JS-shell pages are inconclusive.
    """
    strong = re.findall(r'"name"\s*:\s*"([^"]{2,120})"', body)[:3]
    m = re.search(
        r'<meta[^>]+(?:property|name)=["\']twitter:title["\'][^>]+content=["\']([^"\']+)["\']',
        body, re.I)
    if m:
        strong.append(m.group(1))
    for tag in re.findall(r"<video\b[^>]*>", body, re.I)[:3]:
        for attr in ("data-title", "aria-label", "title"):
            am = re.search(attr + r'\s*=\s*["\']([^"\']+)["\']', tag, re.I)
            if am:
                strong.append(am.group(1))
    candidates = []
    m = re.search(r"<title[^>]*>(.*?)</title>", body, re.I | re.S)
    if m:
        candidates.append(m.group(1))
    m = re.search(
        r'<meta[^>]+(?:property|name)=["\']og:title["\'][^>]+content=["\']([^"\']+)["\']',
        body, re.I)
    if m:
        candidates.append(m.group(1))
    candidates += re.findall(r"<h1[^>]*>(.*?)</h1>", body, re.I | re.S)[:3]
    expected = _title_tokens(expected_title)
    if not expected:
        return "inconclusive"

    def verdict_of(cands):
        saw = False
        for cand in cands:
            cand = re.sub(r"<[^>]+>", " ", cand)
            toks = _title_tokens(cand)
            if not toks:
                continue
            if toks <= expected:
                return "match"
            overlap = len(expected & toks) / len(expected)
            if overlap >= 0.6:
                return "match"
            if overlap <= 0.34:
                saw = True
        return "mismatch" if saw else "inconclusive"

    strong_verdict = verdict_of(strong)
    if strong_verdict != "inconclusive":
        return strong_verdict
    saw_mismatch = False
    for cand in candidates:
        cand = re.sub(r"<[^>]+>", " ", cand)
        toks = _title_tokens(cand)
        if not toks:
            continue
        if toks <= expected:
            return "match"
        overlap = len(expected & toks) / len(expected)
        if overlap >= 0.6:
            return "match"
        if overlap <= 0.34:
            saw_mismatch = True
    return "mismatch" if saw_mismatch else "inconclusive"


def classify(status, body, latency, ok_markers=(), expected_title=None):
    """Shared verdict logic for one HTTP response."""
    text = body.lower()
    if status in INCONCLUSIVE_CODES or any(m in text for m in INCONCLUSIVE_MARKERS):
        return Result("inconclusive", f"HTTP {status} (region/bot/token block?)", latency)
    if status >= 400:
        return Result("fail", f"HTTP {status}", latency)
    visible = visible_text(body).lower().replace("\u2019", "'")
    if any(m in visible for m in BROWSER_BLOCK_MARKERS):
        return Result("fail", f"HTTP {status} browser-block page", latency)
    if any(m in visible for m in PLACEHOLDER_MARKERS):
        return Result("fail", f"HTTP {status} placeholder/not-found page", latency)
    if expected_title and title_identity_verdict(body, expected_title) == "mismatch":
        return Result("fail", f"HTTP {status} wrong title page", latency)
    if ok_markers and not any(m.lower() in text for m in ok_markers):
        return Result("fail", f"HTTP {status} but expected content missing", latency)
    if len(body.strip()) < 20:
        return Result("fail", f"HTTP {status} near-empty body", latency)
    return Result("ok", f"HTTP {status}", latency)


def _fill(template, sample):
    url = template
    for key, value in sample.items():
        url = url.replace("{" + key + "}", value)
    return url


def probe_embed(server):
    sid = server["id"]
    template = server.get("movieUrlTemplate") or ""
    if not template:
        return Result("inconclusive", "no movieUrlTemplate to check")
    sample = {**SAMPLE, **SAMPLE_OVERRIDES.get(sid, {})}
    url = _fill(template, sample)
    if "{" in url:
        return Result("inconclusive", f"unfilled placeholder in {url}")
    # Buzz carries one Urdu title whose name we do not sample;
    # identity-checking it against Endgame would false-fail it.
    expected = None if sid in SAMPLE_OVERRIDES else SAMPLE_TITLE
    status, body, latency = http_probe(url)
    movie = classify(status, body, latency, expected_title=expected)
    if movie.verdict == "fail":
        return movie
    tv_template = server.get("tvUrlTemplate") or ""
    if not tv_template:
        return movie
    tv_sample = {**TV_SAMPLE, **TV_SAMPLE_OVERRIDES.get(sid, {})}
    tv_url = _fill(tv_template, tv_sample)
    if "{" in tv_url:
        return movie
    tv_expected = None if sid in TV_SAMPLE_OVERRIDES else TV_SAMPLE_TITLE
    status, body, tv_latency = http_probe(tv_url)
    tv = classify(status, body, tv_latency, expected_title=tv_expected)
    worst_latency = max(x for x in (movie.latency_ms, tv.latency_ms)
                        if x is not None)
    if tv.verdict == "fail":
        return Result("fail", f"tv: {tv.detail}", worst_latency)
    if "inconclusive" in (movie.verdict, tv.verdict):
        detail = movie.detail if movie.verdict == "inconclusive" \
            else f"tv: {tv.detail}"
        return Result("inconclusive", detail, worst_latency)
    return Result("ok", f"{movie.detail} movie+tv", worst_latency)


def probe_moviebox():
    # Same guest-token endpoint the app uses first. From cloud this may
    # answer with a region/token block, which classify() keeps
    # inconclusive instead of marking MovieBox dead.
    headers = {
        "Origin": "https://movie-box.co",
        "Referer": "https://movie-box.co/",
        "Accept": "application/json, text/plain, */*",
    }
    status, body, latency = http_probe(
        "https://h5-api.aoneroom.com/wefeed-h5api-bff/subject/everyone-search",
        headers=headers,
    )
    return classify(status, body, latency)


def probe_netmirror():
    # Discovery endpoint the app probes; a token_hash in the reply
    # proves the backend route is alive.
    headers = {
        "X-Requested-With": "NetmirrorNewTV v1.0",
        "Ott": "nf",
        "Accept": "application/json, text/plain, */*",
    }
    last = None
    for domain in ("https://mobiledetects.com", "https://mobiledetect.app"):
        try:
            status, body, latency = http_probe(
                f"{domain}/checknewtv.php", headers=headers
            )
        except Exception as exc:  # try the next discovery domain
            last = Result("fail", f"{domain}: {type(exc).__name__}")
            continue
        result = classify(status, body, latency, ok_markers=("token_hash",))
        if result.verdict == "ok":
            return result
        last = result
        if result.verdict == "inconclusive":
            return result
    return last or Result("fail", "no discovery domain answered")


def probe_hdhub4u():
    status, body, latency = http_probe("https://hdhub4v.cc/sitemap.xml")
    return classify(status, body, latency, ok_markers=("sitemap-posts", "<loc>"))


PROVIDER_PROBES = {
    "moviebox": probe_moviebox,
    "netmirror": probe_netmirror,
    "hdhub4u": probe_hdhub4u,
}


def _probe_once(server):
    if server.get("kind") == "provider":
        fn = PROVIDER_PROBES.get(server["id"])
        if fn is None:
            return Result("inconclusive", "no health probe for this provider")
        return fn()
    return probe_embed(server)


def _transient_code(result):
    """HTTP code if this failure is a transient 5xx, else None."""
    if result.verdict != "fail":
        return None
    m = re.search(r"HTTP (\d+)", result.detail)
    if not m:
        return None
    code = int(m.group(1))
    return code if code in TRANSIENT_CODES else None


def probe(server):
    try:
        result = _probe_once(server)
        if _transient_code(result) is not None:
            # One retry after a short pause: a Cloudflare 520-style
            # origin blip should not count as a failed run, but an
            # origin that is really down fails the retry too.
            time.sleep(RETRY_PAUSE_S)
            result = _probe_once(server)
        return result
    except urllib.error.URLError as exc:
        return Result("fail", f"network: {exc.reason}")
    except (TimeoutError, OSError) as exc:
        return Result("fail", f"network: {type(exc).__name__}: {exc}")


def apply_result(server, result, today):
    """Anti-flap status update. Returns a short change note."""
    old_status = server.get("status", "alive")
    failures = int(server.get("consecutiveFailures") or 0)
    fast = int(server.get("consecutiveFast") or 0)
    slow = int(server.get("consecutiveSlow") or 0)

    server["lastChecked"] = today
    if result.latency_ms is not None:
        server["lastLatencyMs"] = result.latency_ms
    server["healthNote"] = f"{result.verdict}: {result.detail}"

    if server.get("manualStatus"):
        return "manual status pinned, unchanged"

    if result.verdict == "inconclusive":
        # Region/bot/token blocks say nothing about Pakistan, so
        # never dead from here. But a server the checker can never
        # confirm should not keep a top slot forever: after
        # INCONCLUSIVE_RUNS_TO_SLOW in a row, demote alive -> slow
        # (pushed back, still shown, revives on a clear ok).
        streak = int(server.get("consecutiveInconclusive") or 0) + 1
        server["consecutiveInconclusive"] = streak
        if streak >= INCONCLUSIVE_RUNS_TO_SLOW and old_status == "alive":
            server["status"] = "slow"
            return (f"inconclusive x{streak}, alive -> slow "
                    f"(unconfirmed too long)")
        return f"inconclusive x{streak}, status kept"

    server["consecutiveInconclusive"] = 0
    if result.verdict == "fail":
        failures += 1
        fast = 0
        slow = 0
        server["consecutiveFailures"] = failures
        server["consecutiveFast"] = 0
        server["consecutiveSlow"] = 0
        if failures >= FAILURES_TO_DEAD and old_status != "dead":
            server["status"] = "dead"
            return f"{old_status} -> dead ({failures} failed runs)"
        return f"failure {failures}/{FAILURES_TO_DEAD}, status kept"

    # Success: revive immediately, then judge speed.
    server["consecutiveFailures"] = 0
    latency = result.latency_ms or 0
    if latency > SLOW_MS:
        slow += 1
        fast = 0
    elif latency < FAST_MS:
        fast += 1
        slow = 0
    else:
        fast = 0
        slow = 0
    server["consecutiveFast"] = fast
    server["consecutiveSlow"] = slow

    if old_status == "dead":
        server["status"] = "slow" if slow >= SLOW_RUNS_TO_SLOW else "alive"
        return f"dead -> {server['status']} (revived)"
    if old_status != "slow" and slow >= SLOW_RUNS_TO_SLOW:
        server["status"] = "slow"
        return f"{old_status} -> slow ({slow} slow runs)"
    if old_status == "slow" and fast >= FAST_RUNS_TO_ALIVE:
        server["status"] = "alive"
        return f"slow -> alive ({fast} fast runs)"
    return "status kept"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", default="servers.json")
    parser.add_argument("--dry-run", action="store_true",
                        help="probe and report, write nothing")
    args = parser.parse_args()

    path = Path(args.config)
    try:
        config = json.loads(path.read_text(encoding="utf-8"))
        servers = config["servers"]
        assert isinstance(servers, list) and servers
    except Exception as exc:
        print(f"config error: {exc}", file=sys.stderr)
        return 2

    today = date.today().isoformat()
    rows = []
    rate_limited_hosts = set()
    for server in servers:
        sid = server.get("id", "?")
        if not server.get("enabled", True):
            rows.append((sid, "skipped", "disabled", server.get("status", "-"), "-"))
            continue
        result = probe(server)
        if "429" in result.detail:
            rate_limited_hosts.add(sid)
        note = apply_result(server, result, today)
        latency = f"{result.latency_ms}ms" if result.latency_ms is not None else "-"
        rows.append((sid, result.verdict, result.detail, server.get("status", "-"), latency, note))

    width = max(len(r[0]) for r in rows)
    for row in rows:
        print(f"{row[0]:<{width}}  {row[1]:<12}  {row[4]:>7}  "
              f"status={row[3]:<6}  {row[2]}  [{row[5] if len(row) > 5 else ''}]")
    if rate_limited_hosts:
        print("rate-limited (inconclusive, no retry):", ", ".join(sorted(rate_limited_hosts)))

    if args.dry_run:
        print("dry-run: nothing written")
        return 0

    config["updated"] = today
    path.write_text(
        json.dumps(config, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    print(f"wrote {path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
