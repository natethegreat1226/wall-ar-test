"""Takes the app's own data out of a test clip, and works out what it showed."""
import json
import struct
from dataclasses import dataclass

import numpy as np


def clip_data(path):
    """The data the app put into the video file, or None."""
    with open(path, "rb") as file:
        while len(header := file.read(8)) == 8:
            size, kind = struct.unpack(">I4s", header)
            skip = 8
            if size == 1:  # A very large part has its length after the type.
                size, skip = struct.unpack(">Q", file.read(8))[0], 16
            if size < skip:
                return None
            start = file.tell()
            if kind == b"uuid" and file.read(16) == b"TraceOverlayClip":
                return json.loads(file.read(size - skip - 16))
            file.seek(start + size - skip)
    return None


def matrix(numbers):
    return np.array(numbers, float).reshape(4, 4).T


@dataclass
class Camera:
    place: np.ndarray  # From the camera to the room.
    lens: list

    def pixels(self, points):
        """Where points of the room are in the picture, or None behind the camera."""
        seen = np.linalg.inv(self.place) @ np.vstack([points.T, np.ones(len(points))])
        if (seen[2] > -0.01).any():
            return None
        fx, fy, cx, cy = self.lens
        return np.stack([cx - fx * seen[0] / seen[2], cy + fy * seen[1] / seen[2]], 1)

    def on_plane(self, pixels, point, normal):
        """Where the lines of sight through pixels meet a plane of the room."""
        fx, fy, cx, cy = self.lens
        rays = np.stack([(pixels[:, 0] - cx) / fx, (cy - pixels[:, 1]) / fy, -np.ones(len(pixels))], 1)
        rays = rays @ self.place[:3, :3].T
        eye = self.place[:3, 3]
        slope = rays @ normal
        if (np.abs(slope) < 1e-6).any():
            return None
        reach = (point - eye) @ normal / slope
        return None if (reach <= 0).any() else eye + rays * reach[:, None]


@dataclass
class AppPage:
    corners: np.ndarray  # 4 x 3, in metres in the room.
    normal: np.ndarray


def app_page(picture):
    """The page as the app had it, or None."""
    if not all(picture.get(key) for key in ("anchor", "board", "page")):
        return None
    board = matrix(picture["anchor"]) @ matrix(picture["board"])
    w, h = np.array(picture["page"]) / 2
    corners = (board @ np.array([[-w, h, 0, 1], [w, h, 0, 1], [w, -h, 0, 1], [-w, -h, 0, 1]]).T)[:3].T
    normal = np.cross(corners[1] - corners[0], corners[3] - corners[0])
    return AppPage(corners, normal / np.linalg.norm(normal))


def camera(picture):
    return Camera(matrix(picture["camera"]), picture["lens"])


def same_order(found, wanted):
    """Turns four corners so that they fit the wanted ones best."""
    options = [np.roll(side, turn, 0) for side in (found, found[::-1]) for turn in range(4)]
    return min(options, key=lambda o: np.linalg.norm(o - wanted, axis=1).max())
