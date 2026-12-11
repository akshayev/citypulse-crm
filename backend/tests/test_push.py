"""Follow-up reminders over web push: message text, sending, cleanup."""

import asyncio
from types import SimpleNamespace

import pytest

from backend.notifications import push


class FakeQuery:
    def __init__(self, db, table, op=None, values=None):
        self.db, self.table, self.op, self.values, self.filters = (
            db,
            table,
            op,
            values,
            {},
        )

    def select(self, *_):
        self.op = "select"
        return self

    def update(self, values):
        self.op, self.values = "update", values
        return self

    def delete(self):
        self.op = "delete"
        return self

    def eq(self, col, val):
        self.filters[col] = val
        return self

    def execute(self):
        self.db.calls.append((self.table, self.op, self.values, dict(self.filters)))
        if self.op == "select":
            return SimpleNamespace(
                data=self.db.subs.get(self.filters.get("user_id"), [])
            )
        if self.op == "rpc":
            return SimpleNamespace(data=self.db.rpcs.get(self.table, []))
        return SimpleNamespace(data=[])


class FakeDB:
    def __init__(self, subs=None, rpcs=None):
        self.subs, self.rpcs, self.calls = subs or {}, rpcs or {}, []

    def table(self, name):
        return FakeQuery(self, name)

    def rpc(self, name, _params):
        return FakeQuery(self, name, op="rpc")


def _sub(i, failures=0):
    return {
        "id": f"s{i}",
        "endpoint": f"https://push.example/{i}",
        "p256dh": "k",
        "auth": "a",
        "failures": failures,
    }


@pytest.fixture
def keys(monkeypatch):
    monkeypatch.setattr(push.settings, "vapid_public_key", "pub")
    monkeypatch.setattr(push.settings, "vapid_private_key", "priv")


def test_due_message_single_lead_names_it_and_links_to_it():
    msg = push.due_message(
        [{"lead_id": "L1", "shop_name": "Glow Studio", "last_outcome": "call:busy"}]
    )
    assert msg["title"] == "Follow up: Glow Studio"
    assert msg["body"] == "Last time: Busy, call back"
    assert msg["url"] == "/dashboard/leads/L1"


def test_due_message_many_leads_links_to_today():
    rows = [
        {"lead_id": f"L{i}", "shop_name": f"Shop {i}", "last_outcome": None}
        for i in range(5)
    ]
    msg = push.due_message(rows)
    assert msg["title"] == "5 follow-ups due now"
    assert msg["body"] == "Shop 0, Shop 1, Shop 2 and more"
    assert msg["url"] == "/dashboard"


def test_digest_message():
    assert (
        push.digest_message(2, 3)["body"] == "5 follow-ups (2 overdue). Tap to start."
    )
    assert push.digest_message(0, 1)["body"] == "1 follow-up. Tap to start."
    assert push.digest_message(0, 1)["url"] == "/dashboard?start=1"


def test_send_to_user_success_resets_failures(monkeypatch, keys):
    db = FakeDB(subs={"u1": [_sub(1, failures=2)]})
    sent_to = []
    monkeypatch.setattr(push, "get_supabase_client", lambda: db)
    monkeypatch.setattr(
        push, "_send_one", lambda sub, payload: sent_to.append(sub["endpoint"])
    )
    assert asyncio.run(push.send_to_user("u1", {"title": "x"})) == 1
    assert sent_to == ["https://push.example/1"]
    update = [c for c in db.calls if c[1] == "update"][0]
    assert update[2]["failures"] == 0 and "last_success_at" in update[2]


def _raise(status):
    def boom(sub, payload):
        raise push.WebPushException(
            "failed", response=SimpleNamespace(status_code=status)
        )

    return boom


def test_expired_subscription_is_deleted(monkeypatch, keys):
    db = FakeDB(subs={"u1": [_sub(1)]})
    monkeypatch.setattr(push, "get_supabase_client", lambda: db)
    monkeypatch.setattr(push, "_send_one", _raise(410))
    assert asyncio.run(push.send_to_user("u1", {})) == 0
    assert ("push_subscriptions", "delete", None, {"id": "s1"}) in db.calls


def test_other_failure_is_counted_then_dropped(monkeypatch, keys):
    db = FakeDB(
        subs={"u1": [_sub(1, failures=0), _sub(2, failures=push.MAX_FAILURES - 1)]}
    )
    monkeypatch.setattr(push, "get_supabase_client", lambda: db)
    monkeypatch.setattr(push, "_send_one", _raise(500))
    asyncio.run(push.send_to_user("u1", {}))
    assert ("push_subscriptions", "update", {"failures": 1}, {"id": "s1"}) in db.calls
    assert ("push_subscriptions", "delete", None, {"id": "s2"}) in db.calls


def test_tick_groups_due_reminders_per_user_and_sends_digests(monkeypatch, keys):
    db = FakeDB(
        rpcs={
            "claim_due_reminders": [
                {
                    "user_id": "u1",
                    "lead_id": "L1",
                    "shop_name": "A",
                    "last_outcome": None,
                },
                {
                    "user_id": "u1",
                    "lead_id": "L2",
                    "shop_name": "B",
                    "last_outcome": None,
                },
                {
                    "user_id": "u2",
                    "lead_id": "L3",
                    "shop_name": "C",
                    "last_outcome": "call:no_answer",
                },
            ],
            "claim_daily_digests": [{"user_id": "u3", "overdue": 1, "today": 2}],
        }
    )
    sent = []

    async def fake_send(user_id, payload):
        sent.append((user_id, payload["title"]))
        return 1

    monkeypatch.setattr(push, "get_supabase_client", lambda: db)
    monkeypatch.setattr(push, "send_to_user", fake_send)
    result = asyncio.run(push.reminder_tick())
    assert result == {"due_users": 2, "digests": 1, "assigned_users": 0}
    assert sent == [
        ("u1", "2 follow-ups due now"),
        ("u2", "Follow up: C"),
        ("u3", "Today in CityPulse"),
    ]


def test_worker_does_nothing_without_keys(monkeypatch):
    monkeypatch.setattr(push.settings, "vapid_private_key", None)
    called = []
    monkeypatch.setattr(push, "reminder_tick", lambda: called.append(1))
    asyncio.run(push.reminder_worker())  # returns at once
    assert called == []


def test_push_test_endpoint(monkeypatch, keys):
    from fastapi.testclient import TestClient
    from backend import main
    from backend.api import ops

    async def fake_send(user_id, payload):
        return 1 if user_id == "11111111-1111-1111-1111-111111111111" else 0

    monkeypatch.setattr(ops, "send_to_user", fake_send)
    client = TestClient(main.app)
    h = {"X-API-Key": "dev-secret-key-123"}
    ok = client.post(
        "/api/push/test",
        json={"user_id": "11111111-1111-1111-1111-111111111111"},
        headers=h,
    )
    assert ok.status_code == 200 and ok.json() == {"sent": 1}
    none = client.post(
        "/api/push/test",
        json={"user_id": "22222222-2222-2222-2222-222222222222"},
        headers=h,
    )
    assert none.status_code == 404
    assert (
        client.post("/api/push/test", json={"user_id": "x"}, headers=h).status_code
        == 422
    )
    assert client.post(
        "/api/push/test", json={"user_id": "11111111-1111-1111-1111-111111111111"}
    ).status_code in (401, 403)


def test_assignment_message():
    one = push.assignment_message(1, "L9", "Glow Studio")
    assert one["title"] == "New lead for you"
    assert one["body"] == "Glow Studio"
    assert one["url"] == "/dashboard/leads/L9"
    many = push.assignment_message(4, "L9", "Glow Studio")
    assert many["title"] == "4 new leads for you"
    assert many["body"] == "Including Glow Studio."
    assert many["url"] == "/dashboard/leads?owner=me"


def test_tick_sends_assignment_notices(monkeypatch, keys):
    db = FakeDB(
        rpcs={
            "claim_new_assignments": [
                {"user_id": "u5", "lead_count": 3, "lead_id": "L1", "shop_name": "A"}
            ]
        }
    )
    sent = []

    async def fake_send(user_id, payload):
        sent.append((user_id, payload["title"]))
        return 1

    monkeypatch.setattr(push, "get_supabase_client", lambda: db)
    monkeypatch.setattr(push, "send_to_user", fake_send)
    assert asyncio.run(push.reminder_tick())["assigned_users"] == 1
    assert sent == [("u5", "3 new leads for you")]
