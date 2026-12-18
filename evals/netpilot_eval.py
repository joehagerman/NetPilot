#!/usr/bin/env python3
"""Offline local observability, closed-loop outcome, and A/B prompt evaluation for NetPilot."""

import argparse
import csv
import glob
import json
import os
import sys
import urllib.request
from pathlib import Path


def cohens_kappa(y_true, y_pred):
    if len(y_true) != len(y_pred) or not y_true:
        return 0.0
    n = len(y_true)
    labels = sorted(set(y_true) | set(y_pred))
    agree = sum(1 for a, b in zip(y_true, y_pred) if a == b) / n
    pe = sum(
        (y_true.count(lbl) / n) * (y_pred.count(lbl) / n)
        for lbl in labels
    )
    if pe >= 1.0:
        return 1.0 if agree == 1.0 else 0.0
    return (agree - pe) / (1.0 - pe)


def analyze_logs(logs_glob: str, out_md: str | None = None):
    try:
        import duckdb
    except ImportError:
        print("duckdb is required: pip install duckdb", file=sys.stderr)
        sys.exit(1)

    files = sorted(glob.glob(os.path.expanduser(logs_glob)))
    if not files:
        print(f"No JSONL files found matching: {logs_glob}")
        return

    con = duckdb.connect(":memory:")
    con.execute(
        "CREATE TABLE events AS SELECT * FROM read_json_auto(?, union_by_name=true, ignore_errors=true)",
        [files],
    )

    spans_summary = con.execute(
        """
        SELECT
            COUNT(*) AS total_spans,
            ROUND(MEDIAN(TRY_CAST(payload.duration_ms AS DOUBLE)), 2) AS p50_duration_ms,
            ROUND(QUANTILE_CONT(TRY_CAST(payload.duration_ms AS DOUBLE), 0.95), 2) AS p95_duration_ms,
            ROUND(MEDIAN(TRY_CAST(payload.ttft_ms AS DOUBLE)), 2) AS p50_ttft_ms,
            ROUND(QUANTILE_CONT(TRY_CAST(payload.ttft_ms AS DOUBLE), 0.95), 2) AS p95_ttft_ms,
            ROUND(AVG(TRY_CAST(payload.tokens_per_sec AS DOUBLE)), 2) AS avg_tps,
            ROUND(AVG(TRY_CAST(payload.context_utilization AS DOUBLE)), 4) AS avg_ctx_util,
            ROUND(100.0 * AVG(CASE WHEN TRY_CAST(payload.truncated AS BOOLEAN) THEN 1 ELSE 0 END), 2) AS truncation_pct,
            ROUND(100.0 * AVG(CASE WHEN TRY_CAST(payload.fallback_used AS BOOLEAN) THEN 1 ELSE 0 END), 2) AS fallback_pct
        FROM events
        WHERE event = 'afm_span'
        """
    ).fetchall()

    print("=== NetPilot AFM Span Summary ===")
    print(spans_summary)

    if out_md:
        Path(out_md).write_text(f"# NetPilot Eval Report\n\n```\n{spans_summary}\n```\n")
        print(f"Wrote report to {out_md}")


def judge_with_ollama(prompt: str, response: str, judge_model: str, ollama_url: str) -> dict:
    judge_prompt = (
        "Score the following NetPilot network diagnostic response on an even 1-4 scale "
        "(1=poor, 2=fair, 3=good, 4=excellent) for groundedness and tone. "
        "Return JSON with keys: score (int 1-4), rationale (string).\n\n"
        f"Prompt:\n{prompt}\n\nResponse:\n{response}\n"
    )
    req = urllib.request.Request(
        f"{ollama_url.rstrip('/')}/api/generate",
        data=json.dumps({"model": judge_model, "prompt": judge_prompt, "stream": False}).encode(),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=60) as resp:
        data = json.loads(resp.read().decode())
        return {"raw": data.get("response", "")}


def calibrate_kappa(csv_path: str):
    y_human, y_judge = [], []
    with open(csv_path, newline="") as f:
        for row in csv.DictReader(f):
            y_human.append(int(row["human_score"]))
            y_judge.append(int(row["judge_score"]))
    kappa = cohens_kappa(y_human, y_judge)
    print(f"Cohen's kappa = {kappa:.3f} ({'PASS >= 0.60' if kappa >= 0.60 else 'FLAGGED < 0.60'})")


def main():
    parser = argparse.ArgumentParser(description="NetPilot Offline Local Eval Lab")
    parser.add_argument("--logs", default="~/.netpilot/logs/netpilot-data-*.jsonl", help="JSONL logs glob")
    parser.add_argument("--out-md", default=None, help="Optional Markdown report output path")
    parser.add_argument("--judge-model", default="gemma4:26b-a4b", help="Local Ollama judge model")
    parser.add_argument("--ollama-url", default="http://127.0.0.1:11434", help="Local Ollama base URL")
    parser.add_argument("--calibrate-kappa", default=None, help="CSV with human_score,judge_score columns")
    args = parser.parse_args()

    if args.calibrate_kappa:
        calibrate_kappa(args.calibrate_kappa)
        return

    analyze_logs(args.logs, args.out_md)


if __name__ == "__main__":
    main()
