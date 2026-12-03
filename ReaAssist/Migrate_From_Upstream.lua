-- =============================================================================
-- Migrate_From_Upstream.lua
-- Copia claves de API y ajustes desde el namespace de ReaAssist (`reaassist`)
-- al namespace aislado de ReaAssistant Pro (`reaassistant_pro`).
--
-- Uso: cargar este script en REAPER y ejecutarlo UNA vez, antes de abrir
--      ReaAssistant_Pro.lua. No borra nada del namespace original.
-- =============================================================================

local SRC = "reaassist"
local DST = "reaassistant_pro"

local res = reaper.GetResourcePath and reaper.GetResourcePath() or ""
local ini = res .. "/reaper-extstate.ini"

local f = io.open(ini, "r")
if not f then
  reaper.ShowMessageBox("No encuentro el archivo:\n" .. ini, "ReaAssistant Pro", 0)
  return
end

-- Ajustes seguros de copiar. Las claves api_key_* ya van codificadas y el
-- encoding es independiente del namespace, asi que se copian tal cual.
local allowed = {
  ["tos_accepted_version"] = true,
  ["first_launch_complete"] = true,
  ["auto_run"] = true,
  ["stream_responses"] = true,
  ["theme"] = true,
  ["language_code"] = true,
  ["show_details"] = true,
  ["show_reasoning_summaries"] = true,
  ["turn_cost_limit_usd"] = true,
  ["turn_token_limit"] = true,
}

local section = nil
local copied = {}

for line in f:lines() do
  local sec = line:match("^%[([^%]]+)%]$")
  if sec then
    section = sec
  elseif section == SRC then
    local key, value = line:match("^([^=]+)=(.*)$")
    if key then
      value = value:gsub("\r$", "")
      local wanted = key:match("^api_key_")
        or key:match("^model_idx_")
        or key:match("^thinking_idx_")
        or allowed[key]
      if wanted and value ~= "" and reaper.GetExtState(DST, key) == "" then
        reaper.SetExtState(DST, key, value, true)
        copied[#copied + 1] = key
      end
    end
  end
end
f:close()

if #copied > 0 then
  reaper.ShowMessageBox(
    "Se migraron " .. #copied .. " ajustes al namespace de ReaAssistant Pro:\n\n"
      .. table.concat(copied, "\n")
      .. "\n\nAhora abre ReaAssistant_Pro.lua.",
    "ReaAssistant Pro", 0)
else
  reaper.ShowMessageBox(
    "No habia ajustes nuevos que migrar (puede que ya estuvieran copiados).",
    "ReaAssistant Pro", 0)
end
