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


def completed(session_id, cwd=None, **_):
    # The request observer may have reported a different serving model after routing.
    send("post_llm_call", session_id, cwd=cwd)


def context_capacity(model, base_url):
    if not model or not base_url:
        return None
    try:
        from agent.model_metadata import get_cached_context_length
        return get_cached_context_length(model, base_url)
    except (ImportError, OSError, TypeError, ValueError):
        return None


def requesting(session_id, model=None, base_url=None, approx_input_tokens=None, cwd=None, **_):
    estimate = approx_input_tokens if type(approx_input_tokens) is int else None
    send("pre_api_request", session_id, model, cwd, context_window=context_capacity(model, base_url),
         estimated_input_tokens=estimate)


def responded(session_id, model=None, response_model=None, base_url=None, usage=None,
              context_length=None, cwd=None, **_):
    serving_model = response_model or model
    counts = {key: value for key, value in (usage or {}).items()
              if key in {"prompt_tokens", "total_tokens"} and type(value) is int}
    same_model = (serving_model or "").rsplit("/", 1)[-1] == (model or "").rsplit("/", 1)[-1]
    capacity = context_length if same_model and type(context_length) is int else None
    if capacity is None:
        capacity = context_capacity(serving_model, base_url)
    send("post_api_request", session_id, serving_model, cwd, usage=counts, context_window=capacity)


def ended(session_id, completed=False, interrupted=False, **_):
    send("on_session_end", session_id, completed=completed, interrupted=interrupted)


def finalized(session_id=None, **_):
    send("on_session_finalize", session_id)


def register(ctx):
    ctx.register_hook("pre_llm_call", started)
    ctx.register_hook("post_llm_call", completed)
    ctx.register_hook("pre_api_request", requesting)
    ctx.register_hook("post_api_request", responded)
    ctx.register_hook("on_session_end", ended)
    ctx.register_hook("on_session_finalize", finalized)
