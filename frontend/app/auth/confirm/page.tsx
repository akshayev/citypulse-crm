import { redirect } from "next/navigation";
import { AuthCard } from "@/components/shell/brand";
import { confirmLink } from "./actions";
import { JoinButton } from "./join-button";

/**
 * Invite and copied links land here. Opening the page must not use the one-time
 * token: WhatsApp and email apps open links on their own to build previews. It
 * is used only when the button is pressed. Works on any device, unlike the PKCE
 * flow.
 */
export default async function ConfirmPage({
  searchParams,
}: {
  searchParams: Promise<{ [key: string]: string | string[] | undefined }>;
}) {
  const { token_hash, type, next } = await searchParams;
  if (typeof token_hash !== "string" || typeof type !== "string") redirect("/login?error=link");

  return (
    <AuthCard title="Your CityPulse link" subtitle="Continue to choose your password">
      <form action={confirmLink} className="space-y-5">
        <input type="hidden" name="token_hash" value={token_hash} />
        <input type="hidden" name="type" value={type} />
        <input type="hidden" name="next" value={typeof next === "string" ? next : ""} />
        <JoinButton />
        <p className="text-center text-xs text-muted-foreground">
          This signs this device in. Only continue if the link was sent to you.
        </p>
      </form>
    </AuthCard>
  );
}
