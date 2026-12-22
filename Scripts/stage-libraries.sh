#!/bin/bash
set -euo pipefail

media_prefix="${MEDIAINFO_HOMEBREW_PREFIX}/opt/libmediainfo"
zen_prefix="${MEDIAINFO_HOMEBREW_PREFIX}/opt/libzen"
brotli_prefix="${MEDIAINFO_HOMEBREW_PREFIX}/opt/brotli"
stage="${TARGET_TEMP_DIR}/MediaInfoLibraries"

media_original="${media_prefix}/lib/libmediainfo.0.dylib"
zen_original="${zen_prefix}/lib/libzen.0.dylib"
if [[ ! -f "$media_original" || ! -f "$zen_original" ]]; then
    echo "error: libmediainfo or libzen is missing. Run brew install libmediainfo and check MEDIAINFO_HOMEBREW_PREFIX."
    exit 1
fi

dependencies() {
    otool -L "$1" | awk 'NR > 2 { sub(/^[[:space:]]+/, ""); sub(/ \(compatibility version.*$/, ""); print }'
}

mkdir -p "$stage"
sources=("$media_original" "$zen_original")
has_brotli=false
if dependencies "$media_original" | grep -E '/libbrotli(dec|common)\.1\.dylib$' >/dev/null; then
    has_brotli=true
    sources+=("$brotli_prefix/lib/libbrotlidec.1.dylib" "$brotli_prefix/lib/libbrotlicommon.1.dylib")
fi

for source in "${sources[@]}"; do
    library="$stage/${source##*/}"
    install -m 755 "$source" "$library"
    links=(-id "@rpath/${library##*/}")
    while IFS= read -r dependency; do
        case "$dependency" in
            /usr/lib/*|/System/Library/*) ;;
            */libzen.0.dylib|*/libbrotlidec.1.dylib|*/libbrotlicommon.1.dylib)
                links+=(-change "$dependency" "@loader_path/${dependency##*/}")
                ;;
            *)
                echo "error: ${library##*/} has an unbundled dependency: $dependency"
                exit 1
                ;;
        esac
    done < <(dependencies "$source")
    install_name_tool "${links[@]}" "$library"
done

if [[ "${PRODUCT_TYPE}" == "com.apple.product-type.application" ]]; then
    frameworks="${TARGET_BUILD_DIR}/${FRAMEWORKS_FOLDER_PATH}"
    notices="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/Licenses"
    mkdir -p "$frameworks" "$notices"
    for source in "${sources[@]}"; do
        embedded="$frameworks/${source##*/}"
        install -m 755 "$stage/${source##*/}" "$embedded"
        codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$embedded"
    done
    install -m 644 "$SRCROOT/LICENSE" "$notices/MediaInfoExt.txt"
    install -m 644 "$media_prefix/LICENSE" "$notices/libmediainfo.txt"
    install -m 644 "$zen_prefix/License.txt" "$notices/libzen.txt"
    install -m 644 "$SRCROOT/Licenses/libmediainfo-third-party.txt" "$notices/libmediainfo-third-party.txt"
    if [[ "$has_brotli" == true ]]; then
        install -m 644 "$brotli_prefix/LICENSE" "$notices/brotli.txt"
    else
        rm -f "$frameworks/libbrotlidec.1.dylib" "$frameworks/libbrotlicommon.1.dylib" "$notices/brotli.txt"
    fi
fi
