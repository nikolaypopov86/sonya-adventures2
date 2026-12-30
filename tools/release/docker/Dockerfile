# syntax=docker/dockerfile:1
#
# Release builder for «Приключения кошки Сони» / Sonya Adventures.
#
# Targets the Linux (AppImage + .deb) and Windows (MSI) release scripts:
#   tools/release/linux.sh, tools/release/windows-msi.sh
# on top of a fixed, old Debian 12 ("bookworm", glibc 2.36) userland. Building
# on an old glibc keeps the exported Godot binary and the .deb compatible with
# Debian 12, Ubuntu 22.04/24.04 and recent Fedora, instead of linking against a
# newer glibc from a rolling base image.
#
# Build (no build context needed; the file is self-contained):
#   docker build -f tools/release/docker/Dockerfile -t sonya-adventures-release:4.8 .
#
# Run the Linux artifacts (mount the repo at /workspace, the WORKDIR):
#   mkdir -p dist build/release-parts
#   docker run --rm -v "$PWD":/workspace -w /workspace \
#       -e RELEASE_SIGN=0 -e RELEASE_REQUIRE_SIGNING=0 \
#       sonya-adventures-release:4.8 bash tools/release/linux.sh
# Windows MSI can run in the same container/run right after linux.sh:
#   ... bash -c 'bash tools/release/linux.sh && bash tools/release/windows-msi.sh'
# The image works both as root and with --user uid:gid (HOME=/tmp): Godot's
# data/config/cache paths point at the world-writable /opt/godot-data, and the
# wix/rcedit wrappers copy the Wine prefix per uid when it is not owned by the
# caller (see /usr/local/lib/sonya/wine-env.sh below).
#
# Tooling and versions are pinned below with SHA-256 checksums verified at
# image build time. Network access is needed only while building the image;
# the release scripts themselves run offline (WiX extensions are pre-cached).
#
# Multi-stage image:
#   default (last stage "linux")  Go, Godot + templates, appimagetool,
#                                 linuxdeploy, python3, dpkg-deb, git/curl...
#                                 NO Wine/WiX — used by CI linux job and
#                                 `tools/release.sh --targets linux`.
#   --target wine                 base + Wine + WiX 5.0.2 CLI + rcedit;
#                                 used for building the Windows MSI in Docker
#                                 (local macOS `tools/release.sh --targets all`).
#                                 CI builds the MSI natively on windows-latest.
#
# What is installed where:
#   go                      /usr/local/go/bin/go (1.27.5, GOTOOLCHAIN=local)
#   godot                   /usr/local/bin/godot (4.8-stable, headless-capable)
#   export templates        /opt/godot-data/godot/export_templates/4.8.stable
#                           (XDG_DATA_HOME=/opt/godot-data, so HOME may be /tmp)
#   appimagetool, linuxdeploy  /usr/local/bin (pinned AppImages, type 2)
#   (stage "wine") WiX 5.0.2 (Windows CLI) via Wine: /usr/local/bin/wix; the
#                           real wix.exe is installed from the official
#                           wix-cli-x64.msi into the Wine prefix (see note below)
#   WiX extensions          WixToolset.UI.wixext/5.0.2 and
#                           WixToolset.Util.wixext/5.0.2 in the global cache at
#                           WIX_EXTENSIONS=C:/wix-extensions (offline builds)
#   (stage "wine") rcedit 2.0.0  /opt/rcedit/rcedit-x64.exe, wrapper /usr/local/bin/rcedit
#   (stage "wine") wine / wine64 / winepath / wineboot   Debian 12 wine 8.0
#   osslsigncode, gnupg, dpkg-deb, fakeroot, desktop-file-utils, appstream,
#   python3, file, binutils, zip/unzip, xz, zstd, git, curl
#
# WiX note: WiX 5.0.2 cannot build MSI files with its Linux .NET build (it
# needs Windows msi.dll; wixtoolset/issues#7154). The image therefore runs
# the official self-contained Windows CLI (wix-cli-x64.msi, pinned SHA-256)
# under Wine. `wix build -ext WixToolset.UI.wixext/5.0.2 ...` then works on
# Linux paths converted with winepath; tools/release/windows-msi.sh relies on
# the /usr/local/bin/wix wrapper accepting Windows-style path arguments.

FROM debian:12-slim@sha256:8fc23199a66929a35c183c2592c022cd5a99f07fd512fc0e1b9cee4b7329fe2c AS base

ARG DEBIAN_FRONTEND=noninteractive

# --- pinned inputs -----------------------------------------------------------
ARG GO_VERSION=1.27.5
ARG GO_URL=https://go.dev/dl/go1.27.5.linux-amd64.tar.gz
ARG GO_SHA256=174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91

ARG GODOT_RELEASE=4.8-stable
ARG GODOT_EDITOR_URL=https://github.com/godotengine/godot/releases/download/4.8-stable/Godot_v4.8-stable_linux.x86_64.zip
ARG GODOT_EDITOR_SHA256=df6cc1aa1dab73ae61bfe9607a4cbcd8e9d8312f1c2792bc7234c2c3bb3b8893
ARG GODOT_TEMPLATES_URL=https://github.com/godotengine/godot/releases/download/4.8-stable/Godot_v4.8-stable_export_templates.tpz
ARG GODOT_TEMPLATES_SHA256=b8469c093e25fab3b78c8e3e12474cd962550116ba363eac7bb83adc9c730c78
# Directory name Godot expects under export_templates/ ("<major>.<minor>.stable").
ARG GODOT_TEMPLATES_DIR=4.8.stable

ARG APPIMAGETOOL_VERSION=1.9.1
ARG APPIMAGETOOL_URL=https://github.com/AppImage/appimagetool/releases/download/1.9.1/appimagetool-x86_64.AppImage
ARG APPIMAGETOOL_SHA256=ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0

ARG LINUXDEPLOY_VERSION=1-alpha-20251107-1
ARG LINUXDEPLOY_URL=https://github.com/linuxdeploy/linuxdeploy/releases/download/1-alpha-20251107-1/linuxdeploy-x86_64.AppImage
ARG LINUXDEPLOY_SHA256=c20cd71e3a4e3b80c3483cef793cda3f4e990aca14014d23c544ca3ce1270b4d

# WiX Toolset v5.0.2: self-contained Windows CLI, run through Wine.
ARG WIX_CLI_MSI_URL=https://github.com/wixtoolset/wix/releases/download/v5.0.2/wix-cli-x64.msi
ARG WIX_CLI_MSI_SHA256=097383b2773bdd3d76a6a2cd3f4de6357bae59172e1b6fa5ad87ce062074e8d0
ARG WIX_EXTENSION_VERSION=5.0.2

ARG RCEDIT_VERSION=2.0.0
ARG RCEDIT_URL=https://github.com/electron/rcedit/releases/download/v2.0.0/rcedit-x64.exe
ARG RCEDIT_SHA256=3e7801db1a5edbec91b49a24a094aad776cb4515488ea5a4ca2289c400eade2a

# --- environment -------------------------------------------------------------
ENV LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    GOTOOLCHAIN=local \
    CGO_ENABLED=1 \
    GOCACHE=/opt/godot-data/go-cache \
    XDG_DATA_HOME=/opt/godot-data \
    XDG_CONFIG_HOME=/opt/godot-data/config \
    XDG_CACHE_HOME=/opt/godot-data/cache \
    APPIMAGE_EXTRACT_AND_RUN=1 \
    WINEPREFIX=/opt/wineprefix \
    WINEARCH=win64 \
    WINEDEBUG=-all \
    WIX_EXTENSIONS=C:/wix-extensions \
    PATH=/usr/local/go/bin:/usr/local/bin:/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin

# --- packages ----------------------------------------------------------------
# Runtime libs for Godot headless import/export and for the AppImage tooling;
# Python 3 for tools/release/gen_icons.py and the release helper scripts (the
# icon generator is Python-stdlib-only, so Pillow is not needed); desktop/
# AppStream validators for smoke checks; Wine + xvfb for the Windows MSI path;
# osslsigncode for Authenticode signing; gnupg for Linux .asc signatures.
# gcc + libc6-dev are required for `go test -race` (cgo); the sidecar and
# Windows cross-builds override CGO_ENABLED=0 explicitly in their scripts.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
    ca-certificates curl git unzip zip xz-utils zstd file binutils diffutils findutils \
    gcc libc6-dev \
    fakeroot dpkg-dev desktop-file-utils appstream python3 \
    libx11-6 libxext6 libxrandr2 libxcursor1 libxinerama1 libxi6 libxrender1 \
    libxfixes3 libxtst6 libsm6 libice6 \
    libgl1 libegl1 libglx0 libglapi-mesa \
    libasound2 libpulse0 libfontconfig1 libfreetype6 libudev1 libdbus-1-3 \
    libwayland-client0 libwayland-cursor0 libwayland-egl1 libxkbcommon0 \
    libfuse2 patchelf gnupg \
    osslsigncode \
 && rm -rf /var/lib/apt/lists/*

# --- Go 1.27.5 ---------------------------------------------------------------
RUN set -eux; \
    curl -fsSL -o /tmp/go.tar.gz "$GO_URL"; \
    echo "$GO_SHA256  /tmp/go.tar.gz" | sha256sum -c -; \
    tar -C /usr/local -xzf /tmp/go.tar.gz; \
    rm -f /tmp/go.tar.gz; \
    go version

# --- Godot 4.8-stable + export templates -------------------------------------
# The editor zip holds a single executable; the .tpz holds templates/ with
# linux_release.x86_64, windows_release_x86_64.exe, ... (macOS templates are
# not used here). Templates go to XDG_DATA_HOME=/opt/godot-data so they are
# found even when the container runs with --user uid:gid and HOME=/tmp.
RUN set -eux; \
    curl -fsSL -o /tmp/godot.zip "$GODOT_EDITOR_URL"; \
    echo "$GODOT_EDITOR_SHA256  /tmp/godot.zip" | sha256sum -c -; \
    unzip -p /tmp/godot.zip 'Godot_v*_linux.x86_64' > /usr/local/bin/godot; \
    chmod 0755 /usr/local/bin/godot; \
    rm -f /tmp/godot.zip; \
    curl -fsSL -o /tmp/godot-templates.tpz "$GODOT_TEMPLATES_URL"; \
    echo "$GODOT_TEMPLATES_SHA256  /tmp/godot-templates.tpz" | sha256sum -c -; \
    mkdir -p "/opt/godot-data/godot/export_templates/$GODOT_TEMPLATES_DIR"; \
    unzip -q /tmp/godot-templates.tpz -d /tmp/godot-templates; \
    cp -a /tmp/godot-templates/templates/. "/opt/godot-data/godot/export_templates/$GODOT_TEMPLATES_DIR/"; \
    rm -rf /tmp/godot-templates /tmp/godot-templates.tpz; \
    mkdir -p /opt/godot-data/go-cache /opt/godot-data/config /opt/godot-data/cache; \
    chmod -R a+rwX /opt/godot-data; \
    godot --version; \
    test -f "/opt/godot-data/godot/export_templates/$GODOT_TEMPLATES_DIR/linux_release.x86_64"; \
    test -f "/opt/godot-data/godot/export_templates/$GODOT_TEMPLATES_DIR/windows_release_x86_64.exe"

# --- AppImage tooling --------------------------------------------------------
RUN set -eux; \
    mkdir -p /opt/appimage-tools; \
    curl -fsSL -o /opt/appimage-tools/appimagetool "$APPIMAGETOOL_URL"; \
    echo "$APPIMAGETOOL_SHA256  /opt/appimage-tools/appimagetool" | sha256sum -c -; \
    chmod 0755 /opt/appimage-tools/appimagetool; \
    ln -sf /opt/appimage-tools/appimagetool /usr/local/bin/appimagetool; \
    curl -fsSL -o /opt/appimage-tools/linuxdeploy "$LINUXDEPLOY_URL"; \
    echo "$LINUXDEPLOY_SHA256  /opt/appimage-tools/linuxdeploy" | sha256sum -c -; \
    chmod 0755 /opt/appimage-tools/linuxdeploy; \
    ln -sf /opt/appimage-tools/linuxdeploy /usr/local/bin/linuxdeploy

# ===========================================================================
# Stage "wine": additive Wine + WiX 5.0.2 CLI + rcedit toolchain for building
# the Windows MSI inside the container (local macOS `tools/release.sh
# --targets all`). The default final stage "linux" below does NOT include this
# layer, so the Linux CI job never installs Wine/WiX.
# ===========================================================================
FROM base AS wine

# ARG declarations are stage-scoped; redeclare what this stage uses.
ARG GODOT_TEMPLATES_DIR=4.8.stable
ARG WIX_CLI_MSI_URL=https://github.com/wixtoolset/wix/releases/download/v5.0.2/wix-cli-x64.msi
ARG WIX_CLI_MSI_SHA256=097383b2773bdd3d76a6a2cd3f4de6357bae59172e1b6fa5ad87ce062074e8d0
ARG WIX_EXTENSION_VERSION=5.0.2
ARG RCEDIT_URL=https://github.com/electron/rcedit/releases/download/v2.0.0/rcedit-x64.exe
ARG RCEDIT_SHA256=3e7801db1a5edbec91b49a24a094aad776cb4515488ea5a4ca2289c400eade2a

RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends wine wine64 xvfb xauth; \
    rm -rf /var/lib/apt/lists/*

# --- Wine environment helper for the wix/rcedit wrappers ---------------------
# Wine refuses a WINEPREFIX that is not owned by the calling uid. CI runs the
# image as --user uid:gid, so the wrappers use /opt/wineprefix when it is
# theirs (root) and otherwise copy the already-initialized prefix once to
# ${XDG_CACHE_HOME:-${TMPDIR:-/tmp}}/sonya-wine-<uid>. drive_c carries wix.exe,
# the WiX extension cache (C:/wix-extensions) and rcedit, so the copy is fully
# functional. POSIX sh; sourced by /usr/local/bin/{wix,rcedit}.
RUN mkdir -p /usr/local/lib/sonya
RUN cat > /usr/local/lib/sonya/wine-env.sh <<'WINE_ENV'
# shellcheck shell=sh
# Common Wine environment for the wix/rcedit wrappers (see Dockerfile).
: "${WINEPREFIX:=/opt/wineprefix}"
export WINEPREFIX
export WINEDEBUG="${WINEDEBUG:--all}"
export WINEARCH="${WINEARCH:-win64}"
# Do NOT default WINEDLLOVERRIDES to "mscoree,mshtml=": disabling mscoree
# breaks the self-contained .NET WiX 5 CLI under Wine (wix.exe exits with
# code 53 without printing anything). The override is only applied to
# wineboot/msiexec in the image build below to silence the Mono/Gecko prompts.
# Make sure an inherited override cannot break wix/rcedit either.
unset WINEDLLOVERRIDES

_wine_env_uid="$(id -u)"
_wine_env_owner="$(stat -c %u "$WINEPREFIX" 2>/dev/null || printf 'none')"

if [ "$_wine_env_owner" != "$_wine_env_uid" ] || [ ! -w "$WINEPREFIX" ]; then
  _wine_env_base="${XDG_CACHE_HOME:-}"
  case "$_wine_env_base" in
    /*)
      if [ ! -w "$_wine_env_base" ]; then
        _wine_env_base=""
      fi
      ;;
    *)
      _wine_env_base=""
      ;;
  esac
  if [ -z "$_wine_env_base" ]; then
    _wine_env_base="${TMPDIR:-/tmp}"
  fi
  _wine_env_alt="$_wine_env_base/sonya-wine-$_wine_env_uid"
  if [ ! -d "$_wine_env_alt" ]; then
    _wine_env_tmp="$_wine_env_alt.tmp.$$"
    rm -rf -- "$_wine_env_tmp"
    if ! cp -R -P --preserve=mode,timestamps "$WINEPREFIX" "$_wine_env_tmp"; then
      rm -rf -- "$_wine_env_tmp"
      printf 'sonya-wine: cannot create a writable Wine prefix in %s (source: %s)\n' \
        "$_wine_env_base" "$WINEPREFIX" >&2
      exit 1
    fi
    if [ -d "$_wine_env_alt" ]; then
      # Another process of the same uid won the race; keep its prefix.
      rm -rf -- "$_wine_env_tmp"
    else
      # The baked prefix is root-owned; keep the modes, but make sure the new
      # owner can write even if the image read-only-mounted parts of it.
      chmod -R u+w "$_wine_env_tmp"
      mv -- "$_wine_env_tmp" "$_wine_env_alt"
    fi
  fi
  if [ ! -w "$_wine_env_alt" ]; then
    printf 'sonya-wine: Wine prefix is not writable: %s\n' "$_wine_env_alt" >&2
    exit 1
  fi
  WINEPREFIX="$_wine_env_alt"
  export WINEPREFIX
fi

unset _wine_env_uid _wine_env_owner _wine_env_base _wine_env_alt _wine_env_tmp
WINE_ENV
RUN chmod 0644 /usr/local/lib/sonya/wine-env.sh && sh -n /usr/local/lib/sonya/wine-env.sh

# --- Wine prefix, WiX 5.0.2 CLI (MSI under Wine), rcedit ---------------------
# wineboot initializes /opt/wineprefix as win64. The WiX CLI MSI is installed
# quietly (xvfb-run supplies a throwaway X display for msiexec). The wrapper
# discovers the installed wix.exe path and embeds it, so a change of the MSI
# install directory does not silently break the build. WIX_EXTENSIONS points
# at C:/wix-extensions inside the prefix, independent of the Windows user
# profile, so the extension cache survives a per-uid prefix copy.
RUN set -eux; \
    mkdir -p "$WINEPREFIX" "$WINEPREFIX/drive_c/wix-extensions" /opt/rcedit; \
    WINEDLLOVERRIDES="mscoree,mshtml=" timeout 300 xvfb-run -a wineboot --init >/dev/null 2>&1 || true; \
    curl -fsSL -o /tmp/wix-cli-x64.msi "$WIX_CLI_MSI_URL"; \
    echo "$WIX_CLI_MSI_SHA256  /tmp/wix-cli-x64.msi" | sha256sum -c -; \
    WINEDLLOVERRIDES="mscoree,mshtml=" timeout 900 xvfb-run -a wine msiexec /i /tmp/wix-cli-x64.msi /qn /norestart; \
    rm -f /tmp/wix-cli-x64.msi; \
    WIX_EXE_UNIX="$(find "$WINEPREFIX/drive_c" -type f -iname 'wix.exe' | head -n 1)"; \
    test -n "$WIX_EXE_UNIX"; \
    echo "WiX CLI installed at: $WIX_EXE_UNIX"; \
    WIX_EXE_WIN="$(WINEPREFIX="$WINEPREFIX" winepath -w "$WIX_EXE_UNIX" 2>/dev/null)"; \
    test -n "$WIX_EXE_WIN"; \
    printf '#!/bin/sh\n# WiX 5.0.2 Windows CLI under Wine (see tools/release/docker/Dockerfile).\n. /usr/local/lib/sonya/wine-env.sh\nexec wine '\''%s'\'' "$@"\n' "$WIX_EXE_WIN" > /usr/local/bin/wix; \
    chmod 0755 /usr/local/bin/wix; \
    curl -fsSL -o /opt/rcedit/rcedit-x64.exe "$RCEDIT_URL"; \
    echo "$RCEDIT_SHA256  /opt/rcedit/rcedit-x64.exe" | sha256sum -c -; \
    chmod 0755 /opt/rcedit/rcedit-x64.exe; \
    printf '#!/bin/sh\n# rcedit 2.0.0 (x64 Windows exe) under Wine.\n. /usr/local/lib/sonya/wine-env.sh\nexec wine /opt/rcedit/rcedit-x64.exe "$@"\n' > /usr/local/bin/rcedit; \
    chmod 0755 /usr/local/bin/rcedit; \
    sh -n /usr/local/bin/wix; \
    sh -n /usr/local/bin/rcedit; \
    cat /usr/local/bin/wix; \
    wix --version

# Pre-cache the WiX UI (installer dialogs) and Util extensions for offline
# builds: windows-msi.sh calls `wix build -ext WixToolset.UI.wixext/5.0.2`.
# The extension cache lives in $WIX_EXTENSIONS/.wix (C:/wix-extensions/.wix).
RUN set -eux; \
    wix extension add --global "WixToolset.UI.wixext/$WIX_EXTENSION_VERSION"; \
    wix extension add --global "WixToolset.Util.wixext/$WIX_EXTENSION_VERSION"; \
    test -n "$(find "$WINEPREFIX/drive_c/wix-extensions" -iname '*WixToolset.UI.wixext*' -print -quit)"; \
    find "$WINEPREFIX/drive_c/wix-extensions" -maxdepth 8 | head -n 40

# --- final sanity check of the wine stage -------------------------------------
RUN set -eux; \
    go version; \
    test "$(go env CGO_ENABLED)" = 1; \
    gcc --version | head -n 1; \
    godot --version; \
    test -f "$XDG_DATA_HOME/godot/export_templates/$GODOT_TEMPLATES_DIR/linux_release.x86_64"; \
    test -f "$XDG_DATA_HOME/godot/export_templates/$GODOT_TEMPLATES_DIR/windows_release_x86_64.exe"; \
    appimagetool --version; \
    linuxdeploy --version; \
    wix --version; \
    wine64 --version || wine --version; \
    python3 --version; \
    dpkg-deb --version | head -n 1

# ===========================================================================
# Default final stage "linux": Linux tools only (AppImage + .deb). No Wine,
# no WiX, no rcedit. `docker build -f tools/release/docker/Dockerfile .`
# builds this stage; use `--target wine` for the Windows-in-Docker toolchain.
# ===========================================================================
FROM base AS linux

ARG GODOT_TEMPLATES_DIR=4.8.stable

RUN set -eux; \
    go version; \
    test "$(go env CGO_ENABLED)" = 1; \
    gcc --version | head -n 1; \
    godot --version; \
    test -f "$XDG_DATA_HOME/godot/export_templates/$GODOT_TEMPLATES_DIR/linux_release.x86_64"; \
    test -f "$XDG_DATA_HOME/godot/export_templates/$GODOT_TEMPLATES_DIR/windows_release_x86_64.exe"; \
    appimagetool --version; \
    linuxdeploy --version; \
    python3 --version; \
    dpkg-deb --version | head -n 1

WORKDIR /workspace
CMD ["/bin/bash"]
