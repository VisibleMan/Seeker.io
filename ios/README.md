# Rysteria for iOS (native)

The game code of `rrolf/Client` compiled natively (flag `RR_NATIVE`), drawn with CoreGraphics
(`rrolf/Client/Renderer/CoreGraphics.c`); no web view for the game. The app (Swift) gives the game what the
browser gave it: the websocket, storage, text boxes, the login page, the phone's safe area
(`rrolf/Client/Native/Host.h` is the list).

```sh
brew install xcodegen
./build-core.sh simulator      # the game code as a static library (device: ./build-core.sh device)
xcodegen && open Rysteria.xcodeproj
```

* `Rysteria/App.swift` the app, landscape, full screen
* `Rysteria/GameView.swift` shows a frame per screen refresh, touches go to the game
* `Rysteria/Host.swift` the table the game code calls (socket, storage, text boxes, pages)
* `Rysteria/Auth.swift` the stored login, the session check, the login page of the site in a web view (Apple /
  Google / Discord sheets as before)
* Test without a finger (Simulator, Debug build): `SIMCTL_CHILD_RYS_TAPS="9:596,160" xcrun simctl launch ...`
  presses the game at those points (seconds:x,y in points)
* `rrolf/Client/Native/harness.c`: draws frames to PNG files on the Mac, no phone needed
  (`cmake -S rrolf/Client -B /tmp/nat -DRR_NATIVE=1 -DRR_NATIVE_HARNESS=1 && cmake --build /tmp/nat`)

Parshwaznia (gardn, C++) is not ported yet.
