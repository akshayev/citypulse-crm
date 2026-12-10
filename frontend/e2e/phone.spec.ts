import { expect, expectAccessible, expectNoSidewaysScroll, test } from "./fixtures";
import { ADMIN_STATE, REP_STATE } from "./shared";

const phone = { viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true };

for (const colorScheme of ["light", "dark"] as const) {
  test.describe(`phone, ${colorScheme}`, () => {
    test.use({ ...phone, colorScheme, storageState: REP_STATE });

    test("main pages fit the screen and are accessible", async ({ page, seeded }) => {
      for (const url of ["/dashboard", "/dashboard/leads?q=E2E", `/dashboard/leads/${seeded.leads.cap}`, "/dashboard/map", "/dashboard/settings"]) {
        await test.step(url, async () => {
          await page.goto(url);
          await expect(page.getByTestId("page-title")).toBeVisible();
          await expectAccessible(page);
          await expectNoSidewaysScroll(page);
        });
      }
    });
  });
}

test.describe("phone admin", () => {
  test.use({ ...phone, storageState: ADMIN_STATE });

  test("the audit log is under More", async ({ page }) => {
    await page.goto("/dashboard");
    await page.getByRole("button", { name: "More" }).click();
    await page.getByRole("dialog").getByRole("link", { name: "Audit log" }).click();
    await expect(page.getByTestId("audit-filters")).toBeVisible();
    await expectNoSidewaysScroll(page);
    await expectAccessible(page);
  });
});
