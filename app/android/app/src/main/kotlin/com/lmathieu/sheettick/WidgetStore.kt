package com.lmathieu.sheettick

import android.content.Context
import org.json.JSONArray

data class WidgetTaskItem(
  val id: String,
  val title: String,
  val subtitle: String,
  val priority: Int,
)

object WidgetStore {
  private const val PREFS = "sheettick_widget"
  private const val KEY_ITEMS_JSON = "today_items_json"
  private const val KEY_COUNT = "today_count"

  fun saveToday(context: Context, itemsJson: String, count: Int) {
    context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
      .edit()
      .putString(KEY_ITEMS_JSON, itemsJson)
      .putInt(KEY_COUNT, count)
      .apply()
  }

  fun loadCount(context: Context): Int =
    context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getInt(KEY_COUNT, 0)

  fun loadItems(context: Context): List<WidgetTaskItem> {
    val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
      .getString(KEY_ITEMS_JSON, null) ?: return emptyList()
    return try {
      val array = JSONArray(raw)
      buildList(array.length()) {
        for (i in 0 until array.length()) {
          val obj = array.optJSONObject(i) ?: continue
          val id = obj.optString("id").trim()
          if (id.isEmpty()) continue
          add(
            WidgetTaskItem(
              id = id,
              title = obj.optString("title", "(untitled)"),
              subtitle = obj.optString("subtitle", ""),
              priority = obj.optInt("priority", 0),
            ),
          )
        }
      }
    } catch (_: Exception) {
      emptyList()
    }
  }
}
