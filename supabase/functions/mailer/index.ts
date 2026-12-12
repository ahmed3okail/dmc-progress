// Edge Function `mailer` (deploy with verify_jwt OFF — it checks callers itself).
// Two callers:
//  1. The app, as the platform owner (my_company().platform_admin = injaz account with the 2FA code):
//     { kind: "welcome" | "reset_pw", to, company, login, password, name?, lang? }
//  2. The database (db/41 mail_send via pg_net) with header x-mail-secret, checked by RPC mail_hook_ok:
//     new_trial {company,name,email,phone} → ADMIN_EMAIL · trial_end {to,company,days,ends}
//     pay_ok {to,company,plan,plan_ar,amount,period,ends,reply} · pay_rejected {to,company,plan,plan_ar,amount,reply}
//     pw_reset {to,token,name,login,lang} (db/42, link = APP_URL#reset=<token>)
//     db/43: new_ticket {no,subject,body,urgent,company} / new_change {no,what,details,cur,new,company} → ADMIN_EMAIL
//            ticket_reply {to,no,subject,body,closed,company} · change_reply {to,no,what,status,reply,price,company}
//     db/44: user_help {to,what,name,login,note,company} → company contact e-mail
//     db/45: ticket_ack {to,no,subject,urgent,company} · trial_nudge {to,company} · daily_digest {items,kpi} → ADMIN_EMAIL
// Reply: { ok: true } | { error }
// Secrets (set by Ahmed in Supabase › Edge Functions › Secrets, never in chat):
//   SMTP_HOST (e.g. smtp.gmail.com), SMTP_PORT (465), SMTP_USER, SMTP_PASS (Gmail: an App Password),
//   MAIL_FROM (e.g. "Injaz <no-reply@blueprintegypt.com>"), MAIL_REPLY_TO (optional), MAIL_FROM_NOREPLY (optional; default no-reply@<MAIL_FROM domain>, used for user_help = team → their own admin), APP_URL (e.g. https://injaz.blueprintegypt.com/login),
//   ADMIN_EMAIL (where new trial requests are announced). Zoho: smtp.zoho.com / ZeptoMail: smtp.zeptomail.com
import { createClient } from "npm:@supabase/supabase-js@2.45.4";
import nodemailer from "npm:nodemailer@6.9.16";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (o: unknown, status = 200) =>
  new Response(JSON.stringify(o), { status, headers: { ...CORS, "Content-Type": "application/json" } });
const esc = (s: unknown) =>
  String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]!));
const EMAIL = /^[^@\s]+@[^@\s]+\.[a-z]{2,}$/i;

function shell(ar: boolean, inner: string, app: string, btn: string) {
  return `<!doctype html><html lang="${ar ? "ar" : "en"}" dir="${ar ? "rtl" : "ltr"}"><body style="margin:0;background:#f4f1ea;font-family:Tahoma,Arial,sans-serif;color:#1b1a17">
<div style="max-width:560px;margin:0 auto;padding:24px">
<div style="background:#0f3d3e;color:#fff;border-radius:14px 14px 0 0;padding:18px 22px;font-size:22px;font-weight:700">${ar ? "إنجاز" : "Injaz"}</div>
<div style="background:#fff;border:1px solid #e2ded6;border-top:none;border-radius:0 0 14px 14px;padding:22px">${inner}
${btn ? `<p style="margin:18px 0"><a href="${esc(app)}" style="display:inline-block;background:#145457;color:#fff;text-decoration:none;font-weight:700;padding:12px 22px;border-radius:10px">${esc(btn)}</a></p>` : ""}
</div></div></body></html>`;
}
const P = (t: string) => `<p style="font-size:15px;line-height:1.7;margin:0 0 14px">${t}</p>`;
function table(ar: boolean, rows: [string, unknown][]) {
  return `<table style="width:100%;border-collapse:collapse;background:#f4f1ea;border-radius:10px">${rows.filter((r) => r[1] != null && r[1] !== "")
    .map(([k, v]) => `<tr><td style="padding:8px 12px;color:#5f5a52">${esc(k)}</td><td style="padding:8px 12px;font-weight:700;direction:ltr;text-align:${ar ? "right" : "left"}">${esc(v)}</td></tr>`).join("")}</table>`;
}
const CHG: Record<string, string> = { users: "زيادة مستخدمين", projects: "زيادة مشاريع", activities: "زيادة أنشطة", upgrade: "ترقية الباقة",
  feature: "ميزة جديدة", quote: "عرض سعر لباقة المؤسسات", other: "طلب آخر" };
const CHS: Record<string, string> = { new: "جديد", review: "بنراجعه", wait_pay: "مستني الدفع", done: "اتنفذ", rejected: "اترفض" };
const money = (n: unknown) => Number(n || 0).toLocaleString("en-US") + " EGP";

function hookMail(b: Record<string, string>, app: string) {
  const ar = b.lang !== "en";
  const text = (h: string) => h.replace(/<[^>]+>/g, " ").replace(/\s+/g, " ").trim();
  let subject = "", inner = "", btn = "", link = app;
  if (b.kind === "new_trial") {
    subject = `طلب تجربة جديد: ${b.company}`;
    inner = P("وصل طلب تجربة مجانية جديد على إنجاز:") +
      table(true, [["الشركة", b.company], ["الاسم", b.name], ["الإيميل", b.email], ["الموبايل", b.phone]]) +
      P("<br>افتح حساب المنصة وفعّله من: طلبات التجربة.");
    btn = "افتح المنصة";
  } else if (b.kind === "trial_end") {
    const d = Number(b.days);
    subject = ar ? `تجربة إنجاز هتخلص خلال ${d === 1 ? "يوم" : d + " أيام"}` : `Your Injaz trial ends in ${d} day${d === 1 ? "" : "s"}`;
    inner = P(ar ? `التجربة المجانية لشركة <b>${esc(b.company)}</b> هتخلص يوم <b dir="ltr">${esc(b.ends)}</b>.` :
      `The free trial for <b>${esc(b.company)}</b> ends on <b>${esc(b.ends)}</b>.`) +
      P(ar ? "بعد كده الحساب هيبقى للقراءة بس لحد ما تختار باقة. بياناتك محفوظة ومش هتتمسح." :
        "After that the account becomes read-only until you pick a plan. Your data is kept.") +
      P(ar ? "عشان تكمل: ادخل على إنجاز، وافتح تبويب «اشتراكي»، واختار الباقة." : "To continue: open Injaz, go to “My subscription” and choose a plan.");
    btn = ar ? "اختار باقتك" : "Choose a plan";
  } else if (b.kind === "pay_ok") {
    subject = ar ? "تم تفعيل اشتراكك في إنجاز" : "Your Injaz subscription is active";
    inner = P(ar ? `استلمنا الدفع وتم تفعيل اشتراك <b>${esc(b.company)}</b>. شكرًا ليك.` : `We received your payment and activated the subscription for <b>${esc(b.company)}</b>. Thank you.`) +
      table(ar, ar ? [["الباقة", b.plan_ar || b.plan], ["المبلغ", money(b.amount)], ["المدة", b.period === "year" ? "سنة" : "شهر"], ["ساري لحد", b.ends], ["ملاحظة", b.reply]]
        : [["Plan", b.plan], ["Amount", money(b.amount)], ["Period", b.period === "year" ? "1 year" : "1 month"], ["Valid until", b.ends], ["Note", b.reply]]);
    btn = ar ? "ادخل على إنجاز" : "Open Injaz";
  } else if (b.kind === "pay_rejected") {
    subject = ar ? "طلب الدفع في إنجاز محتاج مراجعة" : "Your Injaz payment request needs attention";
    inner = P(ar ? `مقدرناش نأكد طلب الدفع لشركة <b>${esc(b.company)}</b>.` : `We could not confirm the payment request for <b>${esc(b.company)}</b>.`) +
      table(ar, ar ? [["الباقة", b.plan_ar || b.plan], ["المبلغ", money(b.amount)], ["السبب", b.reply]] : [["Plan", b.plan], ["Amount", money(b.amount)], ["Reason", b.reply]]) +
      P(ar ? "<br>تقدر تبعت طلب جديد من تبويب «اشتراكي» بعد ما تراجع البيانات." : "<br>You can send a new request from “My subscription”.");
    btn = ar ? "افتح اشتراكي" : "Open my subscription";
  } else if (b.kind === "pw_reset") {
    if (!/^[0-9a-f]{48}$/.test(String(b.token || ""))) return null;
    link = app.replace(/#.*$/, "") + "#reset=" + b.token;
    subject = ar ? "تغيير كلمة السر في إنجاز" : "Reset your Injaz password";
    inner = P((ar ? "أهلاً " : "Hello ") + esc(b.name || "") + (ar ? "،" : ",")) +
      P(ar ? "حد طلب تغيير كلمة السر لحسابك على إنجاز. اضغط الزرار واختار كلمة سر جديدة. اللينك شغال ٣٠ دقيقة ومرة واحدة بس." :
        "Someone asked to reset the password of your Injaz account. Press the button and choose a new password. The link works once, for 30 minutes.") +
      table(ar, ar ? [["اسم المستخدم", b.login]] : [["Username", b.login]]) +
      P(ar ? "<br>لو مش إنت اللي طلبت، تجاهل الرسالة وكلمة السر القديمة هتفضل زي ما هي." : "<br>If this wasn't you, ignore this e-mail; your password stays the same.");
    btn = ar ? "اختار كلمة سر جديدة" : "Choose a new password";
  } else if (b.kind === "new_ticket") {
    subject = `${b.urgent === "true" || (b.urgent as unknown) === true ? "🔴 عاجل: " : ""}تذكرة دعم جديدة ${b.no} من ${b.company}`;
    inner = P("وصلت تذكرة دعم جديدة على إنجاز:") +
      table(true, [["الشركة", b.company], ["رقم التذكرة", b.no], ["الموضوع", b.subject], ["مرفق", String(b.att) === "true" ? "صورة مرفقة 📎" : ""]]) +
      `<div style="white-space:pre-wrap;background:#f4f1ea;border-radius:10px;padding:12px;margin-top:12px;font-size:14px;line-height:1.7">${esc(b.body)}</div>` +
      P("<br>رد عليها من حساب المنصة، قسم: الدعم الفني.");
    btn = "افتح المنصة";
  } else if (b.kind === "new_change") {
    subject = `طلب تغيير جديد ${b.no} من ${b.company}`;
    inner = P("وصل طلب تغيير جديد على إنجاز:") +
      table(true, [["الشركة", b.company], ["رقم الطلب", b.no], ["النوع", CHG[b.what] || b.what], ["الحالي", b.cur], ["المطلوب", b.new], ["التفاصيل", b.details]]);
    btn = "افتح المنصة";
  } else if (b.kind === "ticket_reply") {
    subject = `رد على تذكرتك ${b.no}: ${b.subject}`;
    inner = P(`فريق إنجاز رد على تذكرة الدعم بتاعة <b>${esc(b.company)}</b>:`) +
      `<div style="white-space:pre-wrap;background:#f4f1ea;border-radius:10px;padding:12px;font-size:14px;line-height:1.7">${esc(b.body)}</div>` +
      P(String(b.closed) === "true" ? "<br>التذكرة اتقفلت. لو المشكلة لسه موجودة رد عليها من التطبيق وهتتفتح تاني." :
        "<br>تقدر ترد من التطبيق: تبويب «اشتراكي»، ثم «الدعم الفني».");
    btn = "افتح إنجاز";
  } else if (b.kind === "change_reply") {
    subject = `تحديث على طلبك ${b.no}`;
    inner = P(`فيه تحديث على طلب التغيير بتاع <b>${esc(b.company)}</b>:`) +
      table(true, [["النوع", CHG[b.what] || b.what], ["الحالة", CHS[b.status] || b.status], ["السعر", b.price], ["الرد", b.reply]]);
    btn = "افتح اشتراكي";
  } else if (b.kind === "user_help") {
    subject = b.what === "no_project" ? `${b.name || b.login} محتاج تضيفه على مشروع` : `رسالة من ${b.name || b.login} على إنجاز`;
    inner = P(b.what === "no_project" ? "الحساب ده دخل إنجاز ولسه مش متضاف على أي مشروع، فبيشوف صفحة فاضية:" : "وصلتك رسالة من حد في فريقك على إنجاز:") +
      table(true, [["الاسم", b.name], ["اسم المستخدم", b.login], ["الرسالة", b.note]]) +
      P(b.what === "no_project" ? "<br>من تبويب «المستخدمين» اختار «حسب المشروع» وضيفه على المشروع المناسب." : "<br>تقدر تشوف الرسائل من تبويب «المستخدمين».");
    btn = "افتح إنجاز";
  } else if (b.kind === "ticket_ack") {
    const urg = String(b.urgent) === "true";
    subject = ar ? `استلمنا تذكرتك ${b.no}: ${b.subject}` : `We got your ticket ${b.no}: ${b.subject}`;
    inner = P(ar ? `شكرًا ليك، فريق إنجاز استلم تذكرة الدعم بتاعة <b>${esc(b.company)}</b>.` :
      `Thank you. The Injaz team has received the support ticket from <b>${esc(b.company)}</b>.`) +
      table(ar, ar ? [["رقم التذكرة", b.no], ["الموضوع", b.subject]] : [["Ticket", b.no], ["Subject", b.subject]]) +
      P(ar ? (urg ? "<br>التذكرة عاجلة، وهنرد عليك في أسرع وقت النهارده." : "<br>هنرد عليك خلال يوم عمل واحد. هيوصلك إيميل أول ما نرد.") :
        (urg ? "<br>It is marked urgent, so we will answer today." : "<br>We will answer within one working day and e-mail you when we do.")) +
      P(ar ? "تقدر تتابعها أو تضيف تفاصيل من تبويب «اشتراكي»، ثم «الدعم الفني»." : "You can follow it or add details from “My subscription”, then “Support”.");
    btn = ar ? "افتح إنجاز" : "Open Injaz";
  } else if (b.kind === "trial_nudge") {
    subject = ar ? "خطوة واحدة وتشوف إنجاز شغال على مشروعك" : "One step to see Injaz on your project";
    inner = P(ar ? `أهلاً فريق <b>${esc(b.company)}</b>،` : `Hello <b>${esc(b.company)}</b> team,`) +
      P(ar ? "لاحظنا إنكم لسه مرفعتوش جدول المشروع. أسهل بداية:" : "Your company has not uploaded a project schedule yet. To get started:") +
      `<ol style="font-size:15px;line-height:1.9;margin:0 0 14px;padding-${ar ? "right" : "left"}:22px">` +
      (ar ? "<li>افتح تبويب «استيراد» وارفع ملف بريمافيرا أو الإكسل.</li><li>أو جرّب المشروع التجريبي من دليل البداية في التطبيق.</li><li>ضيف فريقك من تبويب «المستخدمين».</li>"
        : "<li>Open the Import tab and upload your Primavera or Excel file.</li><li>Or load the sample project from the getting-started guide.</li><li>Add your team from the Users tab.</li>") +
      "</ol>" +
      P(ar ? "لو محتاج مساعدة رد على الإيميل ده أو افتح تذكرة دعم، وهنساعدك ترفع أول جدول." : "Need help? Reply to this e-mail or open a support ticket and we'll help you upload it.");
    btn = ar ? "افتح إنجاز" : "Open Injaz";
  } else if (b.kind === "daily_digest") {
    const items = (Array.isArray((b as any).items) ? (b as any).items : []) as Record<string, unknown>[];
    const k = ((b as any).kpi || {}) as Record<string, unknown>;
    const KL: Record<string, string> = { trial: "طلب تجربة", pay: "طلب دفع", ticket: "تذكرة دعم", change: "طلب تغيير",
      trial_end: "تجربة بتخلص", health: "شركة محتاجة متابعة", never: "مستخدم مدخلش" };
    const dot = (u: unknown) => (Number(u) === 1 ? "#d93a2b" : Number(u) === 2 ? "#e0871b" : "#8a857c");
    subject = `إنجاز النهارده: ${items.length} حاجة محتاجاك`;
    inner = P("صباح الخير، دي الحاجات اللي مستنياك النهارده:") +
      table(true, [["الشركات", k.companies as string], ["تجربة", k.trials as string], ["مدفوعة", k.paid as string], ["نشطين آخر ٧ أيام", k.active7 as string]]) +
      `<div style="margin-top:14px">` + items.slice(0, 30).map((i) =>
        `<div style="display:flex;gap:10px;align-items:flex-start;padding:10px 0;border-bottom:1px solid #eee"><span style="width:10px;height:10px;border-radius:50%;background:${dot(i.u)};margin-top:6px;flex:none"></span><div><div style="font-weight:700;font-size:14px">${esc(KL[String(i.k)] || i.k)}: ${esc(i.t)}</div>${i.s ? `<div style="font-size:13px;color:#5f5a52">${esc(i.s)}</div>` : ""}</div></div>`).join("") +
      (items.length > 30 ? P(`<br>و${items.length - 30} حاجة كمان في لوحة المنصة.`) : "") + `</div>`;
    btn = "افتح المنصة";
  } else return null;
  const html = shell(ar, inner, link, btn);
  return { subject, html, text: text(inner) + "\n" + link };
}

function welcome(b: Record<string, string>, app: string) {
  const ar = b.lang !== "en", rs = b.kind === "reset_pw";
  const hi = b.name ? (ar ? "أهلاً " : "Hello ") + esc(b.name) : (ar ? "أهلاً بيك" : "Hello");
  const rows = (ar
    ? [["الشركة", b.company], ["اسم المستخدم", b.login], ["كلمة السر المؤقتة", b.password]]
    : [["Company", b.company], ["Username", b.login], ["Temporary password", b.password]])
    .map(([k, v]) => `<tr><td style="padding:8px 12px;color:#5f5a52">${esc(k)}</td><td style="padding:8px 12px;font-weight:700;direction:ltr;text-align:${ar ? "right" : "left"}">${esc(v)}</td></tr>`).join("");
  const subject = rs ? (ar ? "كلمة سر جديدة لحسابك على إنجاز" : "A new password for your Injaz account") : (ar ? "حسابك على إنجاز جاهز" : "Your Injaz account is ready");
  const intro = rs ? (ar ? "فريق إنجاز عمل لحسابك كلمة سر مؤقتة جديدة بناءً على طلبك. دي بيانات الدخول:" : "The Injaz team set a new temporary password for your account, as you asked. Your sign-in details:")
    : (ar ? "حساب شركتك على إنجاز اتفتح، وعندك تجربة مجانية ١٤ يوم على الباقة الأساسية. دي بيانات الدخول:" : "Your company account on Injaz is open, with a 14-day free trial on the Basic plan. Your sign-in details:");
  const html = `<!doctype html><html lang="${ar ? "ar" : "en"}" dir="${ar ? "rtl" : "ltr"}"><body style="margin:0;background:#f4f1ea;font-family:Tahoma,Arial,sans-serif;color:#1b1a17">
<div style="max-width:560px;margin:0 auto;padding:24px">
<div style="background:#0f3d3e;color:#fff;border-radius:14px 14px 0 0;padding:18px 22px;font-size:22px;font-weight:700">${ar ? "إنجاز" : "Injaz"}</div>
<div style="background:#fff;border:1px solid #e2ded6;border-top:none;border-radius:0 0 14px 14px;padding:22px">
<p style="font-size:16px;margin:0 0 12px">${hi}،</p>
<p style="font-size:15px;line-height:1.7;margin:0 0 14px">${intro}</p>
<table style="width:100%;border-collapse:collapse;background:#f4f1ea;border-radius:10px">${rows}</table>
<p style="font-size:14px;line-height:1.7;color:#b23c1d;margin:14px 0">${ar ? "أول ما تدخل هيطلب منك تغيّر كلمة السر. كلمة السر المؤقتة دي مش هتشتغل بعد كده." : "You will be asked to change the password at your first sign-in. This temporary password will stop working after that."}</p>
<p style="margin:18px 0"><a href="${esc(app)}" style="display:inline-block;background:#145457;color:#fff;text-decoration:none;font-weight:700;padding:12px 22px;border-radius:10px">${ar ? "ادخل على إنجاز" : "Open Injaz"}</a></p>
<p style="font-size:13px;color:#5f5a52;margin:0">${ar ? "لو مطلبتش الحساب ده، تجاهل الرسالة." : "If you did not ask for this account, ignore this e-mail."}</p>
</div></div></body></html>`;
  const text = rs ? (ar ? `${intro}\nاسم المستخدم: ${b.login}\nكلمة السر المؤقتة: ${b.password}\nأول ما تدخل هيطلب منك تغيّر كلمة السر.\n${app}`
      : `${intro}\nUsername: ${b.login}\nTemporary password: ${b.password}\nYou will be asked to change it at sign-in.\n${app}`) : (ar
    ? `حساب شركتك على إنجاز جاهز.\nالشركة: ${b.company}\nاسم المستخدم: ${b.login}\nكلمة السر المؤقتة: ${b.password}\nأول ما تدخل هيطلب منك تغيّر كلمة السر.\n${app}`
    : `Your Injaz account is ready.\nCompany: ${b.company}\nUsername: ${b.login}\nTemporary password: ${b.password}\nYou will be asked to change it at first sign-in.\n${app}`);
  return { subject, html, text };
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ error: "method" }, 405);
  try {
    const hook = req.headers.get("x-mail-secret");
    const b = await req.json().catch(() => ({}));
    const host = Deno.env.get("SMTP_HOST"), user = Deno.env.get("SMTP_USER"), pass = Deno.env.get("SMTP_PASS");
    const port = Number(Deno.env.get("SMTP_PORT") || "465");
    const from = Deno.env.get("MAIL_FROM") || `Injaz <${user}>`;
    const replyTo = (Deno.env.get("MAIL_REPLY_TO") || "").trim() || undefined; // e.g. sales@ when MAIL_FROM is no-reply@
    const app = Deno.env.get("APP_URL") || "https://injaz.blueprintegypt.com/login";
    // Messages inside a customer's company (a user writing to their own admin) never carry the Injaz sales address.
    const dom = (from.match(/@([^>\s]+)/) || [])[1] || "blueprintegypt.com";
    const fromNoReply = Deno.env.get("MAIL_FROM_NOREPLY") || `Injaz <no-reply@${dom}>`;
    const INTERNAL = new Set(["user_help"]);
    const send = async (to: string, m: { subject: string; html: string; text: string }) => {
      const tr = nodemailer.createTransport({ host, port, secure: port === 465, auth: { user, pass } });
      const inside = INTERNAL.has(String(b.kind));
      await tr.sendMail({ from: inside ? fromNoReply : from, to, ...(!inside && replyTo ? { replyTo } : {}), subject: m.subject, html: m.html, text: m.text });
      console.log("mail", b.kind, "sent", to.replace(/^(.).*@/, "$1***@"));
    };
    if (hook) {
      const svc = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
      const ok = await svc.rpc("mail_hook_ok", { p_secret: hook });
      if (ok.error || ok.data !== true) return json({ error: "forbidden" }, 403);
      if (!host || !user || !pass) { console.log("mail", b.kind, "skipped: not_configured"); return json({ error: "not_configured" }); }
      const to = (b.kind === "new_trial" || b.kind === "new_ticket" || b.kind === "new_change" || b.kind === "daily_digest") ? (Deno.env.get("ADMIN_EMAIL") || "") : String(b.to || "").trim();
      if (!EMAIL.test(to)) return json({ error: "bad_to" }, 400);
      const m = hookMail(b, app);
      if (!m) return json({ error: "kind" }, 400);
      await send(to, m);
      return json({ ok: true });
    }
    const auth = req.headers.get("Authorization") || "";
    const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, {
      global: { headers: { Authorization: auth } }, auth: { persistSession: false },
    });
    const co = await sb.rpc("my_company");
    if (co.error || !co.data || co.data.platform_admin !== true) return json({ error: "forbidden" }, 403);

    if (b.kind !== "welcome" && b.kind !== "reset_pw") return json({ error: "kind" }, 400);
    const to = String(b.to || "").trim();
    if (!EMAIL.test(to) || to.length > 160) return json({ error: "bad_to" }, 400);
    for (const k of ["company", "login", "password"]) {
      if (!b[k] || String(b[k]).length > 200) return json({ error: "bad_" + k }, 400);
    }

    if (!host || !user || !pass) return json({ error: "not_configured" }, 200);
    await send(to, welcome(b, app));
    return json({ ok: true });
  } catch (e) {
    console.log("mail error", (e as Error)?.message || e);
    return json({ error: "send_failed" }, 200);
  }
});
