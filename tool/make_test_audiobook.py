#!/usr/bin/env python3
"""Builds a long test audiobook for the playback spike (plan, spike S1).

macOS only: uses `say` for speech and `afconvert` for AAC encoding.

The audio has a spoken timestamp every few minutes ("Marker: 3 hours,
25 minutes") and a soft tick every second. After seeking to a marker, the
voice should start right away, which makes seek accuracy easy to judge by
ear. Silence-only audio would hide timing errors.

Usage:
    tool/make_test_audiobook.py OUT.m4b [--hours 20] [--every 5]

Output is mono 16 kHz AAC at 24 kbps: about 215 MB for 20 hours. A large
temporary WAV (~2.3 GB for 20 hours) is written next to the output and
deleted afterwards.
"""

import argparse
import array
import math
import os
import subprocess
import sys
import tempfile
import wave

RATE = 16000


def speak(text: str, tmp: str) -> array.array:
    """Renders text to 16-bit mono samples at RATE."""
    path = os.path.join(tmp, "say.wav")
    subprocess.run(
        ["say", "-o", path, f"--data-format=LEI16@{RATE}", "--file-format=WAVE", text],
        check=True,
    )
    with wave.open(path) as w:
        assert w.getframerate() == RATE and w.getsampwidth() == 2
        samples = array.array("h", w.readframes(w.getnframes()))
        if w.getnchannels() == 2:
            samples = samples[::2]
    return samples


def tick() -> array.array:
    """A 15 ms, 1 kHz click, quiet enough to ignore."""
    n = int(RATE * 0.015)
    return array.array(
        "h", (int(1500 * math.sin(2 * math.pi * 1000 * i / RATE) * (1 - i / n)) for i in range(n))
    )


def label(seconds: int) -> str:
    h, m = divmod(seconds // 60, 60)
    parts = []
    if h:
        parts.append(f"{h} hour" + ("s" if h != 1 else ""))
    if m or not h:
        parts.append(f"{m} minute" + ("s" if m != 1 else ""))
    return "Marker: " + ", ".join(parts)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("out")
    ap.add_argument("--hours", type=float, default=20)
    ap.add_argument("--every", type=int, default=5, help="minutes between spoken markers")
    args = ap.parse_args()

    total = int(args.hours * 3600)
    out_dir = os.path.dirname(os.path.abspath(args.out))
    click = tick()
    one_second_silence = array.array("h", bytes(RATE * 2))

    with tempfile.TemporaryDirectory(dir=out_dir) as tmp:
        wav_path = os.path.join(tmp, "book.wav")
        with wave.open(wav_path, "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(RATE)
            second = 0
            while second < total:
                if second % (args.every * 60) == 0:
                    voice = speak(label(second), tmp)
                    # Pad the speech to whole seconds so markers stay aligned.
                    whole = -(-len(voice) // RATE)
                    pad = whole * RATE - len(voice)
                    voice.extend(array.array("h", bytes(pad * 2)))
                    w.writeframes(voice.tobytes())
                    second += whole
                    print(f"\r{label(second - whole)} ({second / total:.0%})", end="", file=sys.stderr)
                    continue
                chunk = array.array("h", one_second_silence)
                chunk[: len(click)] = click
                w.writeframes(chunk.tobytes())
                second += 1
        print("\nEncoding AAC...", file=sys.stderr)
        subprocess.run(
            ["afconvert", "-f", "m4af", "-d", "aac", "-b", "24000", wav_path, args.out],
            check=True,
        )
    print(f"Wrote {args.out}", file=sys.stderr)


if __name__ == "__main__":
    main()
