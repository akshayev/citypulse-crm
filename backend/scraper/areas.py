"""
CityPulse CRM — city areas used to widen an exhausted search.

Google Maps returns at most ~120 results per query. When "{niche} in {city}"
is used up, the scraper moves on to "{niche} in {area}, {city}" for each
locality of the city. The locality list is asked from an LLM once per city
(Groq first: free; Gemini as fallback, within the daily FinOps cap) and saved
in city_areas, where an admin can also edit it.
"""

import asyncio
import json
import logging

import httpx
from fastapi import HTTPException
from google import genai
from google.genai import types

from backend.config import settings
from backend.database.supabase_client import get_supabase_client
from backend.database.finops import (
    check_and_increment_gemini_quota,
    refund_gemini_quota,
)
from backend.scraper.normalize import normalize_city

logger = logging.getLogger(__name__)

_MAX_AREAS = 15

AREAS_SYSTEM_PROMPT = (
    "You list the well-known residential and commercial localities "
    "(neighbourhoods) of a city, the way people type them into Google Maps. "
    'Reply with strict JSON only: {"areas": ["Locality 1", "Locality 2"]}. '
    f"Give 10 to {_MAX_AREAS} distinct localities, most commercially active first. "
    "Never include the city name itself, districts outside the city, or "
    "anything you are not sure exists."
)


def parse_areas(text: str, city: str) -> list[str]:
    """Parse the LLM reply into a clean, de-duplicated list of localities."""
    text = (text or "").strip()
    if text.startswith("```"):
        text = text.strip("`")
        text = text[text.find("{") :] if "{" in text else text
    data = json.loads(text)
    raw = data.get("areas", []) if isinstance(data, dict) else data
    if not isinstance(raw, list):
        return []

    city_key = normalize_city(city)
    seen: set[str] = set()
    areas: list[str] = []
    for a in raw:
        if not isinstance(a, str):
            continue
        name = " ".join(a.split())[:80]
        key = name.lower()
        if not name or key == city_key or key in seen:
            continue
        seen.add(key)
        areas.append(name)
        if len(areas) >= _MAX_AREAS:
            break
    return areas


def _groq_areas_sync(city: str) -> str:
    resp = httpx.post(
        "https://api.groq.com/openai/v1/chat/completions",
        headers={"Authorization": f"Bearer {settings.groq_api_key}"},
        json={
            "model": settings.groq_model,
            "messages": [
                {"role": "system", "content": AREAS_SYSTEM_PROMPT},
                {"role": "user", "content": f"City: {city}"},
            ],
            "temperature": 0.2,
            "response_format": {"type": "json_object"},
        },
        timeout=30.0,
    )
    resp.raise_for_status()
    return resp.json()["choices"][0]["message"]["content"]


def _gemini_areas_sync(city: str) -> str:
    client = genai.Client(api_key=settings.gemini_api_key)
    response = client.models.generate_content(
        model="gemini-2.5-flash",
        contents=f"City: {city}",
        config=types.GenerateContentConfig(
            system_instruction=AREAS_SYSTEM_PROMPT,
            temperature=0.2,
            response_mime_type="application/json",
        ),
    )
    return response.text


async def suggest_areas(city: str) -> list[str]:
    """Ask an LLM for the city's localities. Returns [] if no provider works."""
    if settings.groq_api_key:
        try:
            text = await asyncio.to_thread(_groq_areas_sync, city)
            areas = parse_areas(text, city)
            if areas:
                return areas
        except Exception as e:  # noqa: BLE001 — fall through to Gemini
            logger.warning(f"Groq area suggestion failed for '{city}': {e}")

    try:
        await check_and_increment_gemini_quota()
    except HTTPException:
        logger.warning("Gemini quota reached; no area suggestions for '%s'.", city)
        return []
    try:
        text = await asyncio.to_thread(_gemini_areas_sync, city)
        return parse_areas(text, city)
    except Exception as e:  # noqa: BLE001
        await refund_gemini_quota()
        logger.warning(f"Gemini area suggestion failed for '{city}': {e}")
        return []


async def get_city_areas(city: str) -> list[str]:
    """Saved areas for the city, asking the LLM (once) when none are saved."""
    db = get_supabase_client()
    city_norm = normalize_city(city)
    result = await asyncio.to_thread(
        db.table("city_areas")
        .select("area")
        .eq("city_norm", city_norm)
        .order("position")
        .execute
    )
    if result.data:
        return [r["area"] for r in result.data]

    areas = await suggest_areas(city)
    if not areas:
        return []

    rows = [
        {"city_norm": city_norm, "area": a, "position": i, "source": "ai"}
        for i, a in enumerate(areas)
    ]
    try:
        await asyncio.to_thread(
            db.table("city_areas")
            .upsert(rows, on_conflict="city_norm,area", ignore_duplicates=True)
            .execute
        )
    except Exception as e:  # noqa: BLE001 — still usable for this run
        logger.warning(f"Could not save areas for '{city}': {e}")
    logger.info(f"Saved {len(areas)} areas for '{city}': {', '.join(areas)}")
    return areas
