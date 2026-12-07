package com.lmathieu.sheettick

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.os.Bundle
import android.speech.RecognizerIntent
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
  private var shareChannel: MethodChannel? = null
  private var widgetsChannel: MethodChannel? = null
  private var pendingShare: Map<String, String>? = null
  private var pendingAction: Map<String, String?>? = null
  private var pendingSpeechResult: MethodChannel.Result? = null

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
    private const val REQ_SPEECH = 4102

    const val ACTION_QUICK_ADD = "com.lmathieu.sheettick.ACTION_QUICK_ADD"
    const val ACTION_VOICE_QUICK_ADD = "com.lmathieu.sheettick.ACTION_VOICE_QUICK_ADD"
    const val ACTION_OPEN_TODAY = "com.lmathieu.sheettick.ACTION_OPEN_TODAY"
    const val ACTION_OPEN_TASK = "com.lmathieu.sheettick.ACTION_OPEN_TASK"
    const val EXTRA_ACTION = "sheettick_action"
    const val EXTRA_TASK_ID = "sheettick_task_id"
  }
}
