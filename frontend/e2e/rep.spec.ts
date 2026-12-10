import { expect, expectAccessible, test } from "./fixtures";
import { REP_STATE } from "./shared";

test.use({ storageState: REP_STATE });

test("a rep has no export, scrapes or audit log", async ({ page }) => {
  await page.goto("/dashboard/leads?q=E2E");
  await expect(page.getByTestId("lead-row").first()).toBeVisible();
  await expect(page.getByRole("button", { name: "Export CSV" })).toHaveCount(0);
  await expect(page.locator('a[href="/dashboard/audit"], a[href="/dashboard/scrapes"]')).toHaveCount(0);
  for (const url of ["/dashboard/audit", "/dashboard/scrapes", "/dashboard/users"]) {
    await page.goto(url);
    await page.waitForURL((u) => u.pathname === "/dashboard");
  }
  await page.goto("/dashboard/settings");
  await expect(page.getByTestId("dnc-section")).toBeVisible();
  await expect(page.getByTestId("privacy-card")).toHaveCount(0);
  await expectAccessible(page);
});

test("the fourth try in a week asks first", async ({ page, seeded }) => {
  await page.goto(`/dashboard/leads/${seeded.leads.cap}`);
  await expect(page.getByTestId("attempts-chip")).toHaveText("3 tries this week");
  await page.getByTestId("lead-actions").first().getByRole("link", { name: "Call" }).click();
  const warning = page.getByTestId("contact-cap-dialog");
  await expect(warning).toContainText("3 times in the last 7 days");
  await expectAccessible(page);
  await warning.getByRole("button", { name: "Not now" }).click();
  await expect(warning).toHaveCount(0);
});
