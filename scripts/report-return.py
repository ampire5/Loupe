"""Summarize completed native photo-to-grid benchmark runs from TRACE59 logs."""

import argparse
from collections import defaultdict
from math import ceil
from pathlib import Path
from statistics import median


def returns(path):
    traces = defaultdict(lambda: defaultdict(dict))
    expected = None
    for line in path.read_text().splitlines():
        fields = line.split()
        if line.startswith("Return series PASS "):
            expected = int(fields[-1])
        if len(fields) == 6 and fields[0] == "TRACE59":
            _, flight, frame, event, micros, _ = fields
            traces[flight][event][frame] = int(micros) / 1000
    result = [trace for trace in traces.values() if trace.get("reverse")]
    if not expected or len(result) != expected:
        raise ValueError(f"Incomplete return series in {path}")
    for trace in result:
        frames = set(trace["present"])
        drops = set(trace["discarded"])
        if not frames or frames & drops or frames | drops != set(trace["sent"]):
            raise ValueError(f"Incomplete drawable accounting in {path}")
        yield trace


def summarize(paths):
    sent = dropped = ready = 0
    first = []
    gaps = []
    for path in paths:
        for trace in returns(path):
            sent += len(trace["sent"])
            dropped += len(trace["discarded"])
            ready += sum(trace["gpuEnd"].get(frame, float("inf")) < trace["target"][frame]
                         for frame in trace["discarded"])
            times = sorted(trace["present"].values())
            first.append(times[0])
            gaps.extend(b - a for a, b in zip(times, times[1:]))
    if not gaps:
        raise ValueError("No consecutive presentations in the supplied return series")
    print(f"{len(first)} returns, {sent} submitted, {dropped} discarded, "
          f"{ready} discarded after GPU completion before the display target")
    print(f"First presentation median {median(first):.2f} ms, maximum {max(first):.2f} ms")
    print(f"Intervals median {median(gaps):.2f} ms, p95 {sorted(gaps)[ceil(.95 * len(gaps)) - 1]:.2f} ms, "
          f"maximum {max(gaps):.2f} ms")
    print(f"Above 23 ms on the 60 Hz fixture {sum(gap > 23 for gap in gaps)}/{len(gaps)}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("logs", nargs="+", type=Path)
    args = parser.parse_args()
    try:
        summarize(args.logs)
    except (ValueError, OSError) as error:
        parser.error(str(error))
