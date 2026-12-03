#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# setup.sh — Instalador del entorno virtual Python (.venv) para ReaAssistant Pro
# Compatible con Linux (REAPER x86_64 / arm64)
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENV_DIR="${SCRIPT_DIR}/.venv"
REQ_FILE="${SCRIPT_DIR}/requirements.txt"
EARS_SCRIPT="${SCRIPT_DIR}/audio_ears.py"
TEST_WAV="/dev/shm/reaper_analysis_selftest.wav"

echo "==> [ReaAssistant Pro] Configurando modulo de oidos en: ${SCRIPT_DIR}"

if ! command -v python3 >/dev/null 2>&1; then
  echo "ERROR: No se encontro python3 en el sistema. Instalalo con tu gestor de paquetes." >&2
  exit 1
fi

PY_VER="$(python3 -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')"
echo "==> Python detectado: ${PY_VER}"

if [ ! -d "${VENV_DIR}" ]; then
  echo "==> Creando entorno virtual en ${VENV_DIR}..."
  if ! python3 -m venv "${VENV_DIR}"; then
    echo "ERROR: No se pudo crear .venv. En Debian/Ubuntu instala: sudo apt install python3-venv libsndfile1" >&2
    exit 1
  fi
else
  echo "==> Entorno virtual existente encontrado en ${VENV_DIR}"
fi

echo "==> Actualizando pip e instalando dependencias DSP (${REQ_FILE})..."
"${VENV_DIR}/bin/python" -m pip install --upgrade pip >/dev/null
"${VENV_DIR}/bin/pip" install -r "${REQ_FILE}"

chmod +x "${EARS_SCRIPT}"

# Asegurar bandera de aislamiento para desactivar auto-actualizaciones del ReaAssist original
mkdir -p "${SCRIPT_DIR}/Data"
touch "${SCRIPT_DIR}/Data/disable_update_checks.flag"

echo "==> Ejecutando autoprueba en /dev/shm (WAV estereo 5 s @ 48 kHz)..."
"${VENV_DIR}/bin/python" - <<PY
import numpy as np
import soundfile as sf

sr = 48000
t = np.linspace(0.0, 5.0, sr * 5, endpoint=False, dtype=np.float32)
sig_l = 0.25 * np.sin(2 * np.pi * 55.0 * t) + 0.15 * np.sin(2 * np.pi * 1000.0 * t) + 0.04 * np.sin(2 * np.pi * 7500.0 * t)
sig_r = 0.25 * np.sin(2 * np.pi * 55.0 * t) + 0.14 * np.sin(2 * np.pi * 1000.0 * t) + 0.05 * np.sin(2 * np.pi * 7500.0 * t)
stereo = np.column_stack([sig_l, sig_r])
sf.write("${TEST_WAV}", stereo, sr, subtype="PCM_24")
PY

T0_MS="$(date +%s%3N)"
OUT="$("${VENV_DIR}/bin/python" "${EARS_SCRIPT}" "${TEST_WAV}")"
T1_MS="$(date +%s%3N)"
ELAPSED_MS="$((T1_MS - T0_MS))"
rm -f "${TEST_WAV}"

echo "==> Respuesta JSON de autoprueba (${ELAPSED_MS} ms):"
echo "${OUT}"

echo ""
echo "==> Instalacion completada con exito."
echo "    Python venv: ${VENV_DIR}/bin/python"
echo "    Tiempo de analisis: ${ELAPSED_MS} ms"
echo "    Lanzador REAPER: ${SCRIPT_DIR}/ReaAssistant_Pro.lua"
