// Finds the video that a YouTube channel is streaming right now.
// GET /.netlify/functions/ytlive?channel=UC...  ->  {"videoId":"abc123xyz00","live":true}
// The website uses it so viewers see the actual live video, not the channel's old thumbnail.
export default async (req) => {
  const headers = { "content-type": "application/json", "access-control-allow-origin": "*", "cache-control": "public, max-age=15" };
  const ch = new URL(req.url).searchParams.get("channel") || "";
  if (!/^UC[\w-]{22}$/.test(ch)) return new Response(JSON.stringify({ videoId: null, error: "bad channel" }), { status: 400, headers });
  try {
    const r = await fetch(`https://www.youtube.com/channel/${ch}/live`, {
      headers: {
        "user-agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36",
        "accept-language": "en-GB,en;q=0.9",
        "cookie": "CONSENT=YES+1; SOCS=CAI"
      }
    });
    const html = await r.text();
    const m = html.match(/<link rel="canonical" href="https:\/\/www\.youtube\.com\/watch\?v=([\w-]{11})"/);
    const live = !!m && /"isLiveNow":true/.test(html);
    return new Response(JSON.stringify({ videoId: live ? m[1] : null, live }), { headers });
  } catch (e) {
    return new Response(JSON.stringify({ videoId: null, error: String(e && e.message || e) }), { status: 502, headers });
  }
};
