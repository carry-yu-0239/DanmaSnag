package com.example.piliplus;

import android.app.Activity;
import android.app.Instrumentation;
import android.content.*;
import android.media.MediaExtractor;
import android.media.MediaFormat;
import android.os.*;
import android.util.Log;
import java.io.*;
import java.nio.file.Files;
import java.util.*;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

/** Framework-only release test, deliberately independent of AndroidX/Kotlin test runtimes. */
public final class CacheExportRunner extends Instrumentation {
    @Override public void onCreate(Bundle arguments) {
        super.onCreate(arguments);
        start();
    }
    @Override public void onStart() {
        StringBuilder report = new StringBuilder();
        int failed = 0;
        try { remux(); report.append("PASS nativeCacheExport\n"); }
        catch (Throwable t) { failed++; report.append("FAIL nativeCacheExport\n").append(Log.getStackTraceString(t)); }
        report.append(failed == 0 ? "OK (1 test)\n" : "FAILED\n");
        Bundle bundle = new Bundle();
        bundle.putString("stream", report.toString());
        finish(failed == 0 ? Activity.RESULT_OK : Activity.RESULT_CANCELED, bundle);
    }

    private static void check(boolean value, String message) {
        if (!value) throw new AssertionError(message);
    }

    private File fixture(File dir, String name) throws Exception {
        File f = new File(dir, name);
        try (InputStream in = getContext().getAssets().open(name); OutputStream out = new FileOutputStream(f)) {
            byte[] buf = new byte[8192];
            int size;
            while ((size = in.read(buf)) != -1) out.write(buf, 0, size);
        }
        return f;
    }

    private Bundle media(File video, File audio, File output) throws Exception {
        Context ctx = getTargetContext();
        CountDownLatch latch = new CountDownLatch(1);
        AtomicReference<Bundle> response = new AtomicReference<>();
        Messenger reply = new Messenger(new Handler(Looper.getMainLooper(), msg -> {
            response.set(msg.getData()); latch.countDown(); return true;
        }));
        ServiceConnection conn = new ServiceConnection() {
            private void fail(String message) {
                Bundle b = new Bundle(); b.putString("error", message); response.set(b); latch.countDown();
            }
            @Override public void onServiceConnected(ComponentName name, IBinder binder) {
                try {
                    Message m = Message.obtain(null, 1);
                    Bundle b = new Bundle();
                    b.putString("video", video.getAbsolutePath());
                    b.putString("audio", audio.getAbsolutePath());
                    b.putString("output", output.getAbsolutePath());
                    m.setData(b); m.replyTo = reply; new Messenger(binder).send(m);
                } catch (Exception e) { fail("binder"); }
            }
            @Override public void onServiceDisconnected(ComponentName name) { fail("worker disconnected"); }
            @Override public void onBindingDied(ComponentName name) { fail("binding died"); }
            @Override public void onNullBinding(ComponentName name) { fail("null binding"); }
        };
        boolean bound = ctx.bindService(new Intent().setClassName(ctx, "com.example.piliplus.CacheExportService"), conn, Context.BIND_AUTO_CREATE);
        check(bound, "service binding failed");
        try {
            check(latch.await(60, TimeUnit.SECONDS), "media worker timed out");
            return Objects.requireNonNull(response.get());
        } finally { ctx.unbindService(conn); }
    }

    private Set<String> tracks(File f) throws Exception {
        MediaExtractor extractor = new MediaExtractor();
        try {
            extractor.setDataSource(f.getAbsolutePath());
            Set<String> result = new HashSet<>();
            for (int i = 0; i < extractor.getTrackCount(); i++) {
                String mime = extractor.getTrackFormat(i).getString(MediaFormat.KEY_MIME);
                if (mime != null) result.add(mime.split("/")[0]);
            }
            return result;
        } finally { extractor.release(); }
    }

    private void remux() throws Exception {
        File dir = new File(getTargetContext().getCacheDir(), "danmasnag-native-tests");
        dir.mkdirs();
        File v = fixture(dir, "fixture-video.mp4");
        File a = fixture(dir, "fixture-audio.m4a");
        File out = new File(dir, "output.mp4");
        try {
            byte[] beforeV = Files.readAllBytes(v.toPath()), beforeA = Files.readAllBytes(a.toPath());
            Bundle result = media(v, a, out);
            check(result.getBoolean("ok"), result.getString("error"));
            check(out.isFile() && out.length() > 0L, "no output");
            check(tracks(out).equals(new HashSet<>(Arrays.asList("video", "audio"))), "missing media track");
            check(Arrays.equals(beforeV, Files.readAllBytes(v.toPath())), "video cache changed");
            check(Arrays.equals(beforeA, Files.readAllBytes(a.toPath())), "audio cache changed");
            Bundle invalid = media(v, new File(dir, "missing.m4a"), new File(dir, "invalid.mp4"));
            check(!invalid.getBoolean("ok"), "missing input should fail");
            check(!new File(dir, "invalid.mp4").exists(), "failed output left behind");
        } finally {
            File[] files = dir.listFiles();
            if (files != null) for (File f : files) f.delete();
            dir.delete();
        }
    }
}
