"""Loopback only: the Mac app must never mistake an occupied port for its own server."""
import asyncio
import errno
import socket

import pytest
from websockets.asyncio.client import connect

from freefall import server
from freefall.config import Config


def test_only_managed_vision_falls_back_and_uses_the_actual_control_port(monkeypatch, tmp_path):
    async def run():
        cfg = Config(provider="vision:zh", decider="local")
        calls = []
        # Use a short path to stay within Darwin's Unix socket length limit.
        monkeypatch.chdir(tmp_path)
        monkeypatch.setattr(server, "socket_path", lambda port: calls.append(port) or f"control-{port}.sock")
        with socket.socket() as occupied:
            occupied.bind(("127.0.0.1", 0))
            occupied.listen()
            occupied.setblocking(False)
            requested = occupied.getsockname()[1]
            with pytest.raises(OSError) as busy:
                await server.serve("127.0.0.1", requested, cfg)
            assert busy.value.errno == errno.EADDRINUSE
            assert not calls
            ready = asyncio.get_running_loop().create_future()
            task = asyncio.create_task(server.serve(
                "127.0.0.1", requested, cfg, app_local=True, on_ready=ready.set_result
            ))
            try:
                actual = await asyncio.wait_for(ready, 4)
                assert actual != requested and calls == [actual]
                async with connect(f"ws://127.0.0.1:{actual}/v1/session", proxy=None) as ws:
                    await ws.send('{"type":"session.create","data":{"mode":"dry-run"}}')
                    assert '"vision:zh"' in await asyncio.wait_for(ws.recv(), 3)
                with pytest.raises(BlockingIOError):
                    occupied.accept()
            finally:
                task.cancel()
                await asyncio.gather(task, return_exceptions=True)
            assert occupied.getsockname()[1] == requested

    asyncio.run(run())


def test_managed_vision_rejects_remote_or_cloud(monkeypatch):
    def unexpected(*args, **kwargs):
        pytest.fail("must reject before binding")

    monkeypatch.setattr(server, "listen", unexpected)
    local = Config(provider="vision:zh", decider="local")
    for host, cfg in [("0.0.0.0", local), ("127.0.0.1", Config()), ("127.0.0.1", Config(provider="vision:zh"))]:
        with pytest.raises(ValueError, match="loopback Vision"):
            asyncio.run(server.serve(host, 0, cfg, app_local=True))
