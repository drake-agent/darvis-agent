#!/bin/bash
set -euo pipefail

prefix="$HOME/.local/darvis-homebrew"
brew_version=7.0.12
tesseract_version=5.5.4
tesseract_sha256=a8dbf8b8c8ee427ff6ad1d99116502feaf59440af1adb893caf60a6576826cf4
eng_url=https://github.com/tesseract-ocr/tessdata_fast/raw/4.1.0/eng.traineddata
eng_sha256=7d4322bd2a7749724879683fc3912cb542f19906c83bcc1a52132556427170b2
keg="$prefix/Cellar/tesseract/$tesseract_version"
tesseract="$prefix/bin/tesseract"
model="$keg/share/tessdata/eng.traineddata"

binary_works() { [[ -x "$tesseract" && -x "$keg/bin/tesseract" ]] && "$tesseract" --version >/dev/null 2>&1; }
model_matches() { [[ -f "$model" ]] && echo "$eng_sha256  $model" | shasum -a 256 -c - >/dev/null 2>&1; }
installed() { binary_works && model_matches; }
report() { printf '%s %s (%s)\n' "$1" "$tesseract" "$("$tesseract" --version 2>&1 | head -n 1)"; }
fetch() {
  curl -fsSL "$1" -o "$2"
  echo "$3  $2" | shasum -a 256 -c - >/dev/null || { echo "setup-studio-tesseract: checksum mismatch for $1" >&2; exit 1; }
}

if installed; then
  report "tesseract already installed:"
  exit 0
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/darvis-homebrew.XXXXXX")"
trap 'rm -rf "$work"' EXIT
export HOMEBREW_CACHE="$work/cache" HOMEBREW_LOGS="$work/logs" HOMEBREW_TEMP="$work/tmp"
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_INSTALL_CLEANUP=1
mkdir -p "$HOMEBREW_TEMP"

if binary_works; then
  echo "setup-studio-tesseract: $model is missing or fails its checksum; downloading it again" >&2
  fetch "$eng_url" "$work/eng.traineddata" "$eng_sha256"
  mkdir -p "$(dirname "$model")"
  mv -f "$work/eng.traineddata" "$model"
  if ! installed; then
    echo "setup-studio-tesseract: $model still fails its checksum after the download" >&2
    exit 1
  fi
  report "tesseract model repaired:"
  exit 0
fi

if [[ ! -x "$prefix/bin/brew" ]]; then
  mkdir -p "$prefix"
  curl -fsSL "https://github.com/Homebrew/brew/archive/refs/tags/$brew_version.tar.gz" | tar -xz --strip-components 1 -C "$prefix"
fi
"$prefix/bin/brew" install leptonica libarchive cmake

fetch "https://github.com/tesseract-ocr/tesseract/archive/refs/tags/$tesseract_version.tar.gz" "$work/tesseract.tar.gz" "$tesseract_sha256"
mkdir "$work/src"
tar -xzf "$work/tesseract.tar.gz" --strip-components 1 -C "$work/src"

lept="$prefix/opt/leptonica"
lept_version="$(sed -n 's/^Version: //p' "$lept/lib/pkgconfig/lept.pc")"
mkdir "$work/leptonica-cmake"
printf 'set(Leptonica_VERSION %s)\nset(Leptonica_INCLUDE_DIRS "%s")\nset(Leptonica_LIBRARIES "%s")\nset(Leptonica_FOUND TRUE)\n' \
  "$lept_version" "$lept/include/leptonica" "$lept/lib/libleptonica.dylib" > "$work/leptonica-cmake/LeptonicaConfig.cmake"
printf 'set(PACKAGE_VERSION %s)\nif(PACKAGE_FIND_VERSION VERSION_GREATER PACKAGE_VERSION)\n  set(PACKAGE_VERSION_COMPATIBLE FALSE)\nelse()\n  set(PACKAGE_VERSION_COMPATIBLE TRUE)\nendif()\n' \
  "$lept_version" > "$work/leptonica-cmake/LeptonicaConfigVersion.cmake"

rm -rf "$keg"
"$prefix/bin/cmake" -S "$work/src" -B "$work/build" -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$keg" -DCMAKE_INSTALL_NAME_DIR="$keg/lib" -DCMAKE_MACOSX_RPATH=OFF \
  -DCMAKE_PREFIX_PATH="$prefix/opt/libarchive;$prefix" -DLeptonica_DIR="$work/leptonica-cmake" \
  -DBUILD_SHARED_LIBS=ON -DBUILD_TRAINING_TOOLS=OFF -DBUILD_TESTS=OFF -DENABLE_NATIVE=OFF -DENABLE_CCACHE=OFF
"$prefix/bin/cmake" --build "$work/build" -j 4
"$prefix/bin/cmake" --install "$work/build"
cp "$work/src/LICENSE" "$keg/LICENSE"
mkdir -p "$keg/share/tessdata"
fetch "$eng_url" "$model" "$eng_sha256"
mkdir -p "$prefix/bin"
ln -sfn "../Cellar/tesseract/$tesseract_version/bin/tesseract" "$tesseract"

if ! installed; then
  echo "setup-studio-tesseract: build finished but $tesseract or $model does not work" >&2
  exit 1
fi
report "tesseract installed:"
