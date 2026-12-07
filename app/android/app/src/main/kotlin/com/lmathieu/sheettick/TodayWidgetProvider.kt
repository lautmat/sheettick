package com.lmathieu.sheettick

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.widget.RemoteViews

class TodayWidgetProvider : AppWidgetProvider() {
  override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
    for (widgetId in appWidgetIds) {
      updateWidget(context, appWidgetManager, widgetId)
    }
  }

  companion object {
    fun refreshAll(context: Context) {
      val manager = AppWidgetManager.getInstance(context)
      val component = ComponentName(context, TodayWidgetProvider::class.java)
      val ids = manager.getAppWidgetIds(component)
      if (ids.isEmpty()) return
      @Suppress("DEPRECATION")
      manager.notifyAppWidgetViewDataChanged(ids, R.id.widget_task_list)
      for (id in ids) {
        updateWidget(context, manager, id)
      }
    }

    private fun immutableFlags(): Int =
      PendingIntent.FLAG_UPDATE_CURRENT or
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0

    private fun mutableFlags(): Int =
      PendingIntent.FLAG_UPDATE_CURRENT or
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0

    private fun launchIntent(context: Context, action: String): Intent =
      Intent(context, MainActivity::class.java).apply {
        this.action = action
        putExtra(MainActivity.EXTRA_ACTION, when (action) {
          MainActivity.ACTION_OPEN_TODAY -> "open_today"
          MainActivity.ACTION_QUICK_ADD -> "quick_add"
          MainActivity.ACTION_OPEN_TASK -> "open_task"
          else -> "open_today"
        })
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
      }

    private fun updateWidget(context: Context, manager: AppWidgetManager, widgetId: Int) {
      val views = RemoteViews(context.packageName, R.layout.widget_today)
      views.setTextViewText(R.id.widget_count, WidgetStore.loadCount(context).toString())

      val adapterIntent = Intent(context, TodayWidgetService::class.java).apply {
        putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, widgetId)
        data = Uri.parse(toUri(Intent.URI_INTENT_SCHEME))
      }
      @Suppress("DEPRECATION")
      views.setRemoteAdapter(R.id.widget_task_list, adapterIntent)
      views.setEmptyView(R.id.widget_task_list, R.id.widget_empty)

      val openTodayPending = PendingIntent.getActivity(
        context,
        101,
        launchIntent(context, MainActivity.ACTION_OPEN_TODAY),
        immutableFlags(),
      )
      views.setOnClickPendingIntent(R.id.widget_header, openTodayPending)

      val quickAddPending = PendingIntent.getActivity(
        context,
        102,
        launchIntent(context, MainActivity.ACTION_QUICK_ADD),
        immutableFlags(),
      )
      views.setOnClickPendingIntent(R.id.widget_add_button, quickAddPending)

      val itemTemplatePending = PendingIntent.getActivity(
        context,
        103,
        launchIntent(context, MainActivity.ACTION_OPEN_TASK),
        mutableFlags(),
      )
      views.setPendingIntentTemplate(R.id.widget_task_list, itemTemplatePending)

      manager.updateAppWidget(widgetId, views)
    }
  }
}
