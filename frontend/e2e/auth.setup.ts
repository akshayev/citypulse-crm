import { readFileSync } from "node:fs";
import { expect, test as setup, type Page } from "@playwright/test";
import { ADMIN_EMAIL, ADMIN_STATE, REP_EMAIL, REP_STATE, USERS_FILE, type Seeded } from "./shared";

async function signIn(page: Page, email: string, password: string, state: string) {
  await page.goto("/login");
  await page.locator("input[type=email]").fill(email);
  await page.locator("input[type=password]").fill(password);
  await page.locator("button[type=submit]").click();
  await page.waitForURL("**/dashboard**");
  await expect(page.getByTestId("page-title")).toHaveText("Today");
  await page.context().storageState({ path: state });
}

const seeded = () => JSON.parse(readFileSync(USERS_FILE, "utf8")) as Seeded;

setup("sign in as the admin", async ({ page }) => {
  await signIn(page, ADMIN_EMAIL, seeded().passwords.admin, ADMIN_STATE);
});

setup("sign in as a sales rep", async ({ page }) => {
  await signIn(page, REP_EMAIL, seeded().passwords.rep, REP_STATE);
});
