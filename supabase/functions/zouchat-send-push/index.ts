import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const PROJECT_ID = "zouchat-a0f5a";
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

function base64Url(bytes: Uint8Array): string {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function encodeJson(value: unknown): string {
  return base64Url(new TextEncoder().encode(JSON.stringify(value)));
}

async function getGoogleAccessToken(account: { client_email: string; private_key: string }) {
  const now = Math.floor(Date.now() / 1000);
  const unsigned = encodeJson({ alg: "RS256", typ: "JWT" }) + "." +
    encodeJson({
      iss: account.client_email,
      scope: "https://www.googleapis.com/auth/firebase.messaging",
      aud: "https://oauth2.googleapis.com/token",
      iat: now,
      exp: now + 3600,
    });
  const pem = account.private_key.replace(/-----BEGIN PRIVATE KEY-----|-----END PRIVATE KEY-----|\s/g, "");
  const keyBytes = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey(
    "pkcs8", keyBytes,
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false, ["sign"],
  );
  const signature = new Uint8Array(await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(unsigned),
  ));
  const assertion = unsigned + "." + base64Url(signature);
  const response = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion,
    }),
  });
  const result = await response.json();
  if (!response.ok || !result.access_token) {
    throw new Error("Google OAuth token request failed: " + (result.error_description || result.error || response.status));
  }
  return result.access_token as string;
}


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

  const authorization = req.headers.get("authorization") || "";
  const accessToken = authorization.replace(/^Bearer\s+/i, "");
  if (!accessToken) return json({ error: "Authentication required" }, 401);

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !anonKey || !serviceRoleKey) {
    return json({ error: "Supabase server configuration is incomplete" }, 500);
  }

  const userClient = createClient(supabaseUrl, anonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: "Bearer " + accessToken } },
  });
  const { data: userData, error: userError } = await userClient.auth.getUser(accessToken);
  if (userError || !userData.user) return json({ error: "Invalid session" }, 401);
  const userId = userData.user.id;
  const { data: isBanned, error: banCheckError } = await userClient.rpc("is_zouchat_banned");
  if (banCheckError) return json({ error: "Could not verify account status" }, 503);
  if (isBanned === true) return json({ error: "Account is suspended" }, 403);

  let body: { message_id?: string; conversation_id?: string; kind?: string; mode?: string };
  try { body = await req.json(); } catch { return json({ error: "Invalid JSON body" }, 400); }
  if (body.kind === "call") {
    const mode = body.mode === "video" ? "video" : body.mode === "audio" ? "audio" : null;
    if (!body.conversation_id || !mode) return json({ error: "conversation_id and mode are required" }, 400);
    const adminForCall = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: callerMembership } = await adminForCall
      .from("conversation_members").select("user_id")
      .eq("conversation_id", body.conversation_id).eq("user_id", userId).maybeSingle();
    if (!callerMembership) return json({ error: "Not a conversation member" }, 403);
    const { data: callRecipients } = await adminForCall
      .from("conversation_members").select("user_id")
      .eq("conversation_id", body.conversation_id).neq("user_id", userId);
    const callRecipientIds = await allowedRecipients(adminForCall, (callRecipients || []).map((row) => row.user_id), body.conversation_id, userId, true);
    if (!callRecipientIds.length) return json({ sent: 0, reason: "No recipients" });
    const { data: callTokenRows } = await adminForCall
      .from("zouchat_push_tokens").select("fcm_token").in("user_id", callRecipientIds);
    const callTokens = [...new Set((callTokenRows || []).map((row) => row.fcm_token).filter(Boolean))];
    if (!callTokens.length) return json({ sent: 0, reason: "Recipients have not enabled Android notifications" });
    const { data: callerProfile } = await adminForCall
      .from("profiles").select("username").eq("id", userId).maybeSingle();
    const rawAccount = Deno.env.get("FIREBASE_SERVICE_ACCOUNT");
    if (!rawAccount) return json({ error: "Firebase service account secret is not configured yet" }, 503);
    let account: { project_id: string; client_email: string; private_key: string };
    try { account = JSON.parse(rawAccount); } catch { return json({ error: "Invalid Firebase service account" }, 500); }
    if (account.project_id !== PROJECT_ID) return json({ error: "Firebase service account does not match the ZouChat Firebase project" }, 500);
    try {
      const googleToken = await getGoogleAccessToken(account);
      const results = await Promise.all(callTokens.map(async (token) => {
        const response = await fetch(`https://fcm.googleapis.com/v1/projects/${PROJECT_ID}/messages:send`, {
          method: "POST",
          headers: { "Authorization": "Bearer " + googleToken, "Content-Type": "application/json" },
          // Message de données uniquement : l'application Android affiche elle-même l'écran d'appel.
          body: JSON.stringify({ message: {
            token,
            data: {
              type: "call",
              mode,
              conversation_id: body.conversation_id!,
              caller: (callerProfile?.username as string) || "Un contact",
            },
            android: { priority: "HIGH", ttl: "45s" },
          } }),
        });
        if (response.ok) return true;
        console.error("FCM call send failed", response.status, (await response.text()).slice(0, 300));
        return false;
      }));
      return json({ sent: results.filter(Boolean).length, failed: results.filter((x) => !x).length });
    } catch (error) {
      console.error("Call push error", error);
      return json({ error: "Notification service failed" }, 502);
    }
  }
  if (!body.message_id || !body.conversation_id) {
    return json({ error: "message_id and conversation_id are required" }, 400);
  }

  const admin = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: message, error: messageError } = await admin
    .from("messages")
    .select("id, conversation_id, sender_id")
    .eq("id", body.message_id)
    .eq("conversation_id", body.conversation_id)
    .maybeSingle();
  if (messageError || !message || message.sender_id !== userId) {
    return json({ error: "Message not found or not owned by caller" }, 404);
  }

  const { data: senderMembership } = await admin
    .from("conversation_members")
    .select("user_id")
    .eq("conversation_id", body.conversation_id)
    .eq("user_id", userId)
    .maybeSingle();
  if (!senderMembership) return json({ error: "Not a conversation member" }, 403);

  const { data: recipients, error: membersError } = await admin
    .from("conversation_members")
    .select("user_id")
    .eq("conversation_id", body.conversation_id)
    .neq("user_id", userId);
  if (membersError) return json({ error: "Could not load conversation recipients" }, 500);
  const recipientIds = await allowedRecipients(admin, (recipients || []).map((row) => row.user_id), body.conversation_id, userId, false);
  if (!recipientIds.length) return json({ sent: 0, reason: "No recipients" });

  const { data: tokenRows, error: tokenError } = await admin
    .from("zouchat_push_tokens")
    .select("fcm_token")
    .in("user_id", recipientIds);
  if (tokenError) return json({ error: "Could not load notification tokens" }, 500);
  const tokens = [...new Set((tokenRows || []).map((row) => row.fcm_token).filter(Boolean))];
  if (!tokens.length) return json({ sent: 0, reason: "Recipients have not enabled Android notifications" });

  const serviceAccountRaw = Deno.env.get("FIREBASE_SERVICE_ACCOUNT");
  if (!serviceAccountRaw) {
    return json({ error: "Firebase service account secret is not configured yet" }, 503);
  }

  let serviceAccount: { project_id: string; client_email: string; private_key: string };
  try { serviceAccount = JSON.parse(serviceAccountRaw); } catch {
    return json({ error: "FIREBASE_SERVICE_ACCOUNT must contain valid service-account JSON" }, 500);
  }
  if (serviceAccount.project_id !== PROJECT_ID || !serviceAccount.client_email || !serviceAccount.private_key) {
    return json({ error: "Firebase service account does not match the ZouChat Firebase project" }, 500);
  }

  try {
    const googleToken = await getGoogleAccessToken(serviceAccount);
    const results = await Promise.all(tokens.map(async (token) => {
      const response = await fetch(
        `https://fcm.googleapis.com/v1/projects/${PROJECT_ID}/messages:send`,
        {
          method: "POST",
          headers: {
            "Authorization": "Bearer " + googleToken,
            "Content-Type": "application/json",
          },
          body: JSON.stringify({
            message: {
              token,
              notification: {
                title: "Nouveau message ZouChat",
                body: "Tu as reçu un nouveau message.",
              },
              data: { conversation_id: body.conversation_id },
              android: { priority: "HIGH", notification: { channel_id: "zouchat_messages" } },
            },
          }),
        },
      );
      if (response.ok) return true;
      const detail = await response.text();
      console.error("FCM send failed", response.status, detail.slice(0, 500));
      return false;
    }));
    return json({ sent: results.filter(Boolean).length, failed: results.filter((x) => !x).length });
  } catch (error) {
    console.error("Push notification error", error);
    return json({ error: "Notification service failed" }, 502);
  }
});
