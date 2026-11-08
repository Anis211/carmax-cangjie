"""Shared, bounded stdin contract for the Node -> Python Rossko bridges (W1.1).

Secrets and privacy data (VIN, SSD, Rossko auth sessions) must never appear in
a process command line: argv is world-readable through process listings, crash
reports, and endpoint/EDR telemetry. Every Phase 10 bridge therefore reads a
single JSON document from stdin instead.

Contract
--------
One JSON object, UTF-8, at most ``MAX_STDIN_BYTES``, terminated by EOF::

    {"v": 1, "ssd": "...", "catalog_id": "...", "auth_session": "..."}

``v`` must equal ``PAYLOAD_VERSION``. Unknown keys are ignored; every key named
in ``required`` must be present as a string. Any violation is a structured,
non-retryable failure -- there is no fallback to positional argv and no
hardcoded default, so a missing input can never silently reuse live vendor
state.
"""

import json
import sys

PAYLOAD_VERSION = 1
# Mirrors MAX_STDIN_BYTES in src/lib/vendors/pythonBridge.js.
MAX_STDIN_BYTES = 1024 * 1024
# Guards against an unbounded single value (an SSD is ~1 KB in practice).
MAX_VALUE_BYTES = 64 * 1024


class BridgeInputError(Exception):
    """Structured, non-retryable stdin contract violation."""

    def __init__(self, error: str):
        super().__init__(error)
        self.error = error


def read_stdin_payload(required=(), optional=()):
    """Read, bound, and validate the stdin JSON document.

    Returns a dict containing exactly the requested ``required``/``optional``
    keys (optional keys default to ""). Raises :class:`BridgeInputError` with a
    stable error class on any violation. Never echoes a received value into the
    error text.
    """
    raw = sys.stdin.buffer.read(MAX_STDIN_BYTES + 1)
    if len(raw) > MAX_STDIN_BYTES:
        raise BridgeInputError("stdin_too_large")
    if not raw.strip():
        raise BridgeInputError("missing_stdin_payload")

    try:
        payload = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        raise BridgeInputError("malformed_stdin_payload")

    if not isinstance(payload, dict):
        raise BridgeInputError("malformed_stdin_payload")
    if payload.get("v") != PAYLOAD_VERSION:
        raise BridgeInputError("unsupported_stdin_version")

    result = {}
    for key in required:
        value = payload.get(key)
        if not isinstance(value, str) or not value.strip():
            raise BridgeInputError("missing_stdin_field")
        if len(value.encode("utf-8")) > MAX_VALUE_BYTES:
            raise BridgeInputError("stdin_field_too_large")
        result[key] = value
    for key in optional:
        value = payload.get(key)
        if value is None:
            result[key] = ""
            continue
        if not isinstance(value, str):
            raise BridgeInputError("malformed_stdin_payload")
        if len(value.encode("utf-8")) > MAX_VALUE_BYTES:
            raise BridgeInputError("stdin_field_too_large")
        result[key] = value

    # Best-effort scrub of the decoded copies we no longer need. CPython cannot
    # zero an immutable str, but dropping the references keeps the raw document
    # from lingering in a traceback frame.
    del raw, payload
    return result


def reject_legacy_argv(argv):
    """Refuse the removed positional-secret call form.

    Any extra positional argument is treated as a legacy secret-bearing call
    and rejected outright rather than silently ignored, so a stale caller fails
    loudly instead of running with empty credentials.
    """
    if len(argv) > 1:
        raise BridgeInputError("legacy_argv_rejected")


def emit_error(error: str) -> None:
    sys.stdout.write(
        json.dumps({"ok": False, "error": error, "retryable": False}) + "\n"
    )
    sys.stdout.flush()
