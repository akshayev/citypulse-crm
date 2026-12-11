"""Request and response models."""

import uuid
from enum import Enum
from typing import Literal

from pydantic import BaseModel, Field, field_validator

# Max input length for free-text fields (niche is already enum-bounded).
MAX_CITY_LENGTH = 120


class NicheEnum(str, Enum):
    """Predefined niches to prevent malformed queries (spec: 07-Forms-and-Validation.md)"""

    restaurants = "restaurants"
    salons = "salons"
    gyms = "gyms"
    dental_clinics = "dental clinics"
    real_estate = "real estate agents"
    plumbers = "plumbers"
    electricians = "electricians"
    auto_repair = "auto repair"
    pet_stores = "pet stores"
    photography = "photography studios"
    tutoring = "tutoring centers"
    yoga_studios = "yoga studios"
    bakeries = "bakeries"
    laundry = "laundry services"
    car_wash = "car wash"


class ScrapeRequest(BaseModel):
    city: str = Field(
        ...,
        min_length=1,
        max_length=MAX_CITY_LENGTH,
        description="Target city for scraping",
    )
    niche: NicheEnum = Field(..., description="Business niche to search")
    target: Literal[10, 20, 40, 60] = Field(
        20, description="How many NEW businesses this run should bring"
    )
    # Set by the Next.js proxy from the signed-in admin it verified (B16).
    requested_by: uuid.UUID | None = None


class DuplicateReviewRequest(BaseModel):
    reviewed_by: uuid.UUID | None = None


class ScrapeResponse(BaseModel):
    status: str
    message: str
    run_id: str | None = None
    scrape_id: str | None = None
    results_count: int = 0


class PushTestRequest(BaseModel):
    user_id: uuid.UUID


class ActingUser(BaseModel):
    acting_user_id: uuid.UUID


class InviteRequest(ActingUser):
    email: str = Field(
        ..., min_length=3, max_length=254, pattern=r"^[^@\s]+@[^@\s]+\.[^@\s]+$"
    )
    full_name: str = Field(..., min_length=1, max_length=120)
    role: Literal["admin", "sales_rep"] = "sales_rep"
    cities: list[str] = Field(default_factory=list, max_length=50)
    daily_cap: int = Field(20, ge=0, le=200)

    @field_validator("email", "full_name", mode="before")
    @classmethod
    def _strip(cls, v):
        return v.strip() if isinstance(v, str) else v


class RoleRequest(ActingUser):
    role: Literal["admin", "sales_rep"]


class DeactivateRequest(ActingUser):
    reassign_to: uuid.UUID | None = None
