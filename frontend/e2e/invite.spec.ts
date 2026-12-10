import { createClient } from "@supabase/supabase-js";
import { expect, test } from "./fixtures";

const EMAIL = "e2e-invitee@example.invalid";

test("an invite link survives a link preview and ends with a password", async ({ page, request }) => {
  const db = createClient(process.env.E2E_SUPABASE_URL!, process.env.E2E_SERVICE_ROLE_KEY!, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const old = (await db.auth.admin.listUsers({ perPage: 1000 })).data.users.find((u) => u.email === EMAIL);
  if (old) await db.auth.admin.deleteUser(old.id);

  const made = await db.auth.admin.generateLink({
    type: "invite",
    email: EMAIL,
    options: { data: { full_name: "E2E Invitee" } },
  });
  expect(made.error).toBeNull();
  const link = `/auth/confirm?token_hash=${made.data.properties!.hashed_token}&type=invite&next=%2Fwelcome`;

  // What WhatsApp or an email app does before the person ever taps the link.
  expect((await request.get(link)).ok()).toBe(true);
  expect((await request.get(link)).ok()).toBe(true);

  await page.goto(link);
  await page.getByRole("button", { name: "Join CityPulse" }).click();
  await page.waitForURL("**/welcome");
  await page.getByLabel("Password", { exact: true }).fill("e2e-invitee-pass-1");
  await page.getByLabel("Confirm password").fill("e2e-invitee-pass-1");
  await page.getByRole("button", { name: "Finish and open CityPulse" }).click();
  await page.waitForURL("**/dashboard**");

  const after = await db.auth.admin.getUserById(made.data.user!.id);
  expect(after.data.user?.user_metadata.password_set).toBe(true);
  await db.auth.admin.deleteUser(made.data.user!.id);
});
