import { randomBytes } from "node:crypto";
import { mkdirSync, writeFileSync } from "node:fs";
import { createClient, type SupabaseClient } from "@supabase/supabase-js";
import { ADMIN_EMAIL, AUTH_DIR, REP_EMAIL, USERS_FILE, type Seeded } from "./shared";

const BULK = 130; // more than the list's windowing threshold (100)

function localDb(): SupabaseClient {
  const url = process.env.E2E_SUPABASE_URL ?? "http://127.0.0.1:54321";
  const key = process.env.E2E_SERVICE_ROLE_KEY;
  if (!key) throw new Error("Set E2E_SERVICE_ROLE_KEY (from `supabase status -o env`).");
  const host = new URL(url).hostname;
  if (host !== "127.0.0.1" && host !== "localhost") {
    throw new Error(`Refusing to seed ${host}: browser tests are only for a local database.`);
  }
  return createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
}

function check<T>(res: { data: T; error: { message: string } | null }): T {
  if (res.error) throw new Error(res.error.message);
  return res.data;
}

/** Creates the user, or resets the password of the one left from an earlier run. */
async function user(db: SupabaseClient, email: string, role: "admin" | "sales_rep", name: string) {
  const password = randomBytes(18).toString("base64url");
  const list = await db.auth.admin.listUsers({ perPage: 1000 });
  if (list.error) throw list.error;
  const found = list.data.users.find((u) => u.email === email);
  const attrs = { password, email_confirm: true, app_metadata: { role }, user_metadata: { full_name: name } };
  const res = found
    ? await db.auth.admin.updateUserById(found.id, attrs)
    : await db.auth.admin.createUser({ email, ...attrs });
  if (res.error) throw res.error;
  const id = res.data.user.id;
  check(await db.from("profiles").update({ role, active: true, cities: [] }).eq("id", id));
  return { id, password };
}

export default async function seed() {
  const db = localDb();
  const admin = await user(db, ADMIN_EMAIL, "admin", "E2E Admin");
  const rep = await user(db, REP_EMAIL, "sales_rep", "E2E Rep");

  // Start clean: only rows an earlier run made.
  check(await db.from("crm_leads").delete().like("place_id", "e2e\\_%"));
  check(await db.from("cleaned_shops").delete().like("place_id", "e2e\\_%"));
  check(await db.from("dnc_registry").delete().like("phone", "900000%"));
  check(await db.from("dnc_registry").delete().like("place_id", "e2e\\_%"));
  check(await db.from("team_settings").update({ contact_cap: 3, contact_window_days: 7 }).eq("id", true));

  const shop = (key: string, name: string, n: number, extra: Record<string, unknown> = {}) => ({
    place_id: `e2e_${key}`,
    shop_name: name,
    phone: `90000${String(n).padStart(5, "0")}`,
    address: `${n} Test Road`,
    city: n % 3 === 0 ? "Thrissur" : "Kochi",
    niche: n % 2 === 0 ? "gyms" : "salons",
    lat_lng: `(${9.93 + (n % 40) * 0.001},${76.26 + (n % 40) * 0.001})`,
    ...extra,
  });
  const shops = [
    ...Array.from({ length: BULK }, (_, i) => shop(`bulk${i + 1}`, `E2E Shop ${String(i + 1).padStart(3, "0")}`, i + 1)),
    shop("log", "E2E Log Salon", 5001),
    shop("refuse", "E2E Refusal Bakery", 5002),
    shop("cap", "E2E Cap Gym", 5003),
  ];
  check(await db.from("cleaned_shops").insert(shops));
  const leads = check(
    await db
      .from("crm_leads")
      .insert(
        shops.map((s, i) => ({
          place_id: s.place_id,
          heat_score: 20 + (i % 75),
          reasoning: "Seeded for browser tests",
          assigned_to: s.place_id === "e2e_cap" ? rep.id : null,
        })),
      )
      .select("id, place_id"),
  ) as { id: string; place_id: string }[];
  const id = (key: string) => leads.find((l) => l.place_id === `e2e_${key}`)!.id;

  // Three tries this week: the next call from the app should ask first.
  check(
    await db.from("lead_activity").insert(
      [1, 2, 3].map(() => ({ lead_id: id("cap"), type: "call", content: "No answer", created_by: rep.id })),
    ),
  );

  const seeded: Seeded = {
    passwords: { admin: admin.password, rep: rep.password },
    leads: { log: id("log"), refuse: id("refuse"), cap: id("cap") },
    bulk: BULK,
  };
  mkdirSync(AUTH_DIR, { recursive: true });
  writeFileSync(USERS_FILE, JSON.stringify(seeded), { mode: 0o600 });
}
