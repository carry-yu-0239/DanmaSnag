package io.danmasnag.danmasnag;

import android.app.Activity;
import android.app.Instrumentation;
import android.content.*;
import android.media.MediaExtractor;
import android.media.MediaFormat;
import android.os.*;
import android.util.Log;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.KeyStore;
import java.util.*;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

/** Framework-only, Java-only: release R8 may remove unused Kotlin/AndroidX APIs. */
public final class NativeIntegrationRunner extends Instrumentation {
    private interface Case { void run() throws Exception; }
    @Override public void onCreate(Bundle arguments) {
        super.onCreate(arguments);
        start();
    }

    @Override public void onStart() {
        StringBuilder report = new StringBuilder();
        int failures = 0;
        failures += runCase(report, "encryptedSessionSurvivesFreshStoreAndLogout", this::encryptedSessionSurvivesFreshStoreAndLogout);
        failures += runCase(report, "realAndroidMediaWorkerMergesFragmentedTracks", this::realAndroidMediaWorkerMergesFragmentedTracks);
        failures += runCase(report, "isolatedNativeFfmpegConvertsRealFlv", this::isolatedNativeFfmpegConvertsRealFlv);
        report.append(failures == 0 ? "OK (3 tests)\n" : "FAILED: " + failures + " of 3 tests\n");
        Bundle results = new Bundle();
        results.putString("stream", report.toString());
        finish(failures == 0 ? Activity.RESULT_OK : Activity.RESULT_CANCELED, results);
    }

    private static int runCase(StringBuilder report, String name, Case test) {
        try {
            test.run();
            report.append("PASS ").append(name).append('\n');
            return 0;
        } catch (Throwable t) {
            report.append("FAIL ").append(name).append('\n').append(Log.getStackTraceString(t)).append('\n');
            return 1;
        }
    }

    private static void check(boolean value, String message) {
        if (!value) throw new AssertionError(message);
    }

    private static void eq(Object expected, Object actual) {
        check(Objects.equals(expected, actual), "Expected " + expected + ", got " + actual);
    }

    private void encryptedSessionSurvivesFreshStoreAndLogout() throws Exception {
        Context ctx = getTargetContext();
        String alias = "DanmaSnag.Session.test", name = "danmasnag-session-test";
        String value = "{\"cookies\":{\"SESSDATA\":\"synthetic-fixture\"},\"profile\":{\"uid\":42}}";
        File file = new File(ctx.getNoBackupFilesDir(), name);
        try {
            new SecureSessionStore(ctx, alias, name).write(value);
            SecureSessionStore fresh = new SecureSessionStore(ctx, alias, name);
            eq(value, fresh.read().get("data"));
            check(!new String(Files.readAllBytes(file.toPath()), StandardCharsets.ISO_8859_1).contains("synthetic-fixture"), "Plaintext found");
            fresh.delete();
            eq("empty", new SecureSessionStore(ctx, alias, name).read().get("state"));
        } finally {
            file.delete();
            KeyStore ks = KeyStore.getInstance("AndroidKeyStore");
            ks.load(null);
            if (ks.containsAlias(alias)) ks.deleteEntry(alias);
        }
    }

    private Bundle media(int what, Bundle args) throws Exception {
        Context ctx = getTargetContext();
        CountDownLatch latch = new CountDownLatch(1);
        AtomicReference<Bundle> response = new AtomicReference<>();
        Messenger reply = new Messenger(new Handler(Looper.getMainLooper(), msg -> {
            response.set(msg.getData()); latch.countDown(); return true;
        }));
        ServiceConnection connection = new ServiceConnection() {
            private void fail(String reason) {
                Bundle failure = new Bundle();
                failure.putBoolean("ok", false);
                failure.putString("error", reason);
                response.set(failure); latch.countDown();
            }
            @Override public void onServiceConnected(ComponentName name, IBinder binder) {
                try {
                    Message msg = Message.obtain(null, what);
                    msg.setData(args); msg.replyTo = reply;
                    new Messenger(binder).send(msg);
                } catch (Exception e) { fail("binder: " + e.getClass().getSimpleName()); }
            }
            @Override public void onServiceDisconnected(ComponentName name) { fail("worker disconnected"); }
            @Override public void onBindingDied(ComponentName name) { fail("binding died"); }
            @Override public void onNullBinding(ComponentName name) { fail("null binding"); }
        };
        Intent intent = new Intent().setClassName(ctx, "io.danmasnag.danmasnag.MediaWorkerService");
        boolean bound = ctx.bindService(intent, connection, Context.BIND_AUTO_CREATE);
        check(bound, "Service binding failed");
        try {
            check(latch.await(90, TimeUnit.SECONDS), "Media worker timed out");
            Bundle result = response.get();
            check(result != null, "No media worker reply");
            return result;
        } finally { ctx.unbindService(connection); }
    }

    private File fixture(File dir, String name) throws Exception {
        File f = new File(dir, name);
        try (InputStream in = getContext().getAssets().open(name); OutputStream out = new FileOutputStream(f)) {
            byte[] buf = new byte[4096];
            int n;
            while ((n = in.read(buf)) != -1) out.write(buf, 0, n);
        }
        return f;
    }

    private static Set<String> trackTypes(File file) throws Exception {
        MediaExtractor ex = new MediaExtractor();
        try {
            ex.setDataSource(file.getPath());
            Set<String> types = new HashSet<>();
            for (int i = 0; i < ex.getTrackCount(); i++) {
                String mime = ex.getTrackFormat(i).getString(MediaFormat.KEY_MIME);
                if (mime != null && mime.contains("/")) types.add(mime.substring(0, mime.indexOf('/')));
            }
            return types;
        } finally { ex.release(); }
    }

    private static void cleanup(File f) {
        File[] children = f.listFiles();
        if (children != null) for (File child : children) cleanup(child);
        f.delete();
    }

    private void realAndroidMediaWorkerMergesFragmentedTracks() throws Exception {
        File dir = new File(getTargetContext().getFilesDir(), "native-test-mux");
        dir.mkdirs();
        try {
            File video = fixture(dir, "fixture-video.mp4");
            File audio = fixture(dir, "fixture-audio.m4a");
            File out = new File(dir, "combined.mp4");
            Bundle args = new Bundle();
            args.putString("video", video.getPath());
            args.putString("audio", audio.getPath());
            args.putString("output", out.getPath());
            Bundle result = media(1, args);
            check(result.getBoolean("ok"), result.getString("error"));
            check(out.isFile() && out.length() > 0, "Missing MP4");
            eq(new HashSet<>(Arrays.asList("video", "audio")), trackTypes(out));
        } finally { cleanup(dir); }
    }

    private void isolatedNativeFfmpegConvertsRealFlv() throws Exception {
        File dir = new File(getTargetContext().getFilesDir(), "native-test-flv");
        dir.mkdirs();
        try {
            File flv = fixture(dir, "fixture.flv");
            File out = new File(dir, "converted.mp4");
            Bundle args = new Bundle();
            args.putStringArrayList("args", new ArrayList<>(Arrays.asList("-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-i", flv.getPath(), "-map", "0:v:0", "-c:v", "mpeg4", "-q:v", "3", out.getPath())));
            Bundle result = media(2, args);
            check(result.getBoolean("ok"), result.getString("error"));
            eq(Collections.singleton("video"), trackTypes(out));
        } finally { cleanup(dir); }
    }
}
