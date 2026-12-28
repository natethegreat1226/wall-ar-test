"""Follows the sheets of the SmartDoc recordings with PageTracker.

Download testDataset.tar.gz from https://zenodo.org/records/1230218, unpack it
and build main.swift like the other tests. Then:
    python3 cameras.py <program> <testDataset folder> [part of the names]
"""
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np

SHEET = np.array([[-.105, .1485], [.105, .1485], [.105, -.1485], [-.105, -.1485]])  # A4: tl tr br bl
CENTER = np.array([960., 540.])
STEP = 2  # Every second picture, about 10 a second.


def corners(path):
    frames = []
    for frame in ET.parse(path).getroot().iter("frame"):
        points = {p.get("name"): (float(p.get("x")), float(p.get("y"))) for p in frame.iter("point")}
        frames.append(np.array([points[n] for n in ("tl", "tr", "br", "bl")]) if len(points) == 4 else None)
    return frames


def homography(quad):
    rows = []
    for (x, y), (u, v) in zip(SHEET, quad - CENTER):
        rows += [[x, y, 1, 0, 0, 0, -u * x, -u * y, -u], [0, 0, 0, x, y, 1, -v * x, -v * y, -v]]
    return np.linalg.svd(np.array(rows))[2][-1].reshape(3, 3)


def focal_length(quads):
    """The sheet's sides are at right angles, which gives the lens."""
    found = []
    for quad in quads:
        h = homography(quad)
        a, b = h[:, 0], h[:, 1]
        below = a[2] * b[2]
        if abs(below) > 1e-9 * np.abs(h).max() ** 2:
            square = -(a[0] * b[0] + a[1] * b[1]) / below
            if 900 ** 2 < square < 3000 ** 2:
                found.append(square ** .5)
    return found


def camera(quad, focal):
    h = np.diag([1 / focal, 1 / focal, 1]) @ homography(quad)
    h /= (np.linalg.norm(h[:, 0]) + np.linalg.norm(h[:, 1])) / 2
    if h[2, 2] < 0:
        h = -h
    u, _, v = np.linalg.svd(np.column_stack([h[:, 0], h[:, 1], np.cross(h[:, 0], h[:, 1])]))
    turn, move = u @ v, h[:, 2]
    # A few steps towards the marked corners.
    points = np.column_stack([SHEET, np.zeros(4)])

    def rotation(w):
        angle = np.linalg.norm(w)
        if angle < 1e-12:
            return np.eye(3)
        x, y, z = w / angle
        k = np.array([[0, -z, y], [z, 0, -x], [-y, x, 0]])
        return np.eye(3) + np.sin(angle) * k + (1 - np.cos(angle)) * k @ k

    def misses(p):
        seen = points @ (rotation(p[:3]) @ turn).T + move + p[3:]
        return (seen[:, :2] / seen[:, 2:] * focal + CENTER - quad).ravel()

    p = np.zeros(6)
    for _ in range(8):
        now = misses(p)
        slope = np.column_stack([(misses(p + d) - now) / 1e-6 for d in np.eye(6) * 1e-6])
        p -= np.linalg.lstsq(slope, now, rcond=None)[0]
    turn, move = rotation(p[:3]) @ turn, move + p[3:]
    # Sheet: x right, y up. Room of the test: x right, y up from the table, z towards the reader.
    room = np.array([[1, 0, 0], [0, 0, 1], [0, -1, 0]])
    return room @ (-turn.T @ move), [room @ row for row in turn], np.abs(misses(p)).max()


def follow(program, clip, focal):
    quads = corners(clip.with_suffix(".gt.xml"))
    picked = [(i, q) for i, q in enumerate(quads) if q is not None and i % STEP == 0]
    lines, worst = [], []
    for i, quad in picked:
        place, axes, miss = camera(quad, focal)
        worst.append(miss)
        lines.append(" ".join(f"{v:.7f}" for v in [*place, *axes[0], *axes[1], *axes[2], focal, i * 0.05, *quad.ravel()]))
    with tempfile.NamedTemporaryFile("w", suffix=".txt") as file:
        file.write("\n".join(lines))
        file.flush()
        wanted = "+".join(f"eq(n,{i})" for i, _ in picked)
        film = subprocess.Popen(
            ["ffmpeg", "-loglevel", "error", "-threads", "1", "-i", str(clip), "-vf", f"select='{wanted}'",
             "-fps_mode", "passthrough", "-pix_fmt", "gray", "-f", "rawvideo", "-"], stdout=subprocess.PIPE)
        name = f"{clip.parent.name}/{clip.stem}"
        result = subprocess.run([program, file.name, name], stdin=film.stdout, capture_output=True, text=True)
        film.stdout.close()
        film.wait()
    return f"{result.stdout.strip() or name + ' STOPPED ' + result.stderr[-200:]}, marks fit to {np.median(worst):.1f} px"


if __name__ == "__main__":
    program, folder = sys.argv[1], Path(sys.argv[2])
    clips = sorted(folder.glob("*/*.avi"))
    lens = []
    for clip in clips:
        lens += focal_length([q for q in corners(clip.with_suffix(".gt.xml"))[::10] if q is not None])
    focal = float(np.median(lens))
    print(f"focal length {focal:.0f} pixels", flush=True)
    clips = [c for c in clips if len(sys.argv) < 4 or sys.argv[3] in str(c)]
    with ThreadPoolExecutor(4) as pool:
        for line in pool.map(lambda clip: follow(program, clip, focal), clips):
            print(line, flush=True)
