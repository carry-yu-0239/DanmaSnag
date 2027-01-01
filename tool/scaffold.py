"""Create native Flutter runners using pinned SDK without overwriting application source."""
import pathlib, shutil, subprocess, tempfile, re
root=pathlib.Path(__file__).resolve().parent.parent
with tempfile.TemporaryDirectory() as d:
    subprocess.run([shutil.which("flutter") or "flutter", "create", "--no-pub", "--platforms=android,windows,linux", "--org=io.danmasnag", "--project-name=danmasnag", d],check=True)
    for plat in ("android","windows","linux"):
        shutil.copytree(pathlib.Path(d)/plat,root/plat,dirs_exist_ok=True)
    if not (root/".metadata").exists(): shutil.copy2(pathlib.Path(d)/".metadata",root/".metadata")
manifest=root/"android/app/src/main/AndroidManifest.xml"
s=manifest.read_text().replace("<application",'<uses-permission android:name="android.permission.INTERNET" />\n    <application android:allowBackup="false"',1).replace('android:label="danmasnag"','android:label="DanmaSnag"')
s=s.replace("</application>",'<service android:name=".MediaWorkerService" android:process=":media" android:exported="false" />\n    </application>')
manifest.write_text(s)
gradle=root/"android/app/build.gradle.kts"
s=gradle.read_text().replace("minSdk = flutter.minSdkVersion","minSdk = 29")
s=s.replace("defaultConfig {",'defaultConfig {\n        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"',1)
s+='\nandroid { testBuildType = "release"; buildTypes.getByName("release").proguardFiles("proguard-rules.pro") }\n'
s+='\ndependencies { implementation("com.antonkarpenko:ffmpeg-kit-min:1.0.3"); androidTestImplementation("androidx.test:runner:1.6.2"); androidTestImplementation("androidx.test.ext:junit:1.2.1") }\n'
# Flutter release and AGP instrumentation both refer to this same ephemeral debug config.
s+='''
val danmaCiKey = System.getenv("DANMA_CI_KEYSTORE")
if (danmaCiKey != null) {
    android {
        val ci = signingConfigs.getByName("debug").apply {
            storeFile = file(danmaCiKey)
            storePassword = "android"
            keyAlias = "androiddebugkey"
            keyPassword = "android"
        }
        buildTypes.getByName("debug").signingConfig = ci
        buildTypes.getByName("release").signingConfig = ci
    }
}
'''

gradle.write_text(s)
(root/"android/app/proguard-rules.pro").write_text("-keep class com.antonkarpenko.ffmpegkit.** { *; }\n-keep class io.danmasnag.danmasnag.SecureSessionStore { *; }\n")
test_root=root/"android/app/src/androidTest/java/io/danmasnag/danmasnag"
test_root.mkdir(parents=True,exist_ok=True)
shutil.copy2(root/"tool/androidTest/NativeIntegrationTest.kt",test_root/"NativeIntegrationTest.kt")
target=root/"android/app/src/main/kotlin/io/danmasnag/danmasnag/MainActivity.kt"
target.parent.mkdir(parents=True,exist_ok=True)
shutil.copy2(root/"tool/MainActivity.kt",target)
for name in ("MediaWorkerService.kt","SecureSessionStore.kt"):
    shutil.copy2(root/"tool"/name,target.parent/name)
for nm in ("windows/runner/main.cpp","windows/runner/Runner.rc"):
    file=root/nm
    if file.exists():
        s=file.read_text()
        s=s.replace('L"danmasnag"','L"DanmaSnag"').replace('"danmasnag\\0"','"DanmaSnag\\0"')
        file.write_text(s)

# Preserve the user-provided DanmaSnag mark in generated platform runners.
icons=root/"tool/icons"
shutil.copytree(icons/"android/res", root/"android/app/src/main/res", dirs_exist_ok=True)
shutil.copy2(icons/"windows/app_icon.ico", root/"windows/runner/resources/app_icon.ico")
