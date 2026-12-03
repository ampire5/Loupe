#!/usr/bin/env python3
"""Summarize LOUPE_DEBUG=1 logs from Loupe --local-media-bench ROOT interactive."""

import argparse
import math
import re
from collections import defaultdict
from pathlib import Path


def presented_frames(path):
    frames = defaultdict(dict)
    gesture_start = scroll = latch = None
    with path.open() as log:
        for line in log:
            message = re.match(r"\[loupe ([\d.]+)\] (.*)", line)
            if not message:
                continue
            stamp, event = float(message[1]), message[2]
            if event.startswith("scroll pan"):
                if event == "scroll pan 1.0, 1.0":
                    gesture_start = stamp
                elif event == "scroll pan 0.0, 0.0":
                    gesture_start = None
                # Ignore the initial zoom transition in this synthetic gesture.
                scroll = stamp if gesture_start is not None and stamp - gesture_start > 0.2 else None
            elif match := re.match(r"update gen (\d+) ", event):
                # Associate only the immediate, synchronous pan update.
                if scroll is not None and 0 <= stamp - scroll < 0.002:
                    frames[match[1]].update(scroll=scroll, update=stamp)
                scroll = None
            elif event.startswith("latched") and event.endswith("draw"):
                latch = stamp
            elif match := re.match(r"frame (\d+):", event):
                frame = frames[match[1]]
                if latch is not None:
                    frame.setdefault("latch", latch)
                frame.setdefault("commit", stamp)
                latch = None
            elif match := re.match(r"gpu done gen (\d+) ([\d.]+)", event):
                frame = frames[match[1]]
                frame.setdefault("gpu", stamp)
                frame.setdefault("duration", float(match[2]))
            elif match := re.match(r"latency gen (\d+): input→present [\d.]+ ms present ([\d.]+)", event):
                frames[match[1]].setdefault("present", float(match[2]))

    markers = ("scroll", "update", "latch", "commit", "gpu", "present")
    return [frame for frame in frames.values()
            if all(key in frame for key in (*markers, "duration"))
            and all(frame[a] <= frame[b] for a, b in zip(markers, markers[1:]))]


def percentiles(values):
    ordered = sorted(values)
    return " / ".join(f"{ordered[math.ceil(len(ordered) * p) - 1]:.2f}" for p in (0.5, 0.95))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("logs", type=Path, nargs="+")
    for path in parser.parse_args().logs:
        frames = presented_frames(path)
        if not frames:
            parser.exit(1, f"{path}: no complete steady-pan frames\n")
        print(f"{path} ({len(frames)} matched frames, p50 / p95 in ms)")
        for start, end in (("scroll", "update"), ("update", "latch"), ("latch", "commit"),
                           ("commit", "gpu"), ("gpu", "present"), ("scroll", "present")):
            print(f"  {start} -> {end}: {percentiles((f[end] - f[start]) * 1000 for f in frames)}")
        print(f"  GPU duration: {percentiles(f['duration'] for f in frames)}")


if __name__ == "__main__":
    main()
