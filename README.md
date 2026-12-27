# Wall AR Test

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
8. Open **Wall AR Test** and allow the camera.

The app stops opening after 7 days. Repeat step 5 to renew it.

## Wall mode

1. Aim at the wall and step slowly to the side until it says **Wall found**.
2. Tap **Place here**. At 60 cm wide, every square of the grid is 10 cm.

## Paper mode

1. Aim at the table and move the phone slowly to the side until it says
   **Table found**.
2. Aim at the middle of the page with all four corners in view, and tap
   **Find page**. A page that contrasts with the table is found best.
3. Move around the page. After four views from different sides the app has
   measured its exact size.

The picture stays put when a hand covers part of the page, and it follows when
the paper is moved.

## Measure drift

1. Aim the crosshair at a small real detail, such as the corner of a light
   switch or a cross drawn on the paper, and tap **Mark spot**.
2. Move around and look away. Aim at the real detail again, not at the green
   dot, and tap **Check drift**. Do this about five times.

## Developer view

**Developer** shows ARKit's points in the camera view, a 3D map of the room
(drag to turn it), live numbers, and a graph. In paper mode the page's edges
get dots: green matches, pink is hidden, grey is outside the picture.

- **Flag it** marks this moment in the report.
- **Copy report** copies text for the project chat.
- **Save data** gives a JSON file with everything that was recorded.

To film a test, use the iPhone's own screen recording.

## The code

| File | What it does |
| --- | --- |
| `App/ContentView.swift` | The screen: buttons, sliders and instructions |
| `App/DeveloperView.swift` | The developer view: map, numbers and graph |
| `App/PictureSession.swift` | Runs ARKit and holds the picture in place |
| `App/PageTracker.swift` | Finds, measures and follows the paper |
| `App/EdgeFinder.swift` | Finds the paper's edges in a camera picture |
| `App/PageSolver.swift` | Fits a page to the edges that were found |
| `App/PageDetector.swift` | First rough search, with Apple's Vision library |
| `App/PageWorker.swift` | Runs the page finding in the background |
| `App/Page.swift`, `CameraView.swift`, `PictureGeometry.swift` | The maths |
| `App/TestReport.swift` | Turns a test into text or a data file |
| `Tests/Logic` | Checks the maths and the report without an iPhone |
| `Tests/Page` | Checks the page tracking in a make-believe room |
| `Tests/Clip` | Measures the page tracking on a real recording |
| `project.yml` | App settings. XcodeGen makes the Xcode project from it |
| `.github/workflows/build.yml` | Builds the app on a Mac at GitHub |

A push to `main` that changes the app starts a build.
