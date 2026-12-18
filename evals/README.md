# NetPilot Offline Evaluation & Observability Lab

100% local, zero-cloud evaluation tooling for NetPilot (`NetPilotCore` + `NetPilotGUI`).

## Telemetry & Closed-Loop Analysis (DuckDB)
```bash
python3 evals/netpilot_eval.py --logs "~/.netpilot/logs/netpilot-data-*.jsonl" --out-md evals/report.md
```

## Judge Calibration (Cohen's Kappa)
```bash
python3 evals/netpilot_eval.py --calibrate-kappa evals/labeled_ratings.csv
```
Flags any judge prompt scoring `< 0.60` against manual human ratings.

## Local Ollama Judge
Defaults to `http://127.0.0.1:11434` with `gemma4:26b-a4b` (configurable via `--judge-model`).
