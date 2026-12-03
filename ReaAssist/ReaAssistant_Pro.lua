-- =============================================================================
-- ReaAssistant_Pro.lua — Punto de entrada 100% aislado para REAPER (Linux)
-- =============================================================================
-- Usa exclusivamente rutas relativas mediante debug.getinfo(1, "S") para
-- convivir sin colisiones con cualquier instalacion original de ReaAssist.
-- Desactiva automaticamente las actualizaciones remotas del fork original y
-- activa el espacio de configuracion aislado `reaassistant_pro`.
-- =============================================================================

local SCRIPT_DIR = debug.getinfo(1, "S").source:match("@?(.*[\\/])")
if not SCRIPT_DIR or SCRIPT_DIR == "" then
  local _, action_path = reaper.get_action_context()
  SCRIPT_DIR = tostring(action_path or ""):match("^(.*[\\/])") or ""
end

local SEP = package.config:sub(1, 1)
if SCRIPT_DIR ~= "" and SCRIPT_DIR:sub(-1) ~= "/" and SCRIPT_DIR:sub(-1) ~= "\\" then
  SCRIPT_DIR = SCRIPT_DIR .. SEP
end

local APP_DIR  = SCRIPT_DIR .. "App" .. SEP
local DATA_DIR = SCRIPT_DIR .. "Data" .. SEP
local BODY     = APP_DIR .. "ReaAssist.lua"

-- Garantizar aislamiento de actualizaciones remotas del upstream original
if reaper.RecursiveCreateDirectory then
  reaper.RecursiveCreateDirectory(DATA_DIR, 0)
end
local flag_path = DATA_DIR .. "disable_update_checks.flag"
local flag_f = io.open(flag_path, "r")
if flag_f then
  flag_f:close()
else
  local wf = io.open(flag_path, "w")
  if wf then
    wf:write("ReaAssistant Pro isolated fork — upstream auto-updates disabled.\n")
    wf:close()
  end
end

-- Verificar que el cuerpo de la aplicacion existe en esta misma carpeta
local check_f = io.open(BODY, "r")
if not check_f then
  reaper.ShowMessageBox(
    "ReaAssistant Pro no encontro App/ReaAssist.lua en:\n" .. BODY
      .. "\n\nAsegurate de mantener la carpeta App/ junto a ReaAssistant_Pro.lua.",
    "ReaAssistant Pro", 0)
  return
end
check_f:close()

-- Sembrar variables globales de aislamiento antes de cargar App/ReaAssist.lua
rawset(_G, "REAASSISTANT_PRO_MODE", true)
rawset(_G, "REAASSISTANT_PRO_ROOT", SCRIPT_DIR)
rawset(_G, "REAASSISTANT_PRO_APP_DIR", APP_DIR)
rawset(_G, "REAASSISTANT_PRO_DATA_DIR", DATA_DIR)

-- Capturar marca inicial de arranque para diagnostico interno
local t0 = reaper.time_precise and reaper.time_precise() or os.clock()
rawset(_G, "ReaAssist_STARTUP_TIMING", {
  started_at = t0,
  last_at = t0,
  marks = { { label = "pro_launcher_start", delta_ms = 0, elapsed_ms = 0 } },
})

dofile(BODY)
