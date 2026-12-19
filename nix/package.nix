{ lib
, stdenv
, fetchurl
, autoPatchelfHook
, rustPlatform
, python3
, pkg-config
, makeWrapper
, gnutar
, zstd
, clang
, lld
, binutils
, rclone
, ffmpeg-headless
, sqlite
, libjpeg_turbo
, wl-clipboard
, wayland
, libxkbcommon
, freetype
, harfbuzz
, fontconfig
, vulkan-loader
, lean-ui
}:

let
  leanVersion = lib.removeSuffix "\n" (lib.removePrefix "leanprover/lean4:v" (builtins.readFile ../desktop/lean-toolchain));
  leanArchiveSpec = {
    x86_64-linux = {
      artifact = "lean-${leanVersion}-linux.tar.zst";
      sha256 = "dd354d8f12414de3ca9c53290c70c38f4272bd6d6c9b659da24fd3438873bea1";
    };
    aarch64-linux = {
      artifact = "lean-${leanVersion}-linux_aarch64.tar.zst";
      sha256 = "58a922df91f3ffb084639f0cacc2cf370716c520a41d26c2a4da7e22fc31078f";
    };
  }.${stdenv.hostPlatform.system}
    or (throw "Unsupported system for Lean ${leanVersion}: ${stdenv.hostPlatform.system}");

  leanToolchain = stdenv.mkDerivation {
    pname = "lean4-bin";
    version = leanVersion;
    src = fetchurl {
      url = "https://github.com/leanprover/lean4/releases/download/v${leanVersion}/${leanArchiveSpec.artifact}";
      inherit (leanArchiveSpec) sha256;
    };
    nativeBuildInputs = [ gnutar zstd autoPatchelfHook ];
    buildInputs = [ stdenv.cc.cc.lib ];
    dontConfigure = true;
    dontBuild = true;
    unpackPhase = ''
      runHook preUnpack
      mkdir -p "$out"
      tar --zstd -xf "$src" --strip-components=1 -C "$out"
      runHook postUnpack
    '';
    installPhase = ''
      runHook preInstall
      test -x "$out/bin/lean"
      test -x "$out/bin/lake"
      runHook postInstall
    '';
  };

  rustBins = rustPlatform.buildRustPackage {
    pname = "folio-photos-daemon";
    version = "0.1.0";

    src = lib.cleanSourceWith {
      src = ../.;
      filter = name: _type:
        let rel = lib.removePrefix "${toString ../.}/" (toString name);
        in !(lib.hasPrefix "desktop" rel || lib.hasPrefix "nix" rel || rel == "flake.nix" || rel == "flake.lock");
    };
    cargoLock.lockFile = ../Cargo.lock;

    cargoBuildFlags = [
      "-p" "folio-daemon"
      "--bin" "folio-photosd"
      "--bin" "folio-photos-cli"
    ];

    nativeBuildInputs = [ pkg-config ];
    buildInputs = [ sqlite libjpeg_turbo zstd ];
    nativeCheckInputs = [ rclone ];

    cargoTestFlags = [ "-p" "folio-core" "-p" "folio-daemon" ];
  };

  leanDesktop = stdenv.mkDerivation {
    pname = "folio-photos-desktop";
    version = "0.1.0";
    src = ../desktop;

    nativeBuildInputs = [ pkg-config clang lld binutils ];
    buildInputs = [
      wayland
      libxkbcommon
      freetype
      harfbuzz
      fontconfig
    ];

    dontConfigure = true;

    buildPhase = ''
      runHook preBuild
      export HOME="$TMPDIR/home"
      mkdir -p "$HOME"
      export LEAN_CC="${clang}/bin/clang"
      export LEAN_AR="${binutils}/bin/ar"
      export PATH="$PATH:${leanToolchain}/bin"
      export LEANUI_TEXT_CFLAGS="$(pkg-config --cflags freetype2 harfbuzz fontconfig)"
      export CPATH="$(pkg-config --cflags-only-I wayland-client xkbcommon freetype2 harfbuzz fontconfig | sed 's/-I//g; s/ /:/g')''${CPATH:+:$CPATH}"
      export LIBRARY_PATH="${leanToolchain}/lib:$(pkg-config --libs-only-L wayland-client xkbcommon freetype2 harfbuzz fontconfig | sed 's/-L//g; s/ /:/g')''${LIBRARY_PATH:+:$LIBRARY_PATH}"
      export LEAN_NUM_THREADS=2
      export SANDBOXED_ALLOW_RAW_LAKE=1
      rm -rf .lake/packages/lean-ui
      mkdir -p .lake/packages/lean-ui
      cp -r --no-preserve=mode ${lean-ui}/* .lake/packages/lean-ui/
      lake build folio-photos-desktop
      lake build FolioDesktopSpec
      runHook postBuild
    '';

    doCheck = true;
    checkPhase = ''
      runHook preCheck
      .lake/build/bin/folio-photos-desktop --self-test
      runHook postCheck
    '';

    installPhase = ''
      runHook preInstall
      install -Dm0755 .lake/build/bin/folio-photos-desktop "$out/bin/folio-photos-desktop"
      runHook postInstall
    '';
  };
in
stdenv.mkDerivation {
  pname = "folio-photos";
  version = "0.1.0";
  src = ../.;

  nativeBuildInputs = [ makeWrapper ];
  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/bin"

    install -Dm0755 "${rustBins}/bin/folio-photosd" "$out/bin/folio-photosd"
    install -Dm0755 "${rustBins}/bin/folio-photos-cli" "$out/bin/folio-photos-cli"
    install -Dm0755 "${leanDesktop}/bin/folio-photos-desktop" "$out/bin/.folio-photos-desktop-unwrapped"

    wrapProgram "$out/bin/folio-photosd" \
      --prefix PATH : "${lib.makeBinPath [ rclone wl-clipboard ffmpeg-headless ]}" \
      --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath [ libjpeg_turbo ]}"
    wrapProgram "$out/bin/folio-photos-cli" \
      --prefix PATH : "${lib.makeBinPath [ rclone ffmpeg-headless ]}"

    cat > "$out/bin/folio-photos" <<'SH'
#!${stdenv.shell}
set -euo pipefail
SELF_DIR="@out@/bin"
RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export XDG_RUNTIME_DIR="$RUNTIME_DIR"
export FOLIO_SOCKET="''${FOLIO_SOCKET:-$RUNTIME_DIR/folio-photosd.sock}"
export FOLIO_PHOTOS_CLI="$SELF_DIR/folio-photos-cli"
export PATH="$SELF_DIR:${lib.makeBinPath [ ffmpeg-headless ]}:$PATH"
export LD_LIBRARY_PATH="${lib.makeLibraryPath [ vulkan-loader libjpeg_turbo ]}:/run/opengl-driver/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

"${python3}/bin/python3" -IS ${./ensure_daemon.py} \
  "$SELF_DIR/folio-photosd" "$FOLIO_SOCKET" "$RUNTIME_DIR/folio-photosd.log"

exec "$SELF_DIR/.folio-photos-desktop-unwrapped" "$@"
SH
    substituteInPlace "$out/bin/folio-photos" --replace-fail "@out@" "$out"
    chmod 0755 "$out/bin/folio-photos"
    ln -s "$out/bin/folio-photos" "$out/bin/folio-photos-desktop"

    if [[ -f desktop/assets/folio-photos.desktop ]]; then
      install -Dm0644 desktop/assets/folio-photos.desktop "$out/share/applications/folio-photos.desktop"
    fi
    if [[ -f desktop/assets/folio-photos.svg ]]; then
      install -Dm0644 desktop/assets/folio-photos.svg "$out/share/icons/hicolor/scalable/apps/folio-photos.svg"
    fi
    if [[ -f docs/icon.png ]]; then
      install -Dm0644 docs/icon.png "$out/share/icons/hicolor/512x512/apps/folio-photos.png"
    fi
    runHook postInstall
  '';

  passthru = {
    inherit rustBins leanDesktop;
  };

  meta = with lib; {
    description = "Sovereign personal photo library (Backblaze B2 + dgx-spark hub + pure Lean 4 LeanUI desktop + native Android/Razr app)";
    homepage = "https://github.com/Th0rgal/folio-photos";
    license = licenses.mit;
    platforms = platforms.linux;
    mainProgram = "folio-photos";
  };
}
