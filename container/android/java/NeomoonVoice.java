/* Neomoon's voice: push to talk, and replies read aloud.  build.sh copies
   this file into org/gnu/emacs and calls start from
   EmacsApplication.onCreate.

   Lisp (phone/neomoon-voice.el) and this class talk through small JSON
   files in ~/neomoon-voice/, each written beside and renamed into place,
   taken in the order of their numbers and deleted by whoever reads them:

     do-N.json  {"do": "listen", "words": [...]}  the finger is down
		{"do": "finish"}                  it is up: send the text
		{"do": "cancel"}                  drop what was heard
		{"do": "say", "text": T}          read T after what is queued
		{"do": "hush"}                    stop reading, forget the queue
     is-N.json  {"is": "listening"}               the microphone is open
		{"is": "asking"}                  another app's popup listens
		{"is": "partial", "text": T}      heard so far
		{"is": "heard", "text": T}        all of it, "" for nothing
		{"is": "failed", "text": WHY}     no text comes
		{"is": "reading"}                 a reply is being read
		{"is": "quiet"}                   the queue is empty
		{"is": "unread", "text": WHY}     a reply cannot be read

   The file "ready" says that this APK has the class: the Lisp is updated
   without the APK, so an older one must not offer the button.

   No audio leaves the phone.  Recognition is Android's on-device recognizer;
   without one, the first recognition service that has the language offline and
   names no language it would send away; without one, the popup of FUTO Voice
   Input, which is offline.  Else it fails and says what the phone has.
   A reply is read by a voice that needs no network, and only into
   headphones: pulling them out ends it.

   Everything runs on the main thread, as SpeechRecognizer demands.  Emacs
   compiles its Java with --release 7: no lambdas, and a local that an inner
   class uses must be final.  */

package org.gnu.emacs;

import android.Manifest;
import android.app.Activity;
import android.app.Application;
import android.content.BroadcastReceiver;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.media.AudioAttributes;
import android.media.AudioDeviceInfo;
import android.media.AudioFocusRequest;
import android.media.AudioManager;
import android.os.Bundle;
import android.os.FileObserver;
import android.os.Handler;
import android.os.Looper;
import android.speech.RecognitionListener;
import android.speech.RecognitionService;
import android.speech.RecognitionSupport;
import android.speech.RecognitionSupportCallback;
import android.speech.RecognizerIntent;
import android.speech.SpeechRecognizer;
import android.speech.tts.TextToSpeech;
import android.speech.tts.UtteranceProgressListener;
import android.speech.tts.Voice;
import android.util.Log;
import java.io.File;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Locale;
import org.json.JSONArray;
import org.json.JSONObject;

public final class NeomoonVoice
  implements RecognitionListener, TextToSpeech.OnInitListener,
	     AudioManager.OnAudioFocusChangeListener,
	     Application.ActivityLifecycleCallbacks
{
  private static final String TAG = "NeomoonVoice";

  /* How long the last words may take after the finger is up.  */
  private static final long LAST_WORDS_MS = 4000;

  /* How long a recognition service may take to say what it can.  */
  private static final long SUPPORT_MS = 2000;

  /* An offline recognizer that is a popup and no service.  */
  private static final String FUTO = "org.futo.voiceinput";

  /* The one instance; it holds the observer, which stops when collected.  */
  private static NeomoonVoice voice;

  private final Application app;
  private final File dir;
  private final Handler main = new Handler (Looper.getMainLooper ());
  private FileObserver observer;
  private int written;

  /* The activity on screen: only an activity can ask for the microphone.  */
  private Activity activity;

  private SpeechRecognizer recognizer;
  private Intent request;

  /* HELD while the finger is down; WANTED until the text was handed over;
     ACTIVE while the recognizer runs.  It ends by itself at a pause, so a
     held finger starts it again and HEARD keeps the parts.  */
  private boolean held, wanted, active;
  private String heard = "", partial = "";
  private int refusals;

  /* The service to use when Android has no on-device recognizer, once found.
     While looking: those LEFT to ask, what was FOUND so far in words, and the
     number of the question, so that a late answer to an old one is none.  */
  private ComponentName service;
  private List<ComponentName> left = new ArrayList<ComponentName> ();
  private String found = "";
  private int question;
  private boolean looking, popup;

  private TextToSpeech tts;
  private boolean ttsReady;
  private final List<String> waiting = new ArrayList<String> ();
  private int queued, utterance;
  private AudioFocusRequest focus;

  private final Runnable giveUp = new Runnable ()
    {
      @Override
      public void
      run ()
      {
	hand ();
      }
    };

  private final Runnable again = new Runnable ()
    {
      @Override
      public void
      run ()
      {
	if (wanted && held)
	  recognize ();
      }
    };

  public static void
  start (Application app)
  {
    try
      {
	voice = new NeomoonVoice (app);
      }
    catch (Exception e)
      {
	/* No "ready" file: Lisp offers no button.  */
	Log.w (TAG, "voice did not start", e);
      }
  }

  private
  NeomoonVoice (Application app) throws Exception
  {
    this.app = app;
    dir = new File (app.getFilesDir (), "neomoon-voice");
    dir.mkdirs ();
    /* What a killed app left is not for this one.  */
    File[] old = dir.listFiles ();
    if (old != null)
      for (File file : old)
	file.delete ();

    app.registerActivityLifecycleCallbacks (this);
    app.registerReceiver (new BroadcastReceiver ()
      {
	@Override
	public void
	onReceive (Context context, Intent intent)
	{
	  hush ();
	}
      }, new IntentFilter (AudioManager.ACTION_AUDIO_BECOMING_NOISY),
      Context.RECEIVER_NOT_EXPORTED);

    observer = new FileObserver (dir, FileObserver.MOVED_TO)
      {
	@Override
	public void
	onEvent (int event, String name)
	{
	  if (name != null && name.startsWith ("do-"))
	    main.post (new Runnable ()
	      {
		@Override
		public void
		run ()
		{
		  take ();
		}
	      });
	}
      };
    observer.startWatching ();
    write ("ready", "{}");
  }


  /* The files.  */

  private void
  write (String name, String text) throws Exception
  {
    File tmp = new File (dir, name + ".tmp");

    try (FileOutputStream out = new FileOutputStream (tmp))
      {
	out.write (text.getBytes (StandardCharsets.UTF_8));
      }
    if (!tmp.renameTo (new File (dir, name)))
      throw new Exception ("cannot rename " + tmp);
  }

  private void
  tell (String is, String text)
  {
    try
      {
	JSONObject json = new JSONObject ();
	json.put ("is", is);
	if (text != null)
	  json.put ("text", text);
	write (String.format (Locale.ROOT, "is-%08d.json", ++written), json.toString ());
      }
    catch (Exception e)
      {
	Log.w (TAG, "cannot tell Emacs " + is, e);
      }
  }

  /* Do what Lisp asked, oldest first.  */

  private void
  take ()
  {
    String[] names = dir.list ();

    if (names == null)
      return;
    Arrays.sort (names);
    for (String name : names)
      if (name.startsWith ("do-") && name.endsWith (".json"))
	{
	  File file = new File (dir, name);
	  try
	    {
	      JSONObject json
		= new JSONObject (new String (Files.readAllBytes (file.toPath ()),
					      StandardCharsets.UTF_8));
	      file.delete ();
	      act (json);
	    }
	  catch (Exception e)
	    {
	      file.delete ();
	      Log.w (TAG, "cannot do " + name, e);
	      fail (e.toString ());
	    }
	}
  }

  private void
  act (JSONObject json) throws Exception
  {
    String what = json.getString ("do");

    if (what.equals ("listen"))
      listen (json.optJSONArray ("words"));
    else if (what.equals ("finish"))
      finish ();
    else if (what.equals ("cancel"))
      cancel ();
    else if (what.equals ("say"))
      say (json.getString ("text"));
    else if (what.equals ("hush"))
      hush ();
  }


  /* Listening.  */

  private void
  listen (JSONArray words) throws Exception
  {
    hush ();
    cancel ();
    if (app.checkSelfPermission (Manifest.permission.RECORD_AUDIO)
	!= PackageManager.PERMISSION_GRANTED)
      {
	if (activity != null)
	  activity.requestPermissions (new String[] { Manifest.permission.RECORD_AUDIO }, 0);
	tell ("failed", "allow the microphone, then hold Talk again");
	return;
      }

    ArrayList<String> bias = new ArrayList<String> ();
    for (int i = 0; words != null && i < words.length (); i++)
      bias.add (words.getString (i));
    request = new Intent (RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
      .putExtra (RecognizerIntent.EXTRA_LANGUAGE_MODEL,
		 RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
      .putExtra (RecognizerIntent.EXTRA_LANGUAGE, Locale.getDefault ().toLanguageTag ())
      .putExtra (RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
      .putExtra (RecognizerIntent.EXTRA_ENABLE_FORMATTING,
		 RecognizerIntent.FORMATTING_OPTIMIZE_QUALITY)
      .putStringArrayListExtra (RecognizerIntent.EXTRA_BIASING_STRINGS, bias);
    held = wanted = true;
    heard = partial = "";
    refusals = 0;
    if (SpeechRecognizer.isOnDeviceRecognitionAvailable (app))
      open (SpeechRecognizer.createOnDeviceSpeechRecognizer (app));
    else if (service != null)
      open (SpeechRecognizer.createSpeechRecognizer (app, service));
    else
      {
	looking = true;
	found = "";
	left.clear ();
	for (ResolveInfo info : app.getPackageManager ().queryIntentServices
	       (new Intent (RecognitionService.SERVICE_INTERFACE), 0))
	  if (info.serviceInfo.exported)
	    left.add (new ComponentName (info.serviceInfo.packageName, info.serviceInfo.name));
	look ();
      }
  }

  private void
  open (SpeechRecognizer r)
  {
    recognizer = r;
    recognizer.setRecognitionListener (this);
    recognize ();
  }

  /* Ask the next service what it can.  */

  private void
  look ()
  {
    if (recognizer != null)
      recognizer.destroy ();
    recognizer = null;
    if (left.isEmpty ())
      {
	looking = false;
	popup ();
	return;
      }

    final ComponentName next = left.remove (0);
    final int asked = ++question;

    main.postDelayed (new Runnable ()
      {
	@Override
	public void
	run ()
	{
	  found (asked, next, null);
	}
      }, SUPPORT_MS);
    try
      {
	recognizer = SpeechRecognizer.createSpeechRecognizer (app, next);
	recognizer.checkRecognitionSupport (request, app.getMainExecutor (),
					    new RecognitionSupportCallback ()
	  {
	    @Override
	    public void
	    onSupportResult (RecognitionSupport support)
	    {
	      found (asked, next, support);
	    }

	    @Override
	    public void
	    onError (int error)
	    {
	      found (asked, next, null);
	    }
	  });
      }
    catch (Exception e)
      {
	Log.w (TAG, "cannot ask " + next, e);
	found (asked, next, null);
      }
  }

  /* NEXT answered question ASKED with SUPPORT, null for no answer.  */

  private void
  found (int asked, ComponentName next, RecognitionSupport support)
  {
    if (!looking || asked != question)
      return;
    question++;

    String mine = (support == null ? null
		   : ours (support.getInstalledOnDeviceLanguages ()));
    String says;

    if (support == null)
      says = "does not say if it is offline";
    else if (!support.getOnlineLanguages ().isEmpty ())
      says = "may use the network";
    else if (mine != null)
      {
	looking = false;
	service = next;
	request.putExtra (RecognizerIntent.EXTRA_LANGUAGE, mine);
	if (held)
	  open (recognizer);
	else
	  fail ("ready now, hold Talk again");
	return;
      }
    else if (ours (support.getPendingOnDeviceLanguages ()) != null)
      says = "is still fetching " + language ();
    else if ((mine = ours (support.getSupportedOnDeviceLanguages ())) != null)
      {
	request.putExtra (RecognizerIntent.EXTRA_LANGUAGE, mine);
	recognizer.triggerModelDownload (request);
	says = "was asked to fetch " + language () + ", try again later";
      }
    else
      says = "has no offline " + language ();
    found += (found.isEmpty () ? "" : "; ") + label (next.getPackageName ()) + " " + says;
    look ();
  }

  /* The one of TAGS that is the phone's language, its own region first.  */

  private static String
  ours (List<String> tags)
  {
    Locale own = Locale.getDefault ();
    String near = null;

    for (String tag : tags)
      if (tag.equalsIgnoreCase (own.toLanguageTag ()))
	return tag;
      else if (Locale.forLanguageTag (tag).getLanguage ().equals (own.getLanguage ()))
	near = tag;
    return near;
  }

  private static String
  language ()
  {
    return Locale.getDefault ().getDisplayLanguage ();
  }

  private String
  label (String name)
  {
    try
      {
	PackageManager manager = app.getPackageManager ();
	return (manager.getApplicationLabel (manager.getApplicationInfo (name, 0))
		+ " (" + name + ")");
      }
    catch (Exception e)
      {
	return name;
      }
  }

  /* No service will do: the popup of FUTO, or say what there is.  */

  private void
  popup ()
  {
    String apps = "";

    for (ResolveInfo info : app.getPackageManager ().queryIntentActivities
	   (new Intent (RecognizerIntent.ACTION_RECOGNIZE_SPEECH), 0))
      {
	String name = info.activityInfo.packageName;
	if (name.equals (FUTO) && activity != null)
	  {
	    popup = true;
	    tell ("asking", "FUTO Voice Input");
	    activity.startActivity (new Intent (activity, NeomoonVoiceAsk.class)
				    .putExtra ("package", name));
	    return;
	  }
	apps += (apps.isEmpty () ? "" : ", ") + label (name);
      }
    fail ("no offline speech recognition for " + language () + ". Services: "
	  + (found.isEmpty () ? "none" : found) + ". Popups: "
	  + (apps.isEmpty () ? "none" : apps)
	  + ". FUTO Voice Input would do");
  }

  /* NeomoonVoiceAsk's answer: the words, or WHY there are none.  */

  static void
  asked (String words, String why)
  {
    if (voice == null || !voice.popup)
      return;
    if (why != null)
      voice.fail (why);
    else
      {
	voice.heard = words;
	voice.hand ();
      }
  }

  private void
  recognize ()
  {
    active = true;
    partial = "";
    recognizer.startListening (request);
  }

  private void
  finish ()
  {
    if (!wanted)
      return;
    held = false;
    /* The search and the popup end by themselves.  */
    if (looking || popup)
      return;
    if (active)
      {
	recognizer.stopListening ();
	main.postDelayed (giveUp, LAST_WORDS_MS);
      }
    else
      hand ();
  }

  /* Give Lisp the text and let the microphone go.  */

  private void
  hand ()
  {
    if (!wanted)
      return;
    keep (partial);
    String text = heard;
    cancel ();
    tell ("heard", text);
  }

  private void
  fail (String why)
  {
    cancel ();
    tell ("failed", why);
  }

  private void
  cancel ()
  {
    held = wanted = active = looking = popup = false;
    heard = partial = "";
    main.removeCallbacks (giveUp);
    main.removeCallbacks (again);
    if (recognizer != null)
      recognizer.destroy ();
    recognizer = null;
  }

  /* Add TEXT to what was heard.  */

  private void
  keep (String text)
  {
    text = text.trim ();
    if (!text.isEmpty ())
      heard = heard.isEmpty () ? text : heard + " " + text;
    partial = "";
  }

  private static String
  best (Bundle results)
  {
    List<String> all
      = results.getStringArrayList (SpeechRecognizer.RESULTS_RECOGNITION);
    return all == null || all.isEmpty () || all.get (0) == null ? "" : all.get (0);
  }

  @Override
  public void
  onReadyForSpeech (Bundle params)
  {
    refusals = 0;
    if (wanted)
      tell ("listening", null);
  }

  @Override
  public void
  onPartialResults (Bundle results)
  {
    String text = best (results);

    if (!wanted || text.isEmpty () || text.equals (partial))
      return;
    partial = text;
    tell ("partial", heard.isEmpty () ? text : heard + " " + text);
  }

  @Override
  public void
  onResults (Bundle results)
  {
    if (!wanted)
      return;
    active = false;
    String text = best (results);
    keep (text.isEmpty () ? partial : text);
    if (held)
      main.post (again);
    else
      hand ();
  }

  @Override
  public void
  onError (int error)
  {
    if (!wanted)
      return;
    active = false;
    if (error == SpeechRecognizer.ERROR_NO_MATCH
	|| error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT)
      {
	/* A pause: a held finger may go on speaking.  */
	keep (partial);
	if (held)
	  main.post (again);
	else
	  hand ();
      }
    else if (held && ++refusals <= 3
	     && (error == SpeechRecognizer.ERROR_RECOGNIZER_BUSY
		 || error == SpeechRecognizer.ERROR_CLIENT))
      /* Started again before the last run was over.  */
      main.postDelayed (again, 150);
    else if (error == SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE)
      {
	recognizer.triggerModelDownload (request);
	fail ("Android has to fetch its offline speech model for "
	      + Locale.getDefault ().getDisplayLanguage () + " first; try again later");
      }
    else if (error == SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED)
      fail ("offline speech recognition does not know "
	    + Locale.getDefault ().getDisplayLanguage ());
    else if (!heard.isEmpty () || !partial.isEmpty ())
      /* What was heard before the error is not lost.  */
      hand ();
    else
      {
	service = null;   /* Look again the next time.  */
	fail ("speech recognition error " + error);
      }
  }

  @Override public void onBeginningOfSpeech () { }
  @Override public void onRmsChanged (float rms) { }
  @Override public void onBufferReceived (byte[] buffer) { }
  @Override public void onEndOfSpeech () { }
  @Override public void onEvent (int type, Bundle params) { }


  /* Reading aloud.  */

  private boolean
  headphones ()
  {
    AudioManager audio = (AudioManager) app.getSystemService (Context.AUDIO_SERVICE);

    for (AudioDeviceInfo device : audio.getDevices (AudioManager.GET_DEVICES_OUTPUTS))
      switch (device.getType ())
	{
	case AudioDeviceInfo.TYPE_WIRED_HEADSET:
	case AudioDeviceInfo.TYPE_WIRED_HEADPHONES:
	case AudioDeviceInfo.TYPE_USB_HEADSET:
	case AudioDeviceInfo.TYPE_BLUETOOTH_A2DP:
	case AudioDeviceInfo.TYPE_BLE_HEADSET:
	case AudioDeviceInfo.TYPE_HEARING_AID:
	  return true;
	}
    return false;
  }

  private void
  say (String text)
  {
    if (!headphones ())
      {
	hush ();
	tell ("unread", "no headphones");
	return;
      }
    if (tts == null)
      tts = new TextToSpeech (app, this);
    if (ttsReady)
      speak (text);
    else
      waiting.add (text);
  }

  @Override
  public void
  onInit (int status)
  {
    main.post (new Runnable ()
      {
	@Override
	public void
	run ()
	{
	  voiced ();
	}
      });
  }

  /* The engine answered: take an offline voice and read what waits.  */

  private void
  voiced ()
  {
    Voice offline = tts == null ? null : offline ();

    if (offline == null)
      {
	if (tts != null)
	  tts.shutdown ();
	tts = null;
	waiting.clear ();
	tell ("unread", "Android has no offline voice for "
	      + Locale.getDefault ().getDisplayLanguage ());
	return;
      }
    tts.setVoice (offline);
    tts.setAudioAttributes (attributes ());
    tts.setOnUtteranceProgressListener (new UtteranceProgressListener ()
      {
	@Override public void onStart (String id) { }
	@Override public void onDone (String id) { over (id); }
	@Override public void onError (String id) { over (id); }
	@Override public void onError (String id, int code) { over (id); }
	/* Only hush stops, and it counts for itself.  */
	@Override public void onStop (String id, boolean interrupted) { }
      });
    ttsReady = true;
    for (String text : waiting)
      speak (text);
    waiting.clear ();
  }

  /* The user's own voice if it is offline, else the best installed one of
     the phone's language; null when there is none.  */

  private Voice
  offline ()
  {
    Voice best = null, own = tts.getDefaultVoice ();
    String language = Locale.getDefault ().getLanguage ();

    if (own != null && usable (own, language))
      return own;
    if (tts.getVoices () != null)
      for (Voice v : tts.getVoices ())
	if (usable (v, language) && (best == null || v.getQuality () > best.getQuality ()))
	  best = v;
    return best;
  }

  private static boolean
  usable (Voice v, String language)
  {
    return (!v.isNetworkConnectionRequired ()
	    && v.getLocale ().getLanguage ().equals (language)
	    && !v.getFeatures ().contains (TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED));
  }

  private static AudioAttributes
  attributes ()
  {
    return new AudioAttributes.Builder ()
      .setUsage (AudioAttributes.USAGE_ASSISTANT)
      .setContentType (AudioAttributes.CONTENT_TYPE_SPEECH).build ();
  }

  private void
  speak (String text)
  {
    int most = TextToSpeech.getMaxSpeechInputLength ();

    if (queued == 0)
      {
	focus = new AudioFocusRequest.Builder (AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
	  .setAudioAttributes (attributes ())
	  .setOnAudioFocusChangeListener (this, main).build ();
	((AudioManager) app.getSystemService (Context.AUDIO_SERVICE)).requestAudioFocus (focus);
	tell ("reading", null);
      }
    for (int at = 0; at < text.length (); at += most)
      if (tts.speak (text.substring (at, Math.min (text.length (), at + most)),
		     TextToSpeech.QUEUE_ADD, null, Integer.toString (++utterance))
	  == TextToSpeech.SUCCESS)
	queued++;
    if (queued == 0)
      {
	silent ();
	tell ("unread", "Android's voice refused the text");
      }
  }

  /* The utterance ID was read, or failed.  */

  private void
  over (final String id)
  {
    main.post (new Runnable ()
      {
	@Override
	public void
	run ()
	{
	  /* One of a queue that hush dropped does not count.  */
	  if (queued > 0 && Integer.parseInt (id) > utterance - queued && --queued == 0)
	    silent ();
	}
      });
  }

  /* Nothing is left to read: other apps get their sound back.  */

  private void
  silent ()
  {
    queued = 0;
    if (focus != null)
      ((AudioManager) app.getSystemService (Context.AUDIO_SERVICE)).abandonAudioFocusRequest (focus);
    focus = null;
    tell ("quiet", null);
  }

  private void
  hush ()
  {
    waiting.clear ();
    if (queued == 0)
      return;
    tts.stop ();
    silent ();
  }

  @Override
  public void
  onAudioFocusChange (int change)
  {
    /* A call or another player.  */
    if (change == AudioManager.AUDIOFOCUS_LOSS
	|| change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT)
      hush ();
  }


  /* The activity on screen.  */

  @Override
  public void
  onActivityResumed (Activity activity)
  {
    this.activity = activity;
  }

  @Override
  public void
  onActivityPaused (Activity activity)
  {
    if (this.activity == activity)
      this.activity = null;
    /* Never listen behind another app: the finger is gone too.  */
    finish ();
  }

  @Override public void onActivityCreated (Activity activity, Bundle state) { }
  @Override public void onActivityStarted (Activity activity) { }
  @Override public void onActivityStopped (Activity activity) { }
  @Override public void onActivitySaveInstanceState (Activity activity, Bundle state) { }
  @Override public void onActivityDestroyed (Activity activity) { }
}
