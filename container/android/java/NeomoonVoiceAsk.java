/* The speech popup of another app, for NeomoonVoice on a phone without an
   offline recognition service: this activity has no window of its own, asks
   the package in the intent's extra "package" to recognize speech, and hands
   the words back.  build.sh adds it to the manifest.  */

package org.gnu.emacs;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;
import android.speech.RecognizerIntent;
import java.util.List;

public final class NeomoonVoiceAsk extends Activity
{
  @Override
  public void
  onCreate (Bundle state)
  {
    super.onCreate (state);
    if (state != null)
      return;   /* Made again while the popup is up: its answer still comes.  */
    try
      {
	startActivityForResult
	  (new Intent (RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
	   .setPackage (getIntent ().getStringExtra ("package"))
	   .putExtra (RecognizerIntent.EXTRA_LANGUAGE_MODEL,
		      RecognizerIntent.LANGUAGE_MODEL_FREE_FORM), 1);
      }
    catch (Exception e)
      {
	NeomoonVoice.asked (null, e.toString ());
	finish ();
      }
  }

  @Override
  protected void
  onActivityResult (int request, int result, Intent data)
  {
    List<String> words = (result != RESULT_OK || data == null ? null
			  : data.getStringArrayListExtra (RecognizerIntent.EXTRA_RESULTS));

    NeomoonVoice.asked (words == null || words.isEmpty () ? "" : words.get (0), null);
    finish ();
  }
}
