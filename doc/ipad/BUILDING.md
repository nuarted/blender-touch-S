# Building -=S=- for iPad from source

This is for developers. Testers should install the ready-made app instead: see
[INSTALL.md](INSTALL.md).

The build is Blender 5.3's own CMake build, cross-compiled for iPadOS with Xcode. It is long (the
first build takes over an hour on an M-series Mac) and large (about 26 GB of build files).

## What you need

- A Mac with Apple silicon. The beta was built on macOS 27.2 with **Xcode 27.2** (iOS SDK 27.2).
  Older Xcode versions may work but are untested.
- **CMake 4.x** (the beta used 4.4.5), from [cmake.org](https://cmake.org/download/) or Homebrew.
- **Git** and **Git LFS**.
- About **60 GB** of free disk space (source, libraries and build files).
- An Apple ID. A free one works; with a paid Apple Developer account the app's signing lasts a
  year.
- An iPad on iPadOS 16 or later, connected by cable, with Developer Mode on.

## 1. Get the source

```bash
git clone https://github.com/arshlevon/-S-.git
```

```bash
cd -- -S-
```

(The `--` stops the shell reading the folder name `-S-` as an option.)

## 2. Get the libraries

Two sets of prebuilt libraries go into `lib/`:

- **macOS libraries** (`lib/macos_arm64`), Blender's own. The build uses them to compile its
  host tools (makesdna, makesrna, shader_tool and others) and Python. Blender's update script
  fetches them:

  ```bash
  make update
  ```

- **iOS libraries** (`lib/ios_arm64`, about 1.3 GB unpacked), built for this port. Download
  `lib-ios_arm64.tar.xz` from the [latest release](https://github.com/arshlevon/-S-/releases/latest)
  and unpack it into `lib/`:

  ```bash
  tar -xJf ~/Downloads/lib-ios_arm64.tar.xz -C lib
  ```

  To build them yourself instead, see Blender's dependency build
  (`build_files/build_environment`), run as `make deps ios`; it takes several hours.

## 3. Configure

In this tree, `APPLE_TARGET_DEVICE` defaults to `ios`, so a plain Xcode configure targets the
iPad:

```bash
cmake -S . -B ../build_ios -G Xcode -DCMAKE_BUILD_TYPE=Release
```

## 4. Build and sign

Replace `YOURTEAMID` with your Apple team ID (Xcode > Settings > Accounts shows it), and
`com.yourname.s` with a bundle identifier of your own:

```bash
xcodebuild -project ../build_ios/Blender.xcodeproj -target install -configuration Release -sdk iphoneos -allowProvisioningUpdates -allowProvisioningDeviceRegistration DEVELOPMENT_TEAM=YOURTEAMID CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" PRODUCT_BUNDLE_IDENTIFIER=com.yourname.s build
```

The app is then at `../build_ios/bin/Release/Blender.app`.

The install step copies Blender's data (`Assets`) into the bundle after Xcode signed it, so the
bundle must be signed again, every nested binary included (Python's extension modules are loose
`.so` files under `Assets`). With your "Apple Development" identity:

```bash
APP=../build_ios/bin/Release/Blender.app
codesign -d --entitlements - --xml "$APP" > /tmp/s-entitlements.plist
find "$APP" -type f \( -name '*.so' -o -name '*.dylib' \) -exec codesign -f -s "Apple Development" --timestamp=none {} \;
codesign -f -s "Apple Development" --timestamp=none --entitlements /tmp/s-entitlements.plist --generate-entitlement-der "$APP"
codesign --verify --deep --strict "$APP"
```

## 5. Install on the iPad

```bash
xcrun devicectl list devices
```

```bash
xcrun devicectl device install app --device <your-iPad-id> ../build_ios/bin/Release/Blender.app
```

When the app's signing expires, repeat steps 4 and 5.

## Making an .ipa for others

`release/ios/tools/package_ipa.sh` turns a built app into an unsigned `.ipa` (no signature, no
provisioning profile, nothing naming the builder), the same way the beta's download was made:

```bash
zsh release/ios/tools/package_ipa.sh ../build_ios/bin/Release/Blender.app ~/Desktop/S.ipa
```

## Notes

- These steps are the ones used for the beta on one Mac. A fresh checkout on another Mac has not
  been tried yet; if a step fails, please [open an issue](https://github.com/arshlevon/-S-/issues)
  with the error.
- The host tools build inside the iOS build (a `build_darwin_tools` folder in the build
  directory), from `lib/macos_arm64`.
