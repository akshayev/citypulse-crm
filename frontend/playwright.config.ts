import { defineConfig, devices } from "@playwright/test";

/**
 * Browser smoke tests against a LOCAL stack: Supabase CLI plus a built app.
 * The global setup seeds its own users and businesses (see e2e/seed.ts), so it
 * needs E2E_SERVICE_ROLE_KEY and refuses to run against a hosted database.
 *
 *   npm run build && npm run e2e
 */
const baseURL = process.env.E2E_BASE_URL ?? "http://localhost:3000";

export default defineConfig({
  testDir: "./e2e",
  globalSetup: "./e2e/seed.ts",
  // Every test shares one database.
  workers: 1,
  fullyParallel: false,
  forbidOnly: !!process.env.CI,
  retries: process.env.CI ? 1 : 0,
  timeout: 60_000,
  expect: { timeout: 10_000 },
  reporter: process.env.CI ? [["list"], ["html", { open: "never" }]] : [["list"]],
  use: {
    baseURL,
    timezoneId: "Asia/Kolkata",
    locale: "en-IN",
    trace: "retain-on-failure",
    // Use an installed Chrome instead of Playwright's browser, e.g. locally.
    launchOptions: process.env.E2E_CHROME ? { executablePath: process.env.E2E_CHROME } : {},
  },
  projects: [
    { name: "setup", testMatch: /auth\.setup\.ts/ },
    { name: "app", use: { ...devices["Desktop Chrome"], viewport: { width: 1440, height: 900 } }, dependencies: ["setup"] },
  ],
  webServer: {
    command: "npm run start -- -p 3000",
    url: `${baseURL}/login`,
    reuseExistingServer: true,
    timeout: 60_000,
  },
});
