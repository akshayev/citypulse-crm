import type { Metadata, Viewport } from "next";
import { QueryProvider } from "@/components/providers/query-provider";
import { ServiceWorkerRegister } from "@/components/providers/sw-register";
import { Geist, Geist_Mono } from "next/font/google";
import { ThemeProvider } from "next-themes";
import { Toaster } from "@/components/ui/sonner";
import { TooltipProvider } from "@/components/ui/tooltip";
import "./globals.css";

const geistSans = Geist({ variable: "--font-geist-sans", subsets: ["latin"] });
const geistMono = Geist_Mono({ variable: "--font-geist-mono", subsets: ["latin"] });

export const metadata: Metadata = {
  title: "CityPulse CRM — find, score and win local business leads",
  description:
    "CityPulse finds new local businesses, scores them with AI and helps your team work every lead.",
  appleWebApp: { capable: true, title: "CityPulse", statusBarStyle: "default", startupImage: splashScreens() },
};

/** iPhone launch screens (public/splash), light and dark, one per screen size. */
function splashScreens() {
  const sizes: [number, number, number][] = [
    [440, 956, 3], [430, 932, 3], [428, 926, 3], [402, 874, 3], [393, 852, 3],
    [390, 844, 3], [375, 812, 3], [414, 896, 2], [375, 667, 2],
  ];
  return sizes.flatMap(([w, h, r]) =>
    (["light", "dark"] as const).map((mode) => ({
      url: `/splash/${mode}-${w * r}x${h * r}.png`,
      media: `(device-width: ${w}px) and (device-height: ${h}px) and (-webkit-device-pixel-ratio: ${r}) and (orientation: portrait) and (prefers-color-scheme: ${mode})`,
    }))
  );
}

/** The phone's status bar matches the app's top bar in light and dark. */
export const viewport: Viewport = {
  viewportFit: "cover",
  themeColor: [
    { media: "(prefers-color-scheme: light)", color: "#ffffff" },
    { media: "(prefers-color-scheme: dark)", color: "#141417" },
  ],
};

export default function RootLayout({
  children,
}: Readonly<{
  children: React.ReactNode;
}>) {
  return (
    // suppressHydrationWarning: browser extensions (e.g. webcrx, Grammarly)
    // inject attributes onto <html>/<body> before React hydrates, which would
    // otherwise log a hydration mismatch. This only ignores attribute diffs on
    // these two elements — real mismatches deeper in the tree still surface.
    <html
      lang="en"
      className={`${geistSans.variable} ${geistMono.variable} h-full antialiased font-sans`}
      suppressHydrationWarning
    >
      <body
        className="min-h-full flex flex-col"
        suppressHydrationWarning
      >
        <ThemeProvider
          attribute="class"
          defaultTheme="system"
          enableSystem
          disableTransitionOnChange
        >
          <QueryProvider>
            <TooltipProvider delayDuration={200}>{children}</TooltipProvider>
          </QueryProvider>
          <Toaster
            position="bottom-right"
            mobileOffset={{ bottom: "calc(4.5rem + env(safe-area-inset-bottom))" }}
          />
          <ServiceWorkerRegister />
        </ThemeProvider>
      </body>
    </html>
  );
}
