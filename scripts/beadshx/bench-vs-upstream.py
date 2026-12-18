#!/usr/bin/env python3
"""Paired ABBA OS-timed benchmark comparing bdhx against bd-upstream.

Creates a disposable temporary Beads workspace (never touches any primary
.beads database), seeds a realistic multi-issue fixture with labels, comments,
and dependencies, and interleaves ABBA executions (upstream, bdhx, bdhx,
upstream) across core embedded read commands while recording host posture
(load average, swap usage).
"""

from __future__ import annotations

import argparse
import json
import math
import os
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any


def parse_swap_used_gib() -> float | None:
    try:
        out = subprocess.check_output(["sysctl", "vm.swapusage"], text=True, stderr=subprocess.DEVNULL)
    except Exception:
        return None
    m = re.search(r"used\s*=\s*([0-9.]+)M", out)
    if not m:
        return None
    return round(float(m.group(1)) / 1024.0, 2)


def run_cmd(binary: str, args: list[str], cwd: Path, env: dict[str, str]) -> tuple[int, float, str, str]:
    t0 = time.perf_counter_ns()
    proc = subprocess.run(
        [binary, *args],
        cwd=str(cwd),
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    elapsed_ms = (time.perf_counter_ns() - t0) / 1_000_000.0
    return proc.returncode, elapsed_ms, proc.stdout, proc.stderr


def seed_workspace(upstream: str, workdir: Path, issue_count: int, env: dict[str, str]) -> dict[str, str]:
    rc, _, out, err = run_cmd(upstream, ["init", "--prefix", "bench", "--quiet"], workdir, env)
    if rc != 0:
        raise RuntimeError(f"bd-upstream init failed ({rc}): {out} {err}")

    ids: list[str] = []
    for i in range(issue_count):
        priority = str(i % 4)
        issue_type = ["task", "bug", "feature", "chore"][i % 4]
        title = f"Bench issue {i:03d}: embedded read workload fixture"
        desc = f"Benchmark fixture item {i} for paired bdhx vs bd-upstream comparison."
        rc, _, out, err = run_cmd(
            upstream,
            ["create", title, "-t", issue_type, "-p", priority, "-d", desc, "--json"],
            workdir,
            env,
        )
        if rc != 0:
            raise RuntimeError(f"create #{i} failed ({rc}): {out} {err}")
        parsed = json.loads(out)
        issue_id = parsed["id"] if isinstance(parsed, dict) else parsed[0]["id"]
        ids.append(issue_id)

    # Add labels, comments, blocking deps, and closed issues for realistic query work.
    for i in range(0, min(issue_count, 20), 2):
        run_cmd(upstream, ["label", "add", ids[i], "perf", "m17"], workdir, env)
    for i in range(0, min(issue_count, 10)):
        run_cmd(upstream, ["comments", "add", ids[i], f"Seeded comment #{i} for benchmark parity."], workdir, env)
    for i in range(1, min(issue_count, 15)):
        run_cmd(upstream, ["dep", "add", ids[i], ids[i - 1], "--type", "blocks"], workdir, env)
    for i in range(issue_count - min(issue_count // 5, 10), issue_count):
        run_cmd(upstream, ["close", ids[i], "--reason", "Seeded closed benchmark item for filtering"], workdir, env)

    return {
        "first_id": ids[0],
        "chain_leaf_id": ids[min(issue_count - 1, 14)],
        "commented_id": ids[0],
    }


def percentile(values: list[float], p: float) -> float:
    ordered = sorted(values)
    if not ordered:
        return 0.0
    k = (len(ordered) - 1) * p
    lo = math.floor(k)
    hi = math.ceil(k)
    if lo == hi:
        return ordered[lo]
    return ordered[lo] + (ordered[hi] - ordered[lo]) * (k - lo)


def main() -> int:
    parser = argparse.ArgumentParser(description="Paired ABBA benchmark: bdhx vs bd-upstream")
    parser.add_argument("--bdhx", required=True, help="Path to bdhx binary")
    parser.add_argument("--upstream", required=True, help="Path to bd-upstream binary")
    parser.add_argument("--issues", type=int, default=60, help="Number of seeded issues (default: 60)")
    parser.add_argument("--rounds", type=int, default=5, help="Number of ABBA rounds per command (default: 5 => 10 samples each)")
    parser.add_argument("--json-out", default="", help="Optional path to write JSON benchmark artifact")
    args = parser.parse_args()

    bdhx = str(Path(args.bdhx).resolve())
    upstream = str(Path(args.upstream).resolve())
    for label, path in [("bdhx", bdhx), ("upstream", upstream)]:
        if not os.path.isfile(path) or not os.access(path, os.X_OK):
            print(f"error: {label} binary not executable: {path}", file=sys.stderr)
            return 2

    base_env = os.environ.copy()
    base_env["BEADS_ACTOR"] = "bench-runner"
    base_env["NO_COLOR"] = "1"
    base_env["BD_NON_INTERACTIVE"] = "1"

    tmp_root = Path(tempfile.mkdtemp(prefix="beadshx-bench-"))
    try:
        swap_before = parse_swap_used_gib()
        load_before = [round(x, 2) for x in os.getloadavg()]
        print(f"Seeding disposable fixture ({args.issues} issues) in {tmp_root} ...", file=sys.stderr)
        seeded = seed_workspace(upstream, tmp_root, args.issues, base_env)

        workloads: list[tuple[str, list[str]]] = [
            ("show --json", ["show", seeded["first_id"], "--json"]),
            ("list --json", ["list", "--json"]),
            ("ready --json", ["ready", "--json"]),
            ("search --json", ["search", "workload", "--json"]),
            ("blocked --json", ["blocked", "--json"]),
            ("dep tree --json", ["dep", "tree", seeded["chain_leaf_id"], "--json"]),
            ("count --json", ["count", "--json"]),
            ("status --json", ["status", "--json"]),
            ("comments --json", ["comments", seeded["commented_id"], "--json"]),
        ]

        results: list[dict[str, Any]] = []
        for name, cmd_args in workloads:
            # Untimed warmup on both binaries.
            for bin_label, bin_path in [("upstream", upstream), ("bdhx", bdhx)]:
                rc, _, _, err = run_cmd(bin_path, cmd_args, tmp_root, base_env)
                if rc != 0:
                    raise RuntimeError(f"warmup {bin_label} `{name}` failed ({rc}): {err}")

            up_samples: list[float] = []
            hx_samples: list[float] = []
            # Interleaved ABBA schedule to cancel drift.
            schedule = [("upstream", upstream), ("bdhx", bdhx), ("bdhx", bdhx), ("upstream", upstream)]
            for _ in range(args.rounds):
                for bin_label, bin_path in schedule:
                    rc, ms, _, err = run_cmd(bin_path, cmd_args, tmp_root, base_env)
                    if rc != 0:
                        raise RuntimeError(f"{bin_label} `{name}` failed ({rc}): {err}")
                    if bin_label == "upstream":
                        up_samples.append(ms)
                    else:
                        hx_samples.append(ms)

            up_p50 = statistics.median(up_samples)
            hx_p50 = statistics.median(hx_samples)
            ratio = hx_p50 / up_p50 if up_p50 > 0 else 0.0
            results.append(
                {
                    "command": name,
                    "samples_per_arm": len(up_samples),
                    "upstream_ms": {
                        "p50": round(up_p50, 2),
                        "p90": round(percentile(up_samples, 0.9), 2),
                        "min": round(min(up_samples), 2),
                    },
                    "bdhx_ms": {
                        "p50": round(hx_p50, 2),
                        "p90": round(percentile(hx_samples, 0.9), 2),
                        "min": round(min(hx_samples), 2),
                    },
                    "ratio_bdhx_over_upstream": round(ratio, 3),
                }
            )

        swap_after = parse_swap_used_gib()
        load_after = [round(x, 2) for x in os.getloadavg()]
        report = {
            "issues": args.issues,
            "rounds": args.rounds,
            "host_posture": {
                "swap_used_gib_before": swap_before,
                "swap_used_gib_after": swap_after,
                "loadavg_before": load_before,
                "loadavg_after": load_after,
            },
            "workloads": results,
        }

        if args.json_out:
            Path(args.json_out).write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

        print("| Command | `bd-upstream` p50 (ms) | `bdhx` p50 (ms) | Ratio (`bdhx`/`up`) | `bdhx` p90 (ms) |")
        print("|---|---:|---:|---:|---:|")
        for row in results:
            print(
                f"| `{row['command']}` | {row['upstream_ms']['p50']:.2f} | {row['bdhx_ms']['p50']:.2f} "
                f"| {row['ratio_bdhx_over_upstream']:.2f}x | {row['bdhx_ms']['p90']:.2f} |"
            )
        print(
            f"\nHost posture: swap={swap_before}->{swap_after} GiB, loadavg={load_before}->{load_after}",
            file=sys.stderr,
        )
        return 0
    finally:
        shutil.rmtree(tmp_root, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
