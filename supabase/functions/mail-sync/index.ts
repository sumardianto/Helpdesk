// =====================================================================
//  Supabase Edge Function: mail-sync
//  Dipanggil setiap menit oleh pg_cron (lihat supabase/02-jadwal.sql).
//   1. Membaca email belum-dibaca di kotak helpdesk Microsoft 365 -> tiket / balasan
//   2. Mengirim antrian email (notifikasi) lewat Microsoft Graph (atau Resend)
//
//  Secrets (Edge Functions > Secrets):
//   CRON_SECRET       teks acak, sama dengan 'cron_secret' di 02-jadwal.sql
//   MAIL_PROVIDER     graph (bawaan) | resend | none
//   MS_TENANT_ID      Directory (tenant) ID aplikasi "Helpdesk Mail" di Microsoft Entra
//   MS_CLIENT_ID      Application (client) ID
//   MS_CLIENT_SECRET  Client secret (Value)
//   MS_MAILBOX        helpdesk@perusahaan.co.id
//   RESEND_API_KEY    hanya bila MAIL_PROVIDER=resend
//   MAIL_FROM         hanya bila resend, mis. "Helpdesk <helpdesk@perusahaan.co.id>"
//  SUPABASE_URL dan kunci service (SUPABASE_SERVICE_ROLE_KEY / SUPABASE_SECRET_KEYS) disediakan otomatis.
// =====================================================================
import { createClient } from "jsr:@supabase/supabase-js@2";

type Db = ReturnType<typeof createClient>;
type Attachment = { path: string; name: string; size: number; type: string };

const env = (k: string, d = "") => (globalThis as any).Deno?.env.get(k) ?? d;
const GRAPH = "https://graph.microsoft.com/v1.0";
const MAX_ATTACHMENT = 5 * 1024 * 1024;
const BUCKET = "attachments";

// ------------------------------------------------------------------ bantuan murni (diuji terpisah)
export function isAutoMessage(subject: string, headers: { name: string; value: string }[] = []): boolean {
  const h = (n: string) => headers.find((x) => x.name.toLowerCase() === n)?.value?.toLowerCase() ?? "";
  if (h("auto-submitted") && h("auto-submitted") !== "no") return true;
  if (h("x-autoreply") || h("x-autorespond")) return true;
  if (["auto_reply", "bulk", "junk"].includes(h("precedence"))) return true;
  return /^(automatic reply|auto(matic)?[- ]?reply|balasan otomatis|out of office|undeliverable|tidak terkirim|delivery status notification|mail delivery failed)/i
    .test(subject.trim());
}

/** Buang kutipan email sebelumnya bila Graph tidak memberi uniqueBody yang bersih */
export function cleanBody(text: string): string {
  const lines = (text || "").replace(/\r\n/g, "\n").split("\n");
  const out: string[] = [];
  for (const line of lines) {
    const l = line.trim();
    if (/^-{2,}\s*(original message|pesan asli|forwarded message)/i.test(l)) break;
    if (/^(from|dari|sent|dikirim):\s/i.test(l) && out.length > 0) break;
    if (/^on .+wrote:$/i.test(l) || /^pada .+menulis:$/i.test(l)) break;
    if (/^_{8,}$/.test(l)) break;
    if (l.startsWith(">")) continue;
    out.push(line);
  }
  return out.join("\n").replace(/\n{3,}/g, "\n\n").trim();
}

export function safeName(name: string): string {
  const n = (name || "lampiran").normalize("NFKD").replace(/[^\w.\- ]+/g, "").replace(/\s+/g, "_").slice(-80);
  return n || "lampiran";
}

// ------------------------------------------------------------------ Microsoft Graph
let cachedToken: { value: string; exp: number } | null = null;

export async function graphToken(): Promise<string> {
  if (cachedToken && cachedToken.exp > Date.now() + 60_000) return cachedToken.value;
  const res = await fetch(`https://login.microsoftonline.com/${env("MS_TENANT_ID")}/oauth2/v2.0/token`, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      client_id: env("MS_CLIENT_ID"),
      client_secret: env("MS_CLIENT_SECRET"),
      scope: "https://graph.microsoft.com/.default",
      grant_type: "client_credentials",
    }),
  });
  const data = await res.json();
  if (!res.ok) throw new Error(`Login Microsoft gagal: ${data.error_description || data.error || res.status}`);
  cachedToken = { value: data.access_token, exp: Date.now() + (data.expires_in ?? 3000) * 1000 };
  return cachedToken.value;
}

async function graph(path: string, init: RequestInit = {}): Promise<any> {
  const token = await graphToken();
  const res = await fetch(path.startsWith("http") ? path : GRAPH + path, {
    ...init,
    headers: {
      Authorization: `Bearer ${token}`,
      "Content-Type": "application/json",
      Prefer: 'outlook.body-content-type="text"',
      ...(init.headers || {}),
    },
  });
  if (res.status === 202 || res.status === 204) return null;
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    const err = new Error(`Graph ${res.status}: ${data?.error?.message || res.statusText}`) as Error & { status?: number };
    err.status = res.status;
    throw err;
  }
  return data;
}

const mailboxPath = () => `/users/${encodeURIComponent(env("MS_MAILBOX"))}`;

export async function syncInbox(db: Db, log: string[]): Promise<number> {
  const select = "id,subject,from,uniqueBody,body,internetMessageId,hasAttachments,internetMessageHeaders,receivedDateTime";
  const list = await graph(`${mailboxPath()}/mailFolders/inbox/messages?$filter=isRead eq false&$top=20&$select=${select}`);
  const messages = (list?.value ?? []).sort((a: any, b: any) => String(a.receivedDateTime).localeCompare(String(b.receivedDateTime)));
  let processed = 0;
  for (const m of messages) {
    const from = m.from?.emailAddress?.address ?? "";
    const subject = m.subject ?? "";
    try {
      if (isAutoMessage(subject, m.internetMessageHeaders ?? [])) {
        log.push(`lewati balasan otomatis dari ${from}`);
      } else {
        const raw = m.uniqueBody?.content || m.body?.content || "";
        const attachments = m.hasAttachments ? await saveAttachments(db, m.id, log) : [];
        const { data, error } = await db.rpc("email_inbound", {
          p_from_email: from,
          p_from_name: m.from?.emailAddress?.name ?? null,
          p_subject: subject,
          p_body: cleanBody(raw).slice(0, 10000),
          p_message_id: m.internetMessageId ?? m.id,
          p_attachments: attachments,
        });
        if (error) throw new Error(error.message);
        log.push(`${from}: ${data?.action}${data?.code ? " " + data.code : ""}`);
      }
      await graph(`${mailboxPath()}/messages/${m.id}`, { method: "PATCH", body: JSON.stringify({ isRead: true }) });
      processed++;
    } catch (e) {
      // Dibiarkan belum-dibaca agar dicoba lagi menit berikutnya (aman dari duplikat)
      log.push(`gagal memproses email dari ${from}: ${(e as Error).message}`);
    }
  }
  return processed;
}

async function saveAttachments(db: Db, messageId: string, log: string[]): Promise<Attachment[]> {
  const data = await graph(`${mailboxPath()}/messages/${messageId}/attachments`);
  const out: Attachment[] = [];
  for (const a of data?.value ?? []) {
    if (a["@odata.type"] !== "#microsoft.graph.fileAttachment" || a.isInline || !a.contentBytes) continue;
    if (a.size > MAX_ATTACHMENT) { log.push(`lampiran ${a.name} dilewati (>5 MB)`); continue; }
    if (out.length >= 5) break;
    const bytes = Uint8Array.from(atob(a.contentBytes), (c) => c.charCodeAt(0));
    const month = new Date().toISOString().slice(0, 7);
    const path = `e/${month}/${crypto.randomUUID()}/${safeName(a.name)}`;
    const { error } = await db.storage.from(BUCKET).upload(path, bytes, { contentType: a.contentType || "application/octet-stream" });
    if (error) { log.push(`gagal unggah ${a.name}: ${error.message}`); continue; }
    out.push({ path, name: a.name, size: a.size, type: a.contentType || "" });
  }
  return out;
}

// ------------------------------------------------------------------ kirim email
async function deliver(m: { to_email: string; subject: string; html: string }): Promise<void> {
  const provider = env("MAIL_PROVIDER", "graph");
  if (provider === "graph") {
    await graph(`${mailboxPath()}/sendMail`, {
      method: "POST",
      body: JSON.stringify({
        message: {
          subject: m.subject,
          body: { contentType: "HTML", content: m.html },
          toRecipients: [{ emailAddress: { address: m.to_email } }],
        },
        saveToSentItems: true,
      }),
    });
    return;
  }
  if (provider === "resend") {
    const res = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { Authorization: `Bearer ${env("RESEND_API_KEY")}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        from: env("MAIL_FROM"), to: [m.to_email], subject: m.subject, html: m.html,
        reply_to: env("MS_MAILBOX") || undefined,
      }),
    });
    if (!res.ok) throw new Error(`Resend ${res.status}: ${(await res.text()).slice(0, 300)}`);
    return;
  }
  throw new Error("MAIL_PROVIDER=none: email tidak dikirim");
}

export async function sendOutbox(db: Db, log: string[]): Promise<{ sent: number; failed: number }> {
  if (env("MAIL_PROVIDER", "graph") === "none") return { sent: 0, failed: 0 };
  const { data, error } = await db.rpc("mail_claim", { p_limit: 25 });
  if (error) throw new Error(error.message);
  let sent = 0, failed = 0;
  for (const m of (data ?? []) as any[]) {
    try {
      await deliver(m);
      await db.rpc("mail_mark", { p_id: m.id, p_ok: true });
      sent++;
    } catch (e) {
      failed++;
      await db.rpc("mail_mark", { p_id: m.id, p_ok: false, p_error: (e as Error).message });
      log.push(`gagal kirim ke ${m.to_email}: ${(e as Error).message}`);
      if ((e as any).status === 429) break; // dibatasi Microsoft, lanjut menit berikutnya
    }
  }
  return { sent, failed };
}

// ------------------------------------------------------------------ handler
/** Kunci service: format lama (SUPABASE_SERVICE_ROLE_KEY) atau baru (SUPABASE_SECRET_KEYS) */
export function serviceKey(): string {
  if (env("SERVICE_KEY")) return env("SERVICE_KEY");
  if (env("SUPABASE_SERVICE_ROLE_KEY")) return env("SUPABASE_SERVICE_ROLE_KEY");
  try {
    const keys = JSON.parse(env("SUPABASE_SECRET_KEYS", "{}"));
    return keys.default ?? Object.values(keys)[0] ?? "";
  } catch { return ""; }
}

export async function handle(req: Request, db?: Db): Promise<Response> {
  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
  const secret = env("CRON_SECRET");
  if (!secret || req.headers.get("x-cron-secret") !== secret) return json({ error: "unauthorized" }, 401);

  db ??= createClient(env("SUPABASE_URL"), serviceKey(), { auth: { persistSession: false } });
  const log: string[] = [];
  const result: Record<string, unknown> = { inbound: 0, sent: 0, failed: 0 };
  if (env("MAIL_PROVIDER", "graph") === "graph") {
    try { result.inbound = await syncInbox(db, log); } catch (e) { log.push(`kotak masuk: ${(e as Error).message}`); }
  }
  try { Object.assign(result, await sendOutbox(db, log)); } catch (e) { log.push(`antrian: ${(e as Error).message}`); }
  if (log.length) console.log(log.join("\n"));
  return json({ ...result, log });
}

if ((globalThis as any).Deno?.serve) (globalThis as any).Deno.serve((req: Request) => handle(req));
