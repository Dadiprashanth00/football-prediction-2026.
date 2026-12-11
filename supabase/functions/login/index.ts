// Football Prediction 2026 - sign in and password recovery by USERNAME (or email).
// Looks up the user's email on the server, so emails are never exposed to the app.
// Deploy in Supabase: Edge Functions -> Deploy a new function -> Via editor, name it "login",
// paste this file, deploy, then turn OFF "Verify JWT" for this function.
import { createClient } from "npm:@supabase/supabase-js@2";

const URL = Deno.env.get("SUPABASE_URL")!;
const ANON = Deno.env.get("SUPABASE_ANON_KEY")!;
const admin = createClient(URL, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const reply = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

async function emailFor(login: string): Promise<string | null> {
  const v = login.trim().toLowerCase();
  if (v.includes("@")) return v;
  if (!/^[a-z0-9_]{3,20}$/.test(v)) return null;
  const { data } = await admin.from("profiles").select("email").eq("username", v).maybeSingle();
  return data?.email ?? null;
}

async function auth(path: string, body: unknown, req: Request) {
  const ip = req.headers.get("x-forwarded-for")?.split(",")[0]?.trim();
  const r = await fetch(`${URL}/auth/v1/${path}`, {
    method: "POST",
    headers: { apikey: ANON, "Content-Type": "application/json", ...(ip ? { "X-Forwarded-For": ip } : {}) },
    body: JSON.stringify(body),
  });
  const text = await r.text();
  let j: unknown = {};
  try { j = text ? JSON.parse(text) : {}; } catch { /* keep empty */ }
  return { status: r.status, body: j };
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply(405, { msg: "Method not allowed" });
  let b: { action?: string; login?: string; password?: string; token?: string };
  try { b = await req.json(); } catch { return reply(400, { msg: "Bad request" }); }
  const email = await emailFor(String(b.login || ""));

  if (b.action === "login") {
    if (!email || !b.password) return reply(400, { msg: "Invalid login credentials" });
    const r = await auth("token?grant_type=password", { email, password: b.password }, req);
    return reply(r.status, r.body);
  }
  if (b.action === "recover") {
    // Always answer the same way, so nobody can test which usernames exist.
    if (email) await auth("recover", { email }, req);
    return reply(200, { ok: true });
  }
  if (b.action === "verify") {
    if (!email || !b.token) return reply(403, { msg: "Token has expired or is invalid" });
    const r = await auth("verify", { type: "recovery", email, token: String(b.token).trim() }, req);
    return reply(r.status, r.body);
  }
  return reply(400, { msg: "Unknown action" });
});
