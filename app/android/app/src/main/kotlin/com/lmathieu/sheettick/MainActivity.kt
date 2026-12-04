package com.lmathieu.sheettick

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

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
  }
}
