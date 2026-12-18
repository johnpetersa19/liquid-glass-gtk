#!/usr/bin/env bash
set -euo pipefail

THEME_NAME="LiquidGlass"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/liquid-glass-gtk"
EXT_UUID="liquid-glass@liquidglass.local"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
THEMES_DIR="${HOME}/.themes/${THEME_NAME}"
GTK3_CONFIG_DIR="${HOME}/.config/gtk-3.0"
GTK3_TARGET="${GTK3_CONFIG_DIR}/gtk.css"
GTK3_BACKUP="${GTK3_CONFIG_DIR}/gtk.css.bak"
GTK4_CONFIG_DIR="${HOME}/.config/gtk-4.0"
GTK4_TARGET="${GTK4_CONFIG_DIR}/gtk.css"
GTK4_BACKUP="${GTK4_CONFIG_DIR}/gtk.css.bak"
EXT_SRC_DIR="${REPO_DIR}/gnome-shell-extension/${EXT_UUID}"
EXT_DEST_DIR="${HOME}/.local/share/gnome-shell/extensions/${EXT_UUID}"

# True when installing over target_file would need a backup that already exists.
backup_collides() {
  local target_file="$1" backup_file="$2"
  if [ -e "${target_file}" ] || [ -L "${target_file}" ]; then
    if [ -L "${target_file}" ] || ! grep -q "Liquid Glass GTK" "${target_file}" 2>/dev/null; then
      if [ -e "${backup_file}" ] || [ -L "${backup_file}" ]; then
        return 0
      fi
    fi
  fi
  return 1
}

# Refuse when any TARGET BACKUP pair would collide, before touching anything.
# Paths are passed positionally: joining them with a delimiter breaks on a HOME
# that contains the delimiter character itself.
preflight_backups() {
  while [ "$#" -ge 2 ]; do
    if backup_collides "$1" "$2"; then
      echo "Refusing to overwrite existing backup: $2" >&2
      echo "Move or delete that backup, then run the installer again." >&2
      return 1
    fi
    shift 2
  done
  return 0
}

link_with_backup() {
  local source_file="$1" target_file="$2" backup_file="$3"
  local staged created_backup=0
  if backup_collides "${target_file}" "${backup_file}"; then
    echo "Refusing to overwrite existing backup: ${backup_file}" >&2
    return 1
  fi
  if [ -e "${target_file}" ] || [ -L "${target_file}" ]; then
    if [ -L "${target_file}" ] || ! grep -q "Liquid Glass GTK" "${target_file}" 2>/dev/null; then
      cp -a -- "${target_file}" "${backup_file}"
      created_backup=1
    fi
  fi
  staged="$(mktemp "${target_file}.XXXXXX")"
  if ! cp -- "${source_file}" "${staged}" || ! mv -fT -- "${staged}" "${target_file}"; then
    rm -f -- "${staged}"
    # Drop the backup made moments ago: leaving it behind with the original CSS
    # still in place turns a failed install into a collision that blocks retry.
    if [ "${created_backup}" = "1" ]; then
      rm -f -- "${backup_file}"
    fi
    return 1
  fi
}

restore_backup() {
  local target_file="$1" backup_file="$2"
  if [ -L "${target_file}" ] || { [ -e "${target_file}" ] && ! grep -q "Liquid Glass GTK" "${target_file}" 2>/dev/null; }; then
    echo "Preserving user configuration: ${target_file}" >&2
    return 0
  fi
  if [ -e "${backup_file}" ] || [ -L "${backup_file}" ]; then
    mv -fT -- "${backup_file}" "${target_file}"
    echo "Backup restored: ${target_file}"
  elif [ -e "${target_file}" ]; then
    rm -f -- "${target_file}"
  fi
}

# Decide which GTK theme uninstall should select.
#   before:  value read before the extension was disabled
#   saved:   contents of the saved-theme record (may be empty/garbage)
#   after:   value read after the extension was disabled (empty when unreadable)
#   name:    the theme name this installer owns, without quotes
#   pending: "1" when an earlier uninstall still owes this restore
# Prints the theme to select, or nothing when the user's choice must be kept.
theme_restore_target() {
  local before="$1" saved="$2" after="$3" name="$4" pending="${5:-0}"
  local blank="${saved//[[:space:]]/}"
  # Use the stripped copy only to decide whether the record holds anything: the
  # value handed back to gsettings must keep spaces inside a quoted theme name.
  saved="${saved%"${saved##*[![:space:]]}"}"
  if [ -n "${blank}" ]; then
    # Restore when the session still had our theme, when it fell back to Adwaita
    # because the extension was disabled, or when the live value is unreadable.
    if [ "${before}" = "'${name}'" ] || [ "${after}" = "'${name}'" ] || [ -z "${after}" ]; then
      printf '%s\n' "${saved}"
      return 0
    fi
    # A previous uninstall owed this restore and was interrupted or failed. Retry
    # it while the session is still on Adwaita, but not when the user has since
    # selected another theme.
    if [ "${pending}" = "1" ] \
       && { [ "${before}" = "'Adwaita'" ] || [ -z "${before}" ]; } \
       && { [ "${after}" = "'Adwaita'" ] || [ -z "${after}" ]; }; then
      printf '%s\n' "${saved}"
    fi
    return 0
  fi
  # No record (legacy install): clear our theme instead of leaving it selected.
  if [ "${before}" = "'${name}'" ] || [ "${after}" = "'${name}'" ]; then
    printf '%s\n' "Adwaita"
  fi
  return 0
}

# True when the saved record was written by this checkout, not by another one
# that happens to share the same state directory.
record_matches_install() {
  local record="$1" install_record="$2" install_dir="$3"
  [ -s "${record}" ] || return 1
  [ "$(cat "${install_record}" 2>/dev/null || true)" = "${install_dir}" ]
}

clean_build_caches() {
  echo "Cleaning build caches for a fresh rebuild..."
  rm -rf "${REPO_DIR}/native-effect/build"
  rm -f "${EXT_SRC_DIR}/schemas/gschemas.compiled"
  rm -rf "${EXT_SRC_DIR}/locale"
  rm -f "${EXT_SRC_DIR}/lib/"*.tmp
}


install_extension() {
  local stage backup current_target

  stage="$(mktemp -d "${EXT_DEST_DIR}.install.XXXXXX")"
  backup="${EXT_DEST_DIR}.previous.$$"

  if ! cp -a "${EXT_SRC_DIR}/." "${stage}/"; then
    rm -rf -- "${stage}"
    echo "Erro: não foi possível copiar a extensão."
    return 1
  fi

  if [ -e "${EXT_DEST_DIR}" ] || [ -L "${EXT_DEST_DIR}" ]; then
    if [ -L "${EXT_DEST_DIR}" ]; then
      current_target="$(readlink -f "${EXT_DEST_DIR}" || true)"
      if [ "${current_target}" != "${EXT_SRC_DIR}" ]; then
        rm -rf -- "${stage}"
        echo "Erro: link existente aponta para outro destino. Instalação preservada."
        return 1
      fi
    elif [ -d "${EXT_DEST_DIR}" ] &&
         grep -Fq "\"uuid\": \"${EXT_UUID}\"" "${EXT_DEST_DIR}/metadata.json"; then
      :
    else
      rm -rf -- "${stage}"
      echo "Erro: destino existente não pertence à extensão Liquid Glass."
      return 1
    fi

    if ! mv -- "${EXT_DEST_DIR}" "${backup}"; then
      rm -rf -- "${stage}"
      return 1
    fi
  fi

  if mv -- "${stage}" "${EXT_DEST_DIR}"; then
    [ ! -e "${backup}" ] || rm -rf -- "${backup}"
    echo "Extensão instalada em diretório físico."
  else
    [ ! -e "${backup}" ] || mv -- "${backup}" "${EXT_DEST_DIR}"
    rm -rf -- "${stage}"
    echo "Erro ao instalar. Tentativa de restauração realizada."
    return 1
  fi
}

install_theme() {
  if command -v flock >/dev/null 2>&1; then
    exec 8>/tmp/liquid-glass-install.lock
    flock 8
  fi

  mkdir -p "${HOME}/.themes" "${GTK3_CONFIG_DIR}" "${GTK4_CONFIG_DIR}" \
           "${HOME}/.local/share/gnome-shell/extensions"

  clean_build_caches

  # 1. Build native C + GLSL module (if g-ir-scanner is available)
  if command -v g-ir-scanner >/dev/null 2>&1 && command -v meson >/dev/null 2>&1; then
    "${REPO_DIR}/native-effect/build.sh"
  else
    echo "Warning: g-ir-scanner/meson not found; extension will use blur fallback."
  fi

  # 2. Compile extension GSettings schemas and translations (.po -> .mo)
  if command -v glib-compile-schemas >/dev/null 2>&1; then
    glib-compile-schemas "${EXT_SRC_DIR}/schemas"
  fi
  if command -v msgfmt >/dev/null 2>&1 && [ -d "${REPO_DIR}/po" ]; then
    for po_file in "${REPO_DIR}/po"/*.po; do
      [ -f "${po_file}" ] || continue
      lang="$(basename "${po_file}" .po)"
      mkdir -p "${EXT_SRC_DIR}/locale/${lang}/LC_MESSAGES"
      msgfmt "${po_file}" -o "${EXT_SRC_DIR}/locale/${lang}/LC_MESSAGES/liquid-glass.mo"
    done
  fi

  # 3. Link theme inside the extension (for auto-sync via prefs) and install extension
  ln -sfn "${REPO_DIR}" "${EXT_SRC_DIR}/gtk-theme"
  install_extension

  # 4. Install GTK3 and GTK4/Libadwaita theme
  # Refuse before touching anything when either GTK config would collide with an
  # existing backup, so a rejected backup can never leave a half-installed theme.
  preflight_backups "${GTK3_TARGET}" "${GTK3_BACKUP}" "${GTK4_TARGET}" "${GTK4_BACKUP}"
  if [ -e "${THEMES_DIR}" ] && [ ! -L "${THEMES_DIR}" ]; then
    mv "${THEMES_DIR}" "${THEMES_DIR}.bak"
    echo "Backup created at: ${THEMES_DIR}.bak"
  fi
  ln -sfn "${REPO_DIR}" "${THEMES_DIR}"

  link_with_backup "${REPO_DIR}/gtk-3.0/gtk.css" "${GTK3_TARGET}" "${GTK3_BACKUP}"
  link_with_backup "${REPO_DIR}/gtk-4.0/gtk.css" "${GTK4_TARGET}" "${GTK4_BACKUP}"

  if command -v gsettings >/dev/null 2>&1; then
    mkdir -p "${STATE_DIR}"
    local record="${STATE_DIR}/gtk-theme" install_record="${STATE_DIR}/gtk-theme.install"
    local current_theme=""
    # A record left by a different checkout must not be reused: the uninstall of
    # this installation would otherwise select that installation's previous theme.
    if [ -s "${record}" ] && ! record_matches_install "${record}" "${install_record}" "${REPO_DIR}"; then
      if [ -e "${install_record}" ]; then
        rm -f "${record}" "${install_record}"
      else
        # Record written before installations were tracked: adopt it instead of
        # dropping the user's captured theme.
        printf '%s\n' "${REPO_DIR}" > "${install_record}.tmp" && mv -f "${install_record}.tmp" "${install_record}"
      fi
    fi
    # Only a readable, non-empty record counts; a truncated capture is replaced
    # rather than reused as if it held the user's previous theme.
    if [ ! -s "${record}" ]; then
      current_theme="$(gsettings get org.gnome.desktop.interface gtk-theme 2>/dev/null || true)"
      if [ -n "${current_theme}" ] && [ "${current_theme}" != "'${THEME_NAME}'" ]; then
        printf '%s\n' "${current_theme}" > "${record}.tmp" && mv -f "${record}.tmp" "${record}"
        printf '%s\n' "${REPO_DIR}" > "${install_record}.tmp" && mv -f "${install_record}.tmp" "${install_record}"
      fi
    fi
    gsettings set org.gnome.desktop.interface gtk-theme "${THEME_NAME}"
  fi

  # 5. Allow Flatpak apps to read GTK CSS
  if command -v flatpak >/dev/null 2>&1; then
    flatpak override --user \
      --filesystem=xdg-config/gtk-3.0:ro \
      --filesystem=xdg-config/gtk-4.0:ro \
      --filesystem="${HOME}/.themes:ro"
    echo "Flatpak permissions configured."
  fi

  # 6. Try enabling the extension automatically (if already discovered by session)
  if command -v gnome-extensions >/dev/null 2>&1; then
    gnome-extensions enable "${EXT_UUID}" >/dev/null 2>&1 || true
  fi

  echo ""
  echo "Liquid Glass installed successfully!"
  echo "- GNOME Shell extension: ${EXT_DEST_DIR}"
  echo "- GTK3: ${THEMES_DIR} and ${GTK3_TARGET}"
  echo "- GTK4/Libadwaita: ${GTK4_TARGET}"
  echo "If this is the first extension install, log out and log back in, then open Extension Manager to configure effects."
}

uninstall_theme() {
  if command -v flock >/dev/null 2>&1; then
    # Share the installer lock: an older uninstall must not clear the record a
    # newer install already relies on.
    exec 8>/tmp/liquid-glass-install.lock
    flock 8
  fi

  # Read the live selection before disabling the extension: its own disable
  # handler resets the theme to Adwaita, which must not look like a user change.
  local before_theme="" saved_theme="" live_theme="" target_theme=""
  local record="${STATE_DIR}/gtk-theme" pending="${STATE_DIR}/gtk-theme.pending"
  if command -v gsettings >/dev/null 2>&1; then
    before_theme="$(gsettings get org.gnome.desktop.interface gtk-theme 2>/dev/null || true)"
  fi

  # Mark that this uninstall still owes a theme restore, so a run interrupted
  # after the disable handler fired can retry instead of reading the Adwaita
  # reset as a deliberate user choice.
  if [ -s "${record}" ]; then
    mkdir -p "${STATE_DIR}" && : > "${pending}" || true
  fi

  if command -v gnome-extensions >/dev/null 2>&1; then
    gnome-extensions disable "${EXT_UUID}" >/dev/null 2>&1 || true
  fi

  if [ -L "${EXT_DEST_DIR}" ]; then
    current_target="$(readlink -f "${EXT_DEST_DIR}" || true)"
    if [ "${current_target}" = "${EXT_SRC_DIR}" ]; then
      rm -f -- "${EXT_DEST_DIR}"
    else
      echo "Aviso: link de destino diferente; preservado."
    fi
  elif [ -d "${EXT_DEST_DIR}" ] &&
       grep -Fq "\"uuid\": \"${EXT_UUID}\"" "${EXT_DEST_DIR}/metadata.json"; then
    rm -rf -- "${EXT_DEST_DIR}"
  elif [ -e "${EXT_DEST_DIR}" ]; then
    echo "Erro: destino não identificado como Liquid Glass; preservado."
    return 1
  fi
  if [ -L "${EXT_SRC_DIR}/gtk-theme" ]; then
    rm -f "${EXT_SRC_DIR}/gtk-theme"
  fi

  if [ -L "${THEMES_DIR}" ]; then
    rm -f "${THEMES_DIR}"
  fi
  if [ -e "${THEMES_DIR}.bak" ]; then
    mv "${THEMES_DIR}.bak" "${THEMES_DIR}"
    echo "Backup restored: ${THEMES_DIR}"
  fi

  restore_backup "${GTK3_TARGET}" "${GTK3_BACKUP}"
  restore_backup "${GTK4_TARGET}" "${GTK4_BACKUP}"

  if command -v gsettings >/dev/null 2>&1; then
    if [ -s "${record}" ]; then
      saved_theme="$(cat "${record}" 2>/dev/null || true)"
    else
      # An empty or unreadable record cannot hold a previous theme; drop it so a
      # later install does not treat it as a valid capture.
      if [ -e "${record}" ]; then
        rm -f "${record}"
      fi
      rm -f "${pending}"
    fi
    live_theme="$(gsettings get org.gnome.desktop.interface gtk-theme 2>/dev/null || true)"
    local pending_flag=0
    if [ -e "${pending}" ]; then pending_flag=1; fi
    target_theme="$(theme_restore_target "${before_theme}" "${saved_theme}" "${live_theme}" "${THEME_NAME}" "${pending_flag}")"
    if [ -n "${target_theme}" ]; then
      if gsettings set org.gnome.desktop.interface gtk-theme "${target_theme}"; then
        echo "GTK theme selected: ${target_theme}"
        if [ -n "${saved_theme}" ]; then
          rm -f "${record}"
        fi
        rm -f "${pending}"
      else
        # Keep record and marker: the restore is still owed, so a retry can apply
        # it without guessing whether the change was the user's.
        echo "Could not select ${target_theme}; saved preference kept in ${record}" >&2
      fi
    elif [ -s "${record}" ]; then
      # The user picked another theme; keep the record instead of discarding it,
      # and stop treating the restore as owed.
      echo "Keeping the theme you selected; saved preference kept in ${record}"
      rm -f "${pending}"
    fi
  fi

  local global_overrides="${HOME}/.local/share/flatpak/overrides/global"
  if [ -f "${global_overrides}" ] && command -v python3 >/dev/null 2>&1; then
    python3 - "${global_overrides}" "${HOME}/.themes:ro" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
targets = {"xdg-config/gtk-3.0:ro", "xdg-config/gtk-4.0:ro", sys.argv[2]}
lines = []
for line in path.read_text().splitlines():
    if line.startswith("filesystems="):
        items = [x for x in line.split("=", 1)[1].split(";") if x and x not in targets]
        if items:
            lines.append("filesystems=" + ";".join(items) + ";")
    else:
        lines.append(line)
path.write_text("\n".join(lines) + ("\n" if lines else ""))
PY
    echo "Flatpak theme permissions removed."
  fi

  echo "${THEME_NAME} theme and extension removed."
}

case "${1:-}" in
  --uninstall)
    uninstall_theme
    ;;
  *)
    install_theme
    ;;
esac
