"""Team management routes (Phase 5): invite, invite link, role, deactivate."""

from types import SimpleNamespace

import pytest
from fastapi.testclient import TestClient
from gotrue.errors import AuthApiError
from postgrest.exceptions import APIError

from backend import main, users

KEY = {"X-API-Key": "dev-secret-key-123"}
ADMIN = "11111111-1111-1111-1111-111111111111"
REP = "22222222-2222-2222-2222-222222222222"
NEW = "33333333-3333-3333-3333-333333333333"


class FakeAdmin:
    def __init__(self, invite_error=None, confirmed=False, password_set=False):
        self.password_set = password_set
        self.calls = []
        self.invite_error = invite_error
        self.confirmed = confirmed

    def invite_user_by_email(self, email, options):
        self.calls.append(("invite", email, options))
        if self.invite_error:
            raise self.invite_error
        return SimpleNamespace(user=SimpleNamespace(id=NEW))

    def generate_link(self, params):
        self.calls.append(("generate_link", params))
        return SimpleNamespace(
            user=SimpleNamespace(id=NEW),
            properties=SimpleNamespace(hashed_token="hashed123"),
        )

    def get_user_by_id(self, uid):
        self.calls.append(("get_user", uid))
        return SimpleNamespace(
            user=SimpleNamespace(
                id=uid,
                email="asha@example.com",
                invited_at="2026-12-09T00:00:00Z",
                user_metadata=({"password_set": True} if self.password_set else {}),
                email_confirmed_at="2026-12-10T00:00:00Z" if self.confirmed else None,
            )
        )

    def update_user_by_id(self, uid, attrs):
        self.calls.append(("update_user", uid, attrs))
        return SimpleNamespace(user=SimpleNamespace(id=uid))


class FakeRPC:
    def __init__(self, db, name, params):
        self.db, self.name, self.params = db, name, params

    def execute(self):
        self.db.rpcs.append((self.name, self.params))
        err = self.db.errors.get(self.name)
        if err:
            raise err
        return SimpleNamespace(data=self.db.results.get(self.name))


class FakeDB:
    def __init__(self, admin, errors=None, results=None):
        self.auth = SimpleNamespace(admin=admin)
        self.rpcs = []
        self.errors = errors or {}
        self.results = results or {}

    def rpc(self, name, params):
        return FakeRPC(self, name, params)


def _pg_error(code, message):
    return APIError({"code": code, "message": message, "details": None, "hint": None})


@pytest.fixture
def setup(monkeypatch):
    def make(**kw):
        admin = FakeAdmin(
            invite_error=kw.pop("invite_error", None),
            confirmed=kw.pop("confirmed", False),
            password_set=kw.pop("password_set", False),
        )
        db = FakeDB(admin, **kw)
        monkeypatch.setattr(users, "get_supabase_client", lambda: db)
        monkeypatch.setattr(users.settings, "site_url", "https://app.test/")
        return db, admin, TestClient(main.app)

    return make


def _invite_body(**over):
    body = {
        "acting_user_id": ADMIN,
        "email": " Asha@Example.com ",
        "full_name": " Asha ",
        "role": "sales_rep",
        "cities": ["Kochi", " ", "Thrissur"],
        "daily_cap": 15,
    }
    body.update(over)
    return body


def test_routes_need_the_api_key(setup):
    _, _, client = setup()
    r = client.post("/api/users/invite", json=_invite_body())
    assert r.status_code == 401


def test_invite_sends_email_and_sets_up_member(setup):
    db, admin, client = setup()
    r = client.post("/api/users/invite", json=_invite_body(), headers=KEY)
    assert r.status_code == 200, r.text
    assert r.json() == {"user_id": NEW, "email_sent": True}
    kind, email, options = admin.calls[0]
    assert (kind, email) == ("invite", "asha@example.com")
    assert options["data"] == {"full_name": "Asha"}
    assert options["redirect_to"] == "https://app.test/auth/confirm"
    assert db.rpcs[0] == ("_assert_admin", {"p_actor": ADMIN})
    name, params = db.rpcs[1]
    assert name == "member_setup"
    assert params["p_cities"] == ["Kochi", "Thrissur"]
    assert params["p_daily_cap"] == 15 and params["p_user"] == NEW
    # a rep keeps the default role in app_metadata
    assert not [c for c in admin.calls if c[0] == "update_user"]


def test_invite_falls_back_to_a_link_when_email_fails(setup):
    db, admin, client = setup(
        invite_error=AuthApiError(
            "Error sending invite email", 500, "unexpected_failure"
        )
    )
    r = client.post("/api/users/invite", json=_invite_body(role="admin"), headers=KEY)
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["email_sent"] is False
    assert body["link"] == (
        "https://app.test/auth/confirm?token_hash=hashed123&type=invite&next=%2Fwelcome"
    )
    gen = [c for c in admin.calls if c[0] == "generate_link"][0][1]
    assert gen["type"] == "invite" and gen["email"] == "asha@example.com"
    # an admin invite also records the role in app_metadata
    assert ("update_user", NEW, {"app_metadata": {"role": "admin"}}) in admin.calls


def test_invite_existing_email_is_a_conflict(setup):
    _, _, client = setup(
        invite_error=AuthApiError("already registered", 422, "email_exists")
    )
    r = client.post("/api/users/invite", json=_invite_body(), headers=KEY)
    assert r.status_code == 409
    assert "already has an account" in r.json()["detail"]


def test_non_admin_actor_is_refused_before_anything_happens(setup):
    db, admin, client = setup(
        errors={"_assert_admin": _pg_error("42501", "Admin access required.")}
    )
    r = client.post("/api/users/invite", json=_invite_body(), headers=KEY)
    assert r.status_code == 403
    assert r.json()["detail"] == "Admin access required."
    assert admin.calls == []


def test_invite_validates_input(setup):
    _, _, client = setup()
    for bad in (
        {"email": "not-an-email"},
        {"full_name": ""},
        {"role": "owner"},
        {"daily_cap": 500},
    ):
        r = client.post("/api/users/invite", json=_invite_body(**bad), headers=KEY)
        assert r.status_code == 422, bad


def test_copy_link_for_pending_member(setup):
    _, admin, client = setup()
    r = client.post(
        f"/api/users/{NEW}/link", json={"acting_user_id": ADMIN}, headers=KEY
    )
    assert r.status_code == 200
    assert "token_hash=hashed123" in r.json()["link"]


def test_copy_link_refused_once_a_password_is_set(setup):
    _, admin, client = setup(confirmed=True, password_set=True)
    r = client.post(
        f"/api/users/{NEW}/link", json={"acting_user_id": ADMIN}, headers=KEY
    )
    assert r.status_code == 409
    assert not [c for c in admin.calls if c[0] == "generate_link"]


def test_copy_link_when_opened_but_no_password_yet(setup):
    # The first link signed them in, but they never chose a password. Supabase
    # won't "invite" a confirmed email again, so it has to be a recovery link.
    _, admin, client = setup(confirmed=True)
    r = client.post(
        f"/api/users/{NEW}/link", json={"acting_user_id": ADMIN}, headers=KEY
    )
    assert r.status_code == 200, r.text
    assert "type=recovery" in r.json()["link"]
    assert [c for c in admin.calls if c[0] == "generate_link"][0][1]["type"] == (
        "recovery"
    )


def test_role_change_updates_app_metadata(setup):
    db, admin, client = setup()
    r = client.post(
        f"/api/users/{REP}/role",
        json={"acting_user_id": ADMIN, "role": "admin"},
        headers=KEY,
    )
    assert r.status_code == 200
    assert db.rpcs[0] == (
        "member_set_role",
        {"p_actor": ADMIN, "p_user": REP, "p_role": "admin"},
    )
    assert ("update_user", REP, {"app_metadata": {"role": "admin"}}) in admin.calls


def test_last_admin_and_self_guards_surface_as_403(setup):
    _, admin, client = setup(
        errors={
            "member_set_role": _pg_error("42501", "You can't change your own role.")
        }
    )
    r = client.post(
        f"/api/users/{ADMIN}/role",
        json={"acting_user_id": ADMIN, "role": "sales_rep"},
        headers=KEY,
    )
    assert r.status_code == 403
    assert r.json()["detail"] == "You can't change your own role."
    assert admin.calls == []


def test_deactivate_moves_leads_then_bans(setup):
    db, admin, client = setup(results={"member_deactivate": 7})
    r = client.post(
        f"/api/users/{REP}/deactivate",
        json={"acting_user_id": ADMIN, "reassign_to": NEW},
        headers=KEY,
    )
    assert r.status_code == 200
    assert r.json() == {"moved": 7}
    assert db.rpcs[0] == (
        "member_deactivate",
        {"p_actor": ADMIN, "p_user": REP, "p_reassign_to": NEW},
    )
    assert ("update_user", REP, {"ban_duration": users.BAN_FOREVER}) in admin.calls


def test_deactivate_to_pool_and_bad_target(setup):
    db, _, client = setup(
        errors={
            "member_deactivate": _pg_error(
                "22023", "Choose an active teammate to take the leads."
            )
        }
    )
    r = client.post(
        f"/api/users/{REP}/deactivate",
        json={"acting_user_id": ADMIN, "reassign_to": REP},
        headers=KEY,
    )
    assert r.status_code == 422
    r = client.post(
        f"/api/users/{REP}/deactivate", json={"acting_user_id": ADMIN}, headers=KEY
    )
    assert db.rpcs[-1][1]["p_reassign_to"] is None


def test_reactivate_lifts_the_ban(setup):
    _, admin, client = setup()
    r = client.post(
        f"/api/users/{REP}/reactivate", json={"acting_user_id": ADMIN}, headers=KEY
    )
    assert r.status_code == 200
    assert ("update_user", REP, {"ban_duration": "none"}) in admin.calls
