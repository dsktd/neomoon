#!/usr/bin/env bash
# The Neomoon APK (net.dsktd.neomoon): GNU Emacs for Android, aarch64, with Neomoon's boot.
# Usage, from the repository root:
#   NEOMOON_KEYSTORE=/host/path/neomoon.keystore nix develop .#android -c container/android/build.sh
# A host with programs.neomoon.remote.apk.enable runs this from its user unit neomoon-apk instead
# (nix/neomoon.nix). APP_ID and APP_NAME make an app of its own (another host's), which lives
# beside the default one on a phone: nothing below or in java/ names the id or the label.
# The Emacs source is the pristine pinned fetch $EMACS_SRC (flake.nix, devShells.android); the
# build rebrands a throwaway copy of it. nm-boot.el comes from container/emacs-next/remote at
# build time, so the APK ships the tree's own copy. The iroh client is the service's own crate
# (container/services/neomoon-iroh), cross-built here for aarch64 Android.
# Out: $NEOMOON_APK_OUT (default container/android/out)/neomoon.apk, neomoon.apk.version and
# neomoon.apk.app-id, the files the gateway serves at /client/apk/ (NEOMOON_APK).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
APP_ID=${APP_ID:-net.dsktd.neomoon}
APP_NAME=${APP_NAME:-Neomoon}
API=${API:-37} # minSdk
OUT=${NEOMOON_APK_OUT:-$here/out}
# Both are put into the manifest, the Java sources and nm-apk.el by sed, as they are
printf '%s\n' "$APP_ID" | grep -Eqx '[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z][a-zA-Z0-9_]*)+' \
  || { echo "build.sh: APP_ID $APP_ID is not a Java package name (a.b, letters, digits, _)" >&2; exit 2; }
case $APP_NAME in '' | *[\"\&\<\>\|\\]*)
  echo "build.sh: APP_NAME must be set and hold none of \" & < > | \\" >&2; exit 2 ;;
esac
: "${ANDROID_HOME:?run inside nix develop .#android}"
: "${EMACS_SRC:?run inside nix develop .#android}"
: "${SHERPA_JAR:?run inside nix develop .#android}" "${SHERPA_AAR:?run inside nix develop .#android}"
: "${FONTS:?run inside nix develop .#android}"
NDK=$(find "$ANDROID_HOME/ndk" -mindepth 1 -maxdepth 1 | head -1)
LLVM="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
BT=$(find "$ANDROID_HOME/build-tools" -mindepth 1 -maxdepth 1 | head -1)
JAR="$ANDROID_HOME/platforms/android-37.2/android.jar"
W=$(mktemp -d "${TMPDIR:-/tmp}/neomoon-apk.XXXXXX")
trap 'rm -rf "$W"' EXIT
start=$(date +%s)

# 1. A writable copy of the pinned source.
mkdir -p "$W/bin" "$OUT"
cp -r "$EMACS_SRC" "$W/src"
chmod -R u+w "$W/src"
cd "$W/src"

# 2. Rebrand. Java classes stay in org.gnu.emacs; only the application id changes.
sed -i "s|android:authorities=\"org.gnu.emacs\"|android:authorities=\"$APP_ID\"|;
        s|android:label=\"Emacs\"|android:label=\"$APP_NAME\"|" java/AndroidManifest.xml.in
# versionCode: the minute (Unix time / 60) of the last commit touching what the APK ships, so it
# rises with every packaging change, even two in one hour, stays above the old yyDDDHH codes
# (2635xxx) and below Android's 2100000000 limit.
# A tree with no git history (the store copy the host unit builds, which passes VERSION_CODE
# itself) falls back to the build's own minute.
if [ -z "${VERSION_CODE:-}" ]; then
  ct=$(git -C "$repo" log -1 --format=%ct \
    -- container/android flake.nix flake.lock container/emacs-next/remote/nm-boot.el \
    container/services/neomoon-iroh container/emacs/fonts 2>/dev/null || true)
  VERSION_CODE=$((${ct:-$(date +%s)} / 60))
fi
sed -i "s|android:versionCode=\"30\"|android:versionCode=\"$VERSION_CODE\"|" java/AndroidManifest.xml.in
# Target the same level as the minimum (Android 17 only); the pinned source says 36.
sed -i "s|android:targetSdkVersion=\"[0-9]*\"|android:targetSdkVersion=\"$API\"|" java/AndroidManifest.xml.in
grep -q "android:targetSdkVersion=\"$API\"" java/AndroidManifest.xml.in
sed -i "s|(\"org.gnu.emacs\",|(\"$APP_ID\",|g" \
  java/org/gnu/emacs/EmacsDocumentsProvider.java \
  java/org/gnu/emacs/EmacsService.java \
  java/org/gnu/emacs/EmacsNoninteractive.java \
  java/org/gnu/emacs/EmacsDesktopNotification.java
sed -i "s|setPackage (\"org.gnu.emacs\")|setPackage (\"$APP_ID\")|" \
  java/org/gnu/emacs/EmacsDesktopNotification.java
# Pairing links: neomoon://pair?gw=..&code=..&pin=.. (the desktop's neomoon-devices-pair QR code) open
# Neomoon, which hands the URI to Emacs like org-protocol links; default.el pairs from it.
sed -i 's|^\( *\)<data android:scheme="org-protocol"/>|&\n\1<data android:scheme="neomoon"/>|' \
  java/AndroidManifest.xml.in
sed -i 's|scheme.equals ("org-protocol"))|(scheme.equals ("org-protocol") \|\| scheme.equals ("neomoon")))|' \
  java/org/gnu/emacs/EmacsOpenActivity.java
grep -q 'android:scheme="neomoon"' java/AndroidManifest.xml.in
grep -q 'scheme.equals ("neomoon")' java/org/gnu/emacs/EmacsOpenActivity.java
# The LAN: an app that targets Android 17 reaches local addresses only with this permission, asked
# for at the start by NeomoonPush; without it the iroh client never gets the direct path to a host
# on the same network.
sed -i 's|^\( *\)<uses-permission android:name="android.permission.POST_NOTIFICATIONS" */>|&\n\1<uses-permission android:name="android.permission.ACCESS_LOCAL_NETWORK"/>|' \
  java/AndroidManifest.xml.in
grep -q 'android.permission.ACCESS_LOCAL_NETWORK' java/AndroidManifest.xml.in
# Push: NeomoonPush receives UnifiedPush messages and posts notifications while Emacs is
# closed; the app registers with the distributor at every start.
cp "$here/java/NeomoonPush.java" java/org/gnu/emacs/
sed -i 's|^\( *\)<receiver android:name=".EmacsDesktopNotification.CancellationReceiver"|\1<receiver android:name=".NeomoonPush" android:exported="true">\n\1  <intent-filter>\n\1    <action android:name="org.unifiedpush.android.connector.MESSAGE"/>\n\1    <action android:name="org.unifiedpush.android.connector.NEW_ENDPOINT"/>\n\1    <action android:name="org.unifiedpush.android.connector.REGISTRATION_FAILED"/>\n\1    <action android:name="org.unifiedpush.android.connector.UNREGISTERED"/>\n\1  </intent-filter>\n\1</receiver>\n\n&|' \
  java/AndroidManifest.xml.in
sed -i 's|^\( *\)super.onCreate ();|\1NeomoonPush.register (this);\n&|' \
  java/org/gnu/emacs/EmacsApplication.java
grep -q 'android:name=".NeomoonPush"' java/AndroidManifest.xml.in
grep -q 'NeomoonPush.register' java/org/gnu/emacs/EmacsApplication.java
# Share: NeomoonShare takes text and files of any type from another app's Share sheet; Lisp asks who gets them.
# Translucent, not NoDisplay: it may stay open while it asks for storage access.
cp "$here/java/NeomoonShare.java" java/org/gnu/emacs/
sed -i 's|^\( *\)<activity android:name="org.gnu.emacs.EmacsMultitaskActivity"|\1<activity android:name=".NeomoonShare" android:exported="true" android:label="'"$APP_NAME"'"\n\1          android:theme="@android:style/Theme.Translucent.NoTitleBar" android:excludeFromRecents="true">\n\1  <intent-filter>\n\1    <action android:name="android.intent.action.SEND"/>\n\1    <action android:name="android.intent.action.SEND_MULTIPLE"/>\n\1    <category android:name="android.intent.category.DEFAULT"/>\n\1    <data android:mimeType="*/*"/>\n\1  </intent-filter>\n\1</activity>\n\n&|' \
  java/AndroidManifest.xml.in
grep -q 'android:name=".NeomoonShare"' java/AndroidManifest.xml.in
grep -qF "android:name=\".NeomoonShare\" android:exported=\"true\" android:label=\"$APP_NAME\"" java/AndroidManifest.xml.in
# Voice: NeomoonVoice listens while the user holds Talk and reads replies aloud, for
# phone/neomoon-voice.el; the source's manifest already asks for the microphone.
cp "$here/java/NeomoonVoice.java" "$here/java/NeomoonVoiceAsk.java" "$here/java/NeomoonEar.java" java/org/gnu/emacs/
# NeomoonEar's engine, sherpa-onnx as released: its classes, which make finds beside Emacs' own,
# and its library with the ONNX runtime inside (NEOMOON_LIBS, below)
unzip -q "$SHERPA_JAR" 'com/*' -d java
# The library makes and reads these classes by name: R8 would drop what no Java calls
echo '-keep class com.k2fsa.sherpa.onnx.** { *; }' >>java/proguard.conf
unzip -q -j "$SHERPA_AAR" jni/arm64-v8a/libsherpa-onnx-jni.so -d "$W"
sed -i 's|^\( *\)<activity android:name="org.gnu.emacs.EmacsMultitaskActivity"|\1<activity android:name=".NeomoonVoiceAsk" android:exported="false"\n\1          android:theme="@android:style/Theme.Translucent.NoTitleBar" android:excludeFromRecents="true"/>\n\n&|' \
  java/AndroidManifest.xml.in
grep -q 'android:name=".NeomoonVoiceAsk"' java/AndroidManifest.xml.in
sed -i 's|^\( *\)super.onCreate ();|&\n\1NeomoonVoice.start (this);|' \
  java/org/gnu/emacs/EmacsApplication.java
grep -q 'NeomoonVoice.start' java/org/gnu/emacs/EmacsApplication.java
grep -q 'android.permission.RECORD_AUDIO' java/AndroidManifest.xml.in
# Install: NeomoonInstall replaces this app with the update Lisp fetched; the source's manifest
# already asks for both permissions it takes.
cp "$here/java/NeomoonInstall.java" java/org/gnu/emacs/
sed -i 's|^\( *\)<receiver android:name=".EmacsDesktopNotification.CancellationReceiver"|\1<receiver android:name=".NeomoonInstall" android:exported="false"/>\n\n&|' \
  java/AndroidManifest.xml.in
grep -q 'android:name=".NeomoonInstall"' java/AndroidManifest.xml.in
grep -q 'android.permission.REQUEST_INSTALL_PACKAGES' java/AndroidManifest.xml.in
grep -q 'android.permission.UPDATE_PACKAGES_WITHOUT_USER_ACTION' java/AndroidManifest.xml.in
sed -i 's|^\( *\)super.onCreate ();|&\n\1NeomoonInstall.start (this);|' \
  java/org/gnu/emacs/EmacsApplication.java
grep -q 'NeomoonInstall.start' java/org/gnu/emacs/EmacsApplication.java
# Fonts: NeomoonFonts puts the ones packed in assets/fonts (the files the gateway serves at /fonts)
# where Emacs looks, before it starts; the next sed packs them.
cp "$here/java/NeomoonFonts.java" java/org/gnu/emacs/
sed -i 's|^\( *\)super.onCreate ();|\1NeomoonFonts.install (this);\n&|' \
  java/org/gnu/emacs/EmacsApplication.java
grep -q 'NeomoonFonts.install' java/org/gnu/emacs/EmacsApplication.java
install -D -m 644 -t "$W/fonts" "$FONTS"/*.ttf "$repo"/container/emacs/fonts/*.ttf
sed -i 's|^# Compress files if AAPT otherwise will not\.$|# Neomoon: the fonts.\n\t$(AM_V_SILENT) cp -r $(NEOMOON_FONTS) install_temp/assets/fonts\n&|' \
  java/Makefile.in
grep -q 'Neomoon: the fonts' java/Makefile.in
# Widget: NeomoonWidget shows the roles' busy state and what waits on the user, from the silent
# status pushes NeomoonPush hands it; a tap opens Neomoon.
cp "$here/java/NeomoonWidget.java" java/org/gnu/emacs/
sed -i 's|^\( *\)<receiver android:name=".EmacsDesktopNotification.CancellationReceiver"|\1<receiver android:name=".NeomoonWidget" android:exported="true">\n\1  <intent-filter>\n\1    <action android:name="android.appwidget.action.APPWIDGET_UPDATE"/>\n\1  </intent-filter>\n\1  <meta-data android:name="android.appwidget.provider" android:resource="@xml/neomoon_widget"/>\n\1</receiver>\n\n&|' \
  java/AndroidManifest.xml.in
grep -q 'android:name=".NeomoonWidget"' java/AndroidManifest.xml.in
mkdir -p java/res/xml java/res/layout
cat >java/res/xml/neomoon_widget.xml <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<appwidget-provider xmlns:android="http://schemas.android.com/apk/res/android"
    android:minWidth="180dp" android:minHeight="40dp"
    android:updatePeriodMillis="0"
    android:initialLayout="@layout/neomoon_widget"
    android:resizeMode="horizontal|vertical"/>
XML
cat >java/res/layout/neomoon_widget.xml <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<TextView xmlns:android="http://schemas.android.com/apk/res/android"
    android:id="@+id/neomoon_widget_text"
    android:layout_width="match_parent" android:layout_height="match_parent"
    android:padding="8dp" android:textSize="14sp" android:gravity="center_vertical"
    android:textColor="#ffffff" android:background="#cc202020"/>
XML
grep -q 'neomoon_widget_text' java/res/layout/neomoon_widget.xml
# Neomoon's Lisp goes in assets/lisp/site-lisp, which update-subdirs puts on load-path and the
# lisp build byte-compiles: default.el, the tree's nm-boot.el and nm-apk.el, the version code
# nm-remote-update compares with the gateway's /client/apk/manifest, and the app id it checks
# the manifest's against.
mkdir -p lisp/site-lisp
cp "$here/site-lisp/default.el" "$repo/container/emacs-next/remote/nm-boot.el" lisp/site-lisp/
printf ';;; nm-apk.el --- The APK this Emacs runs in -*- lexical-binding: t -*-\n(defconst nm-apk-version-code %s)\n(defconst nm-apk-app-id "%s")\n(provide (quote nm-apk))\n' \
  "$VERSION_CODE" "$APP_ID" >lisp/site-lisp/nm-apk.el
# The iroh client goes in lib/arm64-v8a/ as libneomoon-iroh.so: Android keeps a lib*.so there
# executable (the manifest extracts native libraries), and Emacs has that directory on
# exec-path. NEOMOON_LIBS is ours, so nothing else of the build links against it.
sed -i 's|^\(\t\$(AM_V_at) chmod +x install_temp/lib/\$(ANDROID_ABI)/librcs2log.so\)$|\1\n\t$(AM_V_at) cp -f $(NEOMOON_LIBS) install_temp/lib/$(ANDROID_ABI)\n\t$(AM_V_at) $(NEOMOON_STRIP) --strip-unneeded install_temp/lib/$(ANDROID_ABI)/libemacs.so|' \
  java/Makefile.in
grep -q 'NEOMOON_STRIP' java/Makefile.in
grep -q 'android:extractNativeLibs="true"' java/AndroidManifest.xml.in
# No Lisp source beside its byte code: Emacs loads the .elc, and the .el (76 MB of the assets)
# only served help's links to the source. A file with no .elc (subdirs.el, leim-list.el) stays.
sed -i 's|^# Compress files if AAPT otherwise will not\.$|# Neomoon: no Lisp source beside its byte code (the phone never loads it).\n\t$(AM_V_SILENT) cd install_temp/assets/lisp \&\& find . -name "*.elc" \| sed "s/c$$//" \| xargs rm -f\n&|' \
  java/Makefile.in
grep -q 'Neomoon: no Lisp source' java/Makefile.in
# Nor what only a desktop reader opens (#578): the info manuals (6 MB), the input methods of leim
# (4 MB; startup loads leim-list only if there), the tutorials, refcards and NEWS files of etc.
sed -i 's|^# Compress files if AAPT otherwise will not\.$|# Neomoon: no manuals, input methods, tutorials, refcards or NEWS.\n\t$(AM_V_SILENT) rm -rf install_temp/assets/info/* install_temp/assets/lisp/leim install_temp/assets/etc/tutorials install_temp/assets/etc/refcards install_temp/assets/etc/NEWS* install_temp/assets/etc/*-NEWS\n&|' \
  java/Makefile.in
grep -q 'Neomoon: no manuals' java/Makefile.in
# The icon (res/icon.png, 192 px).
rm -f java/res/mipmap-v26/emacs_icon.xml
cp "$here/res/icon.png" java/res/mipmap/emacs_icon.png

# 3. aapt wrapper: rename the manifest package on "package" runs only, so R.java stays in
#    org.gnu.emacs.
cat >"$W/bin/aapt" <<EOF
#!/usr/bin/env bash
if [ "\$1" = p ] || [ "\$1" = package ]; then
  c=\$1; shift; exec "$BT/aapt" "\$c" --rename-manifest-package "$APP_ID" "\$@"
fi
exec "$BT/aapt" "\$@"
EOF
chmod +x "$W/bin/aapt"

# 4. Signing key: a keystore on the host, never in git, named by NEOMOON_KEYSTORE (alias
#    "Emacs keystore"). Runtime updates only install over an APK signed with the same key, so
#    keep it. A missing file gets a fresh key (password "android" unless NEOMOON_KS_PASS).
KS=${NEOMOON_KEYSTORE:?set NEOMOON_KEYSTORE to the signing keystore path on the host}
KS_PASS=${NEOMOON_KS_PASS:-android}
# Both reach the signing tools through make's SIGN_EMACS variables, single-quoted for the recipe's
# shell (a path with spaces works); make would still expand a $, and a ' or newline ends the quote
for v in "$KS" "$KS_PASS"; do
  case $v in *\'* | *\$* | *"
"*)
    echo "build.sh: the keystore path and password must hold no ', \$ or newline" >&2; exit 2 ;;
  esac
done
if [ ! -f "$KS" ]; then
  # made 0600 from the start: keystoreFile may name a directory others can read
  (umask 077 && mkdir -p "$(dirname "$KS")" && keytool -genkeypair -keystore "$KS" \
    -alias "Emacs keystore" -keyalg RSA -keysize 2048 -validity 10000 \
    -storepass "$KS_PASS" -keypass "$KS_PASS" -dname "CN=Neomoon" >/dev/null 2>&1)
  chmod 600 "$KS"
fi

# 5. The iroh client. Its target directory is kept between builds, for the crates it uses. Its own part
# goes: cargo sees a change by a file's date, and in the Nix store each file is from 1970.
CLANG="$LLVM/aarch64-linux-android$API-clang"
cargo clean --release --locked --target aarch64-linux-android -p neomoon-iroh \
  --manifest-path "$repo/container/services/neomoon-iroh/Cargo.toml" \
  --target-dir "${XDG_CACHE_HOME:-$HOME/.cache}/neomoon-apk/target"
CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$CLANG" CC_aarch64_linux_android="$CLANG" \
  AR_aarch64_linux_android="$LLVM/llvm-ar" \
  cargo build --release --locked --target aarch64-linux-android \
  --manifest-path "$repo/container/services/neomoon-iroh/Cargo.toml" \
  --target-dir "${XDG_CACHE_HOME:-$HOME/.cache}/neomoon-apk/target" >"$OUT/cargo.log" 2>&1
cp "${XDG_CACHE_HOME:-$HOME/.cache}/neomoon-apk/target/aarch64-linux-android/release/neomoon-iroh" \
  "$W/libneomoon-iroh.so"

# 6. Configure and build (a host Emacs is built first to compile the Lisp).
./autogen.sh >/dev/null
./configure --with-android="$JAR" \
  ANDROID_CC="$CLANG" \
  SDK_BUILD_TOOLS="$BT" \
  --without-x --with-gnutls=ifavailable --without-native-compilation >"$OUT/configure.log" 2>&1
# configure resets AAPT, so the wrapper goes in on the make line.
make -j"$(nproc)" all AAPT="$W/bin/aapt" NEOMOON_LIBS="$W/libneomoon-iroh.so $W/libsherpa-onnx-jni.so" NEOMOON_STRIP="$LLVM/llvm-strip" NEOMOON_FONTS="$W/fonts" \
  SIGN_EMACS="-keystore '$KS' -storepass '$KS_PASS'" \
  SIGN_EMACS_V2="sign --v2-signing-enabled --ks '$KS' --ks-pass 'pass:$KS_PASS' -debuggable-apk-permitted" \
  >"$OUT/make.log" 2>&1

# The gateway reads the three together: each is written beside and moved over, the version
# code last, so a manifest read in between offers nothing new rather than the old APK
cp java/emacs-*.apk "$OUT/neomoon.apk.new"
echo "$APP_ID" >"$OUT/neomoon.apk.app-id.new"
echo "$VERSION_CODE" >"$OUT/neomoon.apk.version.new"
mv -f "$OUT/neomoon.apk.new" "$OUT/neomoon.apk"
mv -f "$OUT/neomoon.apk.app-id.new" "$OUT/neomoon.apk.app-id"
mv -f "$OUT/neomoon.apk.version.new" "$OUT/neomoon.apk.version"
echo "build_seconds=$(($(date +%s) - start))"
echo "apk=$OUT/neomoon.apk size=$(stat -c %s "$OUT/neomoon.apk")"
