# Third-party software and media

The licence texts are inside the app, except for the two missing sets named here, in `Porthole.app/Contents/Resources/licences`. `scripts/bundle.sh` puts them there: from `licences/` in this repository, from the Swift packages it builds with, and for livekit-server from the source of every Go module that `scripts/build-livekit.sh` links into it. Two sets of texts are still missing, because the published builds do not include them: those of the Rust libraries inside the LiveKit FFI, and those of the small JavaScript libraries inside livekit-client.

- **LiveKit Swift SDK** (`client-sdk-swift`, pinned in `Package.resolved`), Apache License 2.0, https://github.com/livekit/client-sdk-swift. It includes nanopb, zlib License, https://github.com/nanopb/nanopb
- **livekit-client** 2.23.0 (`web/livekit-client.umd.min.js`, unmodified build from npm), Apache License 2.0, https://github.com/livekit/client-sdk-js
- **livekit-server** (not in this repository; `scripts/bundle.sh` copies it into the app from your Homebrew install, and release builds compile it from source with `scripts/build-livekit.sh`, which pins the version), Apache License 2.0, https://github.com/livekit/livekit. A server from Homebrew comes without the licence texts of its Go modules, so `scripts/package.sh` refuses to package an app that has one
- **LiveKit WebRTC** (`LiveKitWebRTC.framework`, a prebuilt WebRTC from `webrtc-xcframework`, pinned in `Package.resolved`, copied into the app), BSD 3-Clause License and the licences of the libraries WebRTC includes, https://github.com/livekit/webrtc-xcframework and https://webrtc.org/support/license. `licences/webrtc.md` is the list LiveKit publishes with its own WebRTC build from the same `m150_release` branch (`webrtc-a6e4448` in https://github.com/livekit/rust-sdks), without the sections for FFmpeg and OpenH264, which the framework in the app does not contain. Its first line names the WebRTC version, and `scripts/check-bundle.sh` compares that with `Package.resolved`
- **LiveKit FFI** (`RustLiveKitFFI.framework`, from `livekit-ffi-xcframework`, pinned in `Package.resolved`, copied into the app), Apache License 2.0, https://github.com/livekit/rust-sdks

## Media in the demo video

- **Big Buck Bunny** (a short section plays inside `docs/video/porthole-demo.mp4`), © Blender Foundation, Creative Commons Attribution 3.0, https://peach.blender.org
