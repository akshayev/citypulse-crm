# CityPulse CRM — web app

Next.js 16 (App Router), React 19, Tailwind 4 + shadcn/ui, TanStack Query, Zustand, Supabase.

```bash
cp .env.example .env.local     # fill in; see the root README for each variable
npm install
npm run dev                    # http://localhost:3000
```

| Script | Does |
|---|---|
| `npm run build` / `npm start` | Production build and server |
| `npm run lint` | ESLint, including the `jsx-a11y` recommended rules |
| `npm run typecheck` | `tsc --noEmit` |
| `npm test` | Vitest unit tests (`tests/`) |
| `npm run e2e` | Playwright + axe browser tests (`e2e/`); local Supabase only, see the root README |

This Next.js version differs from older ones: read the matching guide in `node_modules/next/dist/docs/` before using an API (see `AGENTS.md`).
