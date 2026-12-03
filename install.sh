#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# install.sh — Instala ReaAssistant Pro en la carpeta de scripts de REAPER
#
# Uso:
#   ./install.sh                 # instala en ~/.config/REAPER/Scripts/ReaAssistant_Pro
#   ./install.sh --no-venv       # no crea el entorno Python
#   REAPER_RESOURCE=/ruta ./install.sh
#
# Es idempotente: conserva Data/, .venv/ y Recovery/ de una instalacion previa.
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="${SCRIPT_DIR}/ReaAssist"
ENGINE_SRC="${SCRIPT_DIR}/Helper-Engine"
REAPER_RESOURCE="${REAPER_RESOURCE:-${HOME}/.config/REAPER}"
TARGET="${REAPER_RESOURCE}/Scripts/ReaAssistant_Pro"
WITH_VENV=1

for arg in "$@"; do
  case "${arg}" in
    --no-venv) WITH_VENV=0 ;;
    -h|--help)
      sed -n '2,14p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Opcion desconocida: ${arg}" >&2
      exit 2
      ;;
  esac
done

if [ ! -d "${SRC}" ] || [ ! -f "${SRC}/ReaAssistant_Pro.lua" ]; then
  echo "ERROR: no encuentro ReaAssist/ReaAssistant_Pro.lua junto a este script." >&2
  exit 1
fi

if [ ! -d "${REAPER_RESOURCE}" ]; then
  echo "ERROR: no existe la carpeta de recursos de REAPER: ${REAPER_RESOURCE}" >&2
  echo "       Indica la ruta correcta con REAPER_RESOURCE=/ruta/a/REAPER ./install.sh" >&2
  exit 1
fi

echo "==> Instalando ReaAssistant Pro en: ${TARGET}"
mkdir -p "${TARGET}"

# Copia el paquete sin tocar el estado del usuario.
tar -C "${SRC}" \
  --exclude='./Data' \
  --exclude='./.venv' \
  --exclude='./Recovery' \
  --exclude='./__pycache__' \
  -cf - . | tar -C "${TARGET}" -xf -

# Siembra el motor nativo desde el repo (evita la descarga del primer arranque).
if [ -d "${ENGINE_SRC}" ]; then
  ENGINE_VER="$(find "${ENGINE_SRC}" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -V | tail -n1)"
  if [ -n "${ENGINE_VER}" ] && [ -f "${ENGINE_SRC}/${ENGINE_VER}/index.json" ]; then
    ENGINE_DST="${TARGET}/App/Resources/Engine"
    if [ ! -f "${ENGINE_DST}/index.json" ]; then
      echo "==> Sembrando motor nativo ${ENGINE_VER} en App/Resources/Engine/"
      mkdir -p "${ENGINE_DST}"
      cp -a "${ENGINE_SRC}/${ENGINE_VER}/." "${ENGINE_DST}/"
    else
      echo "==> Motor nativo ya presente; no se sobrescribe."
    fi
  fi
fi

# Bandera de aislamiento (el lanzador tambien la crea, pero la dejamos lista).
mkdir -p "${TARGET}/Data"
touch "${TARGET}/Data/disable_update_checks.flag"

# Registro de las acciones en la lista de REAPER via Scripts/__startup.lua.
# Se anade un bloque marcado e idempotente; no se toca el contenido existente.
STARTUP="${REAPER_RESOURCE}/Scripts/__startup.lua"
MARK="-- >>> ReaAssistant Pro"
if ! grep -qF "${MARK}" "${STARTUP}" 2>/dev/null; then
  if [ -f "${STARTUP}" ]; then
    cp -a "${STARTUP}" "${STARTUP}.bak-reaassistant-$(date +%s)"
  fi
  cat >> "${STARTUP}" <<'LUA'

-- >>> ReaAssistant Pro (registro de acciones del fork) >>>
do
  local base = reaper.GetResourcePath() .. "/Scripts/ReaAssistant_Pro/"
  for _, name in ipairs({ "ReaAssistant_Pro.lua", "Migrate_From_Upstream.lua" }) do
    local path = base .. name
    local f = io.open(path, "r")
    if f then
      f:close()
      reaper.AddRemoveReaScript(true, 0, path, true)
    end
  end
end
-- <<< ReaAssistant Pro <<<
LUA
  echo "==> Registro de acciones anadido a Scripts/__startup.lua (se aplica al reiniciar REAPER)."
fi

if [ "${WITH_VENV}" -eq 1 ]; then
  echo "==> Instalando entorno Python (.venv) y ejecutando autoprueba..."
  ( cd "${TARGET}" && ./setup.sh )
else
  echo "==> Omitiendo entorno Python (--no-venv). Recuerda ejecutar ./setup.sh."
fi

cat <<EOF

==> Instalacion completada.

    Paquete : ${TARGET}
    Accion  : Script: ReaAssistant_Pro.lua
    Visor   : npm start  (desde el repo, http://127.0.0.1:3000)

    En REAPER: Actions > Show action list > New action > Load ReaScript...
    y selecciona:
      ${TARGET}/ReaAssistant_Pro.lua

EOF
