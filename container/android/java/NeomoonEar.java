/* Neomoon's ear: words from sound, inside the app.  build.sh copies this
   file into org/gnu/emacs, beside the classes and the library of
   sherpa-onnx (flake.nix, devShells.android).

   The model is no part of the APK: fetch gets it once, checked against its
   digest, into a directory that is there only when it is whole.  Nothing here
   needs Android, so it runs on a computer too, with the engine's library for
   one.  NeomoonVoice has the microphone; it calls ready and fetch anywhere and
   the rest on one thread.  */

package org.gnu.emacs;

import com.k2fsa.sherpa.onnx.OnlineModelConfig;
import com.k2fsa.sherpa.onnx.OnlineRecognizer;
import com.k2fsa.sherpa.onnx.OnlineRecognizerConfig;
import com.k2fsa.sherpa.onnx.OnlineStream;
import com.k2fsa.sherpa.onnx.OnlineTransducerModelConfig;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.security.MessageDigest;
import java.util.Locale;

final class NeomoonEar
{
  static final int RATE = 16000;

  /* English, with capitals and full stops; its README names the licence.  */
  private static final String MODEL = "sherpa-onnx-streaming-zipformer-en-kroko-2025-08-06";
  private static final String URL
    = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/" + MODEL + ".tar.bz2";
  private static final String SHA256
    = "c8676e5ff9ac2a85296e53ee0fd4d5fb1db6770e7a7647166eeafe349ade6834";
  static final String LANGUAGE = "en";

  /* The model gives a word only once it heard what follows it.  */
  private static final float[] SILENCE = new float[RATE * 8 / 10];

  interface Progress
  {
    void at (int percent);
  }

  private final File parent, model;
  private OnlineRecognizer recognizer;
  private OnlineStream stream;

  NeomoonEar (File parent)
  {
    this.parent = parent;
    model = new File (parent, MODEL);
  }

  /* Whether the model is here.  */

  boolean
  ready ()
  {
    return model.isDirectory ();
  }

  /* Load the model, which takes a moment; once.  */

  void
  load ()
  {
    if (recognizer != null)
      return;
    recognizer = new OnlineRecognizer
      (OnlineRecognizerConfig.builder ()
       .setOnlineModelConfig
       (OnlineModelConfig.builder ()
	.setTransducer (OnlineTransducerModelConfig.builder ()
			.setEncoder (path ("encoder.onnx"))
			.setDecoder (path ("decoder.onnx"))
			.setJoiner (path ("joiner.onnx")).build ())
	.setTokens (path ("tokens.txt"))
	.setNumThreads (2).setDebug (false).build ())
       /* The finger says where a message ends.  */
       .setEnableEndpoint (false).build ());
  }

  private String
  path (String name)
  {
    return new File (model, name).getPath ();
  }

  /* Begin a message.  */

  void
  begin ()
  {
    load ();
    end ();
    stream = recognizer.createStream ();
  }

  /* All of the message's words so far, after these SAMPLES.  */

  String
  hear (float[] samples)
  {
    stream.acceptWaveform (samples, RATE);
    return words ();
  }

  /* All of its words: no more sound comes.  */

  String
  last ()
  {
    stream.acceptWaveform (SILENCE, RATE);
    stream.inputFinished ();
    return words ();
  }

  private String
  words ()
  {
    while (recognizer.isReady (stream))
      recognizer.decode (stream);
    return recognizer.getResult (stream).getText ().trim ();
  }

  /* Drop the message.  */

  void
  end ()
  {
    if (stream != null)
      stream.release ();
    stream = null;
  }

  /* Get the model.  */

  void
  fetch (Progress progress) throws Exception
  {
    File archive = new File (parent, "model.tar.bz2"), unpacked = new File (parent, "model.new");

    if (ready ())
      return;
    remove (unpacked);
    if (!unpacked.mkdirs ())
      throw new Exception ("cannot make " + unpacked);
    try
      {
	download (archive, progress);
	/* Android has tar and bzip2, but Java has no bzip2.  */
	Process tar = new ProcessBuilder ("tar", "-xjf", archive.getPath (),
					  "-C", unpacked.getPath ())
	  .redirectErrorStream (true).start ();
	tar.getOutputStream ().close ();
	byte[] said = new byte[500];
	int n = tar.getInputStream ().read (said);
	while (tar.getInputStream ().read (new byte[500]) > 0)
	  ;
	if (tar.waitFor () != 0)
	  throw new Exception ("cannot unpack the model: "
			       + (n > 0 ? new String (said, 0, n, "UTF-8").trim () : "tar failed"));
	if (!new File (unpacked, MODEL).renameTo (model))
	  throw new Exception ("cannot rename the model");
      }
    finally
      {
	archive.delete ();
	remove (unpacked);
      }
  }

  private static void
  download (File to, Progress progress) throws Exception
  {
    HttpURLConnection link = (HttpURLConnection) new URL (URL).openConnection ();
    MessageDigest digest = MessageDigest.getInstance ("SHA-256");
    byte[] buffer = new byte[1 << 16];
    long got = 0, size;
    int percent = -1;

    link.setConnectTimeout (20000);
    link.setReadTimeout (20000);
    try
      {
	if (link.getResponseCode () != 200)
	  throw new Exception ("the server says " + link.getResponseCode ());
	size = link.getContentLengthLong ();
	try (InputStream in = link.getInputStream ();
	     OutputStream out = new FileOutputStream (to))
	  {
	    for (int n; (n = in.read (buffer)) > 0; got += n)
	      {
		out.write (buffer, 0, n);
		digest.update (buffer, 0, n);
		if (size > 0 && (int) (got * 100 / size) != percent)
		  progress.at (percent = (int) (got * 100 / size));
	      }
	  }
      }
    finally
      {
	link.disconnect ();
      }

    StringBuilder hex = new StringBuilder ();
    for (byte b : digest.digest ())
      hex.append (String.format (Locale.ROOT, "%02x", b));
    if (!hex.toString ().equals (SHA256))
      throw new Exception ("what came is not the model (" + got + " bytes)");
  }

  private static void
  remove (File file)
  {
    File[] inside = file.listFiles ();

    if (inside != null)
      for (File f : inside)
	remove (f);
    file.delete ();
  }
}
