# Phase 5: Team — users, roles, assignment

## Why
CityPulse is for teams of 3–10 reps, but it had one user and no way to add
more. Anyone could sign up and see every unassigned lead; roles were changed by
hand in Supabase; leads were claimed silently and owners showed as "Teammate".

## Decisions (made by the product owner)
- New people join by **email invite** (Gmail SMTP), with **Copy invite link**
  as a backup to share on WhatsApp.
- Reps see **their own leads and the unassigned pool**, and take a lead with
  an explicit **Claim**. Teammates' leads stay hidden.
- New leads are handed out **round robin by city**, with a daily limit per rep.
- Two roles only: admin and sales rep.

## Approach
- **`profiles`** holds role, active, cities and daily limit. `is_admin()` and
  `is_member()` read it, so changes apply on the next request instead of when
  the 1-hour token expires. Every member policy requires an active profile.
- **Ownership changes in one place**: triggers on `crm_leads` fill
  `assigned_at` / `assigned_via` and write an `assignment` history entry,
  whether the change came from Claim, an admin, auto-assignment, or working an
  unassigned lead (which still claims it, with a toast).
- **Auto-assignment** is a `BEFORE INSERT` trigger, so every way a lead is
  created is covered, serialised with an advisory lock.
- **Invites and account changes** go through the backend (service role), which
  re-checks the acting admin in the database. Sign-up is disabled in Supabase.
- **Invite links** use `token_hash` and `/auth/confirm`, so they work on any
  device (the PKCE reset flow only works in the same browser).

*Alternatives rejected:* reading the role from the JWT (changes would lag up to
an hour); admin-set temporary passwords (the admin would handle passwords);
showing reps every lead (they chose own + pool).

## Left for later
A manager role, and team reports and a leaderboard (Phase 7).
