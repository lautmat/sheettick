package com.lmathieu.sheettick

import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.view.View
import android.widget.RemoteViews
import android.widget.RemoteViewsService

class TodayWidgetService : RemoteViewsService() {
  override fun onGetViewFactory(intent: Intent): RemoteViewsFactory =
    TodayRemoteViewsFactory(applicationContext)
}

private class TodayRemoteViewsFactory(
  private val context: Context,
) : RemoteViewsService.RemoteViewsFactory {
  private var items: List<WidgetTaskItem> = emptyList()

  override fun onCreate() {
    items = WidgetStore.loadItems(context)
  }

  override fun onDataSetChanged() {
    items = WidgetStore.loadItems(context)
  }

  override fun onDestroy() {
    items = emptyList()
  }

  override fun getCount(): Int = items.size

  override fun getViewAt(position: Int): RemoteViews? {
    if (position < 0 || position >= items.size) return null
    val item = items[position]
    val views = RemoteViews(context.packageName, R.layout.widget_today_item)
    views.setTextViewText(R.id.widget_task_title, item.title)

    if (item.subtitle.isEmpty()) {
      views.setViewVisibility(R.id.widget_task_subtitle, View.GONE)
    } else {
      views.setViewVisibility(R.id.widget_task_subtitle, View.VISIBLE)
      views.setTextViewText(R.id.widget_task_subtitle, item.subtitle)
    }

    val dotColor = when (item.priority) {
      5 -> Color.parseColor("#FFD93025")
      3 -> Color.parseColor("#FFF9AB00")
      1 -> Color.parseColor("#FF1A73E8")
      else -> Color.parseColor("#FF9AA0A6")
    }
    views.setTextColor(R.id.widget_task_dot, dotColor)

    val fillInIntent = Intent().apply {
      putExtra(MainActivity.EXTRA_ACTION, "open_task")
      putExtra(MainActivity.EXTRA_TASK_ID, item.id)
    }
    views.setOnClickFillInIntent(R.id.widget_task_row, fillInIntent)
    return views
  }

  override fun getLoadingView(): RemoteViews? = null

  override fun getViewTypeCount(): Int = 1

  override fun getItemId(position: Int): Long = position.toLong()

  override fun hasStableIds(): Boolean = true
}
