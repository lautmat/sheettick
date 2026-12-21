package com.lmathieu.sheettick

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.SoundPool
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.speech.RecognizerIntent
import androidx.core.content.FileProvider
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
  private var shareChannel: MethodChannel? = null
  private var widgetsChannel: MethodChannel? = null
  private var pendingShare: Map<String, String>? = null
  private var pendingAction: Map<String, String?>? = null
  private var pendingSpeechResult: MethodChannel.Result? = null
  private val clipboardExecutor = Executors.newSingleThreadExecutor()
  private val mainHandler = Handler(Looper.getMainLooper())
  private var soundPool: SoundPool? = null
  private var completeSoundId: Int = 0
  private var completeSoundLoaded: Boolean = false
  private var pendingCompletePlay: Boolean = false

  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    pendingShare = extractShare(intent)
    pendingAction = extractWidgetAction(intent)
  }

  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SHARE_CHANNEL)
    channel.setMethodCallHandler { call, result ->
      if (call.method == "takeInitialShare") {
        val next = pendingShare
        pendingShare = null
        result.success(next)
      } else {
        result.notImplemented()
      }
    }
    shareChannel = channel

    val wChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, ANDROID_WIDGETS_CHANNEL)
    wChannel.setMethodCallHandler { call, result ->
      when (call.method) {
        "updateTodayWidget" -> {
          val itemsJson = call.argument<String>("itemsJson") ?: "[]"
          val count = call.argument<Int>("count") ?: 0
          WidgetStore.saveToday(this, itemsJson, count)
          TodayWidgetProvider.refreshAll(this)
          result.success(null)
        }
        "takeInitialAction" -> {
          val next = pendingAction
          pendingAction = null
          result.success(next)
        }
        "recognizeSpeech" -> startSpeechCapture(result)
        else -> result.notImplemented()
      }
    }
    widgetsChannel = wChannel

    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FILES_CHANNEL).setMethodCallHandler { call, result ->
      if (call.method == "openFile") {
        val path = call.argument<String>("path")
        val mime = call.argument<String>("mimeType") ?: "*/*"
        if (path.isNullOrEmpty()) {
          result.error("INVALID_ARGS", "Missing file path", null)
          return@setMethodCallHandler
        }
        try {
          val file = File(path)
          val uri = FileProvider.getUriForFile(this, "${applicationContext.packageName}.fileprovider", file)
          val viewIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mime)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
          }
          startActivity(viewIntent)
          result.success(null)
        } catch (_: ActivityNotFoundException) {
          result.error("NO_APP", "No app found on this device to open $mime.", null)
        } catch (e: Exception) {
          result.error("OPEN_FAILED", e.message ?: "Could not open file", null)
        }
      } else {
        result.notImplemented()
      }
    }

    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CLIPBOARD_CHANNEL).setMethodCallHandler { call, result ->
      if (call.method == "readClipboard") {
        readClipboard(result)
      } else {
        result.notImplemented()
      }
    }

    initSoundPool()
    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SOUND_CHANNEL).setMethodCallHandler { call, result ->
      if (call.method == "playComplete") {
        playCompleteSound()
        result.success(null)
      } else {
        result.notImplemented()
      }
    }
  }

  private fun initSoundPool() {
    soundPool?.release()
    completeSoundId = 0
    completeSoundLoaded = false
    pendingCompletePlay = false
    val attrs = AudioAttributes.Builder()
      .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
      .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
      .build()
    val pool = SoundPool.Builder().setMaxStreams(2).setAudioAttributes(attrs).build()
    pool.setOnLoadCompleteListener { _, sampleId, status ->
      if (sampleId == completeSoundId && status == 0) {
        completeSoundLoaded = true
        if (pendingCompletePlay) {
          pendingCompletePlay = false
          pool.play(completeSoundId, 1f, 1f, 1, 0, 1f)
        }
      }
    }
    try {
      val key = FlutterInjector.instance().flutterLoader().getLookupKeyForAsset("assets/complete.wav")
      assets.openFd(key).use { afd ->
        completeSoundId = pool.load(afd, 1)
      }
    } catch (_: Exception) {
      // Missing asset; leave unloaded so playCompleteSound() is a no-op.
    }
    soundPool = pool
  }

  private fun playCompleteSound() {
    val pool = soundPool ?: return
    if (completeSoundId == 0) return
    if (completeSoundLoaded) {
      pool.play(completeSoundId, 1f, 1f, 1, 0, 1f)
    } else {
      pendingCompletePlay = true
    }
  }

  override fun onDestroy() {
    soundPool?.release()
    soundPool = null
    super.onDestroy()
  }

  /// Reads copied files/URIs, literal text and images from the clipboard for pasting into task notes.
  ///
  /// Content URIs are copied into this app's cache so Dart can read them after the clipboard grant is gone; files come
  /// back as {name, path, mime}, images as imageBytes/imageName, and literal text as text.
  private fun readClipboard(result: MethodChannel.Result) {
    val manager = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
    val clip = manager?.primaryClip
    if (clip == null || clip.itemCount == 0) {
      result.success(mapOf("files" to emptyList<Map<String, String>>(), "text" to ""))
      return
    }
    val items = mutableListOf<Map<String, Any?>>()
    for (i in 0 until clip.itemCount) {
      items.add(
        mapOf(
          "uri" to clip.getItemAt(i).uri?.toString(),
          "text" to clip.getItemAt(i).text?.toString(),
          "mime" to clip.getItemAt(i).intent?.type,
        )
      )
    }
    val description = if (clip.description.mimeTypeCount > 0) clip.description.getMimeType(0) else null
    clipboardExecutor.execute {
      pruneOldPasteFiles()
      val files = mutableListOf<Map<String, Any?>>()
      val textParts = mutableListOf<String>()
      try {
        for (item in items) {
          val uri = (item["uri"] as? String)?.let { Uri.parse(it) }
          val plain = (item["text"] as? String)?.trim().orEmpty()
          if (uri != null) {
            val copied = copyClipboardUri(uri, item["mime"] as? String ?: description)
            if (copied != null) {
              files.add(copied)
              continue
            }
          }
          if (plain.isNotEmpty()) textParts.add(plain)
        }
      } catch (_: Exception) {
        // Keep whatever was read before the failure (e.g. a revoked content grant).
      }
      val payload = mutableMapOf<String, Any?>(
        "files" to files,
        "text" to textParts.joinToString("\n"),
      )
      mainHandler.post { result.success(payload) }
    }
  }

  /// Deletes paste temp files left by earlier pastes (the attachment cache keeps its own copy). Keep recent ones: a
  /// copy from the previous paste may still be in flight when the next one starts.
  private fun pruneOldPasteFiles() {
    val cutoff = System.currentTimeMillis() - 60 * 60 * 1000L
    File(cacheDir, "paste").listFiles()?.filter { it.isFile && it.lastModified() < cutoff }?.forEach { it.delete() }
  }

  /// Copies the content behind [uri] into cacheDir/paste and returns {name, path, mime}, or null if it cannot be read.
  private fun copyClipboardUri(uri: Uri, hintMime: String?): Map<String, Any?>? {
    if (uri.scheme != "content" && uri.scheme != "file") return null
    val resolver = contentResolver
    var target: File? = null
    return try {
      var mime = hintMime?.takeIf { it.isNotBlank() && it != "*/*" } ?: resolver.getType(uri)
      var name = displayNameFor(uri)
      val isImage = mime?.startsWith("image/") == true
      if (name.isNullOrBlank()) {
        val ext = mime?.substringAfter('/', "")?.takeIf { it.isNotBlank() }?.let { ".$it" } ?: ""
        name = (if (isImage) "pasted-image" else "pasted-file") + ext
      }
      val dir = File(cacheDir, "paste").apply { mkdirs() }
      val file = File(dir, "${UUID.randomUUID()}_${name.replace(Regex("[/\\\\]"), "_")}")
      target = file
      val input = if (uri.scheme == "file") File(uri.path!!).inputStream() else resolver.openInputStream(uri)
      if (input == null) return null
      input.use { src -> file.outputStream().use { dst -> src.copyTo(dst) } }
      if (mime.isNullOrBlank()) mime = guessMimeFromName(name)
      mapOf("name" to name, "path" to file.absolutePath, "mime" to mime)
    } catch (_: Exception) {
      target?.delete()
      null
    }
  }

  private fun displayNameFor(uri: Uri): String? {
    if (uri.scheme == "file") return uri.lastPathSegment
    return try {
      contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
        if (cursor.moveToFirst()) {
          val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
          if (index >= 0) cursor.getString(index) else null
        } else {
          null
        }
      }
    } catch (_: Exception) {
      null
    }
  }

  private fun guessMimeFromName(name: String): String {
    val ext = name.substringAfterLast('.', "").lowercase()
    return when (ext) {
      "png" -> "image/png"
      "jpg", "jpeg" -> "image/jpeg"
      "gif" -> "image/gif"
      "webp" -> "image/webp"
      "bmp" -> "image/bmp"
      "pdf" -> "application/pdf"
      "txt" -> "text/plain"
      else -> "application/octet-stream"
    }
  }

  override fun onNewIntent(intent: Intent) {
    super.onNewIntent(intent)
    setIntent(intent)
    val payload = extractShare(intent)
    if (payload != null) {
      val channel = shareChannel
      if (channel != null) {
        channel.invokeMethod("onShare", payload)
      } else {
        pendingShare = payload
      }
    }
    val actionPayload = extractWidgetAction(intent)
    if (actionPayload != null) {
      val wChannel = widgetsChannel
      if (wChannel != null) {
        wChannel.invokeMethod("onAction", actionPayload)
      } else {
        pendingAction = actionPayload
      }
    }
  }

  @Suppress("DEPRECATION")
  private fun startSpeechCapture(result: MethodChannel.Result) {
    pendingSpeechResult?.success(null)
    pendingSpeechResult = null
    val speechIntent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
      putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
      putExtra(RecognizerIntent.EXTRA_PROMPT, "Speak a task (e.g. Call Sam fri 3pm)")
    }
    try {
      pendingSpeechResult = result
      startActivityForResult(speechIntent, REQ_SPEECH)
    } catch (_: ActivityNotFoundException) {
      pendingSpeechResult = null
      result.error("UNAVAILABLE", "No speech recognition service available on this device.", null)
    }
  }

  @Suppress("DEPRECATION")
  override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
    super.onActivityResult(requestCode, resultCode, data)
    if (requestCode != REQ_SPEECH) return
    val callback = pendingSpeechResult ?: return
    pendingSpeechResult = null
    if (resultCode != Activity.RESULT_OK) {
      callback.success(null)
      return
    }
    val matches = data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
    callback.success(matches?.firstOrNull()?.trim())
  }

  private fun extractWidgetAction(intent: Intent?): Map<String, String?>? {
    if (intent == null) return null
    val actionName = intent.getStringExtra(EXTRA_ACTION) ?: when (intent.action) {
      ACTION_QUICK_ADD -> "quick_add"
      ACTION_VOICE_QUICK_ADD -> "voice_quick_add"
      ACTION_OPEN_TODAY -> "open_today"
      ACTION_OPEN_TASK -> "open_task"
      else -> null
    } ?: return null
    val taskId = intent.getStringExtra(EXTRA_TASK_ID)
    return mapOf("action" to actionName, "taskId" to taskId)
  }

  private fun extractShare(intent: Intent?): Map<String, String>? {
    if (intent == null || intent.type != "text/plain") return null
    return when (intent.action) {
      Intent.ACTION_SEND -> {
        val text = intent.getStringExtra(Intent.EXTRA_TEXT)?.trim() ?: ""
        val subject = intent.getStringExtra(Intent.EXTRA_SUBJECT)?.trim() ?: ""
        if (text.isEmpty() && subject.isEmpty()) null else mapOf("text" to text, "subject" to subject)
      }
      Intent.ACTION_PROCESS_TEXT -> {
        val text = intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()?.trim() ?: ""
        if (text.isEmpty()) null else mapOf("text" to text, "subject" to "")
      }
      else -> null
    }
  }

  companion object {
    private const val SHARE_CHANNEL = "com.lmathieu.sheettick/share"
    private const val FILES_CHANNEL = "com.lmathieu.sheettick/files"
    private const val ANDROID_WIDGETS_CHANNEL = "com.lmathieu.sheettick/android_widgets"
    private const val CLIPBOARD_CHANNEL = "com.lmathieu.sheettick/clipboard"
    private const val SOUND_CHANNEL = "com.lmathieu.sheettick/sound"
    private const val REQ_SPEECH = 4102

    const val ACTION_QUICK_ADD = "com.lmathieu.sheettick.ACTION_QUICK_ADD"
    const val ACTION_VOICE_QUICK_ADD = "com.lmathieu.sheettick.ACTION_VOICE_QUICK_ADD"
    const val ACTION_OPEN_TODAY = "com.lmathieu.sheettick.ACTION_OPEN_TODAY"
    const val ACTION_OPEN_TASK = "com.lmathieu.sheettick.ACTION_OPEN_TASK"
    const val EXTRA_ACTION = "sheettick_action"
    const val EXTRA_TASK_ID = "sheettick_task_id"
  }
}
