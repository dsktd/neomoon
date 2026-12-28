/* Neomoon's push receiver: UnifiedPush messages become Android
   notifications while Emacs is closed.  build.sh copies this file into
   org/gnu/emacs and calls register from EmacsApplication.onCreate.

   The distributor (for example the ntfy app, on the server #433 uses)
   holds the connection, so Doze does not cut it.  The endpoint it gives
   is written to ~/.emacs.d/nm-remote/push-endpoint for the gateway, and
   how far registering got to push-state beside it (never the endpoint),
   which Lisp reports while there is no endpoint.  A
   message is JSON {"title", "message", "target"}, or plain text; target
   is a query such as "region=main" or "role=manager&id=ID".  A tap opens
   neomoon://open?TARGET in Neomoon, with TARGET also in the extra
   <package>.TARGET (net.dsktd.neomoon.TARGET in the default build);
   Lisp's nm-phone-intent opens it.  A message
   {"kind":"status", ...} is no notification: NeomoonWidget keeps it.

   An approval carries "deny", the request's id: the notification then has
   a Deny button, which works with Neomoon closed.  The button comes back
   here as the broadcast <package>.DENY; the receiver runs the APK's own
   libneomoon-iroh.so (`act deny ID': one request over the tunnel, with
   the key and host ticket the pairing left) and replaces the notification
   with the outcome.  There is no Approve button: an allow is the
   terminal's (docs/ask-sign.md).

   Nothing here names the app: the action strings come from the package
   name (APP_ID of build.sh) and the words shown from the app's label
   (APP_NAME), so two builds with their own ids live side by side on one
   phone.

   Emacs compiles its Java with --release 7: no lambdas, and a local
   that an inner class uses must be final.  */

package org.gnu.emacs;

import android.Manifest;
import android.app.Activity;
import android.app.Application;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.net.Uri;
import android.os.Bundle;
import java.io.BufferedReader;
import java.io.File;
import java.io.InputStreamReader;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import org.json.JSONObject;

public final class NeomoonPush extends BroadcastReceiver
{
  private static final String UP = "org.unifiedpush.android.";
  private static final String NTFY = "io.heckel.ntfy";
  private static final String CHANNEL = "neomoon-push";
  private static final String TAG = "neomoon";

  /* The extra that carries a notification's target.  */

  public static String
  extraTarget (Context context)
  {
    return context.getPackageName () + ".TARGET";
  }

  /* The broadcast of a Deny button.  */

  private static String
  denyAction (Context context)
  {
    return context.getPackageName () + ".DENY";
  }

  /* The app's label (APP_NAME of build.sh): the title of a notification
     that has none, the channel's name, the widget's first line.  */

  public static String
  label (Context context)
  {
    try
      {
	CharSequence name
	  = context.getApplicationInfo ().loadLabel (context.getPackageManager ());
	if (name != null && name.length () > 0)
	  return name.toString ();
      }
    catch (Exception e)
      {
	/* The default below.  */
      }
    return "Neomoon";
  }

  /* The package of the distributor to ask, null when there is none.  An
     app that carries a distributor for itself only is found too, with a
     receiver that is not exported: a broadcast to it is dropped without
     an error, so it does not count.  Of several, ntfy goes first.  */

  private static String
  distributor (List<ResolveInfo> found)
  {
    String first = null;

    for (ResolveInfo info : found)
      if (info.activityInfo.exported)
	{
	  if (info.activityInfo.packageName.equals (NTFY))
	    return NTFY;
	  if (first == null)
	    first = info.activityInfo.packageName;
	}
    return first;
  }

  /* Whether Android shows this app's notifications: a new install may
     not, until the user allows it, and drops them without an error.  */

  private static boolean
  allowed (Context context)
  {
    return ((NotificationManager) context.getSystemService
	    (Context.NOTIFICATION_SERVICE)).areNotificationsEnabled ();
  }

  /* Ask the user for what is missing, once per process, on the first
     activity that comes up: only an activity can ask.  Notifications,
     and the local network: without it Android 17 blocks everything the
     iroh client sends to a LAN address, and the phone
     stays on the relay beside its host (docs/iroh-tunnel.md).  Android
     itself stops showing a question after the user said no twice.
     The file `asking' is there until they are answered, which is when the
     activity comes back: Lisp pairs after that (default.el).  */

  private static void
  askPermissions (Context context)
  {
    final List<String> missing = new ArrayList<> ();

    if (!allowed (context))
      missing.add (Manifest.permission.POST_NOTIFICATIONS);
    if (context.checkSelfPermission (Manifest.permission.ACCESS_LOCAL_NETWORK)
	!= PackageManager.PERMISSION_GRANTED)
      missing.add (Manifest.permission.ACCESS_LOCAL_NETWORK);
    final File asking = new File (endpointFile (context).getParentFile (), "asking");

    asking.delete ();
    if (missing.isEmpty () || !(context instanceof Application))
      return;

    final Application app = (Application) context;

    asking.getParentFile ().mkdirs ();
    try
      {
	asking.createNewFile ();
      }
    catch (java.io.IOException e)
      {
	/* The pairing does not wait then.  */
      }

    app.registerActivityLifecycleCallbacks (new Application.ActivityLifecycleCallbacks ()
      {
	private boolean asked;

	@Override
	public void
	onActivityResumed (Activity activity)
	{
	  if (asked)
	    {
	      app.unregisterActivityLifecycleCallbacks (this);
	      asking.delete ();
	      return;
	    }
	  asked = true;
	  activity.requestPermissions (missing.toArray (new String[0]), 0);
	}

	@Override
	public void onActivityCreated (Activity activity, Bundle state) { }
	@Override
	public void onActivityStarted (Activity activity) { }
	@Override
	public void onActivityPaused (Activity activity) { }
	@Override
	public void onActivityStopped (Activity activity) { }
	@Override
	public void onActivitySaveInstanceState (Activity activity, Bundle state) { }
	@Override
	public void onActivityDestroyed (Activity activity) { }
      });
  }

  /* Ask a UnifiedPush distributor for an endpoint, and the user for the
     permissions.  Safe to repeat: the token stays the same, so the
     endpoint does too.  */

  public static void
  register (Context context)
  {
    try
      {
	askPermissions (context);

	SharedPreferences prefs
	  = context.getSharedPreferences ("neomoon-push", Context.MODE_PRIVATE);
	String token = prefs.getString ("token", null);
	Intent query = new Intent (UP + "distributor.REGISTER");
	List<ResolveInfo> found
	  = context.getPackageManager ().queryBroadcastReceivers (query, 0);

	String distributor = distributor (found);

	if (distributor == null)
	  {
	    state (context, "no distributor app (" + found.size ()
		   + " found, none open to other apps)");
	    return;
	  }

	if (token == null)
	  {
	    token = UUID.randomUUID ().toString ();
	    prefs.edit ().putString ("token", token).apply ();
	  }

	query.setPackage (distributor);
	query.putExtra ("token", token);
	/* Who asks: the name for older distributors, a PendingIntent, whose
	   creator the system vouches for, for newer ones.  */
	query.putExtra ("application", context.getPackageName ());
	query.putExtra ("pi", PendingIntent.getBroadcast
			(context, 0,
			 new Intent ().setPackage (context.getPackageName ()),
			 PendingIntent.FLAG_IMMUTABLE));
	/* Before the broadcast: the answer writes its own state.  */
	state (context, "asked " + distributor + ", no answer yet");
	context.sendBroadcast (query);
      }
    catch (Exception e)
      {
	/* No push is not an error: Emacs still works without it.  */
	state (context, "registering failed: " + e);
      }
  }

  /* Say in push-state how far registering got, and whether Android shows
     what arrives (neomoon-phone-push-report looks for these words).  */

  private static void
  state (Context context, String text)
  {
    File file = new File (endpointFile (context).getParentFile (), "push-state");

    file.getParentFile ().mkdirs ();
    try (FileOutputStream out = new FileOutputStream (file))
      {
	if (!allowed (context))
	  text += "; notifications are off";
	out.write (text.getBytes (StandardCharsets.UTF_8));
      }
    catch (Exception e)
      {
	/* The state is for a diagnosis only.  */
      }
  }

  private static File
  endpointFile (Context context)
  {
    return new File (context.getFilesDir (), ".emacs.d/nm-remote/push-endpoint");
  }

  @Override
  public void
  onReceive (Context context, Intent intent)
  {
    String action = intent.getAction ();

    if (action == null)
      return;

    try
      {
	if (action.equals (denyAction (context)))
	  deny (context, intent, goAsync ());
	else if (action.equals (UP + "connector.NEW_ENDPOINT"))
	  {
	    File file = endpointFile (context);
	    file.getParentFile ().mkdirs ();
	    try (FileOutputStream out = new FileOutputStream (file))
	      {
		out.write (intent.getStringExtra ("endpoint")
			   .getBytes (StandardCharsets.UTF_8));
	      }
	    state (context, "registered");
	  }
	else if (action.equals (UP + "connector.REGISTRATION_FAILED"))
	  state (context, "the distributor refused: "
		 + intent.getStringExtra ("reason") + " "
		 + intent.getStringExtra ("message"));
	else if (action.equals (UP + "connector.UNREGISTERED"))
	  {
	    endpointFile (context).delete ();
	    state (context, "the distributor unregistered the app");
	  }
	else if (action.equals (UP + "connector.MESSAGE"))
	  {
	    byte[] bytes = intent.getByteArrayExtra ("bytes");
	    String text = (bytes != null
			   ? new String (bytes, StandardCharsets.UTF_8)
			   : intent.getStringExtra ("message"));
	    if (text != null && !NeomoonWidget.status (context, text))
	      post (context, text);
	  }
      }
    catch (Exception e)
      {
	/* A bad message or a full disk loses one push, never the app.  */
      }
  }

  /* Whether the user may press Deny now.  The biometric check (#542)
     goes here, before the request leaves the phone.  A notification
     action has no screen to ask on: the check will need the action to
     open an activity first.  */

  private static boolean
  confirmed (Context context)
  {
    return true;
  }

  /* Whether a notification of ours for request ID is up with its Deny
     button: the receiver is exported for UnifiedPush, so another app
     could send the Deny broadcast, and only a prompt Neomoon is showing is answered.
     The outcome that replaces it has no button, so it answers nothing.  */

  private static boolean
  shown (NotificationManager manager, String id)
  {
    for (android.service.notification.StatusBarNotification n
	   : manager.getActiveNotifications ())
      if (TAG.equals (n.getTag ()) && n.getId () == id.hashCode ()
	  && n.getNotification ().actions != null)
	return true;
    return false;
  }

  private static void
  deny (final Context context, Intent intent, final PendingResult pending)
  {
    final String id = intent.getStringExtra ("id");
    final NotificationManager manager
      = (NotificationManager) context.getSystemService (Context.NOTIFICATION_SERVICE);

    if (id == null || !shown (manager, id) || !confirmed (context))
      {
	pending.finish ();
	return;
      }

    new Thread (new Runnable ()
      {
	@Override
	public void
	run ()
	{
	  String result;

	  try
	    {
	      File dir = new File (context.getFilesDir (),
				   ".emacs.d/nm-remote/iroh");
	      Process process
		= new ProcessBuilder (context.getApplicationInfo ().nativeLibraryDir
				      + "/libneomoon-iroh.so", "act", "deny", id)
		.directory (dir).redirectErrorStream (true).start ();
	      BufferedReader out = new BufferedReader
		(new InputStreamReader (process.getInputStream ()));
	      String line, last = "";

	      /* The client gives up by itself after 15 s.  */
	      while ((line = out.readLine ()) != null)
		last = line;
	      process.waitFor ();
	      result = (last.equals ("denied") ? "Denied"
			: last.equals ("already answered") ? "Already answered"
			: "Failed: " + last.replaceFirst ("^neomoon-iroh: ", ""));
	    }
	  catch (Exception e)
	    {
	      result = "Failed: " + e.getMessage ();
	    }

	  show (context, manager, id.hashCode (), label (context), result, null, null);
	  pending.finish ();
	}
      }).start ();
  }

  private static void
  show (Context context, NotificationManager manager, int id, String title,
	  String body, PendingIntent tap, PendingIntent deny)
  {
    manager.createNotificationChannel
      (new NotificationChannel (CHANNEL, label (context),
				NotificationManager.IMPORTANCE_HIGH));
    Notification.Builder builder = new Notification.Builder (context, CHANNEL);

    builder.setSmallIcon (R.drawable.emacs_wrench)
      .setContentTitle (title)
      .setContentText (body)
      .setContentIntent (tap)
      .setAutoCancel (true);
    if (deny != null)
      builder.addAction (new Notification.Action.Builder (null, "Deny", deny).build ());
    manager.notify (TAG, id, builder.build ());
  }

  static void
  post (Context context, String text)
  {
    String title = label (context), body = text, target = "region=main", deny = "";

    try
      {
	JSONObject json = new JSONObject (text);
	title = json.optString ("title", title);
	body = json.optString ("message", "");
	target = json.optString ("target", target);
	deny = json.optString ("deny", "");
      }
    catch (Exception e)
      {
	/* Plain text: the body as it is.  */
      }

    Intent open = new Intent (Intent.ACTION_VIEW,
			      Uri.parse ("neomoon://open?" + target));
    open.setClass (context, EmacsOpenActivity.class);
    open.putExtra (extraTarget (context), target);
    open.addFlags (Intent.FLAG_ACTIVITY_NEW_TASK);
    int id = target.hashCode ();
    PendingIntent tap
      = PendingIntent.getActivity (context, id, open,
				   PendingIntent.FLAG_UPDATE_CURRENT
				   | PendingIntent.FLAG_IMMUTABLE);

    NotificationManager manager
      = (NotificationManager) context.getSystemService (Context.NOTIFICATION_SERVICE);

    /* An approval's notification is keyed by its request, so the
       outcome replaces it.  */
    PendingIntent button = null;

    if (!deny.isEmpty ())
      {
	id = deny.hashCode ();
	button = PendingIntent.getBroadcast
	  (context, id, new Intent (denyAction (context)).setClass (context, NeomoonPush.class)
	   .putExtra ("id", deny),
	   PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
      }
    show (context, manager, id, title, body, tap, button);
  }
};
