#!/usr/bin/env python3
"""Paired ABBA OS-timed benchmark comparing bdhx against bd-upstream.

Creates disposable temporary Beads workspaces (never touches any primary
.beads database), seeds a realistic multi-issue fixture with labels, comments,
and dependencies, and interleaves ABBA executions (upstream, bdhx, bdhx,
upstream) across core embedded read and M09 write commands while recording host
posture (load average, swap usage).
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
        "open_write_id": ids[min(issue_count - 1, 20)] if issue_count > 25 else ids[0],
        "chain_leaf_id": ids[min(issue_count - 1, 14)],
        "commented_id": ids[0],
    }


def read_haxe_go_pin() -> str | None:
    lock_path = Path(__file__).resolve().parents[2] / "upstream" / "locks" / "haxe-go.json"
    if not lock_path.is_file():
        return None
    try:
        return json.loads(lock_path.read_text(encoding="utf-8")).get("requiredCommit")
    except Exception:
        return None


def summarize_arm(samples: list[float]) -> dict[str, float]:
    return {
        "p50": round(statistics.median(samples), 2),
        "p90": round(percentile(samples, 0.9), 2),
        "min": round(min(samples), 2),
    }


def make_result_row(name: str, category: str, up_samples: list[float], hx_samples: list[float]) -> dict[str, Any]:
    up_p50 = statistics.median(up_samples)
    hx_p50 = statistics.median(hx_samples)
    ratio = hx_p50 / up_p50 if up_p50 > 0 else 0.0
    return {
        "command": name,
        "category": category,
        "samples_per_arm": len(up_samples),
        "upstream_ms": summarize_arm(up_samples),
        "bdhx_ms": summarize_arm(hx_samples),
        "ratio_bdhx_over_upstream": round(ratio, 3),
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
    parser.add_argument(
        "--mode",
        choices=["reads", "writes", "all"],
        default="reads",
        help="Workload suite to run: reads (default), writes (core M09 writes), or all",
    )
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
    fixture_dir = tmp_root / "fixture"
    fixture_dir.mkdir()
    try:
        swap_before = parse_swap_used_gib()
        load_before = [round(x, 2) for x in os.getloadavg()]
        print(f"Seeding disposable fixture ({args.issues} issues) in {fixture_dir} ...", file=sys.stderr)
        seeded = seed_workspace(upstream, fixture_dir, args.issues, base_env)

        read_workloads: list[tuple[str, list[str]]] = [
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

        write_target = seeded["open_write_id"]
        write_workloads: list[tuple[str, list[str]]] = [
            (
                "create --json",
                ["create", "Bench created issue", "-t", "task", "-p", "2", "-d", "Benchmark write fixture", "--json"],
            ),
            ("update --claim --json", ["update", write_target, "--claim", "--json"]),
            (
                "update --priority --notes --json",
                ["update", write_target, "--priority", "1", "--notes", "Bench updated note", "--json"],
            ),
            ("label add --json", ["label", "add", write_target, "speed-gate", "--json"]),
            ("comments add --json", ["comments", "add", write_target, "Benchmark comment write", "--json"]),
            ("close --reason --json", ["close", write_target, "--reason", "Benchmark close write", "--json"]),
        ]

        schedule = [("upstream", upstream), ("bdhx", bdhx), ("bdhx", bdhx), ("upstream", upstream)]
        results: list[dict[str, Any]] = []

        if args.mode in ("reads", "all"):
            for name, cmd_args in read_workloads:
                # Untimed warmup on both binaries.
                for bin_label, bin_path in [("upstream", upstream), ("bdhx", bdhx)]:
                    rc, _, _, err = run_cmd(bin_path, cmd_args, fixture_dir, base_env)
                    if rc != 0:
                        raise RuntimeError(f"warmup {bin_label} `{name}` failed ({rc}): {err}")

                up_samples: list[float] = []
                hx_samples: list[float] = []
                # Interleaved ABBA schedule to cancel drift.
                for _ in range(args.rounds):
                    for bin_label, bin_path in schedule:
                        rc, ms, _, err = run_cmd(bin_path, cmd_args, fixture_dir, base_env)
                        if rc != 0:
                            raise RuntimeError(f"{bin_label} `{name}` failed ({rc}): {err}")
                        if bin_label == "upstream":
                            up_samples.append(ms)
                        else:
                            hx_samples.append(ms)

                results.append(make_result_row(name, "read", up_samples, hx_samples))

        if args.mode in ("writes", "all"):
            sample_seq = 0
            for name, cmd_args in write_workloads:
                # Untimed warmup on fresh disposable copies of the seeded fixture.
                for bin_label, bin_path in [("upstream", upstream), ("bdhx", bdhx)]:
                    sample_seq += 1
                    run_dir = tmp_root / f"write-warmup-{sample_seq}"
                    shutil.copytree(fixture_dir, run_dir)
                    try:
                        rc, _, _, err = run_cmd(bin_path, cmd_args, run_dir, base_env)
                        if rc != 0:
                            raise RuntimeError(f"warmup {bin_label} `{name}` failed ({rc}): {err}")
                    finally:
                        shutil.rmtree(run_dir, ignore_errors=True)

                up_samples = []
                hx_samples = []
                # Each write sample runs against an identical fresh copy of the seeded fixture
                # so neither binary faces DB growth bias or prior mutation conflicts.
                for _ in range(args.rounds):
                    for bin_label, bin_path in schedule:
                        sample_seq += 1
                        run_dir = tmp_root / f"write-run-{sample_seq}"
                        shutil.copytree(fixture_dir, run_dir)
                        try:
                            rc, ms, _, err = run_cmd(bin_path, cmd_args, run_dir, base_env)
                            if rc != 0:
                                raise RuntimeError(f"{bin_label} `{name}` failed ({rc}): {err}")
                        finally:
                            shutil.rmtree(run_dir, ignore_errors=True)
                        if bin_label == "upstream":
                            up_samples.append(ms)
                        else:
                            hx_samples.append(ms)

                results.append(make_result_row(name, "write", up_samples, hx_samples))

        swap_after = parse_swap_used_gib()
        load_after = [round(x, 2) for x in os.getloadavg()]
        read_ratios = [r["ratio_bdhx_over_upstream"] for r in results if r["category"] == "read"]
        write_ratios = [r["ratio_bdhx_over_upstream"] for r in results if r["category"] == "write"]
        all_ratios = [r["ratio_bdhx_over_upstream"] for r in results]
        report = {
            "mode": args.mode,
            "issues": args.issues,
            "rounds": args.rounds,
            "haxe_go_commit": read_haxe_go_pin(),
            "host_posture": {
                "swap_used_gib_before": swap_before,
                "swap_used_gib_after": swap_after,
                "loadavg_before": load_before,
                "loadavg_after": load_after,
            },
            "gate_summary": {
                "workloads_total": len(results),
                "max_ratio_reads": max(read_ratios) if read_ratios else None,
                "max_ratio_writes": max(write_ratios) if write_ratios else None,
                "max_ratio_overall": max(all_ratios) if all_ratios else None,
                "all_bdhx_faster_or_equal": all(r <= 1.0 for r in all_ratios),
            },
            "workloads": results,
        }

        if args.json_out:
            Path(args.json_out).write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

        print("| Category | Command | `bd-upstream` p50 (ms) | `bdhx` p50 (ms) | Ratio (`bdhx`/`up`) | `bdhx` p90 (ms) |")
        print("|---|---|---:|---:|---:|---:|")
        for row in results:
            print(
                f"| {row['category']} | `{row['command']}` | {row['upstream_ms']['p50']:.2f} | {row['bdhx_ms']['p50']:.2f} "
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
