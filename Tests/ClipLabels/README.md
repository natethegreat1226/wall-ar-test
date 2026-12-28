# Clip labels

Two small neural networks watch a test clip on your own PC and write down what
happens in it: where the sheet is, when a hand touches it, when it moves, and how
far the app was off. It costs nothing to run, and the clip stays on the PC.

## On Windows

1. Install Python 3.11 or newer (3.13 is tested) from https://www.python.org/downloads/ (once).
2. Unpack this folder anywhere.
3. Drag one or more test clips onto `Label clips.bat`. The first time, it downloads
   about 200 MB.
4. A folder with the clip's name and "labels" appears next to the clip. Send
   `timeline.md` and `moments.jpg` from it.

## What it uses

| Part | Method |
|---|---|
| Outline of the sheet and the hand | Magic Touch, a convolutional neural network (MediaPipe, 6 MB) |
| Finding hands and fingertips | Hand Landmarker, convolutional neural networks (MediaPipe, 8 MB) |
| Four straight sides from the outline | Line fitting that ignores outliers (Huber) |
| Millimetres | The camera's place, lens and table from the app's own data in the clip |

Nothing is trained here. Both networks are used as Google publishes them.

## What to keep in mind

- The network finds the sheet without knowing what the app thought. Only the
  millimetres use the app's data, for the camera and the table's height.
- On a thick pad the network also counts the pad's side, about 1 cm. That's why
  "off" starts at 15 mm.
- It can't tell which way up the sheet is, so a picture turned by 180 degrees goes
  unnoticed.
- A sheet that is lifted or bent is left out of the millimetres.

## How good it is

150 public recordings (SmartDoc 2015, sheets on five tables), 8 pictures of each.
The numbers are recordings where the worst corner is typically under 3 mm. The
app's math is version 16, which was told roughly where the sheet is and followed
every second picture. The network had to find the sheet by itself.

| Table | Network | App's math |
|---|---|---|
| 1 to 3, plain | 87 of 90 | 88 of 90 |
| 4, pale and slanted | 23 of 30 | 22 of 30 |
| 5, stacked sheets with pens and a cable on them | 0 of 30 | 13 of 30 |

On table 5 a cable crosses the sheet, and the network takes the part on one side
of the cable for the whole sheet.

`python score_public.py` scores the network on public recordings with known corners.
`python label_clips.py clip.mp4 --video` also writes the clip with the labels drawn in.
