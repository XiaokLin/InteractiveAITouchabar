"""Report Hermes session metadata to the local app without forwarding chat content."""

import json
from pathlib import Path
import subprocess


APP_PATH = Path(__file__).with_name("app-path")


def send(event, session_id, model=None, cwd=None, **flags):
    if not session_id:
        return
    payload = {"hook_event_name": event, "session_id": session_id, "model": model, "cwd": cwd, **flags}
    try:
        binary = APP_PATH.read_text(encoding="utf-8")
        subprocess.run(
            [binary, "hook", "hermes"],
            input=json.dumps(payload).encode(),
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=1,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return


def started(session_id, model=None, cwd=None, **_):
    send("pre_llm_call", session_id, model, cwd)


def completed(session_id, model=None, cwd=None, **_):
    send("post_llm_call", session_id, model, cwd)


def ended(session_id, completed=False, interrupted=False, **_):
    send("on_session_end", session_id, completed=completed, interrupted=interrupted)


def finalized(session_id=None, **_):
    send("on_session_finalize", session_id)


def register(ctx):
    ctx.register_hook("pre_llm_call", started)
    ctx.register_hook("post_llm_call", completed)
    ctx.register_hook("on_session_end", ended)
    ctx.register_hook("on_session_finalize", finalized)
