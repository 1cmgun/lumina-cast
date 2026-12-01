#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SHELL_DIR="/tmp/lumina_platform_shell"

echo "==> Backing up custom native files..."
BACKUP_DIR="/tmp/lumina_custom_backup"
rm -rf "$BACKUP_DIR" "$SHELL_DIR"
mkdir -p "$BACKUP_DIR"
cp -R "$ROOT_DIR/ios" "$BACKUP_DIR/ios"
cp -R "$ROOT_DIR/android" "$BACKUP_DIR/android"

echo "==> Generating clean Flutter iOS/Android platform shells..."
flutter create \
  --platforms=ios,android \
  --org com.luminacast \
  --project-name app \
  "$SHELL_DIR"

echo "==> Merging generated shells with custom LuminaCast native code..."
rm -rf "$ROOT_DIR/ios" "$ROOT_DIR/android"
cp -R "$SHELL_DIR/ios" "$ROOT_DIR/ios"
cp -R "$SHELL_DIR/android" "$ROOT_DIR/android"

# Restore custom files on top of generated shells
cp -R "$BACKUP_DIR/ios/"* "$ROOT_DIR/ios/"
cp -R "$BACKUP_DIR/android/"* "$ROOT_DIR/android/"

# Remove default Flutter MainActivity if Kotlin package differs, keep ours
rm -rf "$BACKUP_DIR" "$SHELL_DIR"

echo "==> Patching Android minSdk/compileSdk for media_kit & secure storage..."
GRADLE_KTS="$ROOT_DIR/android/app/build.gradle.kts"
GRADLE_GROOVY="$ROOT_DIR/android/app/build.gradle"

if [ -f "$GRADLE_KTS" ]; then
  sed -i.bak 's/minSdk = flutter.minSdkVersion/minSdk = 24/g' "$GRADLE_KTS"
  sed -i.bak 's/minSdkVersion flutter.minSdkVersion/minSdkVersion 24/g' "$GRADLE_KTS" || true
  rm -f "$GRADLE_KTS.bak"
elif [ -f "$GRADLE_GROOVY" ]; then
  sed -i.bak 's/minSdkVersion flutter.minSdkVersion/minSdkVersion 24/g' "$GRADLE_GROOVY"
  sed -i.bak 's/minSdk = flutter.minSdkVersion/minSdk = 24/g' "$GRADLE_GROOVY" || true
  rm -f "$GRADLE_GROOVY.bak"
fi

echo "==> Ensuring iOS Podfile targets iOS 13.0+..."
if [ -f "$ROOT_DIR/ios/Podfile" ]; then
  sed -i.bak "s/# platform :ios, '12.0'/platform :ios, '13.0'/g" "$ROOT_DIR/ios/Podfile"
  sed -i.bak "s/# platform :ios, '13.0'/platform :ios, '13.0'/g" "$ROOT_DIR/ios/Podfile"
  sed -i.bak "s/platform :ios, '12.0'/platform :ios, '13.0'/g" "$ROOT_DIR/ios/Podfile"
  rm -f "$ROOT_DIR/ios/Podfile.bak"
fi

echo "==> Platform bootstrap complete."
