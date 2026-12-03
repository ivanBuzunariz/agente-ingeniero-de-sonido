#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# uninstall.sh — Desinstala ReaAssistant Pro de la carpeta de scripts de REAPER
#
# Uso:
#   ./uninstall.sh          # pide confirmacion
#   ./uninstall.sh --yes    # sin confirmacion
# ==============================================================================

REAPER_RESOURCE="${REAPER_RESOURCE:-${HOME}/.config/REAPER}"
TARGET="${REAPER_RESOURCE}/Scripts/ReaAssistant_Pro"
CONFIRM=1

for arg in "$@"; do
  case "${arg}" in
    --yes|-y) CONFIRM=0 ;;
    -h|--help)
      sed -n '2,10p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Opcion desconocida: ${arg}" >&2
      exit 2
      ;;
  esac
done

if [ ! -d "${TARGET}" ]; then
  echo "==> No hay nada que desinstalar en: ${TARGET}"
  exit 0
fi

if [ "${CONFIRM}" -eq 1 ]; then
  echo "Se eliminara por completo:"
  echo "  ${TARGET}"
  echo "Incluye .venv/, Data/ y Recovery/."
  read -r -p "¿Continuar? [s/N] " answer
  case "${answer}" in
    s|S|si|Si|SI|y|Y|yes|YES) ;;
    *) echo "Cancelado."; exit 1 ;;
  esac
fi

rm -rf -- "${TARGET}"
echo "==> ReaAssistant Pro desinstalado de ${TARGET}"
echo "    (La accion cargada en REAPER puede seguir apareciendo hasta reiniciar REAPER.)"
