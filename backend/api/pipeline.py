"""Scraping, duplicate review and manual scoring."""

import asyncio
import uuid
from typing import Literal

from fastapi import APIRouter, BackgroundTasks, Depends, HTTPException, Request

from backend.ai_pipeline.cleaner import clean_raw_scrape
from backend.ai_pipeline.scorer import score_batch_from_scrape, score_single_lead
from backend.api.deps import (
    limiter,
    score_rate_limit,
    scrape_rate_limit,
    verify_api_key,
)
from backend.api.schemas import DuplicateReviewRequest, ScrapeRequest, ScrapeResponse
from backend.database.finops import check_and_increment_scraper_quota
from backend.database.runs import _now, create_run
from backend.database.supabase_client import get_supabase_client
from backend.pipeline.runner import run_full_pipeline

router = APIRouter()


@router.post(
    "/api/scrape", response_model=ScrapeResponse, dependencies=[Depends(verify_api_key)]
)
@limiter.limit(scrape_rate_limit)
async def trigger_scrape(
    request: Request, body: ScrapeRequest, background_tasks: BackgroundTasks
):
    """
    Trigger a full scraping pipeline: Bronze → Silver → Gold.
    Runs in the background via FastAPI without freezing the UI.

    (slowapi requires the `request: Request` parameter to key the rate limit.)
    """
    # Atomically check and increment scraper quota
    await check_and_increment_scraper_quota()

    # Create a run row so the UI can show live job status, then launch the
    # pipeline in the background.
    created_by = str(body.requested_by) if body.requested_by else None
    run_id = await create_run(
        body.city, body.niche.value, body.target, created_by=created_by
    )
    background_tasks.add_task(
        run_full_pipeline,
        city=body.city,
        niche=body.niche.value,
        run_id=run_id,
        target=body.target,
        created_by=created_by,
    )

    return ScrapeResponse(
        status="accepted",
        run_id=run_id,
        message=f"Scraping pipeline started for '{body.niche.value}' in '{body.city}'. "
        f"Track progress in the Active Jobs panel; results appear on the board live.",
    )


@router.post(
    "/api/duplicates/{candidate_id}/{action}", dependencies=[Depends(verify_api_key)]
)
@limiter.limit(score_rate_limit)
async def review_duplicate(
    request: Request,
    candidate_id: uuid.UUID,
    action: Literal["keep", "discard"],
    body: DuplicateReviewRequest | None = None,
):
    """Admin review of a possible duplicate held back by the scraper.

    keep: it is a different business → run it through Silver + Gold as a lead.
    discard: it is the same business → never offer it again.
    (The Next.js route checks the caller is an admin before proxying here.)
    """
    db = get_supabase_client()
    found = await asyncio.to_thread(
        db.table("duplicate_candidates")
        .select("*")
        .eq("id", str(candidate_id))
        .limit(1)
        .execute
    )
    if not found.data:
        raise HTTPException(status_code=404, detail="Duplicate candidate not found")
    cand = found.data[0]
    if cand["status"] != "pending":
        raise HTTPException(
            status_code=409, detail=f"Already reviewed ({cand['status']})"
        )

    review = {
        "status": "kept" if action == "keep" else "discarded",
        "reviewed_at": _now(),
    }
    if body and body.reviewed_by:
        review["reviewed_by"] = str(body.reviewed_by)

    if action == "discard":
        await asyncio.to_thread(
            db.table("duplicate_candidates")
            .update(review)
            .eq("id", str(candidate_id))
            .execute
        )
        return {"status": "discarded", "place_id": cand["place_id"]}

    # keep: Bronze row with just this business, then the normal Silver + Gold.
    raw = await asyncio.to_thread(
        db.table("raw_scrapes")
        .insert(
            {
                "raw_data": {
                    "local_results": [cand["item"]],
                    "source": "duplicate_review",
                },
                "city": cand.get("city"),
                "niche": cand.get("niche"),
                "source": "duplicate_review",
                **(
                    {"created_by": review["reviewed_by"]}
                    if "reviewed_by" in review
                    else {}
                ),
            }
        )
        .execute
    )
    scrape_id = raw.data[0]["id"]
    clean = await clean_raw_scrape(scrape_id=scrape_id, push_to_dlq_on_error=False)
    if clean.get("status") != "success" or not clean.get("cleaned"):
        reason = "blocked by DNC" if clean.get("blocked") else clean.get("error")
        raise HTTPException(
            status_code=422, detail=f"Could not add this business: {reason}"
        )
    await asyncio.to_thread(
        db.table("duplicate_candidates")
        .update(review)
        .eq("id", str(candidate_id))
        .execute
    )
    score = await score_batch_from_scrape(scrape_id=scrape_id)
    return {
        "status": "kept",
        "place_id": cand["place_id"],
        "scored": score.get("scored", 0),
    }


@router.post("/api/score/{place_id}", dependencies=[Depends(verify_api_key)])
@limiter.limit(score_rate_limit)
async def score_lead(request: Request, place_id: str):
    """Score a single lead manually."""
    # check_and_increment_gemini_quota is called internally by score_single_lead
    result = await score_single_lead(place_id)
    return result
