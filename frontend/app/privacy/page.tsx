import type { Metadata } from "next";
import Link from "next/link";

export const metadata: Metadata = {
  title: "Privacy notice · CityPulse",
  description: "What CityPulse stores about businesses and team members, why, and for how long.",
};

/** Public: what the CRM keeps, why, for how long, and how to be removed. */
export default function PrivacyPage() {
  return (
    <main className="mx-auto max-w-2xl px-5 py-12 text-sm leading-relaxed">
      <p className="mb-6">
        <Link href="/login" className="text-primary underline-offset-2 hover:underline">
          ← Back to sign in
        </Link>
      </p>
      <h1 className="text-2xl font-semibold">Privacy notice</h1>
      <p className="mt-2 text-muted-foreground">
        CityPulse is a sales tool a team uses to find local businesses and keep track of conversations with them. This
        page explains what it stores and for how long.
      </p>

      <section className="mt-8 space-y-2">
        <h2 className="text-base font-semibold">What is stored</h2>
        <ul className="list-disc space-y-1 pl-5">
          <li>
            <span className="font-medium">Businesses:</span> details a business has published on its public Google Maps
            listing, such as its name, category, phone number, website, address, rating and photos.
          </li>
          <li>
            <span className="font-medium">Conversations:</span> notes the sales team writes after calling, messaging or
            visiting a business, and follow-up dates.
          </li>
          <li>
            <span className="font-medium">Team members:</span> name, email address, role and sign-in records for the
            people who use CityPulse.
          </li>
        </ul>
      </section>

      <section className="mt-6 space-y-2">
        <h2 className="text-base font-semibold">Why</h2>
        <p>
          To offer businesses services that may help them, to avoid contacting the same business twice, and to respect a
          business&apos;s wish not to be contacted again.
        </p>
      </section>

      <section className="mt-6 space-y-2">
        <h2 className="text-base font-semibold">How long it is kept</h2>
        <ul className="list-disc space-y-1 pl-5">
          <li>Raw search results: 90 days.</li>
          <li>Records of searches and automatic retries: 180 days.</li>
          <li>
            A business that wasn&apos;t interested: its phone, website, address and notes are removed a year after the
            conversation ended.
          </li>
          <li>Backups: 7 days.</li>
          <li>The do-not-contact list is kept for as long as CityPulse is used, so the wish is respected.</li>
        </ul>
      </section>

      <section className="mt-6 space-y-2">
        <h2 className="text-base font-semibold">Not being contacted, or being removed</h2>
        <p>
          If a business asks not to be contacted, its phone number, website and listing go on a do-not-contact list. It
          is not searched for or contacted again.
        </p>
        <p>
          To have your business&apos;s details removed entirely, tell the team that contacted you. An administrator can
          erase the business&apos;s record; what is kept is the name, phone, website and listing ID needed to keep it on the do-not-contact
          list, and a record that it was erased.
        </p>
      </section>

      <section className="mt-6 space-y-2">
        <h2 className="text-base font-semibold">Who can see it</h2>
        <p>
          Only signed-in members of the team. Sales reps see the leads they work on; administrators see everything. Exports,
          removals and changes to the do-not-contact list are recorded in an audit log that can&apos;t be edited.
        </p>
      </section>
    </main>
  );
}
