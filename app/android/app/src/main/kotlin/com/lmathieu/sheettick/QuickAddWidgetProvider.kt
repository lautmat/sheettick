package com.lmathieu.sheettick

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.os.Build
import android.widget.RemoteViews

class QuickAddWidgetProvider : AppWidgetProvider() {
  override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
    val flags = PendingIntent.FLAG_UPDATE_CURRENT or
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0

    for (widgetId in appWidgetIds) {
      val views = RemoteViews(context.packageName, R.layout.widget_quick_add)

      val quickAddIntent = Intent(context, MainActivity::class.java).apply {
        action = MainActivity.ACTION_QUICK_ADD
        putExtra(MainActivity.EXTRA_ACTION, "quick_add")
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
      }
      views.setOnClickPendingIntent(
        R.id.quick_add_widget_root,
        PendingIntent.getActivity(context, 104, quickAddIntent, flags),
      )

      val voiceIntent = Intent(context, MainActivity::class.java).apply {
        action = MainActivity.ACTION_VOICE_QUICK_ADD
        putExtra(MainActivity.EXTRA_ACTION, "voice_quick_add")
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
      }
      views.setOnClickPendingIntent(
        R.id.quick_add_widget_mic,
        PendingIntent.getActivity(context, 105, voiceIntent, flags),
      )

      appWidgetManager.updateAppWidget(widgetId, views)
    }
  }
}
