/* Neomoon's Share target: text and files another app shares go to the
   session the user picks.  build.sh copies this file into org/gnu/emacs and adds the
   activity to the manifest.

   The payload is spooled to ~/neomoon-share/ID/ (the subject and text in
   the file "text", each stream under its display name), then the link
   neomoon://share?dir=ID opens Neomoon through EmacsOpenActivity, which
   starts Emacs or hands the link to the running one.  Lisp's
   neomoon-phone-share reads the spool, so no shared text passes through
   an emacsclient --eval string.

   A stream the app may not read without storage access (a file:// link,
   or a provider that checks the permission) asks for it: all files access
   in Settings; the share is tried once more when the user comes back.  Any other failure says so
   in a toast instead of vanishing.  */

package org.gnu.emacs;

import android.app.Activity;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
import android.os.Environment;
import android.provider.OpenableColumns;
import android.provider.Settings;
import android.util.Log;
import android.widget.Toast;
import java.io.File;
import java.io.FileNotFoundException;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;

public final class NeomoonShare extends Activity
{
  private static final String TAG = "NeomoonShare";

  private static final int ASK_STORAGE = 1;

  /* True once storage access was asked for: the retry does not ask again.  */
  private boolean asked;

  @Override
  public void
  onCreate (Bundle savedInstanceState)
  {
    super.onCreate (savedInstanceState);
    share ();
  }

  /* Spool the shared payload and open Neomoon on it; finish, unless
     storage access is being asked for.  */

  private void
  share ()
  {
    String id = Long.toString (System.currentTimeMillis ());
    File dir = new File (new File (getFilesDir (), "neomoon-share"), id);

    try
      {
	if (spool (getIntent (), dir))
	  {
	    Intent open = new Intent (Intent.ACTION_VIEW,
				      Uri.parse ("neomoon://share?dir=" + id));
	    open.setClass (this, EmacsOpenActivity.class);
	    startActivity (open);
	  }
      }
    catch (Exception e)
      {
	Log.w (TAG, "share failed", e);
	if (!asked && deniedStorage (e) && !hasStorage ())
	  {
	    asked = true;
	    askStorage ();
	    return;
	  }
	Toast.makeText (this, (hasStorage () || !deniedStorage (e)
			       ? (NeomoonPush.label (this)
				  + " could not take the share: " + e.getMessage ())
			       : (NeomoonPush.label (this)
				  + " needs storage access to read this file")),
			Toast.LENGTH_LONG).show ();
      }

    finish ();
  }

  /* Whether E is a refusal to read for want of a permission.  */

  private static boolean
  deniedStorage (Exception e)
  {
    String m = e.getMessage ();
    return (e instanceof SecurityException
	    || (e instanceof FileNotFoundException && m != null
		&& (m.contains ("EACCES") || m.contains ("ermission denied"))));
  }

  private boolean
  hasStorage ()
  {
    return Environment.isExternalStorageManager ();
  }

  /* Ask for storage access; the answer comes back to share again.  */

  private void
  askStorage ()
  {
    Toast.makeText (this, ("Allow " + NeomoonPush.label (this)
			   + " all files access to share this file"),
		    Toast.LENGTH_LONG).show ();
    startActivityForResult (new Intent (Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
					Uri.parse ("package:" + getPackageName ())),
			    ASK_STORAGE);
  }

  @Override
  protected void
  onActivityResult (int request, int result, Intent data)
  {
    if (request == ASK_STORAGE)
      share ();
  }

  /* Write the text and streams of INTENT into DIR; true if anything was.  */

  private boolean
  spool (Intent intent, File dir) throws Exception
  {
    List<Uri> streams = new ArrayList<Uri> ();
    StringBuilder text = new StringBuilder ();
    CharSequence subject = intent.getCharSequenceExtra (Intent.EXTRA_SUBJECT);
    CharSequence body = intent.getCharSequenceExtra (Intent.EXTRA_TEXT);
    int n = 0;

    if (Intent.ACTION_SEND_MULTIPLE.equals (intent.getAction ()))
      {
	List<Uri> list = intent.getParcelableArrayListExtra (Intent.EXTRA_STREAM, Uri.class);
	if (list != null)
	  streams.addAll (list);
      }
    else
      {
	Uri uri = intent.getParcelableExtra (Intent.EXTRA_STREAM, Uri.class);
	if (uri != null)
	  streams.add (uri);
      }

    if (subject != null && (body == null || !body.toString ().contains (subject)))
      text.append (subject).append ("\n");
    if (body != null)
      text.append (body);
    if (text.length () == 0 && streams.isEmpty ())
      return false;
    if (!dir.mkdirs ())
      throw new Exception ("cannot create " + dir);

    if (text.length () > 0)
      try (OutputStream out = new FileOutputStream (new File (dir, "text")))
	{
	  out.write (text.toString ().getBytes (StandardCharsets.UTF_8));
	}

    for (Uri uri : streams)
      {
	String name = "shared-" + (++n) + "-" + displayName (uri);
	try (InputStream in = getContentResolver ().openInputStream (uri);
	     OutputStream out = new FileOutputStream (new File (dir, name)))
	  {
	    byte[] buf = new byte[65536];
	    for (int r; (r = in.read (buf)) > 0; )
	      out.write (buf, 0, r);
	  }
      }

    return true;
  }

  /* The display name of URI, safe as a file name; "file" if it has none.  */

  private String
  displayName (Uri uri)
  {
    String name = null;

    try (Cursor c = getContentResolver ().query (uri, new String[] { OpenableColumns.DISPLAY_NAME },
						 null, null, null))
      {
	if (c != null && c.moveToFirst ())
	  name = c.getString (0);
      }
    catch (Exception e)
      {
	/* No name: the fallback below.  */
      }

    if (name == null)
      name = uri.getLastPathSegment ();
    if (name == null)
      return "file";
    name = name.replaceAll ("[^A-Za-z0-9._-]", "_");
    return name.isEmpty () || name.startsWith (".") ? "file" + name : name;
  }
}
