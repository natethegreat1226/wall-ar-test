# Wall AR Test

A small iPhone app that does one thing: it pins a picture to a wall with ARKit,
the AR system built into the iPhone. It exists to answer one question. Does
ARKit hold a picture on a wall better than the Trace Overlay web app?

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

## Do the test

Use the same wall as in the web app, and the same light.

1. Aim at the wall and step slowly to the side until it says **Wall found**.
2. Tap **Place here**.
3. Hold a ruler against the grid. Every square should be 10 cm.
4. Aim the crosshair at the corner of a light switch and tap **Mark spot**. A
   small green dot appears there. If the picture hides the corner, lower the
   opacity.
5. Walk around, look away, and come back. Aim at the real switch corner again,
   not at the green dot, and tap **Check drift**. Do this about five times,
   from different places.
6. Tap **Copy report** and paste it into the project chat.

## The code

| File | What it does |
| --- | --- |
| `App/ContentView.swift` | The screen: buttons, sliders and instructions |
| `App/WallSession.swift` | Runs ARKit, pins the picture, measures drift |
| `App/PictureGeometry.swift` | The maths for placing a flat picture |
| `App/TestPicture.swift` | The test grid, and reading photos |
| `App/TestReport.swift` | Turns a test into text |
| `Tests/Logic/main.swift` | Checks the maths and the report without an iPhone |
| `project.yml` | App settings. XcodeGen makes the Xcode project from it |
| `.github/workflows/build.yml` | Builds the app on a Mac at GitHub |

A push to `main` that changes the app starts a build. Builds use the free
monthly Mac time of a private repository, so group changes together.
