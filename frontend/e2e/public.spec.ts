import { expect, expectAccessible, test } from "./fixtures";

test("the privacy notice is public and linked from sign-in", async ({ page }) => {
  await page.goto("/login");
  await expectAccessible(page);
  await page.getByRole("link", { name: "Privacy notice" }).click();
  await expect(page.getByRole("heading", { level: 1 })).toHaveText("Privacy notice");
  await expectAccessible(page);
});

test("the app needs a sign-in", async ({ page }) => {
  for (const url of ["/dashboard", "/dashboard/audit"]) {
    await page.goto(url);
    await page.waitForURL("**/login**");
  }
});
