package org.audreyt.easy2see.sotto.smoke;

import android.app.Activity;
import android.app.Instrumentation;
import android.content.pm.PackageManager;
import android.os.Bundle;
import android.os.SystemClock;

import com.mentra.bluetoothsdk.Bridge;
import com.mentra.bluetoothsdk.DeviceManager;
import com.mentra.bluetoothsdk.DeviceStore;
import com.mentra.bluetoothsdk.sgcs.MemoMindOne;
import com.mentra.bluetoothsdk.translation.AndroidLocalTranslationPipeline;

import java.io.File;
import java.io.InputStream;
import java.util.Map;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;

import kotlin.Unit;

/** Exercise the release pipeline with a bundled public 16 kHz mono s16le sample, never a live mic. */
public final class SpeechTest extends Instrumentation {
  private boolean testMemo;
  private String language = "zh-TW";

  @Override public void onCreate(Bundle args) {
    super.onCreate(args);
    testMemo = args != null && "true".equals(args.getString("memo"));
    if (args != null) language = args.getString("target", "zh-TW");
    start();
  }

  private MemoMindOne connectMemo() throws InterruptedException {
    Bridge.initialize(getTargetContext().getApplicationContext());
    CountDownLatch ready = new CountDownLatch(1);
    DeviceStore store = DeviceStore.INSTANCE;
    String observer = store.getStore().addListener((category, delta) -> {
      if ("glasses".equals(category) && Boolean.TRUE.equals(delta.get("fullyBooted"))) {
        ready.countDown();
      }
      return Unit.INSTANCE;
    });
    try {
      runOnMainSync(() -> DeviceManager.getInstance().connectDevice("MemoMind One", "MemoMind One"));
      if (!ready.await(65, TimeUnit.SECONDS)) throw new AssertionError("No MemoMind GM heartbeat");
      waitForIdleSync();
      return (MemoMindOne) DeviceManager.getInstance().getSgc();
    } finally {
      store.getStore().removeListener(observer);
    }
  }

  @Override public void onStart() {
    Bundle result = new Bundle();
    CountDownLatch loaded = new CountDownLatch(1);
    CountDownLatch speechReady = new CountDownLatch(1);
    ArrayBlockingQueue<Map<String, ?>> finals = new ArrayBlockingQueue<>(1);
    AtomicLong firstEnglish = new AtomicLong();
    AtomicLong firstChinese = new AtomicLong();
    AtomicLong nanoFinal = new AtomicLong();
    long epoch = SystemClock.elapsedRealtime();
    StringBuffer events = new StringBuffer();
    long start = SystemClock.elapsedRealtime();
    AndroidLocalTranslationPipeline pipeline = new AndroidLocalTranslationPipeline(
        getTargetContext(), message -> {
          if (message.startsWith("AndroidLocalTranslate: backend=sotto ")) {
            result.putString("backend", message);
            loaded.countDown();
          }
          if (message.contains("selected backend=sotto") || message.contains("selected backend=lmt")) {
            loaded.countDown();
          }
          if (message.equals("AndroidLocalTranslate: speech ready")) speechReady.countDown();
          if (message.startsWith("AndroidLocalTranslate: verified speech model=")) {
            result.putString("speechModel", message.substring(message.indexOf('=') + 1));
          }
          if (message.startsWith("AndroidLocalTranslate: nano final ms=")) {
            result.putString("nanoMs", message.substring(message.indexOf('=') + 1));
            nanoFinal.compareAndSet(0, SystemClock.elapsedRealtime());
          }
          if (message.startsWith("AndroidLocalTranslate: verified model=")) {
            result.putString("selectedModel", message.substring(message.indexOf('=') + 1));
          }
          return Unit.INSTANCE;
        });
    // Accept verbatim BCP-47 (fr-FR, en-US, zh-Hant-TW) and short codes (fr, en, zh-TW)
    // alike; `language` itself stays exact for the targetLanguage equality check below.
    String normalizedLanguage = language.trim().replace('_', '-').toLowerCase(java.util.Locale.ROOT);
    String primaryLanguage = normalizedLanguage.split("-", 2)[0];
    boolean mandarin = "en".equals(primaryLanguage);
    boolean taiwan = "zh-tw".equals(normalizedLanguage) || "zh-hant-tw".equals(normalizedLanguage);
    result.putString("requestedTarget", language);
    try (InputStream audio = getContext().getAssets().open(mandarin ? "mandarin.pcm" : "english.pcm")) {
      if (getTargetContext().checkSelfPermission("android.permission.INTERNET")
          == PackageManager.PERMISSION_GRANTED) throw new AssertionError("Network enabled");
      MemoMindOne memo = testMemo ? connectMemo() : null;
      if (memo != null) result.putString("link", "GM heartbeat received");
      pipeline.setOnEvent(event -> {
        long now = SystemClock.elapsedRealtime();
        events.append((now - epoch) + ":" + event.get("utteranceId") + ":" +
          (Boolean.TRUE.equals(event.get("isFinal")) ? "F" : "P") +
          ((String) event.get("originalText")).length() + "/" +
          ((String) event.get("text")).length() + " ");
        if (!((String) event.get("originalText")).isEmpty()) firstEnglish.compareAndSet(0, now);
        if (!((String) event.get("text")).isEmpty()) firstChinese.compareAndSet(0, now);
        if (Boolean.TRUE.equals(event.get("isFinal"))) finals.offer(event);
        return Unit.INSTANCE;
      });
      start = SystemClock.elapsedRealtime();
      if (!pipeline.start(language, false)) throw new AssertionError("Speech model unavailable");
      if (!loaded.await(45, TimeUnit.SECONDS)) throw new AssertionError("Translator did not load");
      if (result.containsKey("backend")) throw new AssertionError("Translator initialization failed");
      result.putLong("loadMs", SystemClock.elapsedRealtime() - start);
      if (!speechReady.await(45, TimeUnit.SECONDS)) throw new AssertionError("Sherpa did not initialize");
      File model = new File(getTargetContext().getFilesDir(), taiwan ?
          "models/Sotto-EN-ZH-TW-0.6B-Q5_K_M.gguf" : "models/LMT-60-0.6B.Q4_K_M.gguf");
      if (!model.getName().equals(result.getString("selectedModel")) || !model.canRead()) {
        throw new AssertionError("Expected model was not selected: " + model.getName());
      }
      result.putLong("modelBytes", model.length());
      result.putLong("readyMs", SystemClock.elapsedRealtime() - start);
      long audioStart = SystemClock.elapsedRealtime();
      byte[] frame = new byte[1280];
      int count;
      while ((count = audio.read(frame)) > 0) {
        pipeline.acceptAudio(java.util.Arrays.copyOf(frame, count));
        SystemClock.sleep(count / 32);
      }
      long endOfSpeech = SystemClock.elapsedRealtime();
      for (int i = 0; i < 75 && finals.isEmpty(); ++i) {
        pipeline.acceptAudio(new byte[1280]);
        SystemClock.sleep(40);
      }
      Map<String, ?> caption = finals.poll(45, TimeUnit.SECONDS);
      if (caption == null) throw new AssertionError("No final caption");
      result.putLong("afterAudioMs", SystemClock.elapsedRealtime() - endOfSpeech);
      result.putLong("firstEnglishMs", firstEnglish.get() - audioStart);
      result.putLong("firstChineseMs", firstChinese.get() - audioStart);
      if (nanoFinal.get() != 0) result.putLong("correctionMs", nanoFinal.get() - endOfSpeech);
      String source = (String) caption.get("originalText");
      String target = (String) caption.get("text");
      if (!language.equals(caption.get("targetLanguage")) ||
          !"android-local".equals(caption.get("provider")) || source == null || source.isEmpty() ||
          target == null || target.isEmpty() || target.equals(source) ||
          (taiwan && !target.matches("(?s).*\\p{IsHan}.*")) ||
          (mandarin && (!source.matches("(?s).*\\p{IsHan}.*") || !target.matches("(?s).*[a-zA-Z].*"))) ||
          ("es".equals(primaryLanguage) && !target.toLowerCase(java.util.Locale.ROOT).contains("país"))) {
        throw new AssertionError("Wrong caption for " + language + ": " + source + " => " + target);
      }
      result.putString(mandarin ? "zh-TW" : "english", source);
      result.putString(language, target);
      if (!mandarin && nanoFinal.get() == 0) throw new AssertionError("No Nano final pass");
      if (!mandarin && !source.toLowerCase(java.util.Locale.ROOT).replaceAll("[.?!]+$", "").endsWith("your country")) {
        throw new AssertionError("Final word split across turns");
      }
      if (memo != null) {
        if (!memo.getConnected()) throw new AssertionError("MemoMind disconnected");
        memo.sendDoubleTextWall(target, source);
        sendStatus(1, result);
        // Allow the wearer to read the public fixture, even if the app starts locked.
        SystemClock.sleep(20000);
        if (!memo.getConnected()) throw new AssertionError("Lost MemoMind link during caption");
        runOnMainSync(memo::clearDisplay);
      }
    } catch (Exception | AssertionError failure) {
      result.putString("failure", failure.toString());
    } finally {
      result.putString("eventTimes", events.toString());
      pipeline.shutdown();
    }
    finish(result.containsKey("failure") ? Activity.RESULT_CANCELED : Activity.RESULT_OK, result);
  }
}
