# MediaInfoExt

MediaInfoExt adds a **MediaInfo** submenu to the Finder context menu for individual audio and video files. Hover over the entry to see a short summary. Click a field to copy its value. Choose **Open in MediaInfo** to view the full libmediainfo report, browse the fields by track, search the report, or copy it as JSON. MediaInfoExt uses libmediainfo directly and runs without FFmpeg.

The app and Finder menu support English and German. macOS selects the interface language. Field names and values in the full report come from libmediainfo.

## Build and enable

Install Xcode and run `brew install libmediainfo`. The current build targets macOS 27 to match the Homebrew libraries on the development machine. It builds for the local architecture and packages libmediainfo, ZenLib, and their license notices in the app bundle.

```sh
xcodebuild -project MediaInfoExt.xcodeproj -scheme MediaInfoExt \
  -destination 'generic/platform=macOS' -derivedDataPath build \
  ARCHS="$(uname -m)" ONLY_ACTIVE_ARCH=NO build
open build/Build/Products/Debug/MediaInfoExt.app
```

Enable **MediaInfoExt Finder Menu** under **System Settings → General → Login Items & Extensions**. Right-click a supported file in **Movies**, **Music**, or **Downloads**, then hover over **MediaInfo**. You can also open a file from the app with **⌘O**.

The Finder summary uses the first video and audio tracks. If reading a local file takes longer than the menu can wait, the submenu still offers **Open in MediaInfo**. Reopening the context menu can show the cached result once the analysis finishes.

## Configure the Finder menu

Use the **Finder Menu** tab to choose which fields appear and add monitored folders. macOS may ask for permission when the extension first accesses a folder. Use **Grant Access…** for folders saved by older builds. If a folder becomes unavailable after a restart, open MediaInfoExt to renew the Finder extension's access.

The local ad-hoc build uses the default fields and folders. Shared settings require signing the app and Finder extension with the same Apple Developer team. Set these build settings in Xcode or pass them to `xcodebuild`. Replace `TEAMID` with your team ID.

```text
DEVELOPMENT_TEAM=TEAMID
CODE_SIGN_IDENTITY=Apple Development
MEDIAINFO_SIGNING_MODE=Team
MEDIAINFO_APP_GROUP=TEAMID.dev.mediainfoext
```

To use a custom Homebrew prefix, override `MEDIAINFO_HOMEBREW_PREFIX`. To target an earlier macOS version, build both libraries for that version and set `MACOSX_DEPLOYMENT_TARGET` accordingly.

## Add a language

Translations for the app and Finder extension are in [Localization](Localization/), with one `.json` file per language. Copy [en.json](Localization/en.json) to a file named after the new language tag, such as `fr.json` or `pt-BR.json`. Translate the JSON values, keeping the keys and placeholders such as `%lld`. The `CFBundleDisplayName` entry sets the extension name shown in System Settings.

Rebuild the app. The build converts the JSON files to native macOS localization resources for both bundles, so adding a translation requires no project changes. macOS selects the best available language match and uses English as the default.

## Build the macOS installer

The [macOS Installer workflow](.github/workflows/release.yml) builds an Apple Silicon package for macOS 27 or later. It runs for version tags such as `v0.1.0` and can also be started manually. Tags must match `MARKETING_VERSION` in [Build.xcconfig](Config/Build.xcconfig). Download the package from the workflow run's **Artifacts** section. It installs `MediaInfoExt.app` with its Finder extension into `/Applications`. Open the app once, then enable the Finder extension in System Settings.

Version tags require a signed and notarized package. Manual runs can turn off **Sign and notarize the installer** to build an unsigned test package. The same test build runs locally with Homebrew's `libmediainfo` installed.

```sh
bash Scripts/package-macos.sh --unsigned
```

The script verifies the installer payload and writes the package to `build/installer/`.

## License

MediaInfoExt is available under the [MIT License](LICENSE). The Finder integration was implemented independently. The [sbarex/MediaInfo project](https://github.com/sbarex/MediaInfo) served as a feature reference.

The installer includes the original license notices for [MediaInfoLib](https://mediaarea.net/en/MediaInfo/License) (BSD-2-Clause), [ZenLib](https://github.com/MediaArea/ZenLib) (zlib), and [Brotli](https://github.com/google/brotli) (MIT) when the MediaInfoLib build links to Brotli. [Additional notices](Licenses/libmediainfo-third-party.txt) cover components compiled into MediaInfoLib. You can find the notices in `MediaInfoExt.app/Contents/Resources/Licenses`.
