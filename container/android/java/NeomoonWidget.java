/* Neomoon's home-screen widget: one line with each role's state and what waits on the user, as of
   the last silent status push {"kind":"status","roles":[{"name","busy"}],"waiting":N} the gateway
   sent (see NeomoonPush).  A tap opens Neomoon.  build.sh copies this file into org/gnu/emacs.  */

package org.gnu.emacs;

import android.app.PendingIntent;
import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProvider;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import android.widget.RemoteViews;
import java.text.SimpleDateFormat;
import java.util.Date;
import org.json.JSONArray;
import org.json.JSONObject;

public final class NeomoonWidget extends AppWidgetProvider
{
  private static SharedPreferences
  prefs (Context context)
  {
    return context.getSharedPreferences ("neomoon-widget", Context.MODE_PRIVATE);
  }

  /* Keep TEXT and redraw if it is a status message; false for any other.  */

  public static boolean
  status (Context context, String text)
  {
    try
      {
	JSONObject json = new JSONObject (text);

	if (!json.optString ("kind").equals ("status"))
	  return false;

	JSONArray roles = json.getJSONArray ("roles");
	StringBuilder line = new StringBuilder ();

	for (int i = 0; i < roles.length (); i++)
	  {
	    JSONObject role = roles.getJSONObject (i);
	    line.append (i > 0 ? " · " : "").append (role.getString ("name"))
	      .append (role.optBoolean ("busy") ? " busy" : " idle");
	  }
	line.append (line.length () > 0 ? " · " : "")
	  .append (json.optInt ("waiting") + " waiting on you");
	line.append ("  ").append (new SimpleDateFormat ("HH:mm").format (new Date ()));
	prefs (context).edit ().putString ("line", line.toString ()).apply ();
	update (context);
	return true;
      }
    catch (Exception e)
      {
	return false;
      }
  }

  private static void
  update (Context context)
  {
    AppWidgetManager manager = AppWidgetManager.getInstance (context);
    int[] ids = manager.getAppWidgetIds (new ComponentName (context, NeomoonWidget.class));
    RemoteViews views = new RemoteViews (context.getPackageName (), R.layout.neomoon_widget);
    Intent open = new Intent (Intent.ACTION_VIEW, Uri.parse ("neomoon://open?region=main"));

    open.setClass (context, EmacsOpenActivity.class);
    open.putExtra (NeomoonPush.extraTarget (context), "region=main");
    open.addFlags (Intent.FLAG_ACTIVITY_NEW_TASK);
    views.setTextViewText (R.id.neomoon_widget_text,
			   prefs (context).getString ("line", NeomoonPush.label (context)));
    views.setOnClickPendingIntent
      (R.id.neomoon_widget_text,
       PendingIntent.getActivity (context, 0, open,
				  PendingIntent.FLAG_UPDATE_CURRENT
				  | PendingIntent.FLAG_IMMUTABLE));
    manager.updateAppWidget (ids, views);
  }

  @Override
  public void
  onUpdate (Context context, AppWidgetManager manager, int[] ids)
  {
    update (context);
  }
};
