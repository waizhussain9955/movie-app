<?php
// StreamMax MovieBox proxy — Hostinger PHP version.
// Is file ko hosting par upload karo (masalan tiktdownloader.com/moviebox.php),
// phir website is ko moviebox.php?title=...&year=...&type=movie se call karegi.

$ALLOWED_ORIGINS = [
  "https://waizhussain9955.github.io",
  "https://9771.help",
  "https://www.9771.help"
];
$origin = $_SERVER["HTTP_ORIGIN"] ?? "";
header("Access-Control-Allow-Origin: " . (in_array($origin, $ALLOWED_ORIGINS) ? $origin : $ALLOWED_ORIGINS[0]));
header("Access-Control-Allow-Methods: GET, OPTIONS");
header("Access-Control-Allow-Headers: Content-Type");
header("Content-Type: application/json");
if (($_SERVER["REQUEST_METHOD"] ?? "GET") === "OPTIONS") { http_response_code(204); exit; }

$API = "https://h5-api.aoneroom.com/wefeed-h5api-bff";
$BASE_HEADERS = [
  "Origin: https://movie-box.co",
  "Referer: https://movie-box.co/",
  "User-Agent: Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
  "Accept: application/json, text/plain, */*"
];

function httpReq($url, $headers, $postBody = null) {
  $ch = curl_init($url);
  curl_setopt_array($ch, [
    CURLOPT_RETURNTRANSFER => true,
    CURLOPT_HEADER => true,
    CURLOPT_HTTPHEADER => $headers,
    CURLOPT_TIMEOUT => 25,
    CURLOPT_FOLLOWLOCATION => true
  ]);
  if ($postBody !== null) {
    curl_setopt($ch, CURLOPT_POST, true);
    curl_setopt($ch, CURLOPT_POSTFIELDS, $postBody);
  }
  $raw = curl_exec($ch);
  $status = curl_getinfo($ch, CURLINFO_HTTP_CODE);
  $headerSize = curl_getinfo($ch, CURLINFO_HEADER_SIZE);
  curl_close($ch);
  if ($raw === false) return [$status, "", ""];
  return [$status, substr($raw, 0, $headerSize), substr($raw, $headerSize)];
}

function authHeaders() {
  global $API, $BASE_HEADERS;
  $headers = $BASE_HEADERS;
  list($status, $respHeaders, $body) = httpReq($API . "/subject/everyone-search", $BASE_HEADERS);
  if (preg_match("/^x-user:\s*(.+)$/im", $respHeaders, $m)) {
    $parsed = json_decode(trim($m[1]), true);
    if (!empty($parsed["token"])) $headers[] = "Authorization: Bearer " . $parsed["token"];
  }
  $headers[] = "Content-Type: application/json";
  $headers[] = "X-Client-Info: " . json_encode(["timezone" => "Asia/Karachi"]);
  $headers[] = "X-No-High-Risk-Restrict: 0";
  $headers[] = "X-Request-Lang: en";
  return $headers;
}

function normalizeTitle($raw) {
  $s = strtolower((string)$raw);
  $s = preg_replace("/[^\w\s]/", " ", $s);
  return trim(preg_replace("/\s+/", " ", $s));
}

function searchKeyword($keyword, $headers) {
  global $API;
  list($status, $h, $body) = httpReq($API . "/subject/search", $headers,
    json_encode(["keyword" => $keyword, "page" => 1, "perPage" => 10, "subjectType" => 0]));
  $data = json_decode($body, true);
  return $data["data"]["items"] ?? [];
}

function rankItems($items, $title, $year, $isTv) {
  $noise = ["lyric video","video song","full song","official trailer","official teaser","teaser","trailer","jukebox","bgm","promo"];
  $query = normalizeTitle($title);
  $words = array_filter(explode(" ", $query));
  $targetYear = $year ? intval(substr((string)$year, 0, 4)) : null;
  $scored = [];
  foreach ($items as $item) {
    $candTitle = (string)($item["title"] ?? "");
    $candLower = strtolower($candTitle);
    $skip = false;
    foreach ($noise as $k) { if (strpos($candLower, $k) !== false && strpos($query, "song") === false) { $skip = true; break; } }
    if ($skip) continue;
    $candNoTag = normalizeTitle(preg_replace("/\[[^\]]*\]/", " ", $candTitle));
    $cand = normalizeTitle($candTitle);
    if ($cand === "") continue;
    $candWords = array_flip(explode(" ", $cand));
    $matches = 0;
    foreach ($words as $w) { if (isset($candWords[$w]) || strpos($cand, $w) !== false) $matches++; }
    $minNeeded = count($words) <= 2 ? count($words) : ceil(count($words) * 0.65);
    if ($matches < $minNeeded) continue;
    $score = $matches * 20;
    if ($cand === $query || $candNoTag === $query) $score += 80;
    elseif (strpos($cand, $query) === 0 || strpos($candNoTag, $query) === 0) $score += 50;
    if (strpos($candLower, "hindi") !== false || strpos($candLower, "[hi]") !== false) $score += 45;
    $candYear = !empty($item["releaseDate"]) ? intval(substr((string)$item["releaseDate"], 0, 4)) : null;
    if ($targetYear && $candYear) {
      if ($candYear === $targetYear) $score += 50;
      elseif (abs($candYear - $targetYear) <= 1) $score += 20;
      else $score -= 15;
    }
    $st = $item["subjectType"] ?? null;
    if (($isTv && $st === 2) || (!$isTv && $st === 1)) $score += 15;
    $scored[] = ["item" => $item, "score" => $score];
  }
  usort($scored, function ($a, $b) { return $b["score"] - $a["score"]; });
  return array_map(function ($x) { return $x["item"]; }, $scored);
}

function fetchStreams($subjectId, $detailPath, $headers, $isTv, $season, $episode) {
  global $API;
  $url = $API . "/subject/play?subjectId=" . urlencode($subjectId)
    . ($isTv ? "&se=" . $season . "&ep=" . $episode : "")
    . "&detailPath=" . urlencode($detailPath) . "&streamSignType=1";
  $referer = "https://movie-box.co/movies/" . $detailPath . "?id=" . $subjectId
    . "&type=/movie/detail" . ($isTv ? "&detailSe=" . $season . "&detailEp=" . $episode . "&lang=hi" : "");
  $h = array_filter($headers, function ($x) { return stripos($x, "Referer:") !== 0; });
  $h[] = "Referer: " . $referer;
  list($status, $rh, $body) = httpReq($url, array_values($h));
  $data = json_decode($body, true);
  $streams = $data["data"]["streams"] ?? [];
  $out = [];
  foreach ($streams as $s) {
    $u = $s["url"] ?? "";
    if (!is_string($u) || strpos($u, "http") !== 0 || !empty($s["vipLocked"])) continue;
    if (stripos($u, ".mp4") === false && strtoupper((string)($s["format"] ?? "")) !== "MP4") continue;
    $out[] = [
      "quality" => (string)($s["resolutions"] ?? $s["resolution"] ?? "HD"),
      "url" => $u,
      "size" => $s["size"] ?? null
    ];
  }
  usort($out, function ($a, $b) { return intval($b["quality"]) - intval($a["quality"]); });
  return $out;
}

$title = $_GET["title"] ?? "";
$year = $_GET["year"] ?? "";
$isTv = ($_GET["type"] ?? "") === "tv";
$season = max(1, intval($_GET["season"] ?? 1));
$episode = max(1, intval($_GET["episode"] ?? 1));
if ($title === "") { echo json_encode(["ok" => false, "error" => "title missing"]); exit; }

$headers = authHeaders();
$clean = trim(explode(":", explode("(", $title)[0])[0]);
$combined = [];
$seen = [];
$batches = [searchKeyword($clean, $headers)];
if (stripos($clean, "hindi") === false) $batches[] = searchKeyword($clean . " Hindi", $headers);
foreach ($batches as $batch) {
  foreach ($batch as $item) {
    $sid = (string)($item["subjectId"] ?? "");
    if ($sid !== "" && !isset($seen[$sid])) { $seen[$sid] = true; $combined[] = $item; }
  }
}
$ranked = rankItems($combined, $title, $year, $isTv);
foreach (array_slice($ranked, 0, 3) as $item) {
  $subjectId = (string)($item["subjectId"] ?? "");
  $detailPath = (string)($item["detailPath"] ?? "");
  if ($subjectId === "" || $detailPath === "") continue;
  list($status, $h, $body) = httpReq($API . "/detail?detailPath=" . urlencode($detailPath), $headers);
  $det = json_decode($body, true);
  $dubs = $det["data"]["subject"]["dubs"] ?? [];
  foreach ($dubs as $d) {
    $code = strtolower(trim((string)($d["lanCode"] ?? "")));
    $name = strtolower((string)($d["lanName"] ?? ""));
    if ($code === "hi" || $code === "ur" || strpos($name, "hindi") !== false || strpos($name, "urdu") !== false) {
      $subjectId = (string)($d["subjectId"] ?? $subjectId);
      $detailPath = (string)($d["detailPath"] ?? $detailPath);
      break;
    }
  }
  $streams = fetchStreams($subjectId, $detailPath, $headers, $isTv, $season, $episode);
  if (count($streams)) {
    echo json_encode(["ok" => true, "matchedTitle" => $item["title"] ?? $title, "streams" => $streams]);
    exit;
  }
}
echo json_encode(["ok" => false, "error" => "not found"]);
