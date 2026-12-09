# Phase 3: lead workspace + outreach

## Why
Search, filters and counts only saw the 50 loaded leads, nothing recorded what
happened on a call or message, and reaching out meant copying text by hand.
A lead must be easy to find, open and work, and every contact must leave a
trail. Phase 4 (the Today queue) runs on that trail.

## Decisions (made by the product owner)
- Stages: New → Contacted → Interested → Proposal sent → Negotiating → Won / Lost.
- WhatsApp messages in English, Malayalam and Hindi.
- A next follow-up date is required after logging an outcome, unless Won or Lost.
- `/dashboard` opens the lead list; the board is one tab away.

## Approach
- **Database does the work.** `search_leads` and `lead_counts` (security invoker,
  so row-level security applies); `log_lead_outcome` and `save_lead_pitch`
  (security definer, same ownership rule, claim-on-action). History entries for
  contacts can only be written through these, so they can't be forged.
  *Alternative rejected:* filtering in the browser, which cannot count or search
  beyond what is loaded.
- **One page per lead** (`/dashboard/leads/[id]`) replaces the side drawer and
  the pitch dialog.
- **WhatsApp is manual:** a `wa.me` link with the text filled in. No bulk or
  automated sending.

## Left for later
Assignment and teammate names (Phase 5), Today queue and reminders (Phase 4),
map (Phase 6), sales charts (Phase 7).
