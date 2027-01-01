#!/usr/bin/env python3
"""Tests for the Ryzen OpenTelemetry collector configuration.

Checks the filelog/process_compose operators that keep process-compose log lines
intact, the standard OTel resource attributes, and (when the otelcol-host
binary is available) validates the config and exercises the filelog pipeline
end to end.
"""

from __future__ import annotations

import gzip
import http.server
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
CONFIG_PATH = ROOT / "config" / "otelcol.yaml"
DEFAULT_OTELCOL_BIN = Path(
    os.environ.get(
        "OTELCOL_BIN",
        "/home/rvs/dev/setup-motog8power/.build/openobserve/otelcol-host",
    )
)


def load_config() -> dict:
    with CONFIG_PATH.open(encoding="utf-8") as fh:
        return yaml.safe_load(fh)


def test_filelog_operators(cfg: dict) -> None:
    receiver = cfg["receivers"]["filelog/process_compose"]
    assert receiver["force_flush_period"] == 0, (
        "force_flush_period must be 0 so long log lines are not split"
    )
    assert receiver["on_truncate"] == "read_new", (
        "on_truncate must be read_new so in-place log truncation is followed"
    )
    assert receiver["include"] == [
        "C:/Users/rvsil/.config/process-compose/process-compose.log"
    ]

    operators = receiver["operators"]
    parsers = [op for op in operators if op.get("type") == "json_parser"]
    assert len(parsers) == 1, "expected exactly one json_parser operator"
    parser = parsers[0]
    assert parser["parse_from"] == "body"
    assert parser["on_error"] == "send", (
        "json_parser on_error must be send so non-JSON lines are kept as text"
    )
    assert all(op.get("on_error") != "drop" for op in operators)

    filters = [op for op in operators if op.get("type") == "filter"]
    assert len(filters) == 1, "expected the otelcol-host self-log filter"
    assert filters[0]["expr"] == 'attributes.process == "otelcol-host"', (
        "collector's own log lines must be filtered to avoid a feedback loop"
    )

    moves = [op for op in operators if op.get("type") == "move"]
    assert any(
        op.get("from") == "attributes.message"
        and op.get("to") == "body"
        and op.get("if") == "attributes.message != nil"
        for op in moves
    ), "expected attributes.message -> body move"


def test_resource_attributes(cfg: dict) -> None:
    attrs = {
        item["key"]: item["value"]
        for item in cfg["processors"]["resource/host"]["attributes"]
    }
    assert attrs.get("host.name") == "ryzen"
    assert attrs.get("host.id") == "ryzen"
    assert attrs.get("os.type") == "windows"
    assert attrs.get("deployment.environment.name") == "homelab", (
        "use the standard OTel attribute deployment.environment.name"
    )
    assert "deployment.environment" not in attrs, (
        "legacy deployment.environment must not be emitted alongside the standard name"
    )


def test_pipelines_and_exporters(cfg: dict) -> None:
    logs = cfg["service"]["pipelines"]["logs/homelab"]
    assert "filelog/process_compose" in logs["receivers"]
    assert "otlp" in logs["receivers"]
    assert logs["exporters"] == ["otlphttp/openobserve_logs"]

    for name, exporter in cfg["exporters"].items():
        endpoint = exporter["endpoint"]
        assert not endpoint.endswith("/"), (
            f"{name} endpoint must not have a trailing slash: {endpoint}"
        )
    assert cfg["exporters"]["otlphttp/openobserve_logs"]["headers"][
        "stream-name"
    ] == "homelab_logs"


def run_validate(binary: Path) -> None:
    if not binary.exists():
        print(f"SKIP: otelcol binary not found at {binary} (set OTELCOL_BIN)")
        return
    env = dict(os.environ, OPENOBSERVE_AUTH_B64="dGVzdDp0ZXN0")
    proc = subprocess.run(
        [str(binary), "validate", f"--config={CONFIG_PATH}"],
        env=env,
        capture_output=True,
        text=True,
        timeout=30,
    )
    assert proc.returncode == 0, (
        f"otelcol validate failed ({proc.returncode}):\n"
        f"{proc.stdout}\n{proc.stderr}"
    )
    print("ok: otelcol-host validate --config=config/otelcol.yaml")


def run_filelog_integration(cfg: dict, binary: Path) -> None:
    if not binary.exists():
        print(f"SKIP: otelcol binary not found at {binary} (set OTELCOL_BIN)")
        return

    with tempfile.TemporaryDirectory(prefix="otelcol-ryzen-test-") as tmp:
        tmpdir = Path(tmp)
        log_file = tmpdir / "process-compose.log"
        sample_lines = [
            json.dumps(
                {
                    "level": "info",
                    "process": "mymessages",
                    "replica": 0,
                    "message": json.dumps(
                        {
                            "level": "info",
                            "logger": "mymessages::test",
                            "message": "hello from mymessages",
                        }
                    ),
                }
            ),
            "partial non-json line after truncation",
            json.dumps(
                {
                    "level": "error",
                    "process": "otelcol-host",
                    "replica": 0,
                    "message": "collector self log must be dropped",
                }
            ),
        ]
        log_file.write_text("\n".join(sample_lines) + "\n", encoding="utf-8")

        received: list[dict] = []
        done = threading.Event()

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self) -> None:  # noqa: N802
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length)
                if self.headers.get("Content-Encoding") == "gzip":
                    raw = gzip.decompress(raw)
                try:
                    received.append(json.loads(raw.decode("utf-8")))
                finally:
                    if len(received) >= 1:
                        done.set()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(b"{}")

            def log_message(self, *_args) -> None:
                return

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        server_port = server.server_address[1]
        server_thread = threading.Thread(target=server.serve_forever, daemon=True)
        server_thread.start()

        test_cfg = {
            "receivers": {
                "filelog/process_compose": dict(
                    cfg["receivers"]["filelog/process_compose"],
                    include=[str(log_file)],
                    start_at="beginning",
                    poll_interval="100ms",
                )
            },
            "processors": {
                "memory_limiter": cfg["processors"]["memory_limiter"],
                "resource/host": cfg["processors"]["resource/host"],
                "batch": {
                    "send_batch_size": 1,
                    "timeout": "200ms",
                },
            },
            "exporters": {
                "otlphttp/test": {
                    "endpoint": f"http://127.0.0.1:{server_port}",
                    "encoding": "json",
                    "compression": "none",
                }
            },
            "service": {
                "telemetry": {
                    "logs": {"level": "error"},
                    "metrics": {"level": "none"},
                },
                "pipelines": {
                    "logs/homelab": {
                        "receivers": ["filelog/process_compose"],
                        "processors": [
                            "memory_limiter",
                            "resource/host",
                            "batch",
                        ],
                        "exporters": ["otlphttp/test"],
                    }
                },
            },
        }
        cfg_file = tmpdir / "otelcol.yaml"
        cfg_file.write_text(yaml.safe_dump(test_cfg), encoding="utf-8")
        env = dict(os.environ, OPENOBSERVE_AUTH_B64="dGVzdDp0ZXN0")
        proc = subprocess.Popen(
            [str(binary), f"--config={cfg_file}"],
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        try:
            deadline = time.time() + 15
            while time.time() < deadline and not done.is_set():
                time.sleep(0.1)
            # Give the batch a moment to flush any remaining records.
            time.sleep(0.5)
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=5)
            server.shutdown()
            server.server_close()

        assert received, "collector did not export any log records"
        records = []
        for payload in received:
            for resource_log in payload.get("resourceLogs", []):
                res_attrs = {
                    a["key"]: a["value"].get("stringValue")
                    for a in resource_log.get("resource", {}).get("attributes", [])
                }
                for scope_log in resource_log.get("scopeLogs", []):
                    for record in scope_log.get("logRecords", []):
                        rec_attrs = {
                            a["key"]: a["value"].get("stringValue")
                            for a in record.get("attributes", [])
                        }
                        records.append(
                            (res_attrs, rec_attrs, record.get("body", {}).get("stringValue"))
                        )

        print(f"integration records: {json.dumps(records, indent=2)}")

        assert any(
            rec_attrs.get("process") == "mymessages"
            and res_attrs.get("host.name") == "ryzen"
            and res_attrs.get("deployment.environment.name") == "homelab"
            and res_attrs.get("deployment.environment") is None
            and "hello from mymessages" in (body or "")
            for res_attrs, rec_attrs, body in records
        ), "expected parsed mymessages record with standard resource attributes"

        assert any(
            body == "partial non-json line after truncation"
            for _res_attrs, _rec_attrs, body in records
        ), "expected non-JSON line preserved by json_parser on_error: send"

        assert not any(
            rec_attrs.get("process") == "otelcol-host"
            for _res_attrs, rec_attrs, _body in records
        ), "collector self-log lines must be filtered out"
        print("ok: filelog pipeline preserves non-JSON lines and drops self logs")


def main() -> int:
    cfg = load_config()
    test_filelog_operators(cfg)
    print("ok: filelog/process_compose operators")
    test_resource_attributes(cfg)
    print("ok: resource attributes use deployment.environment.name")
    test_pipelines_and_exporters(cfg)
    print("ok: pipelines and exporters")
    run_validate(DEFAULT_OTELCOL_BIN)
    run_filelog_integration(cfg, DEFAULT_OTELCOL_BIN)
    print("ALL TESTS PASSED")
    return 0


if __name__ == "__main__":
    sys.exit(main())
