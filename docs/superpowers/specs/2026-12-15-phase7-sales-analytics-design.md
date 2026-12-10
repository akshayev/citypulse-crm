# Phase 7: Sales analytics

## Why
The Analytics page showed lead counts by stage and, for admins, engineering
numbers (AI budget, pipeline runs, retry queue). It couldn't answer the
questions a sales team asks: how much did we win this month, what's our win
rate, where do leads stall, why do we lose, which cities and niches pay off,
and who is doing the work.

## Decisions (product owner)
- **Leaderboard:** admins always see it; an admin switch ("Show to reps",
  off by default) shares it with reps.
- **Results and effort:** wins, revenue and win rate, plus calls, WhatsApp,
  visits and check-ins, and how many of those led somewhere.
- **Engineering numbers move to the Scrapes page** (admins only).

## Rules
- India-time date ranges, both ends included; presets This week, This month
  (default), Last month, Last 90 days, This year, Custom; at most 400 days;
  kept in the URL (`?from=&to=&who=`).
- Deltas compare with the same number of days just before. No delta (shown as
  "—") when the earlier number is 0 or missing; win rate changes in points.
- Wins and losses: the lead's owner, the day it closed. Effort: whoever logged
  it, when. Win rate = won ÷ (won + lost) closed in range.
- "Led somewhere": interested / meeting booked / replied interested / met
  interested, or an outcome that moved the lead past Contacted. *(Builder's
  call: a first "no answer" call moves New → Contacted, so "any forward move"
  would have counted it.)*
- Funnel: leads that came in during the range (created; for one person,
  assigned) and the furthest stage in their history; any logged contact counts
  as Contacted; Lost isn't a stage.
- Reps see only their own numbers (enforced in the database). Admins see
  everyone or one person.

## Approach
One `SECURITY DEFINER` function, `sales_stats`, returns every number on the
page as JSON (one round trip, about 60 ms for a year on the local data), with
inner helpers that authenticated users can't call. `team_leaderboard` returns
names and numbers only (no emails). `team_settings` is a one-row table that
members can read; `set_leaderboard_visible` (admins) is the only writer.

Charts are small hand-built HTML/CSS bars rather than a chart library: about
six simple charts didn't justify the bundle. They follow the dataviz rules:
thin bars, 2px gaps, one validated teal for single series, validated
categorical colours for calls/WhatsApp/visits and stage colours (checked in
light and dark), a tooltip on every mark (keyboard too), and a "Show as
table" version of each chart.

*Alternatives rejected:* a chart library (Recharts: bundle size, and more
styling work to meet the same rules); one RPC per card (more round trips and
duplicated access checks); counting effort from `crm_leads.last_outcome` (only
the latest attempt survives there).

## Left for later
Exports of the analytics, targets per rep, and team visit reports by day.
