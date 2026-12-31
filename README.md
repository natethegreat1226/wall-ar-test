# AR Vision

An iPhone app that holds a picture in place so you can trace it, on a wall or
on a sheet of paper. It uses ARKit, the AR system built into the iPhone, to
know where the phone is. The code that finds and follows the paper is our own.

It needs an iPhone with iOS 17 or later.

## Put it on the iPhone from a Windows PC

You need a USB cable and a free Apple account. A spare account is safer than
your main one, because its password goes into a program that Apple didn't make.

1. On the PC, install iTunes and iCloud from Apple's website, not from the
   Microsoft Store. If you have the Store versions, uninstall them first. The
   links are on [sideloadly.io](https://sideloadly.io).
2. Install Sideloadly from [sideloadly.io](https://sideloadly.io).
3. In this repository, open **Releases** and download `WallARTest.ipa` from the
   newest build.
4. Connect the iPhone with the cable, unlock it, and tap **Trust**.
5. Open Sideloadly, drag the IPA file into it, enter the Apple account, and
   press **Start**. Type the code Apple sends you if it asks for one.
6. On the iPhone, open Settings > General > VPN & Device Management, tap the
   Apple account, and tap **Trust**.
7. Open Settings > Privacy & Security > Developer Mode, turn it on, and let the
   iPhone restart. This switch only appears after step 5.
8. Open **AR Vision** and allow the camera.

The app stops opening after 7 days. Repeat step 5 to renew it.

## On a surface

A surface is a wall, a table, or anything else that's flat and stays where it is.
Choose **Surface** or **Paper** at the top of **Position**.

1. Aim at the surface and move slowly to the side until it says **Surface found**.
2. Tap **Place picture here**. At 60 cm wide, every square of the grid is 10 cm.

On a nearly bare wall ARKit can lose its place, for example when a hand comes
in. The app then holds on to details near the picture, such as a light switch or
a few strips of tape. It has to see them from two sides first, so walk past the
picture once after placing it.

## On paper

1. Aim at the table and move the phone slowly to the side until it says
   **Table found**.
2. Aim at the middle of the page with all four corners in view, and tap
   **Find page**. A page that contrasts with the table is found best.
3. Move around the page. After four views from different sides the app has
   measured its exact size.

The picture stays put when a hand covers part of the page, and it follows when
the paper is moved. While you push the paper, the picture goes along. If it was
moved further, the app searches the whole table for a sheet of the same size.

**Fit to page** (in **Position**) makes the picture as large as the page allows. On
a surface it switches to **Paper** and looks for the page.

A pad of paper works too: the app uses the top sheet, not the foot of the pad.

## While you trace

The buttons at the right hide the picture, lock it, switch the
light on, and record a time-lapse. Locked means that your fingers and the
panels can't move the picture by accident.

- **Grid** draws square fields over your photo, to copy it field by field.
  Without a photo the app shows a test grid.
- Test clips and time-lapses stay on the phone until six newer ones exist. Find them
  under **Developer**, **Report**, **Last recordings**.
- **Fingers** drag, pinch and turn the picture. On paper it moves inside the page:
  what goes over the edge is cropped.
- **Adjust** has the look: grey, lines or a few tones, the opacity, removing the
  background, and the hand mask. **Lines** come from a photo or from a drawing.
- **Hand mask** shows your hand and the pen in it in front of the picture. Apple's
  people detection hides the picture behind the hand. It doesn't know pens, so
  the app hides whatever touches the hand and has another colour than the paper.
  A shadow has the paper's colour, only darker, so the picture stays visible there.
  Black is darker than any shadow, so black pens are found too, and grey tips lie
  on the pen's line. Fingers that Apple's detection leaves out are added.
- **1, 2 and 3** enlarge the view for fine details. The camera doesn't zoom, so
  the app still sees the whole page. While the view is enlarged, your fingers
  move the view and not the picture. **0.5** changes to the wide lens, on iPhones
  that offer it for AR.
- **Position** has the choice between surface and paper, the size, turning, and
  steps of 1 mm.
- **Save surface** (in **Position**) keeps the picture and a map of the room, to
  go on with a mural another day. **Open saved** puts it back in the same place:
  stand where you stood when you saved it. The app keeps one surface.

If the picture is off, tap **Find page again** (paper) or aim and tap **Move
picture here** (surface).

## Measure drift

This test is in the **Developer** panel. It measures how far the picture
wanders, and doesn't look for the page.

1. Aim the crosshair at a small real detail, such as the corner of a light
   switch or a cross drawn on the paper, and tap **Mark spot**.
2. Move around and look away. Aim at the real detail again, not at the green
   dot, and tap **Check**. Do this about five times.
3. If the picture is off, aim at the real detail and tap **Realign**.

## Developer view

The version for the App Store has no Developer tab. It is built with
`SWIFT_ACTIVE_COMPILATION_CONDITIONS=STORE`. The first icon, a sheet of paper,
is kept in `Design/icon-paper.png`, the second in `Design/icon-goggles.png`.

**Developer** shows ARKit's points in the camera view, and either live
numbers or a 3D map of the room (drag to turn it) with a graph. In paper mode the page's edges
get dots: green matches, pink is hidden, grey is outside the picture. Red shows
the hand, and orange the pen.

- **Flag it** marks this moment in the report.
- **Test clip** records up to 30 seconds of the camera, without the picture, and
  what the app knew at every moment. Share the file, so that a problem can be
  replayed on a computer. `Tests/Clip/read-clip.py` takes the data out. The clip shows whatever the camera sees.
- **Report** copies the numbers as text, or shares them as a data file. It covers
  the whole test, is saved every ten seconds, and the last few tests are kept.

## The code

| File | What it does |
| --- | --- |
| `ContentView`, `Panels`, `DeveloperView` | The screen: buttons, panels, map and numbers |
| `PictureSession` | Runs ARKit and brings all parts together |
| `SurfaceFinder`, `SceneBoard`, `SavedWall` | Find the wall, hold the picture on it, save it |
| `PictureEntity`, `PictureLayout`, `TouchHandler` | Draw the picture, its place and size, fingers |
| `PictureFilter`, `PicturePreparer`, `TestPicture` | Styles, and loading pictures |
| `PageWorker` | Runs the page and hand finding in the background |
| `PageDetector` | First rough search for the page, with Apple's Vision library |
| `PageTracker` | Measures and follows the page |
| `WallTracker` | Keeps the picture in place with details of the wall, or with print and lines on the paper |
| `Steadier` | Turns many small measurements into calm corrections |
| `PageBend` | Finds folded corners and lifted edges, so the picture can be cropped and bent |
| `PrintMemory` | Remembers what is printed and drawn on the page, and finds the page by it when a fold or a hand hides the edges |
| `PageOutlineShape` | Remembers how the paper's edges are curled |
| `Glide` | Moves the shown picture smoothly to the page's place |
| `EdgeFinder`, `PageSolver` | Find the paper's edges, and fit a page to them |
| `PageFitter`, `PageScan` | Compare the page with a picture, and collect views from all sides to measure it |
| `ScanGuide`, `PageOutline` | The drawing that shows where to hold the phone, and the frame around the page |
| `CalmMessage` | Keeps messages on the screen long enough to read them |
| `PageSearch` | Finds the page again when it was moved |
| `PenFinder`, `PenWorker` | Find the pen in the hand, and notice when Apple's detection takes the sheet for a person |
| `ViewZoom` | Enlarges the view without zooming the camera |
| `HandMask` | Our own hand finding for iPhones without Apple's |
| `Page`, `CameraView`, `PictureGeometry`, `Transforms` | The maths |
| `HandOverlay`, `FlatMap` | The coloured mask in the developer view |
| `Feedback` | Short vibrations |
| `Coach` | Tips when it's too dark or the angle is too flat |
| `VideoRecorder`, `TestClip` | Record time-lapses and test clips |
| `TestReport`, `ReportKeeper`, `ProcessorLoad`, `RoomMap`, `EdgeMarks` | Developer view: report, saving it, map, dots on the edges |

These files are in `App`. `project.yml` has the app's settings, and XcodeGen
makes the Xcode project from it.

## Change the code from a Windows PC

Any editor works, such as Visual Studio Code with the Swift extension. Apple's
tools only run on a Mac, so GitHub builds the app:

1. Change the files in `App` and push to `main`. A build takes about 5 minutes.
2. If it fails, open **Actions**, then the red build. The lines with `error:` name
   the file and the line.
3. If it works, the new IPA is under **Releases**.

The files without ARKit or RealityKit run on the PC too, with Docker Desktop:

    docker run --rm -v "%cd%:/src" -w /src swift:6.2 Tests/run-linux.sh

(`%cd%` is for the Command Prompt. PowerShell needs `${PWD}` there.)

On the iPhone, **Developer** shows live numbers, **Test clip** records what the
app saw, and **Report** has the events. `Tests/Pen` and `Tests/Replay` run a test
clip through the code again.

## The tests

| Folder | What it checks | Where it runs |
| --- | --- | --- |
| `Tests/Logic`, `Tests/Page`, `Tests/WhiteDesk`, `Tests/Wall`, `Tests/Filters` | The maths, following a page and a wall in a make-believe room, the styles | `Tests/run-linux.sh` |
| `Tests/Mac` | Page finding with Vision, drawing, video | A Mac |
| `Tests/Screens` | Takes pictures of the screens in the iPhone simulator | A Mac |
| `Tests/Replay` | Following the page in a test clip from the app | By hand |
| `Tests/Simulator` | Many random drawing sessions: paper, table, light, hand, pushes | A few in `Tests/run-linux.sh`, more by hand |
| `Tests/PublicPages` | Following real sheets in the public SmartDoc recordings | By hand |
| `Tests/Pen` | Finding the pen in a test clip | By hand |
| `Tests/Clip`, `Tests/Mask` | Page and hand finding on other recordings | By hand |

None of them can test ARKit itself. That needs a real iPhone.

A push to `main` that changes the app starts the build at GitHub, unless the
commit's message has `[skip ci]`. The tests there are started by hand, to save
minutes: **Actions > Checks > Run workflow**.
