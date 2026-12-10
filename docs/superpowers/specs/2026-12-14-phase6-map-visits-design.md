# Phase 6: Map, field visits and the installed app

## Why
Reps sell in person as well as by phone and WhatsApp, but CityPulse had no map,
no way to plan a day of visits and no record of who visited where. Separately,
the Home Screen icon opened inside Chrome with a browser bar, because the app
wasn't installable (its service worker only registered when reminders were on).

## Decisions (made by the product owner)
- Home Screen install only: no Play Store or App Store apps.
- Visit planning: **pick stops on the map, get a route**, ordered shortest-first
  and opened in Google Maps.
- **GPS check-in**: records the distance from the shop, then opens the visit
  outcome form.
- Fix the phone issues reported: browser bar, status bar/notch, signing in
  again, no offline screen, blank screen on open.

## Approach
**Installed app.** Service worker registered on every visit, with a fetch
handler: pages network-first (never cached, so deploys are never hidden) with
an offline screen; hashed build files and icons cache-first. Full manifest (id,
scope, shortcuts, screenshots), `viewport-fit=cover` with safe-area padding,
status bar colour matching the top bar, iPhone launch screens, an Install button
with iPhone instructions, an offline banner and a shell skeleton while loading.
iPhone Home Screen apps keep their own login; that can't be shared with Safari,
so the login form supports password managers and the session lasts 400 days.

**Map.** Leaflet + OpenStreetMap (free, no key). Canvas circle markers handle
thousands of pins. `map_leads()` reuses `_filtered_leads`, so the map shows
exactly what the Leads filters show, under the same RLS.

**Visits.** `visit_stops` per person and day; RPCs add, remove and reorder;
`visit_plan()` runs as the caller so a lead a teammate claims drops out.
Ordering runs in the browser (nearest neighbour + 2-opt). Check-in is a
`SECURITY DEFINER` RPC that computes the distance server-side, so the
"verified" flag can't be set by the client. It's a separate `checkin` activity,
not a `visit`, so visit counts in Phase 7 aren't doubled by the outcome that
follows.

*Alternatives rejected:* Google Maps JS (needs a billed API key); a routing API
for true driving order (cost and a key; Google Maps reorders nothing, but for a
day's 5–25 nearby shops straight-line order is close); continuous location
tracking (privacy, battery; not asked for); store apps (fees, review, no gain
over an installed app for this team).

## Left for later
Team visit reports and a leaderboard (Phase 7). Planning for teammates (admins
plan only their own day today).
