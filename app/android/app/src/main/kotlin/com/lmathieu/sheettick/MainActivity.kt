package com.lmathieu.sheettick

import android.content.ActivityNotFoundException
import android.content.Intent
import android.os.Bundle
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
  private var shareChannel: MethodChannel? = null
  private var pendingShare: Map<String, String>? = null

  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    pendingShare = extractShare(intent)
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
    val payload = extractShare(intent) ?: return
    val channel = shareChannel
    if (channel != null) {
      channel.invokeMethod("onShare", payload)
    } else {
      pendingShare = payload
    }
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
  }
}
