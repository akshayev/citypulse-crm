"""
CityPulse CRM — shared normalisation helpers.

Used by both the scraper (to classify candidates before the Silver layer) and
the cleaner (to write cleaned_shops), so both sides compare the same values.
"""

import re


def normalize_phone(phone: str | None) -> str | None:
    """Strip special characters and reduce Indian/US numbers to 10 digits."""
    if not phone:
        return None
    digits = re.sub(r"\D", "", phone)
    if len(digits) == 11 and digits.startswith("1"):
        digits = digits[1:]
    elif len(digits) == 12 and digits.startswith("91"):
        digits = digits[2:]
    elif len(digits) == 11 and digits.startswith("0"):
        digits = digits[1:]  # Indian trunk prefix (0 98765 43210)
    if len(digits) == 10:
        return digits
    return phone  # can't normalise: keep the original


def extract_domain(website: str | None) -> str | None:
    """Extract the bare lowercase domain from a URL."""
    if not website:
        return None
    domain = re.sub(r"^https?://", "", website.strip(), flags=re.IGNORECASE)
    domain = re.sub(r"^www\.", "", domain, flags=re.IGNORECASE)
    domain = domain.split("/")[0].split("?")[0]
    return domain.lower().strip() or None


def normalize_city(city: str) -> str:
    """Key used for cursors and area lists ('  Bengaluru ' → 'bengaluru')."""
    return re.sub(r"\s+", " ", city).strip().lower()


def item_place_id(item: dict) -> str | None:
    """The stable id the pipeline keys on (same precedence as the cleaner)."""
    pid = item.get("place_id") or item.get("data_id") or item.get("data_cid")
    return str(pid) if pid else None


def item_types(item: dict) -> list[str] | None:
    types = item.get("types")
    if isinstance(types, list) and types:
        return [str(t) for t in types]
    if item.get("type"):
        return [str(item["type"])]
    return None
