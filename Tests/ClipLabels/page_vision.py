"""Finds a sheet of paper and hands in single pictures, with two small neural networks.

Both are ready-made convolutional networks from Google's MediaPipe (Apache 2.0):
Magic Touch outlines whatever is under a point, and Hand Landmarker finds hands.
Nothing here knows what the iPhone app thought, so the two can be compared.
"""
import urllib.request
from dataclasses import dataclass, field
from pathlib import Path

import cv2
import numpy as np

MODELS = Path(__file__).parent / "models"
ADDRESS = "https://storage.googleapis.com/mediapipe-models/"
FILES = {
    "magic_touch.tflite": "interactive_segmenter/magic_touch/float32/1/magic_touch.tflite",
    "hand_landmarker.task": "hand_landmarker/hand_landmarker/float16/1/hand_landmarker.task",
}
SIZE = 512  # Magic Touch looks at pictures of 512 x 512.
FINGERTIPS = [4, 8, 12, 16, 20]


def model(name):
    """The path of a model. It is downloaded the first time."""
    path = MODELS / name
    if not path.exists():
        MODELS.mkdir(exist_ok=True)
        print(f"Downloading {name} (only the first time) ...", flush=True)
        part = path.with_suffix(".part")
        urllib.request.urlretrieve(ADDRESS + FILES[name], part)
        part.rename(path)
    return path


@dataclass
class Sheet:
    corners: np.ndarray  # 4 x 2, in pixels, clockwise as seen in the picture.
    mask: np.ndarray  # The part of the sheet that can be seen.
    fit: float  # How well four straight sides describe it, 0 to 1.
    is_cut: bool  # Whether it reaches out of the picture.


@dataclass
class Look:
    sheet: Sheet | None
    hands: list = field(default_factory=list)  # 21 x 2 points for each hand.
    hand_mask: np.ndarray | None = None


class Outliner:
    """Magic Touch: the outline of the thing under a point."""

    def __init__(self):
        from ai_edge_litert.interpreter import Interpreter

        self.network = Interpreter(str(model("magic_touch.tflite")), num_threads=4)
        self.network.allocate_tensors()
        self.input = self.network.get_input_details()[0]["index"]
        self.output = self.network.get_output_details()[0]["index"]

    def mask(self, rgb, points):
        small = cv2.resize(rgb, (SIZE, SIZE), interpolation=cv2.INTER_AREA).astype(np.float32) / 255
        touch = np.zeros((SIZE, SIZE), np.float32)
        scale = np.array([SIZE / rgb.shape[1], SIZE / rgb.shape[0]])
        for point in points:
            cv2.circle(touch, [int(v) for v in np.asarray(point) * scale], 6, 1, -1)
        self.network.set_tensor(self.input, np.dstack([small, touch])[None])
        self.network.invoke()
        return self.network.get_tensor(self.output)[0, ..., -1]


def meeting_point(a, b):
    """Where two lines (vx, vy, x, y) cross."""
    matrix = np.array([[a[0], -b[0]], [a[1], -b[1]]])
    if abs(np.linalg.det(matrix)) < 0.05:
        return None
    t = np.linalg.solve(matrix, [b[2] - a[2], b[3] - a[3]])[0]
    return np.array([a[2] + t * a[0], a[3] + t * a[1]])


def four_sides(points):
    """The four-sided shape around an outline that adds the least area.

    Sides are taken away one by one and their neighbours made longer, so a
    corner that a hand covers comes back.
    """
    hull = cv2.convexHull(points.astype(np.float32))
    shape = cv2.approxPolyDP(hull, 0.004 * cv2.arcLength(hull, True), True)[:, 0].astype(float)
    while len(shape) > 4:
        best = None
        for i in range(len(shape)):
            before, a, b, after = (shape[(i + k) % len(shape)] for k in (-1, 0, 1, 2))
            corner = meeting_point([*(a - before), *a], [*(after - b), *b]) if min(
                np.linalg.norm(a - before), np.linalg.norm(after - b)) > 0 else None
            if corner is None or np.dot(corner - a, a - before) < 0 or np.dot(corner - b, b - after) < 0:
                continue
            added = abs(np.cross(np.append(b - a, 0), np.append(corner - a, 0))[2]) / 2
            if best is None or added < best[0]:
                best = added, i, corner
        if best is None:
            return None
        _, i, corner = best
        shape[i] = corner
        shape = np.delete(shape, (i + 1) % len(shape), axis=0)
    return shape if len(shape) == 4 else None


def straight_sides(outline, corners, usable):
    """Lays a line along each side, without the bits next to hands or the picture's edge."""
    lines = []
    for i in range(4):
        a, b = corners[i], corners[(i + 1) % 4]
        length = np.linalg.norm(b - a)
        if length < 10:
            return None
        along = (outline - a) @ (b - a) / length
        across = np.abs((outline - a) @ np.array([a[1] - b[1], b[0] - a[0]])) / length
        near = usable & (across < 0.03 * length + 3) & (along > 0.06 * length) & (along < 0.94 * length)
        if near.sum() < 0.12 * length:
            lines.append([*(b - a) / length, *a])  # Too little to see: keep the rough side.
        else:
            lines.append(cv2.fitLine(outline[near].astype(np.float32), cv2.DIST_HUBER, 0, 0.01, 0.01).ravel())
    found = [meeting_point(lines[i - 1], lines[i]) for i in range(4)]
    return None if any(c is None for c in found) else np.array(found)


class PageVision:
    def __init__(self):
        import mediapipe as mp
        from mediapipe.tasks.python import BaseOptions, vision

        self.mp = mp
        self.outliner = Outliner()
        # The file is handed over as bytes: on Windows, paths with accents fail otherwise.
        self.hand_finder = vision.HandLandmarker.create_from_options(vision.HandLandmarkerOptions(
            base_options=BaseOptions(model_asset_buffer=model("hand_landmarker.task").read_bytes()),
            num_hands=2, min_hand_detection_confidence=0.4))
        self.forget()

    def forget(self):
        """Starts afresh, for another clip."""
        self.touch = None  # A point on the sheet in the last picture.
        self.size = None  # The sheet's area in the last picture.
        self.seen = None  # What could be seen of the sheet in the last picture.
        self.misses = 0

    def close(self):
        self.hand_finder.close()

    def look(self, rgb):
        height, width = rgb.shape[:2]
        frame = np.array([width, height])
        small = cv2.resize(rgb, (width // 2, height // 2), interpolation=cv2.INTER_AREA)
        seen = self.hand_finder.detect(self.mp.Image(image_format=self.mp.ImageFormat.SRGB, data=small))
        hands = [np.array([[p.x, p.y] for p in hand]) * frame for hand in seen.hand_landmarks]
        hand_mask = self.hands_outline(rgb, hands, self.seen)

        sheet = None
        if self.touch is not None:
            sheet = self.sheet_at(rgb, self.touch, hand_mask)
            if sheet and self.size and not 0.6 < cv2.contourArea(sheet.corners.astype(np.float32)) / self.size < 1.6:
                sheet = None
        if sheet is None:
            sheet = self.search(rgb, hand_mask)
        if sheet is None:
            self.misses += 1
            if self.misses > 5:
                self.forget()
        else:
            self.misses = 0
            self.size = cv2.contourArea(sheet.corners.astype(np.float32))
            self.seen = sheet.mask
            self.touch = self.safest_point(sheet.mask)
        return Look(sheet, hands, hand_mask)

    def hands_outline(self, rgb, hands, sheet_before):
        """The hands with their arms, as far as they can be seen."""
        height, width = rgb.shape[:2]
        mask = np.zeros((height, width), np.uint8)
        for hand in hands:
            fingers = np.zeros((height, width), np.uint8)
            hull = cv2.convexHull(np.round(hand).astype(np.int32))
            cv2.fillPoly(fingers, [hull], 1)
            # The middle of the palm, between the wrist and the knuckles.
            found = self.outliner.mask(rgb, [hand[[0, 5, 9, 17]].mean(0)]) > 0.5
            found = cv2.resize(found.astype(np.uint8), (width, height), interpolation=cv2.INTER_NEAREST)
            # Only the parts that the hand touches.
            count, pieces = cv2.connectedComponents(found)
            touched = np.bincount(pieces[fingers > 0], minlength=count) > 0.05 * fingers.sum()
            touched[0] = False
            found = touched[pieces].astype(np.uint8)
            # Sometimes the sheet comes along with the hand. Then the fingers alone must do.
            took_sheet = sheet_before is not None and (found & sheet_before).sum() > 0.5 * sheet_before.sum()
            if took_sheet or found.mean() > 0.4 or found.sum() < 0.3 * fingers.sum():
                found = cv2.dilate(fingers, np.ones((31, 31), np.uint8))
            mask |= found
        return mask

    @staticmethod
    def safest_point(mask):
        """The point of the sheet that is farthest from its edges."""
        padded = cv2.copyMakeBorder(mask[::4, ::4], 1, 1, 1, 1, cv2.BORDER_CONSTANT)
        return (np.array(cv2.minMaxLoc(cv2.distanceTransform(padded, cv2.DIST_L2, 3))[3]) - 1) * 4.0

    def search(self, rgb, hand_mask):
        """Touches the picture in many places and takes the thing most like a sheet of paper."""
        height, width = rgb.shape[:2]
        brightness = cv2.resize(rgb, (width // 4, height // 4), interpolation=cv2.INTER_AREA)
        best, tried = None, np.zeros((height, width), bool)
        for y in np.linspace(0.14, 0.86, 5):
            for x in np.linspace(0.12, 0.88, 6):
                point = np.array([x * width, y * height])
                if tried[int(point[1]), int(point[0])] or hand_mask[int(point[1]), int(point[0])]:
                    continue
                sheet = self.sheet_at(rgb, point, hand_mask, is_rough=True)
                if sheet is None:
                    continue
                if not sheet.is_cut:  # A table goes on beyond the picture, and the sheet lies on it.
                    tried |= sheet.mask > 0
                inside = sheet.mask[::4, ::4][:brightness.shape[0], :brightness.shape[1]] > 0
                colour = np.median(brightness[inside], axis=0)
                whiteness = colour.min() / max(1, np.percentile(brightness, 90))
                greyness = 1 - (colour.max() - colour.min()) / max(1, colour.max())
                middle = np.linalg.norm(sheet.corners.mean(0) / [width, height] - 0.5)
                area = inside.mean()
                score = sheet.fit * min(1, whiteness) * greyness ** 2 * (1 - 0.8 * middle) * min(1, area / 0.06) ** 0.5
                if sheet.is_cut:  # Walls and tables look like this. A known sheet may leave the picture, though.
                    continue
                if score > 0.35 and (best is None or score > best[0]):
                    best = score, sheet
        if best is None:
            return None
        return self.sheet_at(rgb, self.safest_point(best[1].mask), hand_mask) or best[1]

    def sheet_at(self, rgb, point, hand_mask, is_rough=False):
        height, width = rgb.shape[:2]
        rough = cv2.resize(self.outliner.mask(rgb, [point]), (width, height))
        sheet = self.shape_of(rough, hand_mask)
        if sheet is None or is_rough:
            return sheet
        # A second, closer look makes the corners more exact.
        low, high = sheet.corners.min(0), sheet.corners.max(0)
        margin = 0.18 * (high - low).max()
        x0, y0 = np.maximum(0, low - margin).astype(int)
        x1, y1 = np.minimum([width, height], high + margin).astype(int)
        if (x1 - x0) * (y1 - y0) > 0.7 * width * height or min(x1 - x0, y1 - y0) < 40:
            return sheet
        inside = self.safest_point(sheet.mask) - [x0, y0]
        part = cv2.resize(self.outliner.mask(rgb[y0:y1, x0:x1], [inside]), (int(x1 - x0), int(y1 - y0)))
        full = np.zeros((height, width), np.float32)
        full[y0:y1, x0:x1] = part
        closer = self.shape_of(full, hand_mask)
        return closer if closer and closer.fit > sheet.fit - 0.05 else sheet

    @staticmethod
    def shape_of(strength, hand_mask):
        height, width = strength.shape
        mask = ((strength > 0.5) & (hand_mask == 0)).astype(np.uint8)
        outlines = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_NONE)[0]
        if not outlines:
            return None
        outline = max(outlines, key=cv2.contourArea)[:, 0].astype(float)
        area = cv2.contourArea(outline.astype(np.float32))
        if not 0.006 < area / (width * height) < 0.85:
            return None
        rough = four_sides(outline)
        if rough is None:
            return None
        border = 4
        at_edge = ((outline < border) | (outline > np.array([width, height]) - 1 - border)).any(1)
        near_hand = cv2.dilate(hand_mask, np.ones((25, 25), np.uint8)) > 0
        by_hand = near_hand[outline[:, 1].astype(int), outline[:, 0].astype(int)]
        corners = straight_sides(outline, rough, ~at_edge & ~by_hand)
        if corners is None or not cv2.isContourConvex(corners.astype(np.float32)):
            return None

        # How much the four-sided shape and the outline agree, where no hand is in the way.
        only = np.zeros((height, width), np.uint8)
        cv2.fillPoly(only, [np.round(outline).astype(np.int32)], 1)
        shape = np.zeros((height, width), np.uint8)
        if np.abs(corners).max() > 4 * width:
            return None
        cv2.fillPoly(shape, [np.round(corners).astype(np.int32)], 1)
        free = near_hand[::2, ::2] == 0
        a, b = only[::2, ::2] > 0, shape[::2, ::2] > 0
        together = (a & b & free).sum() / max(1, ((a | b) & free).sum())
        if together < 0.86:
            return None
        if cv2.contourArea(corners.astype(np.float32), True) < 0:
            corners = corners[::-1]
        return Sheet(corners, only, float(together), bool(at_edge.mean() > 0.02))
