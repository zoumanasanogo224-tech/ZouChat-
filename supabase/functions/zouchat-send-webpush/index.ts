import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const ALLOWED_ORIGIN = "https://zoumanasanogo224-tech.github.io";
const corsHeaders = {
  "Access-Control-Allow-Origin": ALLOWED_ORIGIN,
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Vary": "Origin",
};

function json(data: unknown, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}


import webpush from "npm:web-push@3.6.7";

// Retire les destinataires qui ont bloqué l'expéditeur (discussion privée) ou coupé le son de la discussion.
// En cas d'erreur (tables pas encore créées), la liste n'est pas modifiée.
async function allowedRecipients(admin: any, ids: string[], conversationId: string, senderId: string, forCall: boolean): Promise<string[]> {
  try {
    let out = [...ids];
    const { data: conv } = await admin.from("conversations").select("is_group").eq("id", conversationId).maybeSingle();
    if (conv && conv.is_group === false) {
      const { data: blocks, error } = await admin.from("user_blocks").select("blocker_id").eq("blocked_id", senderId).in("blocker_id", out);
      if (!error) { const b = new Set((blocks || []).map((r: any) => r.blocker_id)); out = out.filter((id) => !b.has(id)); }
    }
    if (!forCall && out.length) {
      const { data: prefs, error } = await admin.from("conversation_prefs").select("user_id,muted_until")
        .eq("conversation_id", conversationId).in("user_id", out);
      if (!error) {
        const muted = new Set((prefs || []).filter((r: any) => r.muted_until && new Date(r.muted_until).getTime() > Date.now()).map((r: any) => r.user_id));
        out = out.filter((id) => !muted.has(id));
      }
    }
    return out;
  } catch { return ids; }
}


Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  const origin = req.headers.get("origin");
  if (origin && origin !== ALLOWED_ORIGIN) return json({ error: "Origin not allowed" }, 403);

  const accessToken = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
  if (!accessToken) return json({ error: "Authentication required" }, 401);

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const vapidPublic = Deno.env.get("VAPID_PUBLIC_KEY");
  const vapidPrivate = Deno.env.get("VAPID_PRIVATE_KEY");
  if (!supabaseUrl || !anonKey || !serviceRoleKey) return json({ error: "Supabase server configuration is incomplete" }, 500);
  if (!vapidPublic || !vapidPrivate) return json({ error: "VAPID keys are not configured yet" }, 503);

  const userClient = createClient(supabaseUrl, anonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: "Bearer " + accessToken } },
  });
  const { data: userData, error: userError } = await userClient.auth.getUser(accessToken);
  if (userError || !userData.user) return json({ error: "Invalid session" }, 401);
  const userId = userData.user.id;
  const { data: isBanned, error: banError } = await userClient.rpc("is_zouchat_banned");
  if (banError) return json({ error: "Could not verify account status" }, 503);
  if (isBanned === true) return json({ error: "Account is suspended" }, 403);

  let body: { message_id?: string; conversation_id?: string; kind?: string; mode?: string };
  try { body = await req.json(); } catch { return json({ error: "Invalid JSON body" }, 400); }
  if (!body.conversation_id) return json({ error: "conversation_id is required" }, 400);
  const isCall = body.kind === "call";
  if (isCall && body.mode !== "audio" && body.mode !== "video") return json({ error: "mode is required" }, 400);
  if (!isCall && !body.message_id) return json({ error: "message_id is required" }, 400);

  const admin = createClient(supabaseUrl, serviceRoleKey, { auth: { persistSession: false, autoRefreshToken: false } });
  if (!isCall) {
    const { data: message } = await admin.from("messages").select("id,sender_id")
      .eq("id", body.message_id!).eq("conversation_id", body.conversation_id).maybeSingle();
    if (!message || message.sender_id !== userId) return json({ error: "Message not found or not owned by caller" }, 404);
  }
  const { data: me } = await admin.from("conversation_members").select("user_id")
    .eq("conversation_id", body.conversation_id).eq("user_id", userId).maybeSingle();
  if (!me) return json({ error: "Not a conversation member" }, 403);

  const { data: members } = await admin.from("conversation_members").select("user_id")
    .eq("conversation_id", body.conversation_id).neq("user_id", userId);
  const ids = await allowedRecipients(admin, (members || []).map((r: any) => r.user_id), body.conversation_id, userId, isCall);
  if (!ids.length) return json({ sent: 0, reason: "No recipients" });

  const { data: subs, error: subsError } = await admin.from("zouchat_web_push")
    .select("user_id,endpoint,p256dh,auth").in("user_id", ids);
  if (subsError) return json({ error: "Could not load subscriptions" }, 500);
  if (!subs?.length) return json({ sent: 0, reason: "No web subscriptions" });

  let title = "Nouveau message ZouChat", text = "Tu as reçu un nouveau message.", tag = "msg-" + body.conversation_id;
  if (isCall) {
    const { data: caller } = await admin.from("profiles").select("username").eq("id", userId).maybeSingle();
    title = "📞 Appel " + (body.mode === "video" ? "vidéo" : "audio") + " entrant";
    text = ((caller?.username as string) || "Un contact") + " t’appelle sur ZouChat.";
    tag = "call-" + body.conversation_id;
  }
  const payload = JSON.stringify({ title, body: text, conversation_id: body.conversation_id, tag });
  webpush.setVapidDetails(Deno.env.get("VAPID_SUBJECT") || "mailto:contact@zouchat.app", vapidPublic, vapidPrivate);

  let sent = 0, failed = 0;
  const dead: string[] = [];
  await Promise.all(subs.map(async (s: any) => {
    try {
      await webpush.sendNotification(
        { endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } },
        payload,
        { TTL: isCall ? 45 : 86400, urgency: isCall ? "high" : "normal" },
      );
      sent++;
    } catch (error: any) {
      failed++;
      if (error?.statusCode === 404 || error?.statusCode === 410) dead.push(s.endpoint);
      else console.error("Web push failed", error?.statusCode, String(error?.body || error?.message || "").slice(0, 200));
    }
  }));
  if (dead.length) await admin.from("zouchat_web_push").delete().in("endpoint", dead);
  return json({ sent, failed });
});
