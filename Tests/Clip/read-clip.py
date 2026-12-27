"""Takes the tracking data out of a test clip: read-clip.py <clip.mp4> <data.json>"""
import json
import struct
import sys

with open(sys.argv[1], "rb") as file:
    while header := file.read(8):
        size, kind = struct.unpack(">I4s", header)
        skip = 8
        if size == 1:  # A very large part has its length after the type.
            size = struct.unpack(">Q", file.read(8))[0]
            skip = 16
        body_size = size - skip
        if kind == b"uuid" and file.read(16) == b"TraceOverlayClip":
            data = json.loads(file.read(body_size - 16))
            break
        file.seek(body_size - (16 if kind == b"uuid" else 0), 1)
    else:
        sys.exit("There is no tracking data in this file.")

with open(sys.argv[2], "w") as output:
    json.dump(data, output)
print(len(data["pictures"]), "pictures,", data["device"])
