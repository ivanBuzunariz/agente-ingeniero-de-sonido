-- =============================================================================
-- Resources/ProEars.lua
-- Puente de Renderizado Silencioso a /dev/shm + Modulo de "Oidos" (audio_ears.py)
-- + Controlador del Bucle de Verificacion Espectral Acotado (max. 3 ciclos)
-- =============================================================================

ProEars = ProEars or {}

local SEP = package.config:sub(1, 1)

ProEars.WAV_DIR     = "/dev/shm"
ProEars.WAV_PATTERN = "reaper_analysis"
ProEars.WAV_PATH    = "/dev/shm/reaper_analysis.wav"
ProEars.MAX_CYCLES  = 1

-- Base64 de REAPER para WAV 24-bit PCM ("evaw" + 0x18 + 0x00)
local REAPER_WAV24_FORMAT = "ZXZhdxgA"

ProEars.state = ProEars.state or {
  scope               = "master", -- "master" (Mix/Master) | "track" (Pista seleccionada)
  manual_pending      = false,    -- true cuando el usuario pulso "Analizar Audio"
  last_result         = nil,      -- tabla Lua parseada del ultimo analisis
  prev_result         = nil,      -- medicion anterior para calcular deltas Antes vs Despues
  last_raw_json       = nil,      -- JSON crudo devuelto por audio_ears.py
  last_error          = nil,
  status_text         = "Listo",
  last_delta_text     = nil,
  -- Estado del bucle autonomo de verificacion (max 3 ciclos)
  loop_active         = false,
  loop_cycle          = 0,
  loop_max_cycles     = 3,
  loop_stop_requested = false,
  loop_origin_prompt  = nil,
  loop_armed_by_tool  = false,
  last_turn_was_mix   = false,
}

-- -----------------------------------------------------------------------------
-- Resolucion relativa de rutas (.venv/bin/python y audio_ears.py)
-- -----------------------------------------------------------------------------
function ProEars.package_root()
  local root = rawget(_G, "REAASSISTANT_PRO_ROOT")
    or (RA and RA.PACKAGE_DIR)
    or (RA and RA.APP_DIR)
    or ""
  if root ~= "" and root:sub(-1) ~= "/" and root:sub(-1) ~= "\\" then
    root = root .. SEP
  end
  return root
end

local function file_exists(path)
  local f = io.open(path, "rb")
  if f then f:close(); return true end
  return false
end

local function sh_quote(s)
  return "'" .. tostring(s or ""):gsub("'", "'\\''") .. "'"
end

function ProEars.resolve_python_and_script()
  local root = ProEars.package_root()
  local script_path = root .. "audio_ears.py"
  if not file_exists(script_path) and RA and RA.APP_DIR then
    local alt = RA.APP_DIR .. "audio_ears.py"
    if file_exists(alt) then script_path = alt end
  end

  local venv_py = root .. ".venv" .. SEP .. "bin" .. SEP .. "python"
  local python_bin = file_exists(venv_py) and venv_py or "python3"
  return python_bin, script_path, file_exists(venv_py)
end

-- -----------------------------------------------------------------------------
-- Decodificador JSON ligero de respaldo (usa JSON.decode si existe)
-- -----------------------------------------------------------------------------
local function decode_json(text)
  if type(JSON) == "table" and type(JSON.decode) == "function" then
    local ok, val = pcall(JSON.decode, text)
    if ok and type(val) == "table" then return val end
  end
  local pos = 1
  local function skip()
    while true do
      local c = text:sub(pos, pos)
      if c == " " or c == "\t" or c == "\r" or c == "\n" then
        pos = pos + 1
      else return end
    end
  end
  local parse_val
  local function parse_str()
    pos = pos + 1
    local out = {}
    while pos <= #text do
      local c = text:sub(pos, pos)
      if c == '"' then pos = pos + 1; return table.concat(out) end
      if c == "\\" then
        local e = text:sub(pos + 1, pos + 1)
        pos = pos + 2
        if e == "n" then out[#out + 1] = "\n"
        elseif e == "t" then out[#out + 1] = "\t"
        elseif e == "r" then out[#out + 1] = "\r"
        elseif e == "u" then
          local cp = tonumber(text:sub(pos, pos + 3), 16) or 63
          pos = pos + 4
          out[#out + 1] = cp < 128 and string.char(cp) or "?"
        else out[#out + 1] = e end
      else
        out[#out + 1] = c
        pos = pos + 1
      end
    end
    error("unterminated string")
  end
  parse_val = function()
    skip()
    local c = text:sub(pos, pos)
    if c == '"' then return parse_str() end
    if c == "{" then
      pos = pos + 1
      local obj = {}
      skip()
      if text:sub(pos, pos) == "}" then pos = pos + 1; return obj end
      while true do
        skip()
        local k = parse_str()
        skip()
        if text:sub(pos, pos) ~= ":" then error("expected :") end
        pos = pos + 1
        obj[k] = parse_val()
        skip()
        local d = text:sub(pos, pos)
        pos = pos + 1
        if d == "}" then return obj end
        if d ~= "," then error("expected ,") end
      end
    end
    if c == "[" then
      pos = pos + 1
      local arr = {}
      skip()
      if text:sub(pos, pos) == "]" then pos = pos + 1; return arr end
      while true do
        arr[#arr + 1] = parse_val()
        skip()
        local d = text:sub(pos, pos)
        pos = pos + 1
        if d == "]" then return arr end
        if d ~= "," then error("expected ,") end
      end
    end
    if text:sub(pos, pos + 3) == "true"  then pos = pos + 4; return true end
    if text:sub(pos, pos + 4) == "false" then pos = pos + 5; return false end
    if text:sub(pos, pos + 3) == "null"  then pos = pos + 4; return nil end
    local num = text:match("^%-?%d+%.?%d*[eE]?[%+%-]?%d*", pos)
    if num and #num > 0 then pos = pos + #num; return tonumber(num) end
    error("unexpected token at " .. pos)
  end
  local ok, res = pcall(parse_val)
  if ok then return res end
  return nil, tostring(res)
end

-- -----------------------------------------------------------------------------
-- Detector de intencion de analisis / mezcla / mastering (ES + EN)
-- -----------------------------------------------------------------------------
function ProEars.prompt_needs_audio_analysis(user_text)
  local lt = tostring(user_text or ""):lower()
  if lt == "" then return false end
  -- Normalizar tildes comunes para patrones Lua
  lt = lt:gsub("á", "a"):gsub("é", "e"):gsub("í", "i"):gsub("ó", "o"):gsub("ú", "u")
  local keywords = {
    "analiz", "espectr", "lufs", "true peak", "mezcl", "master",
    "equilibri", "frecuenc", "taponador", "sibilan", "de%-ess", "deess",
    "mix bus", "mixbus", "limitador", "limiter", "clipper", "compres",
    "ecualiz", "%f[%w]eq%f[%W]", "cadena vocal", "vocal chain", "voz",
    "subgrave", "sub bass", "subbass", "fase", "phase", "mono",
    "volumen comercial", "top%-down", "top down", "verifica", "audita",
    "nivelar", "clip gain", "respiracion", "calibr",
    "mix ", "mixing", "mastering", "spectrum", "loudness", "balance",
    "mud", "boxiness", "harsh", "sibilance",
  }
  for _, pat in ipairs(keywords) do
    if lt:find(pat) then return true end
  end
  return false
end

-- -----------------------------------------------------------------------------
-- Render Silencioso a /dev/shm/reaper_analysis.wav (guardando y restaurando
-- integramente los ajustes de render del proyecto)
-- -----------------------------------------------------------------------------
function ProEars.render_to_shm(proj, scope)
  proj = proj or 0
  scope = scope or ProEars.state.scope or "master"

  local track_count = reaper.CountTracks(proj) or 0
  if track_count == 0 then
    return false, "El proyecto no tiene pistas para renderizar."
  end

  local ts_start, ts_end = reaper.GetSet_LoopTimeRange2(proj, false, false, 0, 0, false)
  local has_time_sel = (ts_end or 0) > (ts_start or 0) + 0.05

  -- Guardar configuracion actual de render del proyecto
  local _, orig_file     = reaper.GetSetProjectInfo_String(proj, "RENDER_FILE", "", false)
  local _, orig_pattern  = reaper.GetSetProjectInfo_String(proj, "RENDER_PATTERN", "", false)
  local _, orig_format   = reaper.GetSetProjectInfo_String(proj, "RENDER_FORMAT", "", false)
  local orig_bounds      = reaper.GetSetProjectInfo(proj, "RENDER_BOUNDSFLAG", 0, false)
  local orig_settings    = reaper.GetSetProjectInfo(proj, "RENDER_SETTINGS", 0, false)
  local orig_addtoproj   = reaper.GetSetProjectInfo(proj, "RENDER_ADDTOPROJ", 0, false)
  local orig_tailflag    = reaper.GetSetProjectInfo(proj, "RENDER_TAILFLAG", 0, false)
  local orig_dither      = reaper.GetSetProjectInfo(proj, "RENDER_DITHER", 0, false)

  -- Si scope == "track", comprobar si hay pista seleccionada; aislarla temporalmente
  -- mediante solo/stem para garantizar un unico archivo /dev/shm/reaper_analysis.wav
  local saved_solos = nil
  local target_track_label = "Mix/Master"
  if scope == "track" then
    local sel_tr = reaper.GetSelectedTrack(proj, 0)
    if sel_tr then
      local _, tn = reaper.GetTrackName(sel_tr)
      target_track_label = "Pista: " .. (tn ~= "" and tn or "(sin nombre)")
      saved_solos = {}
      for i = 0, track_count - 1 do
        local tr = reaper.GetTrack(proj, i)
        if tr then
          saved_solos[tr] = reaper.GetMediaTrackInfo_Value(tr, "I_SOLO")
          reaper.SetMediaTrackInfo_Value(tr, "I_SOLO", (tr == sel_tr) and 2 or 0)
        end
      end
    end
  end

  -- Eliminar archivo previo en RAM
  os.remove(ProEars.WAV_PATH)

  local render_ok, render_err = pcall(function()
    reaper.GetSetProjectInfo_String(proj, "RENDER_FILE", ProEars.WAV_DIR, true)
    reaper.GetSetProjectInfo_String(proj, "RENDER_PATTERN", ProEars.WAV_PATTERN, true)
    reaper.GetSetProjectInfo_String(proj, "RENDER_FORMAT", REAPER_WAV24_FORMAT, true)
    -- 2 = Time selection, 1 = Entire project
    reaper.GetSetProjectInfo(proj, "RENDER_BOUNDSFLAG", has_time_sel and 2 or 1, true)
    -- 0 = Master mix (post-Mix Bus; en scope="track" la pista esta en solo)
    reaper.GetSetProjectInfo(proj, "RENDER_SETTINGS", 0, true)
    reaper.GetSetProjectInfo(proj, "RENDER_ADDTOPROJ", 0, true)
    reaper.GetSetProjectInfo(proj, "RENDER_TAILFLAG", 0, true)
    reaper.GetSetProjectInfo(proj, "RENDER_DITHER", 0, true)

    -- Accion 42230: Render project, using the most recent render settings, auto-close render dialog
    reaper.Main_OnCommand(42230, 0)
  end)

  -- Restaurar SIEMPRE los ajustes originales de render y estados de solo
  pcall(function()
    reaper.GetSetProjectInfo_String(proj, "RENDER_FILE", orig_file or "", true)
    reaper.GetSetProjectInfo_String(proj, "RENDER_PATTERN", orig_pattern or "", true)
    reaper.GetSetProjectInfo_String(proj, "RENDER_FORMAT", orig_format or "", true)
    reaper.GetSetProjectInfo(proj, "RENDER_BOUNDSFLAG", orig_bounds or 0, true)
    reaper.GetSetProjectInfo(proj, "RENDER_SETTINGS", orig_settings or 0, true)
    reaper.GetSetProjectInfo(proj, "RENDER_ADDTOPROJ", orig_addtoproj or 0, true)
    reaper.GetSetProjectInfo(proj, "RENDER_TAILFLAG", orig_tailflag or 0, true)
    reaper.GetSetProjectInfo(proj, "RENDER_DITHER", orig_dither or 0, true)
    if saved_solos then
      for tr, s_val in pairs(saved_solos) do
        if reaper.ValidatePtr2(proj, tr, "MediaTrack*") then
          reaper.SetMediaTrackInfo_Value(tr, "I_SOLO", s_val)
        end
      end
    end
  end)

  if not render_ok then
    return false, "Error durante el render silencioso: " .. tostring(render_err)
  end

  if not file_exists(ProEars.WAV_PATH) then
    return false, "REAPER no genero " .. ProEars.WAV_PATH
      .. " (verifica que el proyecto tiene audio/items en la seleccion de tiempo)."
  end

  return true, target_track_label
end

-- -----------------------------------------------------------------------------
-- Ejecutar audio_ears.py sobre /dev/shm/reaper_analysis.wav
-- -----------------------------------------------------------------------------
function ProEars.run_python_analysis(wav_path, genre)
  wav_path = wav_path or ProEars.WAV_PATH
  genre = genre or (ProContext and ProContext.active_genre) or "auto"

  local py_bin, script_path, has_venv = ProEars.resolve_python_and_script()
  if not file_exists(script_path) then
    return nil, nil, "No se encontro audio_ears.py en: " .. script_path
  end

  local cmd = sh_quote(py_bin) .. " " .. sh_quote(script_path)
    .. " " .. sh_quote(wav_path)
    .. " --genre " .. sh_quote(genre)

  local raw_out = reaper.ExecProcess(cmd, 30000)
  if not raw_out then
    return nil, nil, "ExecProcess fallo al lanzar audio_ears.py ("
      .. (has_venv and ".venv" or "python3 — ejecuta ./setup.sh") .. ")"
  end

  local exit_code = tonumber(raw_out:match("^(%-?%d+)"))
  local body = raw_out:match("^%-?%d+\r?\n(.*)$") or raw_out
  local json_str = body:match("(%b{})")
  if not json_str then
    return nil, body, "audio_ears.py no devolvio JSON valido (exit "
      .. tostring(exit_code) .. "): " .. body:sub(1, 300)
  end

  local parsed, parse_err = decode_json(json_str)
  if not parsed then
    return nil, json_str, "Error decodificando JSON de audio_ears.py: " .. tostring(parse_err)
  end
  if parsed.ok == false then
    return nil, json_str, tostring(parsed.error or "Error desconocido en audio_ears.py")
  end

  return parsed, json_str, nil
end

-- -----------------------------------------------------------------------------
-- Captura completa (Render + Python) + Formato de Resumen y Deltas
-- -----------------------------------------------------------------------------
function ProEars.analyze_now(proj, opts)
  opts = opts or {}
  proj = proj or 0
  local scope = opts.scope or ProEars.state.scope or "master"
  local genre = opts.genre or (ProContext and ProContext.active_genre) or "auto"

  ProEars.state.status_text = "Renderizando a RAM (/dev/shm)..."
  ProEars.state.last_error = nil

  local ok_r, scope_label = ProEars.render_to_shm(proj, scope)
  if not ok_r then
    ProEars.state.last_error = scope_label
    ProEars.state.status_text = "Error de render"
    return nil, nil, scope_label
  end

  ProEars.state.status_text = "Midiendo 7 bandas, LUFS y fase..."
  local parsed, raw_json, py_err = ProEars.run_python_analysis(ProEars.WAV_PATH, genre)
  if not parsed then
    ProEars.state.last_error = py_err
    ProEars.state.status_text = "Error Python"
    return nil, nil, py_err
  end

  if ProEars.state.last_result then
    ProEars.state.prev_result = ProEars.state.last_result
  end
  parsed._scope_label = scope_label
  parsed._genre = genre
  ProEars.state.last_result = parsed
  ProEars.state.last_raw_json = raw_json
  ProEars.state.last_error = nil
  ProEars.state.status_text = string.format(
    "%.1f LUFS | %.1f dBTP | Fase %.2f",
    tonumber(parsed.integrated_lufs) or -120,
    tonumber(parsed.true_peak_db) or -120,
    tonumber(parsed.stereo and parsed.stereo.phase_correlation) or 1.0
  )

  if opts.arm_for_next_send then
    ProEars.state.manual_pending = true
  end

  return parsed, raw_json, nil
end

local BAND_ORDER = {
  "sub_bass", "bass_punch", "mud_boxiness",
  "vocal_presence", "clarity_bite", "sibilance", "air",
}

function ProEars.format_delta_summary(before, after)
  if type(before) ~= "table" or type(after) ~= "table" then return nil end
  local function d(a, b)
    a = tonumber(a) or -120
    b = tonumber(b) or -120
    local diff = b - a
    return string.format("%+.2f", diff)
  end
  local lines = {
    string.format(
      "LUFS: %.2f -> %.2f (%s dB) | True Peak: %.2f -> %.2f dBTP | Fase: %.2f -> %.2f (Sub <130Hz: %.2f)",
      tonumber(before.integrated_lufs) or -120,
      tonumber(after.integrated_lufs) or -120,
      d(before.integrated_lufs, after.integrated_lufs),
      tonumber(before.true_peak_db) or -120,
      tonumber(after.true_peak_db) or -120,
      tonumber(before.stereo and before.stereo.phase_correlation) or 1,
      tonumber(after.stereo and after.stereo.phase_correlation) or 1,
      tonumber(after.stereo and after.stereo.low_end_phase_correlation) or 1
    ),
  }
  local b_before = before.bands or {}
  local b_after  = after.bands or {}
  for _, key in ipairs(BAND_ORDER) do
    local bb = b_before[key]
    local ba = b_after[key]
    if bb and ba then
      lines[#lines + 1] = string.format(
        "  %-15s RMS: %6.2f -> %6.2f (%s dB) | Peak: %6.2f -> %6.2f",
        key,
        tonumber(bb.rms_db) or -120,
        tonumber(ba.rms_db) or -120,
        d(bb.rms_db, ba.rms_db),
        tonumber(bb.peak_db) or -120,
        tonumber(ba.peak_db) or -120
      )
    end
  end
  return table.concat(lines, "\n")
end

-- -----------------------------------------------------------------------------
-- Hook Pre-Send: inyecta AUDIO_EARS_JSON en el mensaje si corresponde
-- -----------------------------------------------------------------------------
function ProEars.prepare_for_send(proj, user_text, is_verification_turn)
  local st = ProEars.state
  local auto_trigger = ProEars.prompt_needs_audio_analysis(user_text)
  local manual = st.manual_pending == true

  if not is_verification_turn then
    st.last_turn_was_mix = auto_trigger or manual
    st.loop_armed_by_tool = false
    if not st.loop_active then
      st.loop_cycle = 0
      st.loop_stop_requested = false
      st.loop_origin_prompt = user_text
    end
  end

  -- Si es un turno de verificacion ya medido, reutilizar el JSON recien medido
  if is_verification_turn and st.last_raw_json then
    return "\n\n=== AUDIO_EARS_JSON (MEDICION DE VERIFICACION CICLO "
      .. tostring(st.loop_cycle) .. "/" .. tostring(st.loop_max_cycles) .. ") ===\n"
      .. st.last_raw_json
      .. "\n=== END AUDIO_EARS_JSON ==="
  end

  if manual and st.last_raw_json then
    st.manual_pending = false
    return "\n\n=== AUDIO_EARS_JSON (ANALISIS MANUAL — "
      .. tostring(st.last_result and st.last_result._scope_label or "Mix/Master")
      .. ") ===\n"
      .. st.last_raw_json
      .. "\n=== END AUDIO_EARS_JSON ==="
  end

  if auto_trigger then
    local parsed, raw_json, err = ProEars.analyze_now(proj, { scope = st.scope })
    if parsed and raw_json then
      return "\n\n=== AUDIO_EARS_JSON (ANALISIS AUTOMATICO — "
        .. tostring(parsed._scope_label or "Mix/Master")
        .. ") ===\n"
        .. raw_json
        .. "\n=== END AUDIO_EARS_JSON ==="
    else
      return "\n\n=== AUDIO_EARS_ERROR ===\n"
        .. tostring(err or "No se pudo medir el audio.")
        .. "\n=== END AUDIO_EARS_ERROR ==="
    end
  end

  return ""
end

function ProEars.inject_context_into_snapshot(proj, user_text, snapshot, unmeasured_audio_analysis)
  local pro_extra = {}
  if type(ProContext) == "table" and type(ProContext.build_context_block) == "function" then
    local ok_pc, pc_blk = pcall(ProContext.build_context_block, proj)
    if ok_pc and type(pc_blk) == "string" and pc_blk ~= "" then
      pro_extra[#pro_extra + 1] = pc_blk
    end
  end
  local is_verify = ProEars.state and ProEars.state._next_send_is_verification == true
  if ProEars.state then ProEars.state._next_send_is_verification = false end
  local ok_pe, pe_blk = pcall(ProEars.prepare_for_send, proj, user_text, is_verify)
  if ok_pe and type(pe_blk) == "string" and pe_blk ~= "" then
    pro_extra[#pro_extra + 1] = pe_blk
    if pe_blk:find("AUDIO_EARS_JSON", 1, true) then
      unmeasured_audio_analysis = false
    end
  end
  if #pro_extra > 0 then
    snapshot = (snapshot or "") .. table.concat(pro_extra, "")
  end
  return snapshot, unmeasured_audio_analysis
end

-- -----------------------------------------------------------------------------
-- Bucle de Verificacion Espectral Acotado (max. 3 ciclos automaticos)
-- -----------------------------------------------------------------------------
function ProEars.arm_verification(opts)
  opts = opts or {}
  local st = ProEars.state
  st.loop_armed_by_tool = true
  if opts.scope then st.scope = opts.scope end
  if opts.genre and ProContext and ProContext.GENRE_PROFILES[opts.genre] then
    ProContext.active_genre = opts.genre
  end
  if tonumber(opts.max_cycles) then
    st.loop_max_cycles = math.max(1, math.min(3, math.floor(tonumber(opts.max_cycles))))
  end
end

function ProEars.stop_verification_loop()
  local st = ProEars.state
  st.loop_active = false
  st.loop_stop_requested = true
  st.loop_armed_by_tool = false
  st.status_text = "Bucle detenido por usuario"
end

function ProEars.on_turn_complete(dmsg, assistant_text, ran_ok)
  local st = ProEars.state
  local text = tostring(assistant_text or "")

  -- Si Gemini declaro explicitamente que los objetivos fueron alcanzados, cerrar bucle
  if text:find("%[VERIFICATION_COMPLETE%]") then
    st.loop_active = false
    st.loop_armed_by_tool = false
    st.status_text = "Objetivos espectrales verificados"
    return
  end

  if st.loop_stop_requested then
    st.loop_active = false
    st.loop_armed_by_tool = false
    return
  end

  local should_verify = ran_ok == true
    and (st.loop_armed_by_tool or st.last_turn_was_mix or st.loop_active)

  if not should_verify then
    st.loop_active = false
    return
  end

  if st.loop_cycle >= (st.loop_max_cycles or ProEars.MAX_CYCLES) then
    st.loop_active = false
    st.loop_armed_by_tool = false
    st.status_text = string.format("Verificacion completada (%d/%d ciclos)",
      st.loop_cycle, st.loop_max_cycles or ProEars.MAX_CYCLES)
    return
  end

  st.loop_active = true
  st.loop_armed_by_tool = false
  st.loop_cycle = st.loop_cycle + 1
  local cycle_now = st.loop_cycle
  local max_cycles = st.loop_max_cycles or ProEars.MAX_CYCLES

  -- Esperar varios ticks de REAPER (~0.4 s) para que todos los VST3 recien insertados
  -- inicialicen sus buffers antes del render offline (evita cierres/crashes en Linux)
  local ticks_left = 12
  local function deferred_verify()
    if ProEars.state.loop_stop_requested then
      ProEars.state.loop_active = false
      return
    end
    if ticks_left > 0 then
      ticks_left = ticks_left - 1
      reaper.defer(deferred_verify)
      return
    end
    local ok_step, step_err = pcall(function()
      if S and S.status ~= "idle" then
        ProEars.state.loop_active = false
        return
      end

      local before = ProEars.state.last_result
      local after, raw_json, err = ProEars.analyze_now(0, { scope = ProEars.state.scope })
      if not after or not raw_json then
        ProEars.state.loop_active = false
        if S and S.display_messages then
          S.display_messages[#S.display_messages + 1] = {
            role = "assistant",
            content = "[ReaAssistant Pro — Verificacion Ciclo " .. cycle_now .. "/" .. max_cycles
              .. "] No se pudo re-medir el espectro: " .. tostring(err),
          }
        end
        return
      end

      local delta_txt = ProEars.format_delta_summary(before, after)
      ProEars.state.last_delta_text = delta_txt

      -- Publicar comparativa Antes vs Despues en el chat
      if S and S.display_messages then
        S.display_messages[#S.display_messages + 1] = {
          role = "assistant",
          content = string.format(
            "[ReaAssistant Pro — Auditoria Espectral Ciclo %d/%d]\n%s",
            cycle_now, max_cycles, delta_txt or ProEars.state.status_text
          ),
        }
        S.scroll_to_bottom = true
      end

      -- Reenviar automaticamente a Gemini (protegido con pcall para no cerrar el script)
      if type(Net) == "table" and type(Net.send_to_api) == "function" then
        local verify_prompt = string.format(
          "[AUDITORIA ESPECTRAL AUTOMATICA — CICLO %d/%d]\n"
            .. "Se ejecutaron tus cambios anteriores y se volvio a medir /dev/shm/reaper_analysis.wav.\n"
            .. "Comparativa Antes vs Despues:\n%s\n\n"
            .. "Evalua el nuevo AUDIO_EARS_JSON frente a los objetivos del genero y el Manual Integral "
            .. "(LUFS, True Peak <= -0.3 dBTP, correlacion de fase y subgraves <130 Hz >= 0.85, y las 7 bandas).\n"
            .. "- Si ya se alcanzaron los objetivos con margen saludable, responde un resumen breve y termina con la etiqueta exacta [VERIFICATION_COMPLETE] sin generar mas codigo Lua.\n"
            .. "- Si aun hay desviaciones claras (p. ej. mud_boxiness, sibilance > -14 dB, LUFS lejos del objetivo o subgraves fuera de fase), aplica un ajuste fino en un unico bloque ```lua y cierra con [VERIFICATION_COMPLETE].",
          cycle_now, max_cycles, delta_txt or "(primera medicion)"
        )
        ProEars.state._next_send_is_verification = true
        local send_ok, send_err = pcall(Net.send_to_api, verify_prompt, {
          attachments = {},
          force_provider = true,
        })
        if not send_ok then
          ProEars.state.loop_active = false
          ProEars.state.last_error = tostring(send_err)
        end
      else
        ProEars.state.loop_active = false
      end
    end)
    if not ok_step then
      ProEars.state.loop_active = false
      ProEars.state.last_error = tostring(step_err)
    end
  end
  reaper.defer(deferred_verify)
end

return ProEars
