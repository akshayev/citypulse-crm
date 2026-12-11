import asyncio

import pytest
from fastapi import HTTPException

from backend.config import Settings
from backend.api.deps import verify_api_key


def test_verify_api_key_accepts_correct_key():
    assert asyncio.run(verify_api_key("dev-secret-key-123")) == "dev-secret-key-123"


@pytest.mark.parametrize("key", [None, "", "wrong"])
def test_verify_api_key_rejects_bad_key(key):
    with pytest.raises(HTTPException) as exc:
        asyncio.run(verify_api_key(key))
    assert exc.value.status_code == 401


def test_production_rejects_default_key():
    with pytest.raises(ValueError):
        Settings(
            app_env="production",
            supabase_url="http://x",
            supabase_service_role_key="k",
            gemini_api_key="g",
            backend_api_key="dev-secret-key-123",
        )


def test_development_warns_on_default_key():
    with pytest.warns(UserWarning):
        Settings(
            app_env="development",
            supabase_url="http://x",
            supabase_service_role_key="k",
            gemini_api_key="g",
            backend_api_key="dev-secret-key-123",
        )
