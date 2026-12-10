import { readFileSync } from "node:fs";
import AxeBuilder from "@axe-core/playwright";
import { expect, test as base, type Page } from "@playwright/test";
import { USERS_FILE, type Seeded } from "./shared";

export { expect };

/** Every test fails on an uncaught page error. `seeded` is what the setup made. */
export const test = base.extend<{ seeded: Seeded; pageErrors: void }>({
  seeded: async ({}, provide) => {
    await provide(JSON.parse(readFileSync(USERS_FILE, "utf8")) as Seeded);
  },
  pageErrors: [
    async ({ page }, provide) => {
      const errors: string[] = [];
      page.on("pageerror", (e) => errors.push(e.message));
      await provide();
      expect(errors, "uncaught errors on the page").toEqual([]);
    },
    { auto: true },
  ],
});

/** No serious or critical accessibility problems (WCAG 2 A/AA). */
export async function expectAccessible(page: Page) {
  // Wait for data and for the page's fade-in, or colours are measured mid-animation.
  await expect(page.locator('[data-slot="skeleton"]')).toHaveCount(0);
  await page.waitForFunction(() =>
    document.getAnimations().every((a) => a.playState !== "running" || a.effect?.getTiming().iterations === Infinity),
  );
  const result = await new AxeBuilder({ page }).withTags(["wcag2a", "wcag2aa"]).analyze();
  const problems = result.violations
    .filter((v) => v.impact === "serious" || v.impact === "critical")
    .map((v) => `${v.id} (${v.nodes.length}): ${v.nodes[0].target.join(" ")}`);
  expect(problems).toEqual([]);
}

/** The page's content must not scroll sideways. */
export async function expectNoSidewaysScroll(page: Page) {
  const overflow = await page.evaluate(() => {
    const el = document.querySelector("main") ?? document.documentElement;
    return el.scrollWidth - el.clientWidth;
  });
  expect(overflow).toBeLessThanOrEqual(1);
}
