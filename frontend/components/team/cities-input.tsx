"use client";

import { useId, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { X } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { createClient } from "@/lib/supabase/client";

/** Cities that already have businesses, as suggestions. */
function useKnownCities() {
  return useQuery<string[]>({
    queryKey: ["known-cities"],
    staleTime: 10 * 60 * 1000,
    queryFn: async () => {
      const { data } = await createClient().from("cleaned_shops").select("city").limit(2000);
      const set = new Set<string>();
      for (const r of (data ?? []) as { city: string | null }[]) if (r.city?.trim()) set.add(r.city.trim());
      return [...set].sort((a, b) => a.localeCompare(b));
    },
  });
}

const titleCase = (s: string) => s.replace(/\b\w/g, (c) => c.toUpperCase());

/** Chips for the cities a rep covers. Stored lower-case by the database. */
export function CitiesInput({
  id,
  value,
  onChange,
}: {
  id: string;
  value: string[];
  onChange: (cities: string[]) => void;
}) {
  const listId = useId();
  const [text, setText] = useState("");
  const { data: known = [] } = useKnownCities();

  function add(raw: string) {
    const city = raw.trim().toLowerCase();
    if (!city || city.length > 80) return;
    if (!value.includes(city)) onChange([...value, city].slice(0, 50));
    setText("");
  }

  return (
    <div className="space-y-2">
      <div className="flex gap-2">
        <Input
          id={id}
          list={listId}
          value={text}
          onChange={(e) => setText(e.target.value)}
          onKeyDown={(e) => {
            if (e.key === "Enter" || e.key === ",") {
              e.preventDefault();
              add(text);
            }
          }}
          placeholder="Type a city, then Enter"
          autoComplete="off"
        />
        <Button type="button" variant="secondary" onClick={() => add(text)} disabled={!text.trim()}>
          Add
        </Button>
        <datalist id={listId}>
          {known
            .filter((c) => !value.includes(c.toLowerCase()))
            .map((c) => (
              <option key={c} value={c} />
            ))}
        </datalist>
      </div>
      {value.length > 0 ? (
        <ul className="flex flex-wrap gap-1.5" aria-label="Cities covered">
          {value.map((c) => (
            <li key={c} className="inline-flex items-center gap-1 rounded-full border bg-muted px-2.5 py-0.5 text-sm">
              {titleCase(c)}
              <button
                type="button"
                onClick={() => onChange(value.filter((x) => x !== c))}
                className="-mr-1 rounded-full p-0.5 text-muted-foreground hover:text-foreground focus-visible:outline-2 focus-visible:outline-ring"
                aria-label={`Remove ${titleCase(c)}`}
              >
                <X className="size-3" />
              </button>
            </li>
          ))}
        </ul>
      ) : (
        <p className="text-xs text-muted-foreground">No cities: they won&apos;t get new leads automatically.</p>
      )}
    </div>
  );
}

export { titleCase };
