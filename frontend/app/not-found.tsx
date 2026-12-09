import Link from "next/link";
import { Button } from "@/components/ui/button";

/**
 * 404 boundary — friendly fallback for unknown routes.
 */
export default function NotFound() {
  return (
    <main className="flex min-h-dvh items-center justify-center bg-muted/30 p-6">
      <div className="rounded-xl border bg-card text-card-foreground shadow-sm p-10 max-w-md w-full text-center animate-fade-in">
        <h1 className="text-2xl font-semibold tracking-tight mb-2">
          Page not found
        </h1>
        <p className="text-sm text-muted-foreground mb-6">
          The page you&apos;re looking for doesn&apos;t exist or has moved.
        </p>
        <Button asChild>
          <Link href="/dashboard">Go to dashboard</Link>
        </Button>
      </div>
    </main>
  );
}
