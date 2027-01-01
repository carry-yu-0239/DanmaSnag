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
manifest.write_text(s)
gradle=root/"android/app/build.gradle.kts"
s=gradle.read_text().replace("minSdk = flutter.minSdkVersion","minSdk = 29")
gradle.write_text(s)
target=root/"android/app/src/main/kotlin/io/danmasnag/danmasnag/MainActivity.kt"
target.parent.mkdir(parents=True,exist_ok=True)
shutil.copy2(root/"tool/MainActivity.kt",target)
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
