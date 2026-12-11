"""Team administration. The Next.js /api/users routes pass the signed-in admin as
acting_user_id; backend.users re-checks they are an active admin."""

import uuid

from fastapi import APIRouter, Depends, Request

from backend import users
from backend.api.deps import limiter, score_rate_limit, verify_api_key
from backend.api.schemas import (
    ActingUser,
    DeactivateRequest,
    InviteRequest,
    RoleRequest,
)

router = APIRouter()


@router.post("/api/users/invite", dependencies=[Depends(verify_api_key)])
@limiter.limit(score_rate_limit)
async def users_invite(request: Request, body: InviteRequest):
    return await users.invite_member(
        str(body.acting_user_id),
        body.email.lower(),
        body.full_name,
        body.role,
        [c for c in (c.strip() for c in body.cities) if c][:50],
        body.daily_cap,
    )


@router.post("/api/users/{user_id}/link", dependencies=[Depends(verify_api_key)])
@limiter.limit(score_rate_limit)
async def users_link(request: Request, user_id: uuid.UUID, body: ActingUser):
    return await users.invite_link(str(body.acting_user_id), str(user_id))


@router.post("/api/users/{user_id}/role", dependencies=[Depends(verify_api_key)])
@limiter.limit(score_rate_limit)
async def users_role(request: Request, user_id: uuid.UUID, body: RoleRequest):
    return await users.set_role(str(body.acting_user_id), str(user_id), body.role)


@router.post("/api/users/{user_id}/deactivate", dependencies=[Depends(verify_api_key)])
@limiter.limit(score_rate_limit)
async def users_deactivate(
    request: Request, user_id: uuid.UUID, body: DeactivateRequest
):
    return await users.deactivate(
        str(body.acting_user_id),
        str(user_id),
        str(body.reassign_to) if body.reassign_to else None,
    )


@router.post("/api/users/{user_id}/reactivate", dependencies=[Depends(verify_api_key)])
@limiter.limit(score_rate_limit)
async def users_reactivate(request: Request, user_id: uuid.UUID, body: ActingUser):
    return await users.reactivate(str(body.acting_user_id), str(user_id))
