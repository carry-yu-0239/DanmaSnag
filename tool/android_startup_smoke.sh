#!/usr/bin/env bash
set -euo pipefail
mkdir -p startup-evidence
pkg=io.danmasnag.danmasnag
activity="$pkg/.MainActivity"
adb shell getprop ro.build.version.release | tee startup-evidence/android-version.txt
adb shell getprop ro.product.cpu.abilist | tee startup-evidence/abi.txt
adb shell getconf PAGE_SIZE | tee startup-evidence/page-size.txt
check_launch(){
  local apk="$1" arch="$2"
  local attempt
  adb install -r "$apk"
  for attempt in 1 2; do
    adb shell am force-stop "$pkg"
    adb logcat -c
    adb shell am start -W -n "$activity" | tee "startup-evidence/${arch}-${attempt}-am.txt"
    local ready=0
    for i in $(seq 1 45); do
      adb logcat -d -s DanmaSnag:I '*:S' > "startup-evidence/${arch}-${attempt}-ready.txt"
      if grep -q DANMASNAG_UI_READY "startup-evidence/${arch}-${attempt}-ready.txt"; then ready=1; break; fi
      sleep 1
    done
    sleep 5
    adb logcat -d > "startup-evidence/${arch}-${attempt}-logcat.txt"
    adb logcat -b crash -d > "startup-evidence/${arch}-${attempt}-crash.txt"
    adb shell dumpsys activity activities > "startup-evidence/${arch}-${attempt}-activity.txt"
    adb exec-out screencap -p > "startup-evidence/${arch}-${attempt}.png"
    test "$ready" = 1 || { echo "Flutter main view did not render for $arch" >&2; exit 1; }
    adb shell pidof "$pkg" | grep -E '[0-9]+'
    grep -E 'mResumedActivity|topResumedActivity' "startup-evidence/${arch}-${attempt}-activity.txt" | grep -q "$pkg"
    if grep -E 'io\.danmasnag\.danmasnag|JNI is not initialized' "startup-evidence/${arch}-${attempt}-crash.txt"; then echo "$arch has a runtime crash" >&2; exit 1; fi
    echo "$arch cold start $attempt rendered and stayed alive"
  done
}
native_integration(){
  local arch="$1"
  adb install -r native-tests/instrumentation.apk
  adb logcat -c
  adb shell am instrument -w -r "$pkg.test/io.danmasnag.danmasnag.NativeIntegrationRunner" | tee "startup-evidence/${arch}-native-integration.txt"
  adb logcat -d > "startup-evidence/${arch}-media-logcat.txt"
  adb logcat -b crash -d > "startup-evidence/${arch}-media-crash.txt"
  grep -q 'OK (3 tests)' "startup-evidence/${arch}-native-integration.txt"
  if grep -E 'io\.danmasnag\.danmasnag|JNI is not initialized' "startup-evidence/${arch}-media-crash.txt"; then exit 1; fi
}
check_launch artifacts/DanmaSnag-Android-x64.apk x86_64
native_integration x86_64
# Google APIs system images may include an ARM64 translation layer.
# Test the phone-targeted APK only when it advertises that ABI.
if grep -qw arm64-v8a startup-evidence/abi.txt; then
  adb uninstall "$pkg"
  check_launch artifacts/DanmaSnag-Android-arm64.apk arm64
  native_integration arm64
else
  echo 'arm64 translation unavailable; x86_64 cold start only' | tee startup-evidence/arm64-note.txt
fi
