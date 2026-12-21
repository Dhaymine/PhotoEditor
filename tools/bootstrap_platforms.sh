#!/usr/bin/env bash
# Generates Flutter platform folders (if absent) and installs our native code.
# Idempotent: safe to run locally and in CI on every build.
set -euo pipefail
cd "$(dirname "$0")/.."

if [ ! -d android ]; then
  # Never let the generator clobber our sources.
  mkdir -p /tmp/me_backup && cp -r lib pubspec.yaml analysis_options.yaml /tmp/me_backup/
  flutter create --platforms=android,ios \
    --org com.maskingeditor --project-name masking_editor .
  cp -r /tmp/me_backup/lib/. lib/
  cp /tmp/me_backup/pubspec.yaml /tmp/me_backup/analysis_options.yaml .
fi
# `flutter create` adds a sample test that references a MyApp we don't have.
rm -f test/widget_test.dart

# Android: min SDK 29 (ImageDecoder, modern GLES drivers).
if [ -f android/app/build.gradle.kts ]; then
  GRADLE=android/app/build.gradle.kts
else
  GRADLE=android/app/build.gradle
fi
sed -i 's/flutter\.minSdkVersion/29/' "$GRADLE"

# Android: install native engine into the app's package directory.
MAIN=$(find android/app/src/main -name MainActivity.kt | head -1)
DIR=$(dirname "$MAIN")
PKG=$(grep -m1 '^package ' "$MAIN" | awk '{print $2}')
for f in native_overlay/android/kotlin/*.kt; do
  sed "s/__PKG__/$PKG/g" "$f" > "$DIR/$(basename "$f")"
done
echo "Installed native engine into $DIR (package $PKG), minSdk 29"
