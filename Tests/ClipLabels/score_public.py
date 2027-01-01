"""Scores the networks on sheets whose real corners are known.

The recordings are SmartDoc 2015, challenge 1 (CC BY 4.0). Download
testDataset.tar.gz from https://zenodo.org/records/1230218, unpack it, then:
    python score_public.py <testDataset folder> [part of the names] [--looks 12] [--tell]

The numbers mean the same as in Tests/PublicPages, which scores the app's math:
the corner that is farthest off, in millimetres on the paper. There, though, the
math is told roughly where the sheet is. Here the network has to find it.
--tell gives the network a point on the sheet at the start, to compare like with like.
"""
import argparse
import sys
from pathlib import Path

import cv2
import numpy as np

sys.path.insert(0, str(Path(__file__).parent.parent / "PublicPages"))
from cameras import camera, corners, focal_length  # noqa: E402

from page_vision import PageVision  # noqa: E402

parser = argparse.ArgumentParser()
parser.add_argument("folder", type=Path)
parser.add_argument("part", nargs="?", default="")
parser.add_argument("--looks", type=int, default=12, help="pictures of each recording")
parser.add_argument("--tell", action="store_true", help="give the network a point on the sheet at the start")
options = parser.parse_args()

everything = sorted(options.folder.glob("*/*.avi"))
lens = []
for clip in everything:
    lens += focal_length([q for q in corners(clip.with_suffix(".gt.xml"))[::10] if q is not None])
focal = float(np.median(lens))

vision = PageVision()
for clip in (c for c in everything if options.part in str(c)):
    vision.forget()
    marked = corners(clip.with_suffix(".gt.xml"))
    known = [i for i, q in enumerate(marked) if q is not None]
    picked = {known[int(i)] for i in np.linspace(0, len(known) - 1, options.looks)}
    film, errors, missed = cv2.VideoCapture(str(clip)), [], 0
    for index in range(max(picked) + 1):
        if index not in picked:
            film.grab()
            continue
        worked, picture = film.read()
        if not worked:
            break
        quad = marked[index]
        if options.tell and vision.touch is None:
            vision.touch = quad.mean(0)
        sheet = vision.look(cv2.cvtColor(picture, cv2.COLOR_BGR2RGB)).sheet
        if sheet is None:
            missed += 1
            continue
        distance = np.linalg.norm(camera(quad, focal)[0])
        turned = [np.roll(side, turn, 0) for side in (sheet.corners, sheet.corners[::-1]) for turn in range(4)]
        pixels = min(np.linalg.norm(t - quad, axis=1).max() for t in turned)
        errors.append(pixels * distance / focal * 1000)
    name = f"{clip.parent.name}/{clip.stem}"
    if errors:
        print(f"{name} typical {np.median(errors):.1f}, most {max(errors):.1f} mm, "
              f"missed {missed} of {len(picked)}", flush=True)
    else:
        print(f"{name} NOT FOUND in {len(picked)} pictures", flush=True)
vision.close()
