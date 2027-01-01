"""Watches test clips with neural networks and writes down what happens in them.

    python label_clips.py clip.mp4 [more clips] [--every 2] [--video]

Next to each clip this makes a folder with
    timeline.md   what happened and when, and how far the app was off
    moments.jpg   pictures of the most telling moments
    looks.csv     all numbers
    labelled.mp4  the clip with everything drawn in (only with --video)

Red is where the network sees the sheet, blue is where the app had it.
"""
import argparse
import csv
import sys
import time
from pathlib import Path

import cv2
import numpy as np

from page_vision import FINGERTIPS, PageVision
from read_clip import app_page, camera, clip_data, same_order

OFF = 15  # The app is off when a corner is more than this many millimetres away. The network can be 10 off itself.
RED, BLUE, GREEN = (60, 60, 255), (255, 140, 0), (80, 200, 80)


def look_at(vision, rgb, picture):
    """Everything to know about one picture."""
    height, width = rgb.shape[:2]
    seen = vision.look(rgb)
    row = {"sheet": "not seen", "fit": None, "gap": None, "app_size": None, "size": None, "middle": None,
           "hands": len(seen.hands), "covered": 0.0, "touches": False,
           "app": None, "shows": None, "tracking": None, "place": None, "turn": None}
    drawing = {"sheet": None, "app": None, "hand": seen.hand_mask}
    corners = None
    if seen.sheet:
        corners = seen.sheet.corners
        inside = ((corners > -8) & (corners < np.array([width, height]) + 8)).all()
        row["sheet"] = "whole" if inside and not seen.sheet.is_cut else "partly"
        row["fit"] = seen.sheet.fit
        drawing["sheet"] = corners
        shape = np.zeros((height, width), np.uint8)
        cv2.fillPoly(shape, [np.round(corners).astype(np.int32)], 1)
        row["covered"] = float((seen.hand_mask & shape).sum() / max(1, shape.sum()))
        row["touches"] = row["covered"] > 0.003 or any(
            cv2.pointPolygonTest(corners.astype(np.float32), [float(v) for v in hand[tip]], True) > -0.01 * width
            for hand in seen.hands for tip in FINGERTIPS)
    if picture is None:
        return row, drawing

    row["app"] = picture.get("pageStatus") or "no page"
    row["shows"], row["tracking"] = picture["pictureState"], picture["tracking"]
    view = camera(picture)
    row["place"], row["turn"] = view.place[:3, 3], view.place[:3, :3]
    page = app_page(picture)
    if page is None:
        return row, drawing
    drawing["app"] = view.pixels(page.corners)
    sides = np.linalg.norm(page.corners - np.roll(page.corners, -1, 0), axis=1) * 1000
    row["app_size"] = sorted([(sides[0] + sides[2]) / 2, (sides[1] + sides[3]) / 2])
    if row["sheet"] == "whole":
        real = view.on_plane(corners, page.corners[0], page.normal)
        if real is not None:
            sides = np.linalg.norm(real - np.roll(real, -1, 0), axis=1) * 1000
            row["size"] = sorted([(sides[0] + sides[2]) / 2, (sides[1] + sides[3]) / 2])
            row["middle"] = real.mean(0)
            row["gap"] = float(np.linalg.norm(same_order(real, page.corners) - page.corners, axis=1).max() * 1000)
    return row, drawing


def finish(rows):
    """Works out what needs the whole clip: the true size, bent sheets and movements."""
    sizes = np.array([r["size"] for r in rows if r["size"]])
    true_size = np.median(sizes, 0) if len(sizes) > 4 else None
    for r in rows:
        # A sheet that is lifted or bent seems to have another size on the table.
        r["flat"] = bool(r["size"] and true_size is not None and np.abs(np.array(r["size"]) / true_size - 1).max() < 0.06)
        r["off"] = r["flat"] and r["gap"] > OFF
        r["stretched"] = bool(r["app_size"] and true_size is not None and
                              np.abs(np.array(r["app_size"]) / true_size - 1).max() > 0.06)
        r["phone"] = r["sheet_speed"] = 0.0
    for a, b in zip(rows, rows[1:]):
        pause = max(1e-3, b["time"] - a["time"])
        if a["place"] is not None and b["place"] is not None:
            b["phone"] = float(np.linalg.norm(b["place"] - a["place"]) * 1000 / pause)
    # The sheet moves when its middle leaves the place where it was before.
    known = [r for r in rows if r["flat"]]
    for i, r in enumerate(known):
        before, after = known[max(0, i - 2):i + 1], known[i:i + 3]
        gone = np.median([k["middle"] for k in after], 0) - np.median([k["middle"] for k in before], 0)
        spread = max(0.2, after[-1]["time"] - before[0]["time"])
        r["sheet_speed"] = float(np.linalg.norm(gone) * 1000 / spread)
    return true_size


def stretches(rows, test, shortest=2, bridge=2):
    """From and to where something holds. Short gaps are bridged, single looks don't count."""
    found, start, last = [], None, None
    for i, r in enumerate(rows):
        if test(r):
            start = i if start is None else start
            last = i
        elif start is not None and i - last > bridge:
            found.append((start, last))
            start = None
    if start is not None:
        found.append((start, last))
    return [(a, b) for a, b in found if sum(bool(test(r)) for r in rows[a:b + 1]) >= shortest]


def events(rows, true_size):
    """What happened, as (first look, last look, text, whether to look at it)."""
    found = []

    def add(test, text, matters=False, **options):
        for a, b in stretches(rows, test, **options):
            words = text(rows[a:b + 1])
            if words:
                found.append((a, b, words, matters))

    add(lambda r: r["sheet"] == "not seen", lambda part: "No sheet to be seen")
    add(lambda r: r["sheet"] == "partly", lambda part: "The sheet is partly out of the picture")
    add(lambda r: r["touches"], lambda part:
        f"A hand is at the sheet and covers up to {max(r['covered'] for r in part):.0%} of it")

    def moved(part):
        places = [r["middle"] for r in part if r["flat"]]
        far = np.linalg.norm(np.array(places) - places[0], axis=1).max() * 1000 if len(places) > 1 else 0
        how = "with a hand at it" if any(r["touches"] for r in part) else "with no hand seen at it"
        return f"The sheet moves about {far:.0f} mm, {how}" if far > 12 else None

    add(lambda r: r["sheet_speed"] > 25, moved)
    add(lambda r: r["sheet"] == "whole" and r["size"] and not r["flat"],
        lambda part: "The sheet looks lifted or bent, so distances don't count here")
    add(lambda r: r["phone"] > 400, lambda part: f"The phone moves fast, up to {max(r['phone'] for r in part) / 1000:.1f} m/s")
    add(lambda r: r["app"] == "holding", lambda part: "The app holds the page still and waits")
    add(lambda r: r["sheet"] == "whole" and r["app"] in ("no page", "searching"),
        lambda part: "THE APP HAS NO PAGE although the whole sheet can be seen", True)
    add(lambda r: r["off"], lambda part:
        f"THE APP IS OFF by {np.median([r['gap'] for r in part if r['off']]):.0f} mm, "
        f"at most {max(r['gap'] for r in part if r['off']):.0f} mm, and says \"{most(part, 'app')}\"", True)
    if true_size is not None:
        add(lambda r: r["stretched"], lambda part:
            f"THE APP HAS THE WRONG SIZE, at the end {part[-1]['app_size'][0]:.0f} x {part[-1]['app_size'][1]:.0f} mm "
            f"instead of about {true_size[0]:.0f} x {true_size[1]:.0f} mm" if part[-1]["app_size"] else None, True)
    for key, name in (("tracking", "ARKit's tracking"), ("shows", "The app's picture")):
        for i in range(1, len(rows)):
            if rows[i][key] != rows[i - 1][key]:
                found.append((i, i, f"{name}: {rows[i - 1][key]} -> {rows[i][key]}", False))
    return sorted(found, key=lambda e: (e[0], -e[1]))


def most(rows, key):
    values = [r[key] for r in rows]
    return max(set(values), key=values.count)


def summary(rows, true_size):
    lines = []
    count = len(rows)
    whole = [r for r in rows if r["sheet"] == "whole"]
    lines.append(f"- The network saw the whole sheet in {len(whole)} of {count} looks, part of it in "
                 f"{sum(r['sheet'] == 'partly' for r in rows)}, a hand at it in {sum(r['touches'] for r in rows)}.")
    if rows[0]["app"] is None:
        return lines + ["- The clip has no data from the app, so there is nothing to compare with."]
    flat = [r for r in rows if r["flat"]]
    if flat:
        gaps = np.array([r["gap"] for r in flat])
        lines.append(f"- Where both had a page ({len(flat)} looks): typically {np.median(gaps):.1f} mm apart, "
                     f"95% under {np.percentile(gaps, 95):.0f} mm, at most {gaps.max():.0f} mm.")
        lines.append(f"- The app was off by more than {OFF} mm in {(gaps > OFF).sum()} of them ({(gaps > OFF).mean():.0%}).")
        lines.append(f"- The sheet measures about {true_size[0]:.0f} x {true_size[1]:.0f} mm by the network's corners.")
        app_size = np.median([r["app_size"] for r in flat], 0)
        if (true_size - app_size).max() > 4 and (true_size - app_size).min() > -2 and app_size.max() < true_size.max():
            lines.append(f"- The app has {app_size[0]:.0f} x {app_size[1]:.0f} mm. On a thick pad the network counts "
                         "the pad's side as paper, so the app is probably right about the size.")
    helped = [r for r in whole if r["app"] in ("no page", "searching") or r["off"]]
    lines.append(f"- The network could have helped the app in {len(helped)} of {count} looks ({len(helped) / count:.0%}): "
                 "it saw the sheet while the app had no page or was off.")
    return lines


def draw(picture, drawing, text):
    picture = picture.copy()
    hand = drawing["hand"] > 0
    picture[hand] = (picture[hand] * 0.6 + np.array(GREEN) * 0.4).astype(np.uint8)
    for corners, colour in ((drawing["app"], BLUE), (drawing["sheet"], RED)):
        if corners is not None and np.abs(corners).max() < 1e5:
            cv2.polylines(picture, [np.round(corners).astype(np.int32)], True, colour, 6, cv2.LINE_AA)
    cv2.rectangle(picture, (0, 0), (picture.shape[1], 84), (0, 0, 0), -1)
    cv2.putText(picture, text, (20, 60), cv2.FONT_HERSHEY_SIMPLEX, 1.7, (255, 255, 255), 4, cv2.LINE_AA)
    return cv2.resize(picture, (960, picture.shape[0] * 960 // picture.shape[1]), interpolation=cv2.INTER_AREA)


def caption(row):
    text = f"{row['time']:.1f} s  sheet: {row['sheet']}"
    if row["app"]:
        text += f"  app: {row['app']}"
    if row["flat"]:
        text += f"  {row['gap']:.0f} mm apart"
    return text


def telling(rows, happened, wanted=9):
    """The looks worth a picture: the worst moment of each problem, then an even spread."""
    picks = []
    for a, b, _, matters in sorted(happened, key=lambda e: e[0] - e[1]):
        if matters:
            picks.append(max(range(a, b + 1), key=lambda i: rows[i]["gap"] if rows[i]["flat"] else 0))
    picks = list(dict.fromkeys(picks))[:wanted - 3]
    for i in np.linspace(0, len(rows) - 1, 4 * wanted).astype(int)[np.argsort(np.arange(4 * wanted) * 7 % (4 * wanted))]:
        if len(picks) >= wanted:
            break
        if all(abs(i - p) > len(rows) // 20 for p in picks):
            picks.append(int(i))
    return sorted(picks)


def pictures_of(path):
    film = cv2.VideoCapture(str(path))
    film.set(cv2.CAP_PROP_ORIENTATION_AUTO, 0)  # The app's data belongs to the picture as the camera saw it.
    index = 0
    while True:
        worked, picture = film.read()
        if not worked:
            return
        yield index, film.get(cv2.CAP_PROP_POS_MSEC) / 1000, picture
        index += 1


def label(vision, path, every, with_video):
    begun = time.time()
    data = clip_data(path)
    known = data["pictures"] if data else None
    vision.forget()
    folder = path.with_name(path.stem + " labels")
    folder.mkdir(exist_ok=True)
    rows, drawings = [], []
    total = len(known) if known else int(cv2.VideoCapture(str(path)).get(cv2.CAP_PROP_FRAME_COUNT))
    for index, seconds, picture in pictures_of(path):
        if index % every or known and index >= len(known):
            continue
        told = known[index] if known else None
        row, drawing = look_at(vision, cv2.cvtColor(picture, cv2.COLOR_BGR2RGB), told)
        row["picture"], row["time"] = index, told["time"] if told else seconds
        rows.append(row)
        drawing["hand"] = np.packbits(drawing["hand"])  # Small enough to keep for the whole clip.
        drawings.append(drawing)
        print(f"\r{path.name}: {index + 1} of {total} pictures", end="", flush=True)
    print()
    if not rows:
        print(f"{path.name} can't be read as a video.")
        return False

    true_size = finish(rows)
    happened = events(rows, true_size)
    lines = [f"# {path.name}", "", f"{data['device'] if data else 'No data from the app'}, "
             f"{rows[-1]['time']:.0f} seconds, {len(rows)} looks", "", "## In short", "", *summary(rows, true_size),
             "", "## What happened", ""]
    for a, b, text, _ in happened:
        end = f" to {rows[b]['time']:.1f}" if b > a else ""
        lines.append(f"- {rows[a]['time']:.1f}{end} s: {text}")
    lines += ["", f"Labelled by Magic Touch and Hand Landmarker (MediaPipe). Distances are between the network's corners "
              f"and the app's, on the table. The network itself can be a few millimetres off."]
    (folder / "timeline.md").write_text("\n".join(lines) + "\n", encoding="utf-8")

    with open(folder / "looks.csv", "w", newline="", encoding="utf-8") as file:
        table = csv.writer(file)
        table.writerow(["picture", "seconds", "sheet", "fit", "hands", "hand covers", "hand at sheet", "app status",
                        "app picture", "arkit", "gap mm", "counts", "sheet mm/s", "phone mm/s",
                        *(f"{n}{axis}" for n in range(1, 5) for axis in "xy")])
        for r, d in zip(rows, drawings):
            corners = [] if d["sheet"] is None else [f"{v:.1f}" for v in d["sheet"].ravel()]
            table.writerow([r["picture"], f"{r['time']:.2f}", r["sheet"], number(r["fit"], 2), r["hands"],
                            f"{r['covered']:.3f}", r["touches"], r["app"], r["shows"], r["tracking"],
                            number(r["gap"], 1), r["flat"], f"{r['sheet_speed']:.0f}", f"{r['phone']:.0f}", *corners])

    wanted = set(telling(rows, happened))
    looks = {r["picture"]: i for i, r in enumerate(rows)}
    tiles, film = [], None
    for index, _, picture in pictures_of(path):
        i = looks.get(index)
        if i is None or not with_video and i not in wanted:
            continue
        size = picture.shape[0] * picture.shape[1]
        drawing = {**drawings[i], "hand": np.unpackbits(drawings[i]["hand"], count=size).reshape(picture.shape[:2])}
        drawn = draw(picture, drawing, caption(rows[i]))
        if i in wanted:
            tiles.append(drawn)
        if with_video:
            if film is None:
                speed = len(rows) / max(1, rows[-1]["time"] - rows[0]["time"])
                film = cv2.VideoWriter(str(folder / "labelled.mp4"), cv2.VideoWriter_fourcc(*"mp4v"), speed, drawn.shape[1::-1])
            film.write(drawn)
    if film is not None:
        film.release()
    while len(tiles) % 3:
        tiles.append(np.zeros_like(tiles[0]))
    sheet = np.vstack([np.hstack(tiles[i:i + 3]) for i in range(0, len(tiles), 3)])
    # imwrite can't handle every folder name on Windows.
    (folder / "moments.jpg").write_bytes(cv2.imencode(".jpg", sheet, [cv2.IMWRITE_JPEG_QUALITY, 82])[1].tobytes())
    print("\n".join(summary(rows, true_size)))
    print(f"Done in {time.time() - begun:.0f} seconds: {folder}\n")
    return True


def number(value, digits):
    return "" if value is None else f"{value:.{digits}f}"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Labels test clips with neural networks.")
    parser.add_argument("clips", nargs="+", type=Path)
    parser.add_argument("--every", type=int, default=2, help="look at every n-th picture (2 is about 5 a second)")
    parser.add_argument("--video", action="store_true", help="also write the clip with the labels drawn in")
    options = parser.parse_args()
    vision = PageVision()
    worked = [label(vision, clip.resolve(), max(1, options.every), options.video) for clip in options.clips]
    vision.close()
    sys.exit(0 if all(worked) else 1)
