"use client";

import { useCallback, useState } from "react";
import { useVirtualizer } from "@tanstack/react-virtual";

/** Below this many rows everything is rendered; windowing only pays off for long lists. */
export const WINDOW_FROM = 100;

/**
 * Renders only the rows near the screen for a long list inside the app's
 * scrolling <main>. Callers draw `rows`, with `before` / `after` pixels of empty
 * space around them, and give each row `ref={measure}` and `data-index`.
 */
export function useWindowedRows(count: number, estimate: number, gap = 0) {
  const [scroller, setScroller] = useState<HTMLElement | null>(null);
  const [margin, setMargin] = useState(0);

  // Callback ref on the element that holds the rows.
  const anchor = useCallback((node: HTMLElement | null) => {
    const main = node?.closest("main") ?? null;
    if (!node || !main) return;
    setScroller(main);
    setMargin(Math.round(node.getBoundingClientRect().top - main.getBoundingClientRect().top + main.scrollTop));
  }, []);

  const active = count > WINDOW_FROM;
  // The React Compiler isn't enabled here, so the unmemoisable return value is fine.
  // eslint-disable-next-line react-hooks/incompatible-library
  const virtualizer = useVirtualizer({
    count,
    enabled: active,
    getScrollElement: () => scroller,
    estimateSize: () => estimate,
    gap,
    overscan: 12,
    scrollMargin: margin,
  });

  const items = active ? virtualizer.getVirtualItems() : [];
  const windowed = active && items.length > 0;
  return {
    anchor,
    rows: windowed ? items.map((i) => i.index) : Array.from({ length: count }, (_, i) => i),
    before: windowed ? items[0].start - margin : 0,
    after: windowed ? virtualizer.getTotalSize() - (items[items.length - 1].end - margin) : 0,
    measure: active ? virtualizer.measureElement : undefined,
  };
}
