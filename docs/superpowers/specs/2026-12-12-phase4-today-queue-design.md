# Phase 4: Today queue + reminders

## Why
Phase 3 records every contact and a next follow-up, but nothing used it. A rep
had to filter the list to find who to call, and nothing said when a callback was
due.

## Decisions (made by the product owner)
- `/dashboard` is Today; the lead list moved to `/dashboard/leads`.
- Reminders reach the device even when the app is closed (web push).
- A follow-up has a day and an optional time (10:00 if none).

## Approach
- **One database query** (`today_queue`) feeds the Today page, the Start session
  and the bell, under row-level security.
- **Snooze** (`snooze_lead`) reschedules and writes a history entry.
- **Reminders** are claimed and marked in one statement
  (`claim_due_reminders`, `claim_daily_digests`), so each is sent once. The
  backend that already runs sends them; no new service.
- **The service worker only shows notifications.** It caches nothing, so an old
  build can't be served.

*Alternatives rejected:* in-app only (nothing arrives when the app is closed);
email (needs custom SMTP and is easy to miss in the field).

## Left for later
Teammate names and assignment (Phase 5), map and visit planning (Phase 6).
