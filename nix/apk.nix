# The phone APK (remote.apk): `packages.apk` of the flake, an unsigned and aligned APK built from
# the pinned Emacs source with container/android/build.sh; the signing key never enters the build.
# `passthru.sign` is the host's half, run by home activation (nix/neomoon.nix):
#   neomoon-apk-sign <keystore> <root> <dir under root>
# signs with the keystore (made, mode 600, where missing) and publishes through apk-publish.py,
# only when what comes out differs from what is published (signing with one key is deterministic).
{
  lib,
  stdenv,
  androidenv,
  apksigner,
  autoconf,
  automake,
  craneLib,
  diffutils,
  fetchFromGitHub,
  fetchurl,
  file,
  jdk17,
  jdk17_headless,
  jetbrains-mono,
  ncurses,
  hostname,
  nerd-fonts,
  noto-fonts,
  pkg-config,
  python3,
  runCommand,
  rust-bin,
  texinfo,
  unzip,
  which,
  writeShellApplication,
  zip,
  # neomoon-iroh of flake.nix, with the cross build's arguments
  iroh,
  appId ? "net.dsktd.neomoon",
  appName ? "Neomoon",
}:
let
  sdk = androidenv.composeAndroidPackages {
    platformVersions = [ "37.2" ];
    buildToolsVersions = [ "37.0.0" ];
    includeNDK = true;
    includeEmulator = false;
    includeSystemImages = false;
  };
  API = "37"; # minSdk
  LLVM = "${sdk.ndk-bundle}/libexec/android-sdk/ndk-bundle/toolchains/llvm/prebuilt/linux-x86_64/bin";
  clang = "${LLVM}/aarch64-linux-android${API}-clang";

  # What the APK is made of besides the inputs below: a commit that touches none of these builds
  # nothing. bin/neom-land raises version-code for the same files (APK_INPUTS)
  tree = lib.fileset.toSource {
    root = ./..;
    fileset = lib.fileset.unions [
      ../container/android
      ../container/emacs-next/remote/nm-boot.el
      ../container/emacs/fonts
    ];
  };

  unsigned = stdenv.mkDerivation {
    pname = "neomoon-apk";
    version = lib.trim (builtins.readFile ../container/android/version-code);
    dontUnpack = true;
    # javac and the Lisp build read UTF-8 sources
    env.LC_ALL = "C.UTF-8";
    dontConfigure = true;
    # an Android package: the host's strip and patchelf are not for it
    dontFixup = true;
    nativeBuildInputs = [
      autoconf
      automake
      file
      jdk17
      ncurses
      pkg-config
      texinfo
      unzip
      zip
      hostname
      which
    ];
    buildPhase = ''
      # a plain copy: new times, as autotools and make expect of a fresh checkout
      cp -r "$EMACS_SRC" src
      chmod -R u+w src
      cd src
      bash ${tree}/container/android/build.sh
    '';
    dontInstall = true;

    inherit API LLVM;
    APP_ID = appId;
    APP_NAME = appName;
    ANDROID_HOME = "${sdk.androidsdk}/libexec/android-sdk";
    # The iroh client for the phone
    IROH = iroh {
      lib = craneLib.overrideToolchain (
        rust-bin.stable.latest.minimal.override { targets = [ "aarch64-linux-android" ]; }
      );
      CARGO_BUILD_TARGET = "aarch64-linux-android";
      CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER = clang;
      CC_aarch64_linux_android = clang;
      AR_aarch64_linux_android = "${LLVM}/llvm-ar";
      # an Android program: its tests do not run here, and the host's strip and patchelf are not for it
      doCheck = false;
      dontFixup = true;
    };
    # GNU Emacs as released on its emacs-31 branch, pristine: the build rebrands a copy
    EMACS_SRC = fetchFromGitHub {
      owner = "emacsmirror";
      repo = "emacs";
      rev = "4d338b3cbc6bd4c842c3095addd02873373eac58";
      hash = "sha256-3XtoajK7r8vo7BUkLySKVCeDpHteYjVSyWq4mWbvqwM=";
    };
    # The speech engine of NeomoonEar.java: its Java classes, and its library for Android
    SHERPA_JAR = fetchurl {
      url = "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/sherpa-onnx-jvm-2.0.4.jar";
      sha256 = "fcafcfc2f038d3b6837f6169fb1a1ff58fa67d75dc1461b0045a9f40669df899";
    };
    SHERPA_AAR = fetchurl {
      url = "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/sherpa-onnx-static-link-onnxruntime-2.0.4.aar";
      sha256 = "0a8a733aeec4da28f0a22375606ee1c7d8b9c7125babd707a9a0d4e3a3975087";
    };
    # The fonts the APK carries besides container/emacs/fonts, those the gateway serves (its run)
    FONTS = runCommand "neomoon-apk-fonts" { } ''
      install -D -m 644 -t $out \
        ${jetbrains-mono}/share/fonts/truetype/JetBrainsMono-{Regular,Bold}.ttf \
        ${nerd-fonts.symbols-only}/share/fonts/truetype/NerdFonts/Symbols/SymbolsNerdFontMono-Regular.ttf \
        ${noto-fonts}/share/fonts/noto/NotoSansSymbols.ttf
    '';

    passthru.sign = writeShellApplication {
      name = "neomoon-apk-sign";
      runtimeInputs = [
        apksigner
        diffutils
        jdk17_headless
        python3
      ];
      text = ''
        ks=$1 root=$2 pub=$3
        t=$(mktemp -d)
        trap 'rm -rf "$t"' EXIT
        if [ ! -f "$ks" ]; then
          # made 0600 from the start: keystoreFile may name a directory others can read
          (umask 077 && mkdir -p "$(dirname "$ks")" && keytool -genkeypair -keystore "$ks" \
            -alias "Emacs keystore" -keyalg RSA -keysize 2048 -validity 10000 \
            -storepass android -keypass android -dname "CN=Neomoon" >/dev/null)
          chmod 600 "$ks"
        fi
        apksigner sign --v2-signing-enabled true --v4-signing-enabled false --debuggable-apk-permitted \
          --ks "$ks" --ks-key-alias "Emacs keystore" --ks-pass pass:android \
          --out "$t/neomoon.apk" ${unsigned}/neomoon.apk
        cp ${unsigned}/neomoon.apk.app-id ${unsigned}/neomoon.apk.version "$t"
        # the APK first, the version code last: a manifest read in between offers nothing new
        files=("$t/neomoon.apk" "$t/neomoon.apk.app-id" "$t/neomoon.apk.version")
        for f in "''${files[@]}"; do
          old=$root/$pub/''${f##*/}
          if [ ! -f "$old" ] || ! cmp -s "$f" "$old"; then
            python3 -I ${./apk-publish.py} "$root" "$pub" "''${files[@]}"
            echo "neomoon-apk: published the phone app, version $(<"$t/neomoon.apk.version")"
            break
          fi
        done
      '';
    };
  };
in
unsigned
