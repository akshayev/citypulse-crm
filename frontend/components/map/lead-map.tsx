"use client";

import "leaflet/dist/leaflet.css";
import { useEffect, useMemo, useRef } from "react";
import L from "leaflet";
import { Circle, CircleMarker, MapContainer, Marker, TileLayer, useMap } from "react-leaflet";
import type { MapLead, PlanStop } from "@/lib/visits/data";
import type { LatLng } from "@/lib/visits/geo";
import { pinColor, type ColorBy } from "./colors";

const KOCHI: [number, number] = [9.9312, 76.2673];

export interface LeadMapProps {
  pins: MapLead[];
  stops: PlanStop[];
  colorBy: ColorBy;
  selectedId: string | null;
  onSelect: (id: string | null) => void;
  me: (LatLng & { accuracy: number }) | null;
  /** Changes when the filters change, so the map zooms to the new pins once. */
  fitKey: string;
  /** Bumped to fly to `me`. */
  locateTick: number;
}

function stopIcon(n: number, visited: boolean, selected: boolean) {
  return L.divIcon({
    className: "",
    html: `<span class="plan-pin${visited ? " plan-pin-done" : ""}${selected ? " plan-pin-selected" : ""}">${visited ? "✓" : n}</span>`,
    iconSize: [28, 28],
    iconAnchor: [14, 14],
  });
}

function FitToPins({ pins, stops, fitKey }: { pins: MapLead[]; stops: PlanStop[]; fitKey: string }) {
  const map = useMap();
  const fitted = useRef<string | null>(null);
  useEffect(() => {
    if (fitted.current === fitKey) return;
    const pts: [number, number][] = [
      ...pins.map((p) => [p.lat, p.lng] as [number, number]),
      ...stops.filter((s) => s.point).map((s) => [s.point!.lat, s.point!.lng] as [number, number]),
    ];
    if (!pts.length) return;
    fitted.current = fitKey;
    map.fitBounds(L.latLngBounds(pts).pad(0.1), { maxZoom: 15, animate: false });
  }, [map, pins, stops, fitKey]);
  return null;
}

function FlyToMe({ me, tick }: { me: LeadMapProps["me"]; tick: number }) {
  const map = useMap();
  useEffect(() => {
    if (me && tick > 0) map.flyTo([me.lat, me.lng], Math.max(map.getZoom(), 14), { duration: 0.6 });
    // Only when asked (tick), not on every location update.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [tick]);
  return null;
}

/** Tapping the map background closes the pin card. */
function BackgroundTap({ onTap }: { onTap: () => void }) {
  const map = useMap();
  useEffect(() => {
    map.on("click", onTap);
    return () => {
      map.off("click", onTap);
    };
  }, [map, onTap]);
  return null;
}

export default function LeadMap({ pins, stops, colorBy, selectedId, onSelect, me, fitKey, locateTick }: LeadMapProps) {
  const planned = useMemo(() => new Set(stops.map((s) => s.lead.id)), [stops]);
  const clear = useMemo(() => () => onSelect(null), [onSelect]);

  return (
    <MapContainer
      center={KOCHI}
      zoom={12}
      preferCanvas
      zoomControl={false}
      className="lead-map size-full"
      attributionControl
    >
      <TileLayer
        attribution='&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> contributors'
        url="https://tile.openstreetmap.org/{z}/{x}/{y}.png"
        maxZoom={19}
      />
      <FitToPins pins={pins} stops={stops} fitKey={fitKey} />
      <FlyToMe me={me} tick={locateTick} />
      <BackgroundTap onTap={clear} />

      {pins
        .filter((p) => !planned.has(p.id))
        .map((p) => {
          const selected = p.id === selectedId;
          return (
            <CircleMarker
              key={p.id}
              center={[p.lat, p.lng]}
              radius={selected ? 11 : 8}
              pathOptions={{
                color: selected ? "#0f172a" : "#ffffff",
                weight: selected ? 3 : 1.5,
                fillColor: pinColor(p, colorBy),
                fillOpacity: 0.9,
              }}
              eventHandlers={{
                click: (e) => {
                  L.DomEvent.stopPropagation(e);
                  onSelect(p.id);
                },
              }}
            />
          );
        })}

      {stops
        .filter((s) => s.point)
        .map((s, i) => (
          <Marker
            key={s.lead.id}
            position={[s.point!.lat, s.point!.lng]}
            icon={stopIcon(i + 1, !!s.visited_at, s.lead.id === selectedId)}
            title={`Stop ${i + 1}: ${s.lead.cleaned_shops?.shop_name ?? "Lead"}`}
            eventHandlers={{
              click: (e) => {
                L.DomEvent.stopPropagation(e);
                onSelect(s.lead.id);
              },
            }}
          />
        ))}

      {me && (
        <>
          <Circle
            center={[me.lat, me.lng]}
            radius={Math.min(me.accuracy, 2000)}
            pathOptions={{ color: "#2563eb", weight: 1, fillOpacity: 0.08 }}
            interactive={false}
          />
          <CircleMarker
            center={[me.lat, me.lng]}
            radius={7}
            pathOptions={{ color: "#ffffff", weight: 2.5, fillColor: "#2563eb", fillOpacity: 1 }}
            interactive={false}
          />
        </>
      )}
    </MapContainer>
  );
}
