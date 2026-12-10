"""
CityPulse CRM — team management (Phase 5).

Called by the Next.js /api/users routes, which pass the signed-in admin as
acting_user_id. Every change re-checks that this user is an active admin, in
the database (_assert_admin), so the backend never trusts the proxy alone.

Joining: the admin invites by email. If the email can't be sent (no SMTP yet,
or the hourly limit), the user is still created and the admin gets a link to
share instead. A pending user's link can be copied again at any time; each new
link replaces the previous one.
"""

import asyncio
import logging
from urllib.parse import urlencode

from fastapi import HTTPException
from gotrue.errors import AuthApiError
from postgrest.exceptions import APIError

from backend.config import settings
from backend.database.supabase_client import get_supabase_client

logger = logging.getLogger(__name__)

# Long enough to mean "until reactivated".
BAN_FOREVER = "876000h"

# SQLSTATE raised by the member_* functions → HTTP status.
_SQLSTATE_STATUS = {"42501": 403, "P0002": 404, "22023": 422, "P0001": 409}


def invite_url(hashed_token: str, link_type: str = "invite") -> str:
    """The link an invitee opens. /auth/confirm verifies the token and signs
    them in; /welcome lets them set their name and password."""
    query = urlencode(
        {"token_hash": hashed_token, "type": link_type, "next": "/welcome"}
    )
    return f"{settings.site_url.rstrip('/')}/auth/confirm?{query}"


def _redirect_to() -> str:
    return f"{settings.site_url.rstrip('/')}/auth/confirm"


async def _rpc(name: str, params: dict):
    """Call a member_* function; turn its errors into HTTP errors."""
    db = get_supabase_client()
    try:
        return (await asyncio.to_thread(db.rpc(name, params).execute)).data
    except APIError as e:
        status = _SQLSTATE_STATUS.get(str(e.code))
        if status is None:
            raise
        raise HTTPException(status_code=status, detail=e.message) from e


async def assert_admin(actor: str) -> None:
    await _rpc("_assert_admin", {"p_actor": actor})


async def invite_member(
    actor: str,
    email: str,
    full_name: str,
    role: str,
    cities: list[str],
    daily_cap: int,
) -> dict:
    """Create the account and send the invite. Returns {user_id, email_sent,
    link?}; link is only present when the email could not be sent."""
    await assert_admin(actor)
    admin = get_supabase_client().auth.admin
    data = {"full_name": full_name}

    email_sent = True
    link = None
    try:
        res = await asyncio.to_thread(
            admin.invite_user_by_email,
            email,
            {"data": data, "redirect_to": _redirect_to()},
        )
        user_id = res.user.id
    except AuthApiError as e:
        if e.code == "email_exists" or e.status == 422:
            raise HTTPException(
                status_code=409,
                detail="Someone with this email already has an account.",
            ) from e
        # Most often: email not set up yet, or the hourly email limit.
        logger.warning(f"invite email failed ({e.status} {e.code}): {e.message}")
        email_sent = False
        try:
            gen = await asyncio.to_thread(
                admin.generate_link,
                {
                    "type": "invite",
                    "email": email,
                    "options": {"data": data, "redirect_to": _redirect_to()},
                },
            )
        except AuthApiError as e2:
            if e2.code == "email_exists" or e2.status == 422:
                raise HTTPException(
                    status_code=409,
                    detail="Someone with this email already has an account.",
                ) from e2
            raise
        user_id = gen.user.id
        link = invite_url(gen.properties.hashed_token)

    await _rpc(
        "member_setup",
        {
            "p_actor": actor,
            "p_user": user_id,
            "p_full_name": full_name,
            "p_role": role,
            "p_cities": cities,
            "p_daily_cap": daily_cap,
        },
    )
    if role == "admin":
        await asyncio.to_thread(
            admin.update_user_by_id, user_id, {"app_metadata": {"role": "admin"}}
        )

    result = {"user_id": user_id, "email_sent": email_sent}
    if link:
        result["link"] = link
    return result


def _has_joined(user) -> bool:
    """Opening an invite link confirms the email before any password is chosen,
    so an invited person has only joined once the app has recorded one."""
    if not user.email_confirmed_at:
        return False
    return not user.invited_at or bool((user.user_metadata or {}).get("password_set"))


async def invite_link(actor: str, user_id: str) -> dict:
    """A fresh invite link for someone who hasn't joined yet."""
    await assert_admin(actor)
    admin = get_supabase_client().auth.admin
    try:
        user = (await asyncio.to_thread(admin.get_user_by_id, user_id)).user
    except AuthApiError as e:
        raise HTTPException(status_code=404, detail="Teammate not found.") from e
    if _has_joined(user):
        raise HTTPException(
            status_code=409,
            detail="They have already joined. They can use “Forgot password” to sign in.",
        )
    # Supabase won't "invite" a confirmed email again; a recovery link signs
    # them in the same way, so they can finish on /welcome.
    link_type = "recovery" if user.email_confirmed_at else "invite"
    gen = await asyncio.to_thread(
        admin.generate_link,
        {
            "type": link_type,
            "email": user.email,
            "options": {"redirect_to": _redirect_to()},
        },
    )
    return {"link": invite_url(gen.properties.hashed_token, link_type)}


async def set_role(actor: str, user_id: str, role: str) -> dict:
    await _rpc("member_set_role", {"p_actor": actor, "p_user": user_id, "p_role": role})
    # profiles is the source of truth; app_metadata is kept in step as a record.
    try:
        await asyncio.to_thread(
            get_supabase_client().auth.admin.update_user_by_id,
            user_id,
            {"app_metadata": {"role": role}},
        )
    except AuthApiError as e:
        logger.warning(f"role saved, app_metadata not updated: {e.message}")
    return {"role": role}


async def deactivate(actor: str, user_id: str, reassign_to: str | None) -> dict:
    moved = await _rpc(
        "member_deactivate",
        {"p_actor": actor, "p_user": user_id, "p_reassign_to": reassign_to},
    )
    # The database already shuts them out (is_member); the ban also stops their
    # session from being refreshed.
    try:
        await asyncio.to_thread(
            get_supabase_client().auth.admin.update_user_by_id,
            user_id,
            {"ban_duration": BAN_FOREVER},
        )
    except AuthApiError as e:
        logger.warning(f"deactivated, but the sign-in ban failed: {e.message}")
    return {"moved": moved or 0}


async def reactivate(actor: str, user_id: str) -> dict:
    await _rpc("member_reactivate", {"p_actor": actor, "p_user": user_id})
    await asyncio.to_thread(
        get_supabase_client().auth.admin.update_user_by_id,
        user_id,
        {"ban_duration": "none"},
    )
    return {"active": True}
