#!/bin/sh
# Sonya Adventures — Linux uninstaller (POSIX sh).
#
# Runs both as /usr/bin/sonya-adventures-uninstall (installed by the .deb) and
# as ./sonya-adventures-uninstall.sh next to the AppImage (dist copy).
#
#   * .deb install: if /usr/bin/sonya-adventures-uninstall and
#     /opt/sonya-adventures exist, the package is removed with `dpkg -r`
#     (through sudo/pkexec when the caller is not root).
#   * AppImage: removes the per-user desktop integration (the
#     sonya-adventures.desktop entry and hicolor icons) and, when a path is
#     passed as an argument, that AppImage file.
#   * Always asks "Удалить также сохранения и настройки?" with "keep" as the
#     default: a zenity/kdialog dialog when a display is available, otherwise a
#     prompt on the terminal. Non-interactive runs never delete user data.
#   * Data is deleted only after explicit consent and only if the bootstrap
#     data_dir is absolute, is not "/", $HOME, a system directory (or an
#     ancestor of one) and contains the .sonya-data.json marker. The bootstrap
#     file is removed only after the data directory was deleted successfully.
#
# Never touches user data during a plain package/AppImage removal.
set -eu

MARKER=".sonya-data.json"
APPIMAGE_TO_DELETE=""
DATA_ANSWER="" # "" (ask), "keep", "delete"

usage() {
  cat <<'EOF'
Использование:
  sonya-adventures-uninstall.sh [--help] [--keep-data | --delete-data] [путь-к-AppImage]

Удаляет игру «Приключения кошки Сони»:
  * если игра установлена из .deb (/usr/bin/sonya-adventures-uninstall и
    /opt/sonya-adventures существуют), пакет sonya-adventures удаляется через
    dpkg -r (при необходимости через sudo или pkexec);
  * иначе удаляется desktop-интеграция AppImage в профиле пользователя
    (~/.local/share/applications/sonya-adventures.desktop и иконки hicolor);
  * путь к AppImage, переданный аргументом, удаляется, если его имя начинается
    с sonya-adventures и заканчивается на .AppImage.

Сохранения и настройки по умолчанию НЕ удаляются. Скрипт спрашивает
«Удалить также сохранения и настройки?» (по умолчанию — нет); без графического
дисплея и без терминала (неинтерактивный запуск) данные всегда сохраняются.
Данные удаляются только при явном согласии, только если путь из bootstrap
абсолютный, не является корнем/домашним/системным каталогом и содержит маркер
.sonya-data.json; bootstrap удаляется только после успешного удаления данных.

Флаги для автоматизации:
  --keep-data     не спрашивать и оставить сохранения и настройки;
  --delete-data   явное согласие на удаление данных (без вопроса, но с теми же
                  проверками пути и маркера; при любой ошибке данные остаются).

Переменные окружения:
  SONYA_BOOTSTRAP_PATH  путь к bootstrap.json (по умолчанию
                        ${XDG_CONFIG_HOME:-~/.config}/sonya-adventures/bootstrap.json).

Коды возврата: 0 — успех; 1 — ошибка или данные удалить не удалось; 2 — ошибка
использования.
EOF
}

warn() {
  printf 'ПРЕДУПРЕЖДЕНИЕ: %s\n' "$*" >&2
}

fail() {
  printf 'ОШИБКА: %s\n' "$*" >&2
  exit 1
}

# ---------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------
set_appimage_arg() {
  if [ -n "$APPIMAGE_TO_DELETE" ]; then
    printf 'ОШИБКА: можно передать только один путь к AppImage.\n' >&2
    exit 2
  fi
  APPIMAGE_TO_DELETE="$1"
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --keep-data)
      DATA_ANSWER="keep"
      shift
      ;;
    --delete-data)
      DATA_ANSWER="delete"
      shift
      ;;
    --)
      shift
      while [ "$#" -gt 0 ]; do
        set_appimage_arg "$1"
        shift
      done
      ;;
    -*)
      printf 'ОШИБКА: неизвестный параметр: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
    *)
      set_appimage_arg "$1"
      shift
      ;;
  esac
done

# ---------------------------------------------------------------------------
# Environment (HOME, bootstrap path, XDG data dir)
# ---------------------------------------------------------------------------
if [ -z "${HOME:-}" ]; then
  HOME="$(getent passwd "$(id -u)" 2>/dev/null | cut -d: -f6 || true)"
fi
[ -n "${HOME:-}" ] || fail "не удалось определить домашний каталог (HOME не задан)."

CONFIG_HOME="${XDG_CONFIG_HOME:-}"
case "$CONFIG_HOME" in
  /*) ;;
  *) CONFIG_HOME="$HOME/.config" ;;
esac
BOOTSTRAP_PATH="${SONYA_BOOTSTRAP_PATH:-$CONFIG_HOME/sonya-adventures/bootstrap.json}"

DATA_HOME="${XDG_DATA_HOME:-}"
case "$DATA_HOME" in
  /*) ;;
  *) DATA_HOME="$HOME/.local/share" ;;
esac

export HOME

# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------
have_display() {
  [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]
}

run_as_root() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
    return $?
  fi
  # A terminal lets sudo ask for the password; otherwise prefer the polkit GUI
  # prompt (pkexec) when a display is available.
  if [ -t 0 ] || [ -t 2 ]; then
    if command -v sudo >/dev/null 2>&1; then
      sudo -- "$@"
      return $?
    fi
  fi
  if command -v pkexec >/dev/null 2>&1 && have_display; then
    pkexec "$@"
    return $?
  fi
  if command -v sudo >/dev/null 2>&1; then
    sudo -- "$@"
    return $?
  fi
  if command -v pkexec >/dev/null 2>&1; then
    pkexec "$@"
    return $?
  fi
  printf 'ОШИБКА: нужны права root. Запустите скрипт от root или установите sudo/pkexec.\n' >&2
  return 127
}

# Prints the data_dir stored in the bootstrap JSON file (empty when missing,
# unreadable or invalid). UTF-8 paths are passed through unchanged.
read_data_dir() {
  _file="$1"
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$_file" <<'PY' 2>/dev/null || true
import json
import sys

try:
    with open(sys.argv[1], "r", encoding="utf-8") as fh:
        data = json.load(fh)
except Exception:
    sys.exit(0)
if isinstance(data, dict):
    value = data.get("data_dir")
    if isinstance(value, str):
        sys.stdout.write(value)
PY
    return 0
  fi
  sed -n 's/.*"data_dir"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$_file" \
    | head -n 1 \
    | sed -e 's/\\"/"/g' -e 's/\\\\/\\/g'
}

# ---------------------------------------------------------------------------
# "Delete saves and settings too?" question
# ---------------------------------------------------------------------------
ask_delete_data() {
  if [ "$DATA_ANSWER" = "delete" ] || [ "$DATA_ANSWER" = "keep" ]; then
    return 0
  fi

  _title="Удаление «Приключения кошки Сони»"
  _text="Удалить также сохранения и настройки?

При выборе «Оставить данные» сохранения, настройки и файл bootstrap останутся на месте — их можно будет использовать после переустановки.

По умолчанию данные сохраняются."
  _prompt="Удалить также сохранения и настройки? [y/N]: "

  if have_display; then
    if command -v zenity >/dev/null 2>&1; then
      if zenity --question --title="$_title" --text="$_text" \
          --ok-label="Удалить данные" --cancel-label="Оставить данные" \
          --default-cancel >/dev/null 2>&1; then
        DATA_ANSWER="delete"
      else
        DATA_ANSWER="keep"
      fi
      return 0
    fi
    if command -v kdialog >/dev/null 2>&1; then
      if kdialog --title "$_title" --warningyesno "$_text" \
          --yes-label "Удалить данные" --no-label "Оставить данные" \
          --default no >/dev/null 2>&1; then
        DATA_ANSWER="delete"
      else
        DATA_ANSWER="keep"
      fi
      return 0
    fi
  fi

  _answer=""
  if [ -t 0 ]; then
    printf '%s' "$_prompt" >&2
    IFS= read -r _answer || _answer=""
  elif ( : < /dev/tty ) 2>/dev/null; then
    printf '%s' "$_prompt" >&2
    IFS= read -r _answer < /dev/tty || _answer=""
  else
    # No terminal and no GUI: never delete data without explicit consent.
    DATA_ANSWER="keep"
    printf 'Неинтерактивный запуск: сохранения и настройки остаются на месте.\n'
    return 0
  fi

  case "$_answer" in
    y|Y|yes|YES|Yes|да|Да|ДА|д|Д) DATA_ANSWER="delete" ;;
    *) DATA_ANSWER="keep" ;;
  esac
  return 0
}

# ---------------------------------------------------------------------------
# Delete the data directory after validating it (explicit consent required)
# ---------------------------------------------------------------------------
delete_user_data() {
  if [ ! -f "$BOOTSTRAP_PATH" ]; then
    printf 'Bootstrap не найден (%s) — удалять нечего, данные не тронуты.\n' "$BOOTSTRAP_PATH"
    return 0
  fi

  _data_dir="$(read_data_dir "$BOOTSTRAP_PATH" || true)"
  if [ -z "$_data_dir" ]; then
    printf 'ОТКАЗ: не удалось прочитать data_dir из bootstrap (%s). Данные не удалены.\n' "$BOOTSTRAP_PATH" >&2
    return 1
  fi
  case "$_data_dir" in
    /*) ;;
    *)
      printf 'ОТКАЗ: data_dir в bootstrap не является абсолютным путём: %s. Данные не удалены.\n' "$_data_dir" >&2
      return 1
      ;;
  esac
  if [ ! -d "$_data_dir" ]; then
    printf 'ОТКАЗ: папка данных не найдена: %s. Данные не удалены, bootstrap сохранён.\n' "$_data_dir" >&2
    return 1
  fi

  _data_phys="$(cd -P "$_data_dir" 2>/dev/null && pwd -P)" || {
    printf 'ОТКАЗ: не удалось определить физический путь папки данных: %s. Данные не удалены.\n' "$_data_dir" >&2
    return 1
  }

  # The marker proves the directory was created by the game.
  if [ ! -f "$_data_phys/$MARKER" ] || [ -L "$_data_phys/$MARKER" ]; then
    printf 'ОТКАЗ: в папке нет маркера %s: %s. Данные не удалены.\n' "$MARKER" "$_data_phys" >&2
    return 1
  fi

  if [ "$_data_phys" = "/" ]; then
    printf 'ОТКАЗ: папка данных указывает на корень файловой системы. Данные не удалены.\n' >&2
    return 1
  fi

  _home_phys="$(cd -P "$HOME" 2>/dev/null && pwd -P)" || _home_phys="$HOME"
  if [ "$_data_phys" = "$_home_phys" ]; then
    printf 'ОТКАЗ: папка данных совпадает с домашним каталогом (%s). Данные не удалены.\n' "$_home_phys" >&2
    return 1
  fi
  # Refuse any ancestor of $HOME (for example /home or /).
  case "$_home_phys/" in
    "$_data_phys"/*)
      printf 'ОТКАЗ: папка данных содержит домашний каталог (%s): %s. Данные не удалены.\n' "$_home_phys" "$_data_phys" >&2
      return 1
      ;;
  esac
  # Refuse "/" and system directories, anything below them, and any ancestor
  # of a system directory (for example /usr for /usr/local). Mirrors the
  # rules the game applies in data_dir_store.gd, plus a few extra guards.
  for _sysdir in /bin /boot /dev /etc /home /lib /lib32 /lib64 /libx32 /media \
      /mnt /opt /proc /root /run /sbin /srv /sys /tmp /usr /usr/local /usr/share \
      /var /var/cache /var/lib /var/log /var/tmp; do
    case "$_sysdir/" in
      "$_data_phys"/*)
        printf 'ОТКАЗ: %s — корень или системный каталог (%s). Данные не удалены.\n' "$_data_phys" "$_sysdir" >&2
        return 1
        ;;
    esac
  done
  for _sysroot in /bin /boot /dev /etc /proc /sbin /sys /usr; do
    case "$_data_phys/" in
      "$_sysroot"/*)
        printf 'ОТКАЗ: %s находится внутри системного каталога (%s). Данные не удалены.\n' "$_data_phys" "$_sysroot" >&2
        return 1
        ;;
    esac
  done

  printf 'Удаление папки данных: %s\n' "$_data_phys"
  if ! rm -rf -- "$_data_phys"; then
    printf 'ОШИБКА: не удалось удалить папку данных %s. Bootstrap сохранён.\n' "$_data_phys" >&2
    return 1
  fi
  if [ -e "$_data_phys" ]; then
    printf 'ОШИБКА: папка данных всё ещё существует: %s. Bootstrap сохранён.\n' "$_data_phys" >&2
    return 1
  fi

  if [ -e "$BOOTSTRAP_PATH" ]; then
    if ! rm -f -- "$BOOTSTRAP_PATH"; then
      printf 'ПРЕДУПРЕЖДЕНИЕ: данные удалены, но не удалось удалить bootstrap %s.\n' "$BOOTSTRAP_PATH" >&2
      return 1
    fi
  fi
  rmdir -- "$(dirname -- "$BOOTSTRAP_PATH")" 2>/dev/null || true
  printf 'Сохранения, настройки и bootstrap удалены.\n'
  return 0
}

# ---------------------------------------------------------------------------
# Remove the program itself
# ---------------------------------------------------------------------------
remove_deb_package() {
  if ! command -v dpkg >/dev/null 2>&1; then
    printf 'ОШИБКА: dpkg не найден, пакет sonya-adventures удалить нельзя.\n' >&2
    return 1
  fi
  printf 'Удаление пакета sonya-adventures (dpkg -r)...\n'
  if ! run_as_root dpkg -r sonya-adventures; then
    printf 'ОШИБКА: dpkg -r sonya-adventures завершился с ошибкой. Данные не изменены.\n' >&2
    return 1
  fi
  return 0
}

is_appimage_name() {
  case "$(basename "$1")" in
    sonya-adventures*.AppImage) return 0 ;;
    *) return 1 ;;
  esac
}

remove_appimage_integration() {
  _appimage="$1"

  _desktop="$DATA_HOME/applications/sonya-adventures.desktop"
  if [ -e "$_desktop" ] || [ -L "$_desktop" ]; then
    if rm -f -- "$_desktop"; then
      printf 'Удалён ярлык: %s\n' "$_desktop"
    else
      printf 'ПРЕДУПРЕЖДЕНИЕ: не удалось удалить ярлык %s.\n' "$_desktop" >&2
    fi
  fi

  for _icon in "$DATA_HOME"/icons/hicolor/*/apps/sonya-adventures.png; do
    if [ -e "$_icon" ] || [ -L "$_icon" ]; then
      if rm -f -- "$_icon"; then
        printf 'Удалена иконка: %s\n' "$_icon"
      else
        printf 'ПРЕДУПРЕЖДЕНИЕ: не удалось удалить иконку %s.\n' "$_icon" >&2
      fi
    fi
  done

  if [ -n "$_appimage" ]; then
    if [ ! -e "$_appimage" ] && [ ! -L "$_appimage" ]; then
      printf 'AppImage не найден: %s (возможно, уже удалён).\n' "$_appimage"
    elif [ -L "$_appimage" ] || [ -f "$_appimage" ]; then
      if is_appimage_name "$_appimage"; then
        if rm -f -- "$_appimage"; then
          printf 'Удалён AppImage: %s\n' "$_appimage"
        else
          printf 'ПРЕДУПРЕЖДЕНИЕ: не удалось удалить AppImage %s.\n' "$_appimage" >&2
        fi
      else
        printf 'ПРЕДУПРЕЖДЕНИЕ: %s не похож на AppImage игры (ожидается имя sonya-adventures*.AppImage) — файл не удалён.\n' "$_appimage" >&2
      fi
    else
      printf 'ПРЕДУПРЕЖДЕНИЕ: %s не является обычным файлом — не удалён.\n' "$_appimage" >&2
    fi
  fi
  return 0
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
  _mode="appimage"
  if [ -e /usr/bin/sonya-adventures-uninstall ] && [ -d /opt/sonya-adventures ]; then
    _mode="deb"
  fi

  printf 'Удаление «Приключения кошки Сони»...\n'
  if [ "$_mode" = "deb" ]; then
    printf 'Найден пакет .deb: /opt/sonya-adventures и /usr/bin/sonya-adventures-uninstall.\n'
  else
    printf 'Режим AppImage (пакет .deb не обнаружен).\n'
  fi

  ask_delete_data

  _data_rc=0
  if [ "$_mode" = "deb" ]; then
    if [ -n "$APPIMAGE_TO_DELETE" ]; then
      warn "в режиме .deb путь к AppImage не используется: $APPIMAGE_TO_DELETE"
    fi
    if ! remove_deb_package; then
      printf 'Данные и настройки не изменены.\n' >&2
      exit 1
    fi
  else
    if ! remove_appimage_integration "$APPIMAGE_TO_DELETE"; then
      printf 'ОШИБКА: не удалось удалить desktop-интеграцию. Данные не изменены.\n' >&2
      exit 1
    fi
  fi

  if [ "$DATA_ANSWER" = "delete" ]; then
    if ! delete_user_data; then
      _data_rc=1
    fi
  else
    printf 'Сохранения и настройки оставлены на месте (%s).\n' "$BOOTSTRAP_PATH"
    printf 'Чтобы удалить их позже, запустите удалитель с флагом --delete-data.\n'
  fi

  if [ "$_data_rc" -eq 0 ]; then
    printf 'Готово.\n'
  else
    printf 'Программа удалена, но данные удалить не удалось — см. сообщение выше.\n' >&2
  fi
  return "$_data_rc"
}

main "$@"
