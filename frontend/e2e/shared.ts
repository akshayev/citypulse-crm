import path from "node:path";

export const AUTH_DIR = path.join(__dirname, ".auth");
export const ADMIN_STATE = path.join(AUTH_DIR, "admin.json");
export const REP_STATE = path.join(AUTH_DIR, "rep.json");
export const USERS_FILE = path.join(AUTH_DIR, "users.json");

export const ADMIN_EMAIL = "e2e-admin@example.invalid";
export const REP_EMAIL = "e2e-rep@example.invalid";

export interface Seeded {
  passwords: { admin: string; rep: string };
  /** Lead ids by purpose. */
  leads: { log: string; refuse: string; cap: string };
  /** How many businesses are named "E2E Shop …". */
  bulk: number;
}
