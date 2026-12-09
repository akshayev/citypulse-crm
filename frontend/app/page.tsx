import Link from "next/link";
import { redirect } from "next/navigation";
import { Flame, Radar, Users } from "lucide-react";
import { createClient } from "@/lib/supabase/server";
import { BrandMark } from "@/components/shell/brand";
import { Button } from "@/components/ui/button";
import { ThemeToggle } from "@/components/shell/theme-toggle";

export const dynamic = "force-dynamic";

const FEATURES = [
  {
    icon: Radar,
    title: "Find new businesses",
    text: "Pick a city and a type of business. CityPulse finds the ones you don’t know yet — never the same shop twice.",
  },
  {
    icon: Flame,
    title: "Know who to call first",
    text: "Every business gets a heat score from its reviews, website and phone, so your team starts with the best leads.",
  },
  {
    icon: Users,
    title: "Work together",
    text: "Move leads from New to Won, add notes, and see what your teammates are doing — on your phone or computer.",
  },
];

/** Welcome page. Signed-in people go straight to the app. */
export default async function Home() {
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (user) redirect("/dashboard");

  return (
    <div className="flex min-h-dvh flex-col">
      <header className="flex items-center justify-between px-4 py-4 sm:px-8">
        <div className="flex items-center gap-2.5">
          <BrandMark className="size-8" />
          <span className="text-base font-semibold tracking-tight">CityPulse</span>
        </div>
        <div className="flex items-center gap-2">
          <ThemeToggle />
          <Button asChild variant="outline" size="sm">
            <Link href="/login">Sign in</Link>
          </Button>
        </div>
      </header>

      <main className="mx-auto flex w-full max-w-5xl flex-1 flex-col justify-center px-4 py-12 sm:px-8">
        <div className="max-w-2xl animate-fade-in">
          <h1 className="text-balance text-4xl font-semibold tracking-tight sm:text-5xl">
            Find new local businesses, score them, and work every lead with your team.
          </h1>
          <p className="mt-4 text-lg text-muted-foreground">
            CityPulse is the sales CRM for teams that call and visit local shops. Less searching, more conversations.
          </p>
          <div className="mt-8 flex flex-wrap gap-3">
            <Button asChild size="lg">
              <Link href="/login">Sign in</Link>
            </Button>
            <Button asChild size="lg" variant="outline">
              <Link href="/signup">Create account</Link>
            </Button>
          </div>
        </div>

        <ul className="mt-16 grid gap-4 sm:grid-cols-3">
          {FEATURES.map(({ icon: Icon, title, text }) => (
            <li key={title} className="rounded-xl border bg-card p-5 shadow-sm">
              <span className="mb-3 inline-flex size-9 items-center justify-center rounded-lg bg-primary/10 text-primary">
                <Icon className="size-5" />
              </span>
              <h2 className="text-base font-semibold">{title}</h2>
              <p className="mt-1 text-sm text-muted-foreground">{text}</p>
            </li>
          ))}
        </ul>
      </main>
    </div>
  );
}
