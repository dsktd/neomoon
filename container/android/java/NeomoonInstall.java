/* Neomoon's own update: the APK that Lisp fetched and checked replaces this
   one, without Android's installer app.  build.sh copies this file into
   org/gnu/emacs and calls start from EmacsApplication.onCreate.

   Only this app can be installed so: the session is bound to its own id,
   and Android refuses an APK signed with another key.  Android asks nothing
   when an app updates itself, except once whether it may install at all;
   where it does want a confirmation it is shown.

   Lisp (remote/neomoon-remote.el) writes ~/neomoon-install/do when
   ~/.emacs.d/nm-remote/neomoon.apk is whole, and reads what became of it from
   "is" there, each written beside and renamed into place:

     {"is": "asking"}                Android wants a confirmation
     {"is": "failed", "text": WHY}   it is not installed

   A success has no message: Android ends the app to replace it.  The new one
   may not open itself, so a notification does on a tap.  The file "ready"
   says that this APK has the class.

   Emacs compiles its Java with --release 7: no lambdas, and a local that an
   inner class uses must be final.  */

package org.gnu.emacs;

import android.app.Application;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageInstaller;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.FileObserver;
import android.provider.Settings;
import android.util.Log;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import org.json.JSONObject;

public final class NeomoonInstall extends BroadcastReceiver
{
  private static final String TAG = "NeomoonInstall";

  /* It stops when collected.  */
  private static FileObserver observer;

  private static File
  dir (Context context)
  {
    return new File (context.getFilesDir (), "neomoon-install");
  }

  /* The broadcast with a session's outcome.  */

  private static String
  outcome (Context context)
  {
    return context.getPackageName () + ".INSTALL";
  }

  public static void
  start (final Application app)
  {
    try
      {
	dir (app).mkdirs ();
	new File (dir (app), "do").delete ();
	new File (dir (app), "is").delete ();
	observer = new FileObserver (dir (app), FileObserver.MOVED_TO)
	  {
	    /* On a thread of its own, where copying may take its time.  */
	    @Override
	    public void
	    onEvent (int event, String name)
	    {
	      if ("do".equals (name) && new File (dir (app), name).delete ())
		install (app);
	    }
	  };
	observer.startWatching ();
	write (app, "ready", "{}");
      }
    catch (Exception e)
      {
	/* No "ready" file: Lisp opens Android's installer.  */
	Log.w (TAG, "no installer", e);
      }
  }

  private static void
  write (Context context, String name, String text) throws Exception
  {
    File tmp = new File (dir (context), name + ".tmp");

    try (FileOutputStream out = new FileOutputStream (tmp))
      {
	out.write (text.getBytes (StandardCharsets.UTF_8));
      }
    if (!tmp.renameTo (new File (dir (context), name)))
      throw new Exception ("cannot rename " + tmp);
  }

  private static void
  tell (Context context, String is, String text)
  {
    try
      {
	JSONObject json = new JSONObject ();
	json.put ("is", is);
	if (text != null)
	  json.put ("text", text);
	write (context, "is", json.toString ());
      }
    catch (Exception e)
      {
	Log.w (TAG, "cannot tell Emacs " + is, e);
      }
  }

  private static void
  install (Context context)
  {
    File apk = new File (context.getFilesDir (), ".emacs.d/nm-remote/neomoon.apk");
    String id = context.getPackageName ();

    try
      {
	if (!context.getPackageManager ().canRequestPackageInstalls ())
	  {
	    context.startActivity (new Intent (Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
					       Uri.parse ("package:" + id))
				   .addFlags (Intent.FLAG_ACTIVITY_NEW_TASK));
	    tell (context, "failed", "allow this app to install apps, then tap Update again");
	    return;
	  }

	PackageInstaller installer = context.getPackageManager ().getPackageInstaller ();
	/* What an earlier try left.  */
	for (PackageInstaller.SessionInfo old : installer.getMySessions ())
	  installer.abandonSession (old.getSessionId ());

	PackageInstaller.SessionParams params
	  = new PackageInstaller.SessionParams (PackageInstaller.SessionParams.MODE_FULL_INSTALL);
	params.setAppPackageName (id);
	params.setSize (apk.length ());
	params.setInstallReason (PackageManager.INSTALL_REASON_USER);
	params.setRequireUserAction (PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED);
	try (PackageInstaller.Session session
	       = installer.openSession (installer.createSession (params)))
	  {
	    try (InputStream in = new FileInputStream (apk);
		 OutputStream out = session.openWrite ("neomoon.apk", 0, apk.length ()))
	      {
		byte[] buffer = new byte[1 << 16];
		for (int n; (n = in.read (buffer)) > 0; )
		  out.write (buffer, 0, n);
		session.fsync (out);
	      }
	    /* Mutable: Android puts the outcome into it.  */
	    session.commit (PendingIntent.getBroadcast
			    (context, 0,
			     new Intent (outcome (context)).setClass (context, NeomoonInstall.class),
			     PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_MUTABLE)
			    .getIntentSender ());
	  }
      }
    catch (Exception e)
      {
	Log.w (TAG, "cannot install", e);
	tell (context, "failed", e.toString ());
      }
  }

  @Override
  public void
  onReceive (Context context, Intent intent)
  {
    if (Intent.ACTION_MY_PACKAGE_REPLACED.equals (intent.getAction ()))
      {
	NeomoonPush.post (context, "Updated. Tap to open it again.");
	return;
      }
    if (!outcome (context).equals (intent.getAction ()))
      return;

    int status = intent.getIntExtra (PackageInstaller.EXTRA_STATUS,
				     PackageInstaller.STATUS_FAILURE);
    if (status == PackageInstaller.STATUS_PENDING_USER_ACTION)
      {
	Intent confirm = intent.getParcelableExtra (Intent.EXTRA_INTENT, Intent.class);
	try
	  {
	    context.startActivity (confirm.addFlags (Intent.FLAG_ACTIVITY_NEW_TASK));
	    tell (context, "asking", null);
	  }
	catch (Exception e)
	  {
	    tell (context, "failed", "Android's question cannot be shown: " + e);
	  }
      }
    else if (status != PackageInstaller.STATUS_SUCCESS)
      tell (context, "failed",
	    intent.getStringExtra (PackageInstaller.EXTRA_STATUS_MESSAGE)
	    + " (" + status + ")");
  }
}
