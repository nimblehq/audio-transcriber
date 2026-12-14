from __future__ import annotations

import asyncio
import json
import threading

from backend.services import provisioning, service_config


class TestHealth:
    async def test_health_reports_ready(self, client, monkeypatch):
        import config

        monkeypatch.setattr(config, "current_hf_token", lambda: "")
        res = await client.get("/api/health")
        assert res.status_code == 200
        body = res.json()
        assert body["status"] == "ready"
        assert body["provisioning_completed"] is False
        assert body["diarization_available"] is False


class TestProvisioningEndpoints:
    async def test_get_provisioning_status(self, client):
        res = await client.get("/api/provisioning")
        assert res.status_code == 200
        body = res.json()
        assert body["provisioning_completed"] is False
        assert body["whisper_model"] == "large-v3"
        assert body["download_state"] == "idle"

    async def test_post_token_persists_and_enables_diarization(self, client):
        res = await client.post("/api/provisioning/token", json={"hf_token": "hf_secret"})
        assert res.status_code == 200
        assert res.json()["diarization_available"] is True
        assert service_config.load().hf_token == "hf_secret"

    async def test_post_empty_token_disables_diarization(self, client):
        res = await client.post("/api/provisioning/token", json={"hf_token": ""})
        assert res.status_code == 200
        assert res.json()["diarization_available"] is False

    async def test_post_models_starts_download(self, client, monkeypatch):
        monkeypatch.setattr(provisioning, "_snapshot_downloader", lambda: lambda repo: None)

        res = await client.post("/api/provisioning/models")
        assert res.status_code == 200

        if provisioning._thread is not None:
            provisioning._thread.join(timeout=5)

        health = await client.get("/api/health")
        assert health.json()["provisioning_completed"] is True


class TestAccessCheckEndpoint:
    async def test_returns_the_access_check(self, client, fake_hf):
        """C-1: token line plus one line per gated model; nothing downloaded."""
        await client.post("/api/provisioning/token", json={"hf_token": " hf_secretvalue123 "})

        res = await client.post("/api/provisioning/access-check")

        assert res.status_code == 200
        body = res.json()
        assert body["outcome"] == "all_granted"
        assert body["token"] == {"status": "granted", "account": "jdoe", "role": "read", "can_read_gated_repos": None}
        assert [m["repo_id"] for m in body["models"]] == [m.repo_id for m in provisioning.gated_models()]
        assert all(m["status"] == "granted" for m in body["models"])
        assert "hf_secretvalue123" not in res.text
        assert fake_hf.calls[0] == ("whoami", "hf_secretvalue123")

    async def test_provisioning_status_reports_the_last_check(self, client, fake_hf):
        await client.post("/api/provisioning/token", json={"hf_token": "hf_secretvalue123"})
        await client.post("/api/provisioning/access-check")

        body = (await client.get("/api/provisioning")).json()

        assert body["access_check"]["outcome"] == "all_granted"
        assert body["access_check_running"] is False
        assert body["hf_setup"]["token_create_url"] == provisioning.HF_TOKEN_CREATE_URL
        assert "hf_secretvalue123" not in json.dumps(body)

    async def test_concurrent_checks_give_one_200_and_one_409(self, client, fake_hf):
        """EC-11: the second request is refused at once while the first runs."""
        await client.post("/api/provisioning/token", json={"hf_token": "hf_secretvalue123"})
        release = threading.Event()
        original = fake_hf.whoami

        def _slow_whoami(token):
            release.wait(timeout=5)
            return original(token)

        fake_hf.whoami = _slow_whoami
        first = asyncio.create_task(client.post("/api/provisioning/access-check"))
        for _ in range(200):
            if provisioning._check_lock.locked():
                break
            await asyncio.sleep(0.01)

        second = await client.post("/api/provisioning/access-check")
        release.set()
        first_res = await first

        assert second.status_code == 409
        assert second.json()["detail"] == "check_in_progress"
        assert first_res.status_code == 200
