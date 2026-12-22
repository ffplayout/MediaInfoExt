import json
import os
import plistlib
from pathlib import Path


def main():
    source_directory = Path(os.environ["SRCROOT"]) / "Localization"
    resources = Path(os.environ["TARGET_BUILD_DIR"]) / os.environ["UNLOCALIZED_RESOURCES_FOLDER_PATH"]
    manifest = Path(os.environ["TARGET_TEMP_DIR"]) / "MediaInfoLanguages.txt"
    finder_extension = os.environ["PRODUCT_TYPE"] == "com.apple.product-type.app-extension"

    translations = {}
    for source in sorted(source_directory.glob("*.json")):
        try:
            values = json.loads(source.read_text(encoding="utf-8"))
            if not isinstance(values, dict) or not all(isinstance(value, str) for value in values.values()):
                raise ValueError("Expected a JSON object with string values.")
        except (OSError, ValueError) as error:
            raise SystemExit(f"{source}: error: {error}") from None
        translations[source.stem] = values

    if not translations:
        raise SystemExit(f"{source_directory}: error: No language JSON files found.")

    # Remove generated resources for languages dropped since the previous build.
    if manifest.is_file():
        for language in manifest.read_text(encoding="utf-8").splitlines():
            if language not in translations:
                directory = resources / f"{language}.lproj"
                (directory / "Localizable.strings").unlink(missing_ok=True)
                (directory / "InfoPlist.strings").unlink(missing_ok=True)
                if directory.is_dir() and not any(directory.iterdir()):
                    directory.rmdir()

    for language, values in translations.items():
        directory = resources / f"{language}.lproj"
        directory.mkdir(parents=True, exist_ok=True)
        display_name = values.pop("CFBundleDisplayName", None)
        with (directory / "Localizable.strings").open("wb") as file:
            plistlib.dump(values, file, fmt=plistlib.FMT_BINARY)
        if finder_extension:
            info = directory / "InfoPlist.strings"
            if display_name is None:
                info.unlink(missing_ok=True)
            else:
                with info.open("wb") as file:
                    plistlib.dump({"CFBundleDisplayName": display_name}, file, fmt=plistlib.FMT_BINARY)

    manifest.parent.mkdir(parents=True, exist_ok=True)
    manifest.write_text("".join(f"{language}\n" for language in translations), encoding="utf-8")


if __name__ == "__main__":
    main()
