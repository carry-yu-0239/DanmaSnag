#!/usr/bin/env bash
set -euo pipefail
mkdir -p startup-evidence
pkg=io.danmasnag.piliplus
activity="$pkg/com.example.piliplus.MainActivity"
adb shell getprop ro.build.version.release | tee startup-evidence/android-version.txt
adb shell getprop ro.product.cpu.abilist | tee startup-evidence/abi.txt
check_arch() {
  local apk="$1" arch="$2"
  adb install -r "$apk"
  for attempt in 1 2; do
    adb shell am force-stop "$pkg"
    adb logcat -c
    adb shell am start -W -n "$activity" | tee "startup-evidence/${arch}-${attempt}-am.txt"
    grep -q 'Status: ok' "startup-evidence/${arch}-${attempt}-am.txt"
    sleep 12
    adb shell pidof "$pkg" | grep -E '[0-9]+'
    adb shell dumpsys activity activities > "startup-evidence/${arch}-${attempt}-activity.txt"
    grep -E 'mResumedActivity|topResumedActivity' "startup-evidence/${arch}-${attempt}-activity.txt" | grep -q "$pkg"
    adb exec-out screencap -p > "startup-evidence/${arch}-${attempt}.png"
    adb logcat -b crash -d > "startup-evidence/${arch}-${attempt}-crash.txt"
    if grep -E "$pkg|JNI is not initialized" "startup-evidence/${arch}-${attempt}-crash.txt"; then exit 1; fi
    echo "$arch cold start $attempt alive"
  done
  adb install -r native-tests/instrumentation.apk
  adb logcat -c
  adb shell am instrument -w -r "$pkg.test/com.example.piliplus.CacheExportRunner" | tee "startup-evidence/${arch}-native.txt"
  adb logcat -d > "startup-evidence/${arch}-native-logcat.txt"
  adb logcat -b crash -d > "startup-evidence/${arch}-native-crash.txt"
  grep -q 'OK (1 test)' "startup-evidence/${arch}-native.txt"
  if grep -E "$pkg|JNI is not initialized" "startup-evidence/${arch}-native-crash.txt"; then exit 1; fi
}
check_arch artifacts/DanmaSnag_android_x86_64.apk x86_64
if grep -qw arm64-v8a startup-evidence/abi.txt; then
  adb uninstall "$pkg"
  check_arch artifacts/DanmaSnag_android_arm64-v8a.apk arm64
else
  echo "ARM64 translation unavailable; ARM hardware still requires testing" | tee startup-evidence/arm64-note.txt
fi
