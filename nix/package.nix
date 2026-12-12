{
  lib,
  appimageTools,
  fetchurl,
}:

let
  pname = "localflow";
  version = "1.12.3";
  releaseTag = "v0.1.7";

  src = fetchurl {
    url = "https://github.com/AnuragTummapudi/Localflow/releases/download/${releaseTag}/LocalFlow.AppImage";
    hash = "sha256-x8FkMHpK2gtsX5dDxrb6loOc/9ReWxqnD6AXGQFyiWI=";
  };
in
appimageTools.wrapType2 {
  inherit pname version src;

  # Runtime tools and libraries the AppImage needs but does not bundle.
  # The wrapType2 FHS env already provides the base Chromium/GTK/X11/nss stack;
  # host PATH still resolves compositor tools (hyprctl, qdbus, gsettings, systemctl).
  extraPkgs = pkgs: with pkgs; [
    # Clipboard + keystroke injection backends the app shells out to. See #728.
    xdotool # X11/XWayland keystroke + active-window detection
    wtype # wlroots (Sway/Hyprland) keystroke injection
    ydotool # uinput-based keystroke injection (GNOME/KDE Wayland)
    wl-clipboard # wl-copy / wl-paste
    xclip # X11 clipboard + primary selection
    xsel # X11 clipboard/primary fallback
    kdotool # KDE Wayland active-window class detection for terminal-aware paste
    playerctl # MPRIS media auto-pause fallback
    # Libraries beyond the FHS defaults.
    libsecret # Electron safeStorage keyring (API keys at rest)
    libnotify # Electron desktop notifications
    libpulseaudio # Chromium mic capture via PulseAudio/PipeWire
    pipewire # Native Linux system audio helper links libpipewire-0.3
    stdenv.cc.cc.lib # libstdc++/libgomp for bundled whisper/llama/sherpa/qdrant
  ];

  extraInstallCommands = ''
    install -Dm444 ${../src/assets/icon.png} "$out/share/icons/hicolor/256x256/apps/localflow.png"
    mkdir -p "$out/share/applications"
    cat > "$out/share/applications/localflow.desktop" <<'EOF'
    [Desktop Entry]
    Type=Application
    Name=LocalFlow
    Exec=localflow --no-sandbox %U
    Icon=localflow
    StartupWMClass=LocalFlow
    Categories=Utility;
    MimeType=x-scheme-handler/localflow;
    EOF
  '';

  meta = {
    description = "LocalFlow voice dictation";
    homepage = "https://localflow.in/";
    changelog = "https://github.com/AnuragTummapudi/Localflow/releases/tag/${releaseTag}";
    license = lib.licenses.mit;
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = pname;
  };
}
