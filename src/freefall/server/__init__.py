"""WebSocket sessions and an owner-only local control channel."""

import asyncio
import errno
import json
import os
import struct
from contextlib import AsyncExitStack
from pathlib import Path

from websockets.asyncio.server import serve as listen
from websockets.exceptions import ConnectionClosed

from .dispatch import DryRunOnly
from .session import Session


def socket_path(port):
    directory = Path.home() / ".freefall"
    directory.mkdir(mode=0o700, exist_ok=True)
    info = directory.stat()
    if info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise PermissionError("~/.freefall must be private (0700)")
    return directory / f"control-{port}.sock"


class Hub:
    def __init__(self, cfg):
        self.cfg = cfg
        self.sessions = set()

    async def websocket(self, ws):
        if ws.request.path != "/v1/session":
            await ws.close(1008, "expected /v1/session")
            return
        s = Session(self.cfg, ws)
        try:
            raw = await asyncio.wait_for(ws.recv(), 10)
            if not isinstance(raw, str):
                raise ValueError
            first = json.loads(raw)
            if not isinstance(first["data"], dict):
                raise ValueError
            if first["type"] != "session.create":
                raise ValueError
            await s.create(first["data"])
            self.sessions.add(s)
            async for msg in ws:
                try:
                    await s.receive(msg)
                except DryRunOnly as exc:
                    await s.emit("error", code="dry_run_only", message=str(exc))
                except (
                    ValueError,
                    TypeError,
                    KeyError,
                    AttributeError,
                    RecursionError,
                    OverflowError,
                    SyntaxError,
                    struct.error,
                    OSError,
                ):
                    await s.emit(
                        "error",
                        code="bad_event",
                        message="Invalid event or busy session",
                    )
        except (ValueError, TypeError, KeyError, IndexError, RecursionError, TimeoutError):
            await ws.close(1008, "invalid session.create or missing consent")
        except ConnectionClosed:
            pass
        finally:
            self.sessions.discard(s)
            await s.close()

    async def control(self, reader, writer):
        try:
            req = json.loads(await asyncio.wait_for(reader.readline(), 5))
            if not self.sessions:
                result = {"offline": True}
            elif len(self.sessions) > 1:
                raise ValueError("connect only one app for MCP control")
            else:
                result = {"value": await next(iter(self.sessions)).call(**req)}
        except ValueError as exc:
            result = {"error": str(exc)}
        except Exception:
            result = {"error": "control request failed"}
        try:
            writer.write(json.dumps(result).encode() + b"\n")
            await writer.drain()
        finally:
            writer.close()


async def serve(host, port, cfg, *, app_local=False, on_ready=None):
    """Only the app-owned Vision child can move to an OS-assigned port."""
    if app_local and (host != "127.0.0.1" or cfg.provider != "vision:zh" or cfg.decider != "local"):
        raise ValueError("app-local requires loopback Vision with the local decider")
    hub = Hub(cfg)
    async with AsyncExitStack() as stack:
        async def bind(number):
            return await stack.enter_async_context(
                listen(hub.websocket, host, number, max_size=8 << 20, origins=[None])
            )

        try:
            listener = await bind(port)
        except OSError as exc:
            if not app_local or exc.errno != errno.EADDRINUSE:
                raise
            # Never probe, talk to or take ownership of the existing listener.
            listener = await bind(0)
        actual = listener.sockets[0].getsockname()[1]
        async with await asyncio.start_unix_server(hub.control, socket_path(actual)):
            if on_ready is not None:
                on_ready(actual)
            await asyncio.Future()
