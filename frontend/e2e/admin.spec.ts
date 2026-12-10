import { readFileSync } from "node:fs";
import { expect, expectAccessible, test } from "./fixtures";
import { ADMIN_STATE } from "./shared";

test.use({ storageState: ADMIN_STATE });

test("every main page loads and is accessible", async ({ page }) => {
  const pages: [string, string, string][] = [
    ["/dashboard", "Today", "main"],
    ["/dashboard/leads?q=E2E", "Leads", "[data-testid=lead-row]"],
    ["/dashboard/board", "Leads", "[data-testid=column-new]"],
    ["/dashboard/map", "Map", ".leaflet-container"],
    ["/dashboard/analytics", "Analytics", "[data-testid=analytics-page]"],
    ["/dashboard/users", "Team", "table"],
    ["/dashboard/scrapes", "Scrapes", "[data-testid=schedules]"],
    ["/dashboard/settings", "Settings", "[data-testid=privacy-card]"],
    ["/dashboard/account", "Account", "main"],
  ];
  for (const [url, title, ready] of pages) {
    await test.step(title, async () => {
      await page.goto(url);
      await expect(page.getByTestId("page-title")).toHaveText(title);
      await expect(page.locator(ready).first()).toBeVisible();
      await expectAccessible(page);
    });
  }
});

test("a long list loads as you scroll and only draws what is on screen", async ({ page, seeded }) => {
  await page.goto("/dashboard/leads?q=E2E+Shop");
  const showing = page.getByTestId("showing");
  await expect(showing).toHaveText(`Showing 50 of ${seeded.bulk}`);
  await expect(async () => {
    await page.locator("main").evaluate((m) => m.scrollTo(0, m.scrollHeight));
    await expect(showing).toHaveText(`Showing ${seeded.bulk} of ${seeded.bulk}`, { timeout: 1000 });
  }).toPass();
  expect(await page.getByTestId("lead-row").count()).toBeLessThan(seeded.bulk);
  await page.locator("main").evaluate((m) => m.scrollTo(0, m.scrollHeight));
  await expect(page.getByTestId("lead-row").last()).toBeInViewport();
});

test("city suggestions come from the database", async ({ page }) => {
  await page.goto("/dashboard/leads");
  await page.getByRole("button", { name: "Filters" }).click();
  await expect(page.locator("option", { hasText: "Thrissur" })).toHaveCount(1);
});

test("logging a call updates the history", async ({ page, seeded }) => {
  await page.goto(`/dashboard/leads/${seeded.leads.log}`);
  await page.getByTestId("lead-actions").first().getByRole("button", { name: "Log" }).click();
  const dialog = page.getByRole("dialog");
  await dialog.getByRole("button", { name: "No answer" }).click();
  await dialog.getByLabel("Note (optional)").fill("Rang twice from the browser test");
  await dialog.getByRole("button", { name: "Save" }).click();
  await expect(page.getByTestId("activity")).toContainText("Rang twice from the browser test");
});

test("“asked not to be contacted” turns contact off", async ({ page, seeded }) => {
  await page.goto(`/dashboard/leads/${seeded.leads.refuse}`);
  await page.getByTestId("stage-select").selectOption("lost");
  const dialog = page.getByRole("dialog");
  await dialog.getByRole("button", { name: "Asked not to be contacted" }).click();
  await dialog.getByRole("button", { name: "Move to Lost" }).click();
  await expect(page.getByTestId("dnc-banner")).toBeVisible();
  await expect(page.getByTestId("lead-actions").first().getByRole("button", { name: "Do not contact" })).toBeDisabled();
  await expectAccessible(page);
});

test("the board offers no call to a business that refused", async ({ page }) => {
  await page.goto("/dashboard/board?q=E2E+Refusal");
  const card = page.getByTestId("column-lost").getByRole("group", { name: /^E2E Refusal Bakery/ });
  await expect(card.getByTestId("dnc-chip")).toBeVisible();
  await expect(card.locator('a[href^="tel:"]')).toHaveCount(0);
});

test("a number can be added to do-not-contact and removed with a reason", async ({ page }) => {
  await page.goto("/dashboard/settings");
  await page.getByRole("button", { name: "Add number or website" }).click();
  const dialog = page.getByRole("dialog");
  await dialog.getByLabel("Phone").fill("90000 09999");
  await dialog.getByLabel("Business name (optional)").fill("E2E Stop Shop");
  await dialog.getByRole("button", { name: "Add", exact: true }).click();
  await page.getByLabel("Search the do-not-contact list").fill("E2E Stop");
  const remove = page.getByRole("button", { name: "Remove E2E Stop Shop from the do-not-contact list" });
  await remove.click();
  await page.getByRole("dialog").getByRole("button", { name: "Remove" }).click();
  await expect(page.getByRole("dialog").getByRole("alert")).toContainText("Say why");
  await page.getByRole("dialog").getByLabel("Reason").fill("Added by the browser test");
  await expectAccessible(page);
  await page.getByRole("dialog").getByRole("button", { name: "Remove" }).click();
  await expect(remove).toHaveCount(0);
});

test("an export is downloaded and recorded in the audit log", async ({ page, seeded }) => {
  await page.goto("/dashboard/leads?q=E2E+Shop");
  // The URL's search applies a moment after the page opens; export what it shows then.
  await expect(page.getByTestId("showing")).toHaveText(`Showing 50 of ${seeded.bulk}`);
  const [download] = await Promise.all([
    page.waitForEvent("download"),
    page.getByRole("button", { name: "Export CSV" }).click(),
  ]);
  const csv = readFileSync(await download.path(), "utf8").trim().split("\n");
  expect(csv).toHaveLength(seeded.bulk + 1);

  await page.goto("/dashboard/audit");
  await expect(page.getByTestId("audit-list")).toContainText(`You exported ${seeded.bulk} leads (“E2E Shop”)`);
  await page.getByLabel("What").selectOption("export");
  await expect(page.locator("[data-testid=audit-row]:not([data-action=export])")).toHaveCount(0);
  await expectAccessible(page);
});
