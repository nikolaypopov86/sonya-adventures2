#!/bin/bash
# Uninstall Sonya Adventures — "Приключения кошки Сони" (macOS).
#
# This script is the executable of the "Uninstall Sonya Adventures.app" helper
# bundle. Double-clicking the app runs it in interactive mode (dialogs via
# osascript):
#   * asks "Удалить также сохранения и настройки?" with the buttons
#     «Оставить данные» (default) / «Удалить данные» / «Отмена»;
#   * removes Sonya Adventures.app from /Applications and ~/Applications and,
#     when the helper sits next to the game in another writable folder, from
#     that folder too;
#   * only when «Удалить данные» is chosen AND the data directory passes all
#     safety checks does it delete the data directory and then bootstrap.json.
#
# Non-interactive test mode (no dialogs, no osascript; used by CI/smoke):
#   uninstall --test-mode --app-path PATH [--app-path PATH ...] \
#             (--keep-data | --delete-data) [--bootstrap PATH]
# In test mode at least one --app-path is required and --delete-data requires
# an explicit --bootstrap (or SONYA_BOOTSTRAP_PATH); nothing outside the given
# paths is touched. Exit status 0 = success, 1 = failure, 2 = usage error.
#
# Environment:
#   SONYA_BOOTSTRAP_PATH  override the bootstrap.json location (same variable
#                         as the game uses for development/tests).
#   HOME                  used to derive ~/Applications and the default
#                         bootstrap path.
#
# NOTE: keep this script compatible with the system /bin/bash (3.2): no
# associative arrays, mapfile, ${var,,}, &> or other bash 4+ features.
set -euo pipefail

GAME_BUNDLE_NAME="Sonya Adventures.app"
GAME_BUNDLE_ID="com.sonya.adventures2"
UNINSTALLER_BUNDLE_NAME="Uninstall Sonya Adventures.app"
DATA_MARKER_NAME=".sonya-data.json"
BOOTSTRAP_RELATIVE="Library/Application Support/SonyaAdventures/bootstrap.json"

err() { printf 'ERROR: %s\n' "$*" >&2; }
say() { printf '%s\n' "$*"; }

usage() {
  cat <<'EOF'
Удаление игры «Приключения кошки Сони» и программы «Uninstall Sonya Adventures.app».

Обычный запуск (диалоги):
  Uninstall Sonya Adventures.app            (двойной щелчок)

Тестовый режим без диалогов (для CI):
  uninstall --test-mode --app-path PATH [--app-path PATH ...]
            (--keep-data | --delete-data) [--bootstrap PATH]

  --app-path PATH    путь к удаляемому «Sonya Adventures.app» (можно повторять);
                     в тестовом режиме обязателен.
  --bootstrap PATH   путь к bootstrap.json; при --delete-data обязателен
                     (или задайте SONYA_BOOTSTRAP_PATH).
  --keep-data        удалить только приложение, данные не трогать (по умолчанию).
  --delete-data      после удаления приложения удалить папку данных и bootstrap.
  --help             эта справка.

Безопасность: папка данных удаляется только если путь абсолютный, не корень,
не домашний и не системный каталог, а в самой папке есть маркер .sonya-data.json.
EOF
}

usage_error() {
  err "$*"
  printf '\n' >&2
  usage >&2
  exit 2
}

# ---------------------------------------------------------------------------
# Command line
# ---------------------------------------------------------------------------
TEST_MODE=0
DELETE_CHOICE=""
BOOTSTRAP_OVERRIDE=""
APP_PATHS=()

while [ "$#" -gt 0 ]; do
  case "$1" in
    --test-mode)
      TEST_MODE=1
      shift
      ;;
    --app-path)
      [ "$#" -ge 2 ] || usage_error "--app-path требует значение"
      APP_PATHS+=("$2")
      shift 2
      ;;
    --app-path=*)
      APP_PATHS+=("${1#*=}")
      shift
      ;;
    --bootstrap)
      [ "$#" -ge 2 ] || usage_error "--bootstrap требует значение"
      BOOTSTRAP_OVERRIDE="$2"
      shift 2
      ;;
    --bootstrap=*)
      BOOTSTRAP_OVERRIDE="${1#*=}"
      shift
      ;;
    --keep-data)
      DELETE_CHOICE="keep"
      shift
      ;;
    --delete-data)
      DELETE_CHOICE="delete"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage_error "неизвестный аргумент: $1"
      ;;
  esac
done

if [ -z "${HOME:-}" ]; then
  err "переменная HOME не задана"
  exit 1
fi

if [ "$TEST_MODE" = 1 ]; then
  if [ "${#APP_PATHS[@]}" -eq 0 ]; then
    usage_error "режим --test-mode требует хотя бы один --app-path"
  fi
  if [ "$DELETE_CHOICE" = "delete" ] && [ -z "$BOOTSTRAP_OVERRIDE" ] && [ -z "${SONYA_BOOTSTRAP_PATH:-}" ]; then
    usage_error "режим --test-mode с --delete-data требует --bootstrap PATH или SONYA_BOOTSTRAP_PATH"
  fi
else
  if [ "$DELETE_CHOICE" != "" ]; then
    usage_error "--keep-data/--delete-data допустимы только вместе с --test-mode"
  fi
fi

# ---------------------------------------------------------------------------
# Where are we? (resolve the helper bundle the script lives in)
# ---------------------------------------------------------------------------
SELF_PATH="${BASH_SOURCE[0]}"
while [ -L "$SELF_PATH" ]; do
  SELF_LINK="$(readlink "$SELF_PATH")"
  case "$SELF_LINK" in
    /*) SELF_PATH="$SELF_LINK" ;;
    *) SELF_PATH="$(dirname "$SELF_PATH")/$SELF_LINK" ;;
  esac
done
SELF_EXEC_DIR="$(cd "$(dirname "$SELF_PATH")" && pwd -P)"
# .../Uninstall Sonya Adventures.app/Contents/MacOS -> .../Uninstall Sonya Adventures.app
SELF_BUNDLE="$(dirname "$(dirname "$SELF_EXEC_DIR")")"
SELF_PARENT_DIR="$(dirname "$SELF_BUNDLE")"

# ---------------------------------------------------------------------------
# UI helpers (osascript only in interactive mode; never in test mode)
# ---------------------------------------------------------------------------
osascript_alert() {
  local msg="$1"
  if [ "$TEST_MODE" = 1 ]; then
    err "$msg"
    return 0
  fi
  osascript - "$msg" <<'APPLESCRIPT' >/dev/null 2>&1 || true
on run argv
    display dialog (item 1 of argv) buttons {"Закрыть"} default button "Закрыть" with title "Приключения кошки Сони" with icon caution
end run
APPLESCRIPT
}

# Prints one of: "Оставить данные", "Удалить данные", "Отмена".
ask_data_choice() {
  local result=""
  result="$(osascript - <<'APPLESCRIPT' 2>/dev/null
display dialog "Удалить также сохранения и настройки?" buttons {"Отмена", "Оставить данные", "Удалить данные"} default button "Оставить данные" cancel button "Отмена" with title "Удаление «Приключения кошки Сони»" with icon caution
return button returned of result
APPLESCRIPT
)" || result="Отмена"
  printf '%s' "$result"
}

# ---------------------------------------------------------------------------
# Paths and safety checks
# ---------------------------------------------------------------------------
bootstrap_path() {
  if [ -n "$BOOTSTRAP_OVERRIDE" ]; then
    printf '%s' "$BOOTSTRAP_OVERRIDE"
  elif [ -n "${SONYA_BOOTSTRAP_PATH:-}" ]; then
    printf '%s' "$SONYA_BOOTSTRAP_PATH"
  else
    printf '%s' "$HOME/$BOOTSTRAP_RELATIVE"
  fi
}

# Returns 0 when the path must NOT be removed: root, home, an ancestor of home,
# a top-level directory, a volume root, another user's home, or a system tree.
# The input is expected to be absolute; normalization is checked separately.
is_unsafe_path() {
  local p="$1" home="${HOME:-}"
  case "$p" in
    /*) ;;
    *) return 0 ;;
  esac
  [ "$p" != "/" ] || return 0
  case "$p" in
    *"/../"*|*"/.."|*"/./"*|*"/."|*"//"*) return 0 ;;
  esac
  if [ -n "$home" ]; then
    [ "$p" != "$home" ] || return 0
    # p is an ancestor of HOME (e.g. /Users or /Users/foo when HOME=/Users/foo/bar)
    case "$home/" in
      "$p"/*) return 0 ;;
    esac
  fi
  # User home folders (/Users/<name>, /Users/Shared) and volume roots
  # (/Volumes/<name>) are never data directories. Deeper paths are allowed.
  case "$p" in
    /Users|/Users/*)
      case "$p" in
        /Users/*/*) ;;
        *) return 0 ;;
      esac
      ;;
    /Volumes|/Volumes/*)
      case "$p" in
        /Volumes/*/*) ;;
        *) return 0 ;;
      esac
      ;;
  esac
  # Any other top-level directory is unsafe as well.
  case "$p" in
    /*/*) ;;
    *) return 0 ;;
  esac
  # System trees. The only writable-by-users trees we allow below are the
  # per-user temp folders that macOS uses for $TMPDIR (also used by the CI
  # smoke tests): /private/var/folders/..., /var/folders/... and /tmp/... .
  case "$p" in
    /System|/System/*|/Library|/Library/*|/Applications|/Applications/*|/usr|/usr/*|/bin|/bin/*|/sbin|/sbin/*|/etc|/etc/*|/dev|/dev/*|/cores|/cores/*|/opt|/opt/*|/Network|/Network/*)
      return 0
      ;;
    /private|/private/*)
      case "$p" in
        /private/tmp/*|/private/var/folders/*) ;;
        *) return 0 ;;
      esac
      ;;
    /tmp|/tmp/*)
      case "$p" in
        /tmp/*) ;;
        *) return 0 ;;
      esac
      ;;
    /var|/var/*)
      case "$p" in
        /var/folders/*) ;;
        *) return 0 ;;
      esac
      ;;
  esac
  return 1
}

# validate_data_dir <path>: prints the reason and returns 1 when unsafe.
validate_data_dir() {
  local d="$1" real=""
  if [ -z "$d" ]; then
    err "путь к папке данных пуст"
    return 1
  fi
  case "$d" in
    /*) ;;
    *)
      err "путь к папке данных не абсолютный: $d"
      return 1
      ;;
  esac
  if [ "$d" = "/" ]; then
    err "отказ: корень диска не может быть папкой данных"
    return 1
  fi
  while [ "${d%/}" != "$d" ]; do
    d="${d%/}"
  done
  if is_unsafe_path "$d"; then
    err "отказ: недопустимый путь к папке данных (корень, домашний или системный каталог): $d"
    return 1
  fi
  if [ -e "$d" ] || [ -L "$d" ]; then
    if [ -L "$d" ]; then
      err "отказ: папка данных является символической ссылкой: $d"
      return 1
    fi
    if [ ! -d "$d" ]; then
      err "отказ: путь к данным существует, но это не папка: $d"
      return 1
    fi
    real="$(cd "$d" 2>/dev/null && pwd -P)" || {
      err "отказ: не удалось проверить папку данных: $d"
      return 1
    }
    # Resolve symlinked parents (for example /var -> /private/var) and apply
    # the same rules to the real location.
    if [ "$real" != "$d" ] && is_unsafe_path "$real"; then
      err "отказ: папка данных ведёт в недопустимое место: $real"
      return 1
    fi
  fi
  return 0
}

# Reads .data_dir from bootstrap.json (plutil; sed fallback for old macOS).
read_json_data_dir() {
  local file="$1" out=""
  if [ -x /usr/bin/plutil ]; then
    out="$(/usr/bin/plutil -extract data_dir raw -o - "$file" 2>/dev/null || true)"
    if [ -n "$out" ]; then
      printf '%s' "$out"
      return 0
    fi
  fi
  # Fallback: the game writes bootstrap.json as a single-line JSON object.
  # Handles the usual escapes (\\ and \/); plutil above handles everything.
  out="$(sed -n 's/.*"data_dir"[[:space:]]*:[[:space:]]*"\([^"\\]*\(\\.[^"\\]*\)*\)".*/\1/p' "$file" 2>/dev/null | head -n 1)"
  if [ -z "$out" ]; then
    return 1
  fi
  out="$(printf '%s' "$out" | sed -e 's#\\/#/#g' -e 's/\\\\/\\/g')"
  printf '%s' "$out"
  return 0
}

# Deletes the data directory (only with the marker and only when safe) and
# then bootstrap.json. Returns non-zero and leaves everything intact on error.
delete_data() {
  local bootstrap data_dir
  bootstrap="$(bootstrap_path)"
  if [ ! -e "$bootstrap" ] && [ ! -L "$bootstrap" ]; then
    say "bootstrap not found: $bootstrap (there is nothing to delete)"
    return 0
  fi
  if [ -L "$bootstrap" ] || [ ! -f "$bootstrap" ]; then
    err "bootstrap не является обычным файлом: $bootstrap"
    return 1
  fi
  data_dir="$(read_json_data_dir "$bootstrap" || true)"
  if [ -z "$data_dir" ]; then
    err "не удалось прочитать поле data_dir из $bootstrap"
    return 1
  fi
  if ! validate_data_dir "$data_dir"; then
    return 1
  fi
  if [ -L "$data_dir" ]; then
    err "отказ: папка данных является символической ссылкой: $data_dir"
    return 1
  fi
  if [ ! -e "$data_dir" ]; then
    say "data directory does not exist: $data_dir"
  else
    if [ ! -f "$data_dir/$DATA_MARKER_NAME" ]; then
      err "отказ: в папке нет маркера $DATA_MARKER_NAME — данные не удалены: $data_dir"
      return 1
    fi
    if ! rm -rf "$data_dir" 2>/dev/null; then
      err "не удалось удалить папку данных: $data_dir"
      return 1
    fi
    if [ -e "$data_dir" ] || [ -L "$data_dir" ]; then
      err "не удалось удалить папку данных полностью: $data_dir"
      return 1
    fi
    say "removed data directory: $data_dir"
  fi
  if ! rm -f "$bootstrap" 2>/dev/null; then
    err "не удалось удалить bootstrap: $bootstrap"
    return 1
  fi
  if [ -e "$bootstrap" ]; then
    err "не удалось удалить bootstrap: $bootstrap"
    return 1
  fi
  say "removed bootstrap: $bootstrap"
  return 0
}

# ---------------------------------------------------------------------------
# Finding and removing the game bundle
# ---------------------------------------------------------------------------
# Global arrays (bash 3.2: never expand an empty array under `set -u`).
CANDIDATES=()
INSTALLED_APPS=()

add_candidate() {
  local p="$1" existing
  while [ "${p%/}" != "$p" ] && [ "$p" != "/" ]; do
    p="${p%/}"
  done
  [ -n "$p" ] || return 0
  for existing in ${CANDIDATES[@]+"${CANDIDATES[@]}"}; do
    if [ "$existing" = "$p" ]; then
      return 0
    fi
  done
  CANDIDATES+=("$p")
}

collect_candidates() {
  CANDIDATES=()
  if [ "${#APP_PATHS[@]}" -gt 0 ]; then
    local p
    for p in ${APP_PATHS[@]+"${APP_PATHS[@]}"}; do
      add_candidate "$p"
    done
    return 0
  fi
  add_candidate "/Applications/$GAME_BUNDLE_NAME"
  add_candidate "$HOME/Applications/$GAME_BUNDLE_NAME"
  # The folder the helper was launched from: lets the user keep both apps in
  # the same custom folder. Read-only places (the .dmg volume) are skipped.
  if [ -d "$SELF_PARENT_DIR" ] && [ -w "$SELF_PARENT_DIR" ]; then
    add_candidate "$SELF_PARENT_DIR/$GAME_BUNDLE_NAME"
  fi
}

# Prints the CFBundleIdentifier of the bundle, or nothing.
app_identifier() {
  local plist="$1/Contents/Info.plist" id=""
  [ -f "$plist" ] || return 0
  if [ -x /usr/libexec/PlistBuddy ]; then
    id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist" 2>/dev/null || true)"
  fi
  if [ -z "$id" ] && [ -x /usr/bin/plutil ]; then
    id="$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$plist" 2>/dev/null || true)"
  fi
  printf '%s' "$id"
}

is_game_bundle() {
  local app="$1" id=""
  case "$app" in
    *.app) ;;
    *) return 1 ;;
  esac
  [ -d "$app" ] || return 1
  [ ! -L "$app" ] || return 1
  id="$(app_identifier "$app")"
  [ "$id" = "$GAME_BUNDLE_ID" ]
}

# Fills INSTALLED_APPS with the game bundles that are actually present.
collect_installed_apps() {
  INSTALLED_APPS=()
  local p explicit=0
  if [ "${#APP_PATHS[@]}" -gt 0 ]; then
    explicit=1
  fi
  for p in ${CANDIDATES[@]+"${CANDIDATES[@]}"}; do
    if [ ! -d "$p" ]; then
      if [ "$explicit" = 1 ]; then
        err "приложение не найдено: $p"
        return 1
      fi
      continue
    fi
    if is_game_bundle "$p"; then
      INSTALLED_APPS+=("$p")
    elif [ "$explicit" = 1 ]; then
      err "это не «${GAME_BUNDLE_NAME}» (CFBundleIdentifier должен быть $GAME_BUNDLE_ID): $p"
      return 1
    else
      printf 'WARNING: пропущено, это не «%s»: %s\n' "$GAME_BUNDLE_NAME" "$p" >&2
    fi
  done
  return 0
}

remove_path_plain() {
  local p="$1"
  if [ ! -e "$p" ] && [ ! -L "$p" ]; then
    return 0
  fi
  rm -rf "$p" 2>/dev/null || true
  if [ ! -e "$p" ] && [ ! -L "$p" ]; then
    return 0
  fi
  return 1
}

# Interactive fallback: ask for administrator rights when /Applications is not
# writable by the current user. Never used in test mode.
remove_path_with_admin() {
  local p="$1"
  if [ "$TEST_MODE" = 1 ]; then
    return 1
  fi
  osascript - "$p" <<'APPLESCRIPT' >/dev/null 2>&1 || true
on run argv
    do shell script "/bin/rm -rf " & quoted form of (item 1 of argv) with administrator privileges
end run
APPLESCRIPT
  if [ ! -e "$p" ] && [ ! -L "$p" ]; then
    return 0
  fi
  return 1
}

# The helper removes itself only when it lives in a standard applications
# folder; a copy running from the .dmg or from a custom folder stays there.
schedule_self_removal() {
  case "$SELF_BUNDLE" in
    "/Applications/$UNINSTALLER_BUNDLE_NAME"|"$HOME/Applications/$UNINSTALLER_BUNDLE_NAME") ;;
    *) return 0 ;;
  esac
  if [ ! -f "$SELF_BUNDLE/Contents/Info.plist" ]; then
    return 0
  fi
  (
    sleep 3
    rm -rf "$SELF_BUNDLE" >/dev/null 2>&1 || true
  ) >/dev/null 2>&1 &
}

# ---------------------------------------------------------------------------
# Modes
# ---------------------------------------------------------------------------
run_test_mode() {
  local choice app
  choice="${DELETE_CHOICE:-keep}"
  collect_candidates
  collect_installed_apps || exit 1
  if [ "${#INSTALLED_APPS[@]}" -eq 0 ]; then
    err "приложение «${GAME_BUNDLE_NAME}» не найдено по переданным путям"
    exit 1
  fi
  # Validate every bundle before deleting anything.
  for app in ${INSTALLED_APPS[@]+"${INSTALLED_APPS[@]}"}; do
    if ! is_game_bundle "$app"; then
      err "отказ: это не «${GAME_BUNDLE_NAME}»: $app"
      exit 1
    fi
  done
  for app in ${INSTALLED_APPS[@]+"${INSTALLED_APPS[@]}"}; do
    if ! remove_path_plain "$app"; then
      err "не удалось удалить приложение: $app"
      exit 1
    fi
    say "removed app: $app"
  done
  if [ "$choice" = "delete" ]; then
    if ! delete_data; then
      exit 1
    fi
  else
    say "kept data (bootstrap untouched): $(bootstrap_path)"
  fi
  say "test mode: OK"
}

run_interactive() {
  local choice="" app="" out="" boot="" data="" data_hint=""
  collect_candidates
  if ! collect_installed_apps; then
    osascript_alert "Не удалось проверить найденные приложения. Запустите программу удаления ещё раз."
    exit 1
  fi
  if [ "${#INSTALLED_APPS[@]}" -eq 0 ]; then
    osascript_alert "Приложение «Приключения кошки Сони» не найдено в /Applications или ~/Applications. Если игра установлена в другую папку, перетащите «Sonya Adventures.app» в Корзину вручную — сохранения и настройки останутся."
    exit 0
  fi

  choice="$(ask_data_choice)"
  case "$choice" in
    "Удалить данные") choice="delete" ;;
    "Оставить данные") choice="keep" ;;
    *)
      say "Отменено."
      exit 0
      ;;
  esac

  for app in ${INSTALLED_APPS[@]+"${INSTALLED_APPS[@]}"}; do
    if remove_path_plain "$app" || remove_path_with_admin "$app"; then
      say "removed app: $app"
    else
      osascript_alert "Не удалось удалить «$(basename "$app")» из папки $(dirname "$app"). Закройте игру и запустите программу удаления ещё раз."
      exit 1
    fi
  done
  # The game is gone; remove the helper bundle itself in the background.
  schedule_self_removal

  if [ "$choice" = "delete" ]; then
    if out="$(delete_data 2>&1)"; then
      say "$out"
      osascript_alert "Игра, сохранения и настройки удалены. Файл bootstrap.json тоже удалён."
      exit 0
    fi
    say "$out" >&2
    osascript_alert "Игра удалена, но сохранения и настройки удалить не удалось — они оставлены на месте. $out"
    exit 1
  fi

  boot="$(bootstrap_path)"
  if [ -f "$boot" ] && [ ! -L "$boot" ]; then
    data="$(read_json_data_dir "$boot" || true)"
    if [ -n "$data" ]; then
      data_hint=" Папка данных: $data."
    fi
  fi
  osascript_alert "Игра удалена. Сохранения и настройки сохранены.$data_hint"
  exit 0
}

main() {
  if [ "$TEST_MODE" = 1 ]; then
    run_test_mode
  else
    run_interactive
  fi
}

main "$@"
