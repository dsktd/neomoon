/* The desktop's fonts, packed into the APK's assets/fonts, put where Emacs
   looks for them.  build.sh copies this file into org/gnu/emacs and calls
   install from EmacsApplication.onCreate.

   Emacs reads ~/fonts once, at its start: fonts that Lisp fetched into it
   (phone/neomoon-phone.el) are drawn only after another one, so each fresh
   install began with boxes.  Here they are in place before Emacs starts.  A
   font that is there already stays: Lisp may have fetched a newer one.

   Emacs compiles its Java with --release 7: no lambdas, and a local that an
   inner class uses must be final.  */

package org.gnu.emacs;

import android.content.Context;
import android.util.Log;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;

public final class NeomoonFonts
{
  private static final String TAG = "NeomoonFonts";

  public static void
  install (Context context)
  {
    File dir = new File (context.getFilesDir (), "fonts");

    try
      {
	dir.mkdirs ();
	for (String name : context.getAssets ().list ("fonts"))
	  {
	    File font = new File (dir, name);
	    /* Renamed into place when whole: Emacs reads every file here.  */
	    File tmp = new File (context.getFilesDir (), name + ".tmp");

	    if (font.exists ())
	      continue;
	    try (InputStream in = context.getAssets ().open ("fonts/" + name);
		 FileOutputStream out = new FileOutputStream (tmp))
	      {
		byte[] buffer = new byte[1 << 16];
		for (int n; (n = in.read (buffer)) > 0; )
		  out.write (buffer, 0, n);
	      }
	    if (!tmp.renameTo (font))
	      throw new Exception ("cannot rename " + tmp);
	  }
      }
    catch (Exception e)
      {
	/* Lisp fetches what is missing.  */
	Log.w (TAG, "fonts not installed", e);
      }
  }
}
