import { Zap } from "lucide-react";
import { cn } from "@/lib/utils";

/** The CityPulse mark (teal tile + bolt). */
export function BrandMark({ className }: { className?: string }) {
  return (
    <span
      className={cn(
        "inline-flex size-10 items-center justify-center rounded-xl bg-primary text-primary-foreground",
        className
      )}
      aria-hidden
    >
      <Zap className="size-1/2" strokeWidth={2.25} />
    </span>
  );
}

/** Centred card used by sign-in, sign-up and password pages. */
export function AuthCard({
  title,
  subtitle,
  children,
  footer,
}: {
  title: string;
  subtitle?: string;
  children: React.ReactNode;
  footer?: React.ReactNode;
}) {
  return (
    <main className="flex flex-1 items-center justify-center bg-muted/30 p-4 sm:p-8">
      <div className="w-full max-w-md animate-fade-in rounded-xl border bg-card p-6 text-card-foreground shadow-sm sm:p-10">
        <div className="mb-8 text-center">
          <BrandMark className="mb-3 size-12" />
          <h1 className="text-2xl font-semibold tracking-tight">{title}</h1>
          {subtitle && <p className="mt-1 text-sm text-muted-foreground">{subtitle}</p>}
        </div>
        {children}
        {footer && <div className="mt-6 text-center text-sm text-muted-foreground">{footer}</div>}
      </div>
    </main>
  );
}
