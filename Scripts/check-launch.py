"""Validate XCTest launch metrics on measured hardware only. Input is xcresulttool JSON."""
import json
import math
import statistics
import sys

# Release offline fixture. Median and nearest-rank P95 in milliseconds.
LIMITS = {
    "iPhone18,2": {"launch": (650, 650), "switch": (2400, 2450)},
    "Mac16,10": {"launch": (750, 1100), "switch": (1700, 2800)},
}


def check(platform, cases):
    samples = {"launch": [], "switch": []}
    for case in cases:
        name = case["testIdentifier"]
        for run in case["testRuns"]:
            for metric in run["metrics"]:
                identifier = metric["identifier"]
                if name.endswith("/testLaunchPerformance()") and "XCTMetric_ApplicationLaunch" in identifier:
                    key = "launch"
                elif name.endswith("/testLaunchToWeekSwitchPerformance()") and identifier.endswith("Clock.time.monotonic"):
                    key = "switch"
                else:
                    continue
                if metric["unitOfMeasurement"] != "s":
                    raise ValueError("Unexpected duration unit")
                samples[key].extend(v * 1000 for v in metric["measurements"])

    errors = []
    for key, values in samples.items():
        n = len(values)
        if n < (3 if key == "launch" else 5) or not all(math.isfinite(v) and v > 0 for v in values):
            errors.append(f"{key}: incomplete or invalid samples (n={n})")
            continue
        median = statistics.median(values)
        p95 = sorted(values)[math.ceil(.95 * n) - 1]
        print(f"{platform} {key} n={n} median={median:.2f}ms P95={p95:.2f}ms")
        if platform in LIMITS:
            m, p = LIMITS[platform][key]
            if median > m or p95 > p:
                errors.append(f"{key}: exceeds limits {m}/{p}ms")
    if platform not in LIMITS:
        print("Unmeasured hardware: reporting only")
    if errors:
        raise SystemExit("\n".join(errors))


if __name__ == "__main__":
    check(sys.argv[1], json.load(sys.stdin))
