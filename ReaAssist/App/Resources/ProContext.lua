-- =============================================================================
-- Resources/ProContext.lua
-- Puente de Contexto Real en JSON + Escaner Cacheado de Plugins Linux
-- =============================================================================
-- Recopila antes de cada envio a Gemini:
--   1. Estado real del proyecto en JSON: BPM, compas, seleccion de tiempo,
--      Master FX + parametros, y todas las pistas (indice 1-based, nombre,
--      volumen en dB, paneo, mute/solo, envios y lista de FX + parametros).
--   2. Catalogo cacheado de plugins instalados en Linux leyendo:
--        ~/.config/REAPER/reaper-vstplugins64.ini
--        ~/.config/REAPER/reaper-lv2plugins64.ini
--        ~/.config/REAPER/reaper-clap-linux-x86_64.ini
--      clasificado por las topologias exactas del Manual Integral (FET, Optico,
--      VCA, Vari-Mu, Multibanda, EQ Correctiva, EQ Color, M/S, De-Esser,
--      Saturador, Clipper, Limitador, Reverb, Delay) con respaldo Cockos/ReEQ.
-- =============================================================================

ProContext = ProContext or {}

local SEP = package.config:sub(1, 1)

-- -----------------------------------------------------------------------------
-- JSON Encoder compacto y autocontenido (garantiza JSON puro sin depender de
-- internals de otros chunks)
-- -----------------------------------------------------------------------------
local function json_escape(s)
  s = tostring(s or "")
  s = s:gsub("\\", "\\\\")
       :gsub('"', '\\"')
       :gsub("\b", "\\b")
       :gsub("\f", "\\f")
       :gsub("\n", "\\n")
       :gsub("\r", "\\r")
       :gsub("\t", "\\t")
       :gsub("[%z\1-\31]", function(c)
         return string.format("\\u%04x", string.byte(c))
       end)
  return '"' .. s .. '"'
end

local function is_array(t)
  if type(t) ~= "table" then return false end
  local count = 0
  for k in pairs(t) do
    if type(k) ~= "number" or k < 1 or k ~= math.floor(k) then
      return false
    end
    count = count + 1
  end
  return count == #t
end

function ProContext.json_encode(val)
  local tv = type(val)
  if tv == "nil" then return "null" end
  if tv == "boolean" then return val and "true" or "false" end
  if tv == "number" then
    if val ~= val or val == math.huge or val == -math.huge then
      return "null"
    end
    if val == math.floor(val) and math.abs(val) < 1e15 then
      return string.format("%.0f", val)
    end
    return string.format("%.4g", val):gsub(",", ".")
  end
  if tv == "string" then return json_escape(val) end
  if tv == "table" then
    if is_array(val) then
      local out = {}
      for i = 1, #val do
        out[i] = ProContext.json_encode(val[i])
      end
      return "[" .. table.concat(out, ",") .. "]"
    else
      local keys = {}
      for k in pairs(val) do
        if type(k) == "string" then keys[#keys + 1] = k end
      end
      table.sort(keys)
      local out = {}
      for i = 1, #keys do
        local k = keys[i]
        out[#out + 1] = json_escape(k) .. ":" .. ProContext.json_encode(val[k])
      end
      return "{" .. table.concat(out, ",") .. "}"
    end
  end
  return "null"
end

-- -----------------------------------------------------------------------------
-- Perfiles de Genero del Manual Integral (Objetivos Espectrales de Referencia)
-- -----------------------------------------------------------------------------
ProContext.GENRE_PROFILES = {
  auto = {
    id = "auto",
    label = "Auto",
    lufs_target = "Segun genero detectado (-6 a -11 LUFS)",
    sub_bass_target = "-10 dB (Pop/Urbano) | hasta -5 dB (Trap) | -15 dB (Rock)",
    vocal_target = "-10 dB en medios/presencia",
    highs_target = "Sibilancias -15 dB; aire segun estilo",
  },
  pop = {
    id = "pop",
    label = "Pop Comercial",
    lufs_target = "-8 a -10 LUFS",
    sub_bass_target = "Kick y Bajo equilibrados en -10 dB",
    vocal_target = "Muy presente al frente (-10 dB en medios-altos)",
    highs_target = "Brillo vocal alto en -10 dB; sibilancias controladas en -15 dB",
  },
  reggaeton = {
    id = "reggaeton",
    label = "Reggaeton / Urbano",
    lufs_target = "-6 a -8 LUFS",
    sub_bass_target = "Kick con pegada profunda y subgrave continuo en -10 dB",
    vocal_target = "Calida y frontal en medios (-10 dB), brillo sedoso",
    highs_target = "Brillo de kick y percusion en -10 dB; aire vocal en -15 dB",
  },
  trap = {
    id = "trap",
    label = "Trap / Rap Moderno",
    lufs_target = "-6 a -8 LUFS",
    sub_bass_target = "808 protagonista muy alto (hasta -5 dB en subgraves)",
    vocal_target = "Seca, directa y articulada (-10 dB en 1-4 kHz)",
    highs_target = "Hi-hats y aire de caja nitidos en -10 dB; sibilancias en -15 dB",
  },
  rock = {
    id = "rock",
    label = "Rock / Acustico",
    lufs_target = "-9 a -11 LUFS",
    sub_bass_target = "Subgraves contenidos (-15 dB); mayor peso en 100-250 Hz",
    vocal_target = "Integrada con guitarras y caja contundente (-10 dB)",
    highs_target = "Agudos organicos naturales sin brillo sintetico excesivo (-15 dB)",
  },
}

ProContext.GENRE_ORDER = { "auto", "pop", "reggaeton", "trap", "rock" }
ProContext.active_genre = "auto"

-- -----------------------------------------------------------------------------
-- Escaner Cacheado de Plugins Linux (VST3/VST2, LV2, CLAP + Respaldo Cockos)
-- -----------------------------------------------------------------------------
ProContext._plugin_cache = {
  signature = nil,
  all = {},
  by_format = { vst3 = {}, vst = {}, lv2 = {}, clap = {} },
  by_topology = {},
  scanned_at = 0,
}

-- Reglas de clasificacion por topologia exacta del Manual Integral.
-- El orden de patrones define la prioridad (plugins citados en el manual y
-- nativos Linux de alta calidad primero).
local TOPOLOGY_RULES = {
  eq_corrective = {
    patterns = { "pro%-q", "zl equalizer", "tdr nova", "nova", "para.*equalizer.*stereo", "graphic.*equalizer.*stereo", "lsp para", "eq10q", "calf equalizer", "re%?eq", "reaeq" },
    fallback = { "VST: ReaEQ (Cockos)", "JS: ReEQ" },
  },
  eq_color = {
    patterns = { "pultec", "rare", "bax", "slickeq", "tdr slick", "puigtec", "sie%-q", "eqp", "neve", "1073", "brit", "maag", "luftikus", "airwindows", "zl equalizer" },
    fallback = { "JS: ReEQ", "VST: ReaEQ (Cockos)" },
  },
  ms_control = {
    patterns = { "pro%-q", "ozone imager", "imager", "mid/side", "mid%-side", "monomaker", "wider", "a1stereocontrol", "phase detector", "ms%-matrix" },
    fallback = { "JS: Stereo Width", "JS: ReEQ" },
  },
  comp_fet = {
    patterns = { "fetish", "1176", "cla%-76", "xtressor", "distressor", "zamcompx2", "compressor stereo", "khs comp" },
    fallback = { "VST: ReaComp (Cockos)" },
  },
  comp_opto = {
    patterns = { "lala", "la%-2a", "la2a", "opto", "cla%-2a", "optical", "kotelnikov", "molot", "zamcompx2", "compressor stereo" },
    fallback = { "VST: ReaComp (Cockos)" },
  },
  comp_vca = {
    patterns = { "busterse", "ssl", "g%-bus", "api 2500", "2500", "vca", "glue", "bus comp", "compressor stereo", "zamcompx2", "reacomp" },
    fallback = { "VST: ReaComp (Cockos)" },
  },
  comp_varimu = {
    patterns = { "mjuc", "vari%-mu", "varimu", "fairchild", "670", "manley", "tube comp", "fircomp", "zamcompx2", "compressor stereo" },
    fallback = { "VST: ReaComp (Cockos)" },
  },
  comp_multiband = {
    patterns = { "pro%-mb", "multiband compressor stereo", "multiband compressor", "gott compressor", "ott", "c4", "c6", "tdr nova", "reaxcomp" },
    fallback = { "VST: ReaXcomp (Cockos)" },
  },
  deesser = {
    patterns = { "pro%-ds", "deesser stereo", "de%-ess", "deess", "sibilance", "lisp", "tdr nova" },
    fallback = { "JS: De-esser", "VST: ReaComp (Cockos)" },
  },
  saturator = {
    patterns = { "chowtapemodel", "saturn", "black box", "ivgi", "sdrr", "decapitator", "zamautosat", "zamtube", "wolf%-shaper", "airwindows", "tape", "tube", "saturat", "overdrive" },
    fallback = { "JS: Saturation", "JS: Soft Clipper/Limiter" },
  },
  clipper = {
    patterns = { "kclip", "standardclip", "gclip", "freeclip", "flatline", "clipper stereo", "sir.*clip", "clipper" },
    fallback = { "JS: Soft Clipper/Limiter" },
  },
  limiter = {
    patterns = { "pro%-l", "ozone.*maxim", "limited%-z", "limiter stereo", "zamaximx2", "loudmax", "l2", "l1", "barricade", "elephant", "realimit" },
    fallback = { "VST: ReaLimit (Cockos)", "JS: Master Limiter" },
  },
  reverb = {
    patterns = { "valhalla", "vintageverb", "pro%-r", "dragonfly plate", "dragonfly room", "dragonfly hall", "orilriver", "tal%-reverb", "raum", "plate", "room", "hall", "reverb", "reaverbate" },
    fallback = { "VST: ReaVerbate (Cockos)" },
  },
  delay = {
    patterns = { "valhalla.*delay", "timeless", "echoboy", "chowmatrix", "artistic delay stereo", "zamdelay", "h%-delay", "replika", "supermassive", "tal%-dub", "readelay" },
    fallback = { "VST: ReaDelay (Cockos)" },
  },
  drum_instrument = {
    only_instruments = true,
    patterns = { "mt%-power", "powerdrumkit", "sitala", "drumgizmo", "ssd", "addictive drum", "superior drum", "ezdrummer", "reasyndr", "multi%-sampler.*stereo", "reasamplomatic" },
    fallback = { "VSTi: ReaSynDr (Cockos) (4 out)", "VSTi: ReaSamplOmatic5000 (Cockos)" },
  },
  synth_instrument = {
    only_instruments = true,
    patterns = { "odin", "surge", "vital", "ob%-xd", "dexed", "fluidsynth", "decent", "serum", "diva", "helm", "zebralette", "synth1", "sforzando", "sfizz", "reasynth" },
    fallback = { "VSTi: ReaSynth (Cockos)" },
  },
}

local function reaper_config_dir()
  local res = reaper.GetResourcePath and reaper.GetResourcePath() or ""
  if res ~= "" then return res end
  local home = os.getenv("HOME") or ""
  if home ~= "" then return home .. "/.config/REAPER" end
  return "."
end

local function file_signature(path)
  local f = io.open(path, "rb")
  if not f then return "missing" end
  local size = f:seek("end") or 0
  f:close()
  if reaper.ExecProcess then
    local cmd = "stat -c %Y:%s '" .. path:gsub("'", "'\\''") .. "'"
    local out = reaper.ExecProcess(cmd, 2000)
    if out and out:match("^0\n") then
      local sig = out:match("^0\n([^\r\n]+)")
      if sig and sig ~= "" then return sig end
    end
  end
  return tostring(size)
end

local function trim(s)
  return tostring(s or ""):match("^%s*(.-)%s*$") or ""
end

local function add_unique(list, seen, entry)
  local key = (entry.add_name or entry.name or ""):lower()
  if key == "" or seen[key] then return end
  seen[key] = true
  list[#list + 1] = entry
end

-- Parsear reaper-vstplugins64.ini
-- Formato tipico: archivo.vst3=HEX,ID,Nombre del Plugin (Fabricante)!!!VSTi
local function parse_vst_ini(path, out_vst3, out_vst, seen)
  local f = io.open(path, "r")
  if not f then return end
  for line in f:lines() do
    local lhs, rhs = line:match("^([^=]+)=(.+)$")
    if lhs and rhs then
      local is_vst3 = lhs:lower():find("%.vst3") ~= nil
      -- Extraer nombre tras la segunda coma
      local name_part = rhs:match("^[^,]*,[^,]*,(.+)$")
      if name_part then
        local is_inst = name_part:find("!!!VSTi", 1, true) ~= nil
        local clean = trim(name_part:gsub("!!!VSTi.*$", ""):gsub("!!!.*$", ""))
        if clean ~= "" and not clean:match("^<%w+>$") then
          local prefix = is_vst3 and (is_inst and "VST3i: " or "VST3: ")
            or (is_inst and "VSTi: " or "VST: ")
          local entry = {
            name = clean,
            format = is_vst3 and "VST3" or "VST",
            is_instrument = is_inst,
            add_name = prefix .. clean,
          }
          if is_vst3 then
            add_unique(out_vst3, seen, entry)
          else
            add_unique(out_vst, seen, entry)
          end
        end
      end
    end
  end
  f:close()
end

-- Parsear reaper-lv2plugins64.ini
-- Formato tipico:
--   [URI] o lineas clave=valor con name=... o uri=...,name
local function parse_lv2_ini(path, out_lv2, seen)
  local f = io.open(path, "r")
  if not f then return end
  for line in f:lines() do
    local s = trim(line)
    if s ~= "" and not s:match("^%[") and not s:match("^;") then
      local lhs, rhs = s:match("^([^=]+)=(.+)$")
      if lhs and rhs then
        local name = nil
        local is_inst = false
        if lhs:lower() == "name" then
          name = trim(rhs)
        else
          -- Formato REAPER Linux: http://...=<flags>,<name> o similar
          local after_comma = rhs:match("^[^,]*,(.+)$")
          if after_comma then
            is_inst = after_comma:find("!!!", 1, true) ~= nil
              and after_comma:lower():find("synth", 1, true) ~= nil
            name = trim(after_comma:gsub("!!!.*$", ""))
          end
        end
        if name and name ~= "" and not name:match("^%d+$") and not name:match("^https?://") then
          local prefix = is_inst and "LV2i: " or "LV2: "
          add_unique(out_lv2, seen, {
            name = name,
            format = "LV2",
            is_instrument = is_inst,
            add_name = prefix .. name,
          })
        end
      end
    end
  end
  f:close()
end

-- Parsear reaper-clap-linux-x86_64.ini (y variantes clap)
local function parse_clap_ini(path, out_clap, seen)
  local f = io.open(path, "r")
  if not f then return end
  local current_is_inst = false
  for line in f:lines() do
    local s = trim(line)
    if s ~= "" and not s:match("^;") then
      if s:match("^%[") then
        current_is_inst = false
      else
        local lhs, rhs = s:match("^([^=]+)=(.+)$")
        if lhs and rhs then
          local lkey = lhs:lower()
          if lkey:find("instrument", 1, true) or rhs:lower():find("instrument", 1, true) then
            current_is_inst = true
          end
          if lkey == "name" or lkey:match("^name_%d+$") then
            local clean = trim(rhs)
            if clean ~= "" then
              add_unique(out_clap, seen, {
                name = clean,
                format = "CLAP",
                is_instrument = current_is_inst,
                add_name = (current_is_inst and "CLAPi: " or "CLAP: ") .. clean,
              })
            end
          elseif rhs:find("|", 1, true) then
            -- Algunas versiones guardan id|Name|Vendor|flags
            local parts = {}
            for p in rhs:gmatch("[^|]+") do parts[#parts + 1] = trim(p) end
            if #parts >= 2 and parts[2] ~= "" then
              local is_i = (parts[4] or ""):lower():find("instrument", 1, true) ~= nil
              add_unique(out_clap, seen, {
                name = parts[2],
                format = "CLAP",
                is_instrument = is_i,
                add_name = (is_i and "CLAPi: " or "CLAP: ") .. parts[2],
              })
            end
          end
        end
      end
    end
  end
  f:close()
end

local function format_priority(fmt)
  if fmt == "CLAP" then return 1 end
  if fmt == "VST3" then return 2 end
  if fmt == "LV2"  then return 3 end
  if fmt == "VST"  then return 4 end
  return 5
end

local function classify_plugins_by_topology(all_plugins)
  local by_topo = {}
  for role, rule in pairs(TOPOLOGY_RULES) do
    local matches = {}
    for _, plug in ipairs(all_plugins) do
      local is_inst = plug.is_instrument == true
      if (rule.only_instruments and is_inst) or (not rule.only_instruments and not is_inst) then
        local lname = (plug.name or ""):lower()
        local best_rank = nil
        for idx, pat in ipairs(rule.patterns) do
          if lname:find(pat) then
            best_rank = idx
            break
          end
        end
        if best_rank then
          -- Penalizar variantes estrictamente Mono frente a Stereo para no colapsar buses/pistas estereo
          local mono_penalty = (lname:find("%f[%w]mono%f[%W]") ~= nil and not lname:find("monomaker")) and 1 or 0
          matches[#matches + 1] = {
            add_name = plug.add_name,
            name = plug.name,
            format = plug.format,
            pattern_rank = best_rank,
            mono_penalty = mono_penalty,
            fmt_rank = format_priority(plug.format),
          }
        end
      end
    end
    table.sort(matches, function(a, b)
      if a.mono_penalty ~= b.mono_penalty then return a.mono_penalty < b.mono_penalty end
      if a.pattern_rank ~= b.pattern_rank then return a.pattern_rank < b.pattern_rank end
      if a.fmt_rank ~= b.fmt_rank then return a.fmt_rank < b.fmt_rank end
      return a.name < b.name
    end)

    local final_list = {}
    local seen = {}
    for i = 1, math.min(#matches, 6) do
      local m = matches[i]
      if not seen[m.add_name:lower()] then
        seen[m.add_name:lower()] = true
        final_list[#final_list + 1] = m.add_name
      end
    end
    -- Garantizar siempre respaldo Cockos/ReEQ al final
    for _, fb in ipairs(rule.fallback) do
      if not seen[fb:lower()] then
        seen[fb:lower()] = true
        final_list[#final_list + 1] = fb
      end
    end
    by_topo[role] = final_list
  end
  return by_topo
end

function ProContext.scan_linux_plugins(force)
  local cfg_dir = reaper_config_dir()
  local vst_ini  = cfg_dir .. SEP .. "reaper-vstplugins64.ini"
  local lv2_ini  = cfg_dir .. SEP .. "reaper-lv2plugins64.ini"
  local clap_ini = cfg_dir .. SEP .. "reaper-clap-linux-x86_64.ini"

  -- Fallback a ~/.config/REAPER si GetResourcePath apunta a portable distinto
  local home = os.getenv("HOME") or ""
  if home ~= "" then
    local f_test = io.open(vst_ini, "r")
    if f_test then
      f_test:close()
    else
      local alt = home .. "/.config/REAPER"
      local alt_f = io.open(alt .. "/reaper-vstplugins64.ini", "r")
      if alt_f then
        alt_f:close()
        cfg_dir  = alt
        vst_ini  = cfg_dir .. "/reaper-vstplugins64.ini"
        lv2_ini  = cfg_dir .. "/reaper-lv2plugins64.ini"
        clap_ini = cfg_dir .. "/reaper-clap-linux-x86_64.ini"
      end
    end
  end

  local sig = table.concat({
    file_signature(vst_ini),
    file_signature(lv2_ini),
    file_signature(clap_ini),
  }, "|")

  if not force and ProContext._plugin_cache.signature == sig and #ProContext._plugin_cache.all >= 0 then
    if ProContext._plugin_cache.scanned_at > 0 then
      return ProContext._plugin_cache
    end
  end

  local vst3, vst, lv2, clap = {}, {}, {}, {}
  local seen = {}
  parse_vst_ini(vst_ini, vst3, vst, seen)
  parse_lv2_ini(lv2_ini, lv2, seen)
  parse_clap_ini(clap_ini, clap, seen)

  local all = {}
  local instruments = {}
  for _, list in ipairs({ clap, vst3, lv2, vst }) do
    for _, item in ipairs(list) do
      all[#all + 1] = item
      if item.is_instrument then
        instruments[#instruments + 1] = item.add_name
      end
    end
  end

  local by_topo = classify_plugins_by_topology(all)
  ProContext._plugin_cache = {
    signature = sig,
    all = all,
    instruments = instruments,
    by_format = { vst3 = vst3, vst = vst, lv2 = lv2, clap = clap },
    by_topology = by_topo,
    counts = {
      vst3 = #vst3,
      vst = #vst,
      lv2 = #lv2,
      clap = #clap,
      instruments = #instruments,
      total = #all,
    },
    scanned_at = os.time(),
    config_dir = cfg_dir,
  }

  -- Persistir cache resumen en Data/pro_plugin_cache.json (best-effort)
  local data_dir = (RA and RA.DATA_DIR) or rawget(_G, "REAASSISTANT_PRO_DATA_DIR")
  if data_dir and data_dir ~= "" then
    local cache_path = data_dir .. "pro_plugin_cache.json"
    local wf = io.open(cache_path, "w")
    if wf then
      wf:write(ProContext.json_encode({
        signature = sig,
        counts = ProContext._plugin_cache.counts,
        by_topology = by_topo,
      }))
      wf:close()
    end
  end

  return ProContext._plugin_cache
end

function ProContext.get_best_plugins_for_role(role)
  local cache = ProContext.scan_linux_plugins(false)
  local key = tostring(role or ""):lower()
  if cache.by_topology and cache.by_topology[key] then
    return cache.by_topology[key]
  end
  return { "VST: ReaEQ (Cockos)" }
end

-- -----------------------------------------------------------------------------
-- Recopilacion del Estado Real del Proyecto en JSON
-- -----------------------------------------------------------------------------
local function vol_to_db(vol)
  if not vol or vol <= 0.0000001 then return -120.0 end
  return math.floor((20.0 * math.log(vol, 10)) * 100 + 0.5) / 100
end

local function round2(n)
  if type(n) ~= "number" or n ~= n then return 0 end
  return math.floor(n * 100 + 0.5) / 100
end

local function collect_fx_chain(tr, max_params_per_fx)
  local fx_list = {}
  local fx_count = reaper.TrackFX_GetCount(tr) or 0
  max_params_per_fx = max_params_per_fx or 20
  for f = 0, fx_count - 1 do
    local _, fx_name = reaper.TrackFX_GetFXName(tr, f, "")
    local enabled = reaper.TrackFX_GetEnabled(tr, f)
    local p_count = reaper.TrackFX_GetNumParams(tr, f) or 0
    local params = {}
    local limit = math.min(p_count, max_params_per_fx)
    for p = 0, limit - 1 do
      local _, pname = reaper.TrackFX_GetParamName(tr, f, p, "")
      if pname and pname ~= "" and pname ~= "Bypass" and pname ~= "Wet" and pname ~= "Delta" then
        local norm = reaper.TrackFX_GetParamNormalized(tr, f, p) or 0
        local _, fmt = reaper.TrackFX_GetFormattedParamValue(tr, f, p, "")
        params[#params + 1] = {
          idx = p,
          name = pname,
          norm = round2(norm),
          val = fmt or "",
        }
      end
    end
    fx_list[#fx_list + 1] = {
      idx = f,
      name = fx_name or "",
      enabled = enabled == true,
      param_count = p_count,
      params = params,
    }
  end
  return fx_list
end

local function collect_sends(tr)
  local sends = {}
  local send_count = reaper.GetTrackNumSends(tr, 0) or 0
  for s = 0, send_count - 1 do
    local dest = reaper.GetTrackSendInfo_Value(tr, 0, s, "P_DESTTRACK")
    local dest_name = ""
    if type(dest) == "userdata" and reaper.GetTrackName then
      local _, dn = reaper.GetTrackName(dest)
      dest_name = dn or ""
    end
    local vol = reaper.GetTrackSendInfo_Value(tr, 0, s, "D_VOL") or 1
    local pan = reaper.GetTrackSendInfo_Value(tr, 0, s, "D_PAN") or 0
    local mute = (reaper.GetTrackSendInfo_Value(tr, 0, s, "B_MUTE") or 0) ~= 0
    local mode = math.floor(reaper.GetTrackSendInfo_Value(tr, 0, s, "I_SENDMODE") or 0)
    local src_ch = math.floor(reaper.GetTrackSendInfo_Value(tr, 0, s, "I_SRCCHAN") or 0)
    local dst_ch = math.floor(reaper.GetTrackSendInfo_Value(tr, 0, s, "I_DSTCHAN") or 0)
    sends[#sends + 1] = {
      idx = s,
      dest = dest_name,
      vol_db = vol_to_db(vol),
      pan = round2(pan),
      mute = mute,
      mode = mode,
      src_chan = src_ch,
      dst_chan = dst_ch,
    }
  end
  return sends
end

local function scan_custom_fx_chains()
  local chains = {}
  local root = rawget(_G, "REAASSISTANT_PRO_ROOT") or (RA and RA.PACKAGE_DIR) or ""
  if root == "" or not reaper.EnumerateFiles then return chains end
  local dir = root .. "FXChains"
  local idx = 0
  while true do
    local fname = reaper.EnumerateFiles(dir, idx)
    if not fname then break end
    if fname:lower():match("%.rfxchain$") then
      chains[#chains + 1] = fname:gsub("%.RfxChain$", ""):gsub("%.rfxchain$", "")
    end
    idx = idx + 1
  end
  table.sort(chains)
  return chains
end

function ProContext.collect_project_state(proj)
  proj = proj or 0
  local cursor = reaper.GetCursorPositionEx(proj) or 0
  local num, denom, bpm = reaper.TimeMap_GetTimeSigAtTime(proj, cursor)
  if not bpm or bpm <= 0 then bpm = 120 end
  num = (num and num > 0) and math.floor(num) or 4
  denom = (denom and denom > 0) and math.floor(denom) or 4

  local ts_start, ts_end = reaper.GetSet_LoopTimeRange2(proj, false, false, 0, 0, false)
  local has_time_sel = (ts_end or 0) > (ts_start or 0) + 0.05

  local proj_name = ""
  if reaper.GetProjectName then
    proj_name = reaper.GetProjectName(proj) or ""
  end

  local master_info = nil
  local master = reaper.GetMasterTrack(proj)
  if master then
    master_info = {
      vol_db = vol_to_db(reaper.GetMediaTrackInfo_Value(master, "D_VOL")),
      mute = reaper.GetMediaTrackInfo_Value(master, "B_MUTE") == 1,
      fx = collect_fx_chain(master, 24),
    }
  end

  local tracks = {}
  local count = reaper.CountTracks(proj) or 0
  local max_tracks = math.min(count, 64)
  for i = 0, max_tracks - 1 do
    local tr = reaper.GetTrack(proj, i)
    if tr then
      local _, name = reaper.GetTrackName(tr)
      local selected = reaper.IsTrackSelected(tr)
      local vol = reaper.GetMediaTrackInfo_Value(tr, "D_VOL") or 1
      local pan = reaper.GetMediaTrackInfo_Value(tr, "D_PAN") or 0
      local mute = reaper.GetMediaTrackInfo_Value(tr, "B_MUTE") == 1
      local solo = (reaper.GetMediaTrackInfo_Value(tr, "I_SOLO") or 0) ~= 0
      local folder = math.floor(reaper.GetMediaTrackInfo_Value(tr, "I_FOLDERDEPTH") or 0)
      local main_send = (reaper.GetMediaTrackInfo_Value(tr, "B_MAINSEND") or 1) ~= 0
      local items = reaper.CountTrackMediaItems(tr) or 0
      -- Parametros detallados para pistas seleccionadas o con pocos FX
      local param_cap = selected and 20 or 10
      tracks[#tracks + 1] = {
        index = i + 1,
        name = name or "",
        selected = selected == true,
        vol_db = vol_to_db(vol),
        pan = round2(pan),
        mute = mute,
        solo = solo,
        folder_depth = folder,
        main_send = main_send,
        items = items,
        sends = collect_sends(tr),
        fx = collect_fx_chain(tr, param_cap),
      }
    end
  end

  local plugin_cache = ProContext.scan_linux_plugins(false)
  local genre_info = ProContext.GENRE_PROFILES[ProContext.active_genre]
    or ProContext.GENRE_PROFILES.auto

  return {
    genre_profile = genre_info,
    project = {
      name = proj_name,
      bpm = round2(bpm),
      time_sig = string.format("%d/%d", num, denom),
      cursor_sec = round2(cursor),
      has_time_selection = has_time_sel,
      time_selection_sec = has_time_sel and { round2(ts_start), round2(ts_end) } or nil,
      track_count = count,
    },
    master = master_info,
    tracks = tracks,
    installed_plugins_linux = {
      counts = plugin_cache.counts,
      instruments = plugin_cache.instruments,
      custom_fx_chains = scan_custom_fx_chains(),
      by_topology = plugin_cache.by_topology,
    },
  }
end

function ProContext.build_context_block(proj)
  local ok, state = pcall(ProContext.collect_project_state, proj)
  if not ok or type(state) ~= "table" then
    return ""
  end
  return "\n\n=== PRO_CONTEXT_JSON (ESTADO REAL DEL PROYECTO Y PLUGINS LINUX) ===\n"
    .. ProContext.json_encode(state)
    .. "\n=== END PRO_CONTEXT_JSON ==="
end

return ProContext
