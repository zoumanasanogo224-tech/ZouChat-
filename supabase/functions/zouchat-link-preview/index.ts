import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

// Aperçu d'un lien (titre, description, site). Pas d'image : le visiteur ne contacte jamais le site distant.
const ALLOWED_ORIGIN = "https://zoumanasanogo224-tech.github.io";
const corsHeaders = {
  "Access-Control-Allow-Origin": ALLOWED_ORIGIN,
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Vary": "Origin",
};
function json(data: unknown, status = 200) {
  return new Response(JSON.stringify(data), { status, headers: { ...corsHeaders, "Content-Type": "application/json" } });
}

function isPrivateIp(ip: string): boolean {
  if (ip.includes(":")) {
    const v = ip.toLowerCase();
    return v === "::1" || v === "::" || v.startsWith("fc") || v.startsWith("fd") || v.startsWith("fe8") || v.startsWith("fe9") ||
      v.startsWith("fea") || v.startsWith("feb") || v.startsWith("::ffff:");
  }
  const p = ip.split(".").map(Number);
  if (p.length !== 4 || p.some((n) => !Number.isInteger(n) || n < 0 || n > 255)) return true;
  const [a, b] = p;
  return a === 0 || a === 10 || a === 127 || (a === 100 && b >= 64 && b <= 127) || (a === 169 && b === 254) ||
    (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) || (a === 192 && b === 0) || (a === 198 && (b === 18 || b === 19)) || a >= 224;
}

async function assertPublicUrl(raw: string): Promise<URL> {
  const u = new URL(raw);
  if (u.protocol !== "https:" && u.protocol !== "http:") throw new Error("protocole refusé");
  if (u.username || u.password) throw new Error("identifiants refusés");
  if (u.port && u.port !== "80" && u.port !== "443") throw new Error("port refusé");
  const host = u.hostname.toLowerCase();
  if (host === "localhost" || host.endsWith(".local") || host.endsWith(".internal") || !host.includes(".") && !host.includes(":")) throw new Error("hôte refusé");
  if (/^[0-9.]+$/.test(host) || host.includes(":")) { if (isPrivateIp(host.replace(/^\[|\]$/g, ""))) throw new Error("adresse privée"); }
  else {
    const ips: string[] = [];
    try { ips.push(...await Deno.resolveDns(host, "A")); } catch { /* pas d'IPv4 */ }
    try { ips.push(...await Deno.resolveDns(host, "AAAA")); } catch { /* pas d'IPv6 */ }
    if (!ips.length) throw new Error("hôte introuvable");
    if (ips.some(isPrivateIp)) throw new Error("adresse privée");
  }
  return u;
}

function decode(s: string): string {
  return s.replace(/&amp;/g, "&").replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, '"').replace(/&#39;|&apos;/g, "'")
    .replace(/&#(\d+);/g, (_m, n) => { try { return String.fromCodePoint(Number(n)); } catch { return ""; } }).replace(/\s+/g, " ").trim();
}
function meta(html: string, keys: string[]): string {
  for (const k of keys) {
    const re1 = new RegExp(`<meta[^>]+(?:property|name)=["']${k}["'][^>]*content=["']([^"']*)["']`, "i");
    const re2 = new RegExp(`<meta[^>]+content=["']([^"']*)["'][^>]*(?:property|name)=["']${k}["']`, "i");
    const m = html.match(re1) || html.match(re2);
    if (m && m[1].trim()) return decode(m[1]);
  }
  return "";
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  const origin = req.headers.get("origin");
  if (origin && origin !== ALLOWED_ORIGIN) return json({ error: "Origin not allowed" }, 403);
  const accessToken = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
  if (!accessToken) return json({ error: "Authentication required" }, 401);
  const supabaseUrl = Deno.env.get("SUPABASE_URL"), anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  if (!supabaseUrl || !anonKey) return json({ error: "Supabase server configuration is incomplete" }, 500);
  const userClient = createClient(supabaseUrl, anonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: "Bearer " + accessToken } },
  });
  const { data: userData, error: userError } = await userClient.auth.getUser(accessToken);
  if (userError || !userData.user) return json({ error: "Invalid session" }, 401);
  const { data: isBanned } = await userClient.rpc("is_zouchat_banned");
  if (isBanned === true) return json({ error: "Account is suspended" }, 403);

  let body: { url?: string };
  try { body = await req.json(); } catch { return json({ error: "Invalid JSON body" }, 400); }
  if (!body.url || body.url.length > 2000) return json({ error: "url is required" }, 400);

  try {
    let current = await assertPublicUrl(body.url);
    let res: Response | null = null;
    for (let hop = 0; hop < 4; hop++) {
      res = await fetch(current.toString(), {
        redirect: "manual", signal: AbortSignal.timeout(4000),
        headers: { "User-Agent": "ZouChatLinkPreview/1.0", "Accept": "text/html,application/xhtml+xml", "Accept-Language": "fr,en;q=0.8" },
      });
      if (res.status >= 300 && res.status < 400 && res.headers.get("location")) {
        current = await assertPublicUrl(new URL(res.headers.get("location")!, current).toString());
        continue;
      }
      break;
    }
    if (!res || !res.ok) return json({ preview: null });
    const type = res.headers.get("content-type") || "";
    if (!/text\/html|application\/xhtml/i.test(type) || !res.body) return json({ preview: null });
    const reader = res.body.getReader();
    const chunks: Uint8Array[] = []; let total = 0;
    while (total < 300_000) {
      const { done, value } = await reader.read();
      if (done || !value) break;
      chunks.push(value); total += value.length;
    }
    try { await reader.cancel(); } catch { /* ignore */ }
    const html = new TextDecoder("utf-8", { fatal: false }).decode(new Uint8Array(chunks.flatMap((c) => [...c])));
    const head = html.slice(0, 200_000);
    const title = meta(head, ["og:title", "twitter:title"]) || decode((head.match(/<title[^>]*>([^<]*)<\/title>/i) || [])[1] || "");
    const description = meta(head, ["og:description", "twitter:description", "description"]);
    const site = meta(head, ["og:site_name"]) || current.hostname.replace(/^www\./, "");
    if (!title && !description) return json({ preview: null });
    return json({ preview: { title: title.slice(0, 140), description: description.slice(0, 220), site: site.slice(0, 60), host: current.hostname.replace(/^www\./, "") } });
  } catch (error) {
    console.warn("Link preview refused/failed", String((error as Error)?.message || error).slice(0, 120));
    return json({ preview: null });
  }
});
