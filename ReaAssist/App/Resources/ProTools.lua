-- =============================================================================
-- Resources/ProTools.lua
-- Caja de Herramientas Segura de Produccion, Composicion MIDI, Edicion Vocal,
-- Mezcla Top-Down y Mastering expuesta a los scripts Lua generados por Gemini.
-- =============================================================================

ProTools = ProTools or {}

-- -----------------------------------------------------------------------------
-- Utilidades internas (dB, colores, busqueda de pistas, conversion MIDI)
-- -----------------------------------------------------------------------------
local function db_to_lin(db)
  return 10 ^ ((tonumber(db) or 0) / 20.0)
end

local function lin_to_db(lin)
  if not lin or lin <= 1e-7 then return -120.0 end
  return 20.0 * math.log(lin, 10)
end

local function resolve_track(track_or_ref)
  if type(track_or_ref) == "userdata" then return track_or_ref end
  if type(track_or_ref) == "string" then
    local low = track_or_ref:lower():match("^%s*(.-)%s*$")
    if low == "master" or low == "mix bus" or low == "mixbus" then
      return reaper.GetMasterTrack(0)
    end
    local count = reaper.CountTracks(0)
    for i = 0, count - 1 do
      local tr = reaper.GetTrack(0, i)
      local _, name = reaper.GetTrackName(tr)
      if name:lower() == low then return tr end
    end
    for i = 0, count - 1 do
      local tr = reaper.GetTrack(0, i)
      local _, name = reaper.GetTrackName(tr)
      if name:lower():find(low, 1, true) then return tr end
    end
  elseif type(track_or_ref) == "number" then
    if track_or_ref == 0 then return reaper.GetMasterTrack(0) end
    return reaper.GetTrack(0, math.floor(track_or_ref) - 1)
  end
  return nil
end

function ProTools.find_track(ref)
  return resolve_track(ref)
end

function ProTools.set_bpm(bpm, num, denom)
  bpm = tonumber(bpm) or 120.0
  if bpm < 20 then bpm = 20 elseif bpm > 300 then bpm = 300 end
  reaper.SetCurrentBPM(0, bpm, true)
  if num and denom then
    reaper.SetTempoTimeSigMarker(0, -1, 0, -1, -1, bpm, math.floor(num), math.floor(denom), false)
  end
  reaper.UpdateTimeline()
  return bpm
end

-- -----------------------------------------------------------------------------
-- 1. PISTAS, BUSES DE GRUPO, CARPETAS Y COLORES
-- -----------------------------------------------------------------------------
function ProTools.set_track_color(track_ref, r, g, b)
  local tr = resolve_track(track_ref)
  if not tr then return false end
  if type(r) == "string" then
    local hex = r:gsub("^#", "")
    if #hex == 6 then
      r = tonumber(hex:sub(1, 2), 16) or 128
      g = tonumber(hex:sub(3, 4), 16) or 128
      b = tonumber(hex:sub(5, 6), 16) or 128
    end
  end
  local native = reaper.ColorToNative(
    math.max(0, math.min(255, math.floor(tonumber(r) or 128))),
    math.max(0, math.min(255, math.floor(tonumber(g) or 128))),
    math.max(0, math.min(255, math.floor(tonumber(b) or 128)))
  )
  reaper.SetMediaTrackInfo_Value(tr, "I_CUSTOMCOLOR", native | 0x1000000)
  return true
end

function ProTools.set_track_mix(track_ref, opts)
  local tr = resolve_track(track_ref)
  if not tr then return false, "Pista no encontrada" end
  opts = opts or {}
  if opts.vol_db ~= nil then
    reaper.SetMediaTrackInfo_Value(tr, "D_VOL", db_to_lin(opts.vol_db))
  end
  if opts.pan ~= nil then
    local p = math.max(-1.0, math.min(1.0, tonumber(opts.pan) or 0))
    reaper.SetMediaTrackInfo_Value(tr, "D_PAN", p)
  end
  if opts.mute ~= nil then
    reaper.SetMediaTrackInfo_Value(tr, "B_MUTE", opts.mute and 1 or 0)
  end
  if opts.solo ~= nil then
    reaper.SetMediaTrackInfo_Value(tr, "I_SOLO", opts.solo and 1 or 0)
  end
  if opts.main_send ~= nil then
    reaper.SetMediaTrackInfo_Value(tr, "B_MAINSEND", opts.main_send and 1 or 0)
  end
  if opts.color then
    if type(opts.color) == "table" then
      ProTools.set_track_color(tr, opts.color[1], opts.color[2], opts.color[3])
    else
      ProTools.set_track_color(tr, opts.color)
    end
  end
  return true
end

function ProTools.create_track(name, opts)
  opts = opts or {}
  if opts.reuse_existing then
    local existing = resolve_track(name)
    if existing and existing ~= reaper.GetMasterTrack(0) then
      ProTools.set_track_mix(existing, opts)
      return existing
    end
  end
  local idx = opts.index and math.max(0, math.floor(opts.index) - 1) or reaper.CountTracks(0)
  reaper.InsertTrackAtIndex(idx, true)
  local tr = reaper.GetTrack(0, idx)
  if not tr then error("No se pudo crear la pista: " .. tostring(name), 0) end
  reaper.GetSetMediaTrackInfo_String(tr, "P_NAME", tostring(name or "Track"), true)
  ProTools.set_track_mix(tr, opts)
  return tr
end

-- Crea una carpeta/bus padre y agrupa pistas consecutivas debajo
function ProTools.create_folder_bus(bus_name, child_specs, opts)
  opts = opts or {}
  local bus_idx = reaper.CountTracks(0)
  local bus_tr = ProTools.create_track(bus_name, {
    index = bus_idx + 1,
    color = opts.color,
    vol_db = opts.vol_db or 0,
  })
  local children = {}
  child_specs = child_specs or {}
  for i, spec in ipairs(child_specs) do
    local c_name = type(spec) == "table" and spec.name or tostring(spec)
    local c_opts = type(spec) == "table" and spec or {}
    if not c_opts.color and opts.color then c_opts.color = opts.color end
    local c_tr = ProTools.create_track(c_name, c_opts)
    children[#children + 1] = c_tr
  end
  if #children > 0 then
    reaper.SetMediaTrackInfo_Value(bus_tr, "I_FOLDERDEPTH", 1)
    reaper.SetMediaTrackInfo_Value(children[#children], "I_FOLDERDEPTH", -1)
  end
  return bus_tr, children
end

-- Crea los 4 Buses de Grupo jerarquicos del Manual Integral (Parte II, Cap. 4)
function ProTools.setup_session_buses()
  local specs = {
    { key = "drums",    name = "Bus Bateria",  color = "#E05A47" },
    { key = "bass",     name = "Bus Bajo",     color = "#8B5CF6" },
    { key = "melodies", name = "Bus Melodias", color = "#3B82F6" },
    { key = "vocals",   name = "Bus Voces",    color = "#10B981" },
  }
  local buses = {}
  for _, s in ipairs(specs) do
    buses[s.key] = ProTools.create_track(s.name, {
      reuse_existing = true,
      color = s.color,
      vol_db = 0,
    })
  end
  return buses
end

-- -----------------------------------------------------------------------------
-- 2. TEORIA MUSICAL, VOICE LEADING Y COMPOSICION MIDI HUMANIZADA
-- -----------------------------------------------------------------------------
local NOTE_OFFSETS = {
  C = 0, ["C#"] = 1, Db = 1, D = 2, ["D#"] = 3, Eb = 3,
  E = 4, F = 5, ["F#"] = 6, Gb = 6, G = 7, ["G#"] = 8, Ab = 8,
  A = 9, ["A#"] = 10, Bb = 10, B = 11,
}

local SCALE_INTERVALS = {
  major          = { 0, 2, 4, 5, 7, 9, 11 },
  ionian         = { 0, 2, 4, 5, 7, 9, 11 },
  minor          = { 0, 2, 3, 5, 7, 8, 10 },
  aeolian        = { 0, 2, 3, 5, 7, 8, 10 },
  harmonic_minor = { 0, 2, 3, 5, 7, 8, 11 },
  melodic_minor  = { 0, 2, 3, 5, 7, 9, 11 },
  dorian         = { 0, 2, 3, 5, 7, 9, 10 },
  phrygian       = { 0, 1, 3, 5, 7, 8, 10 },
  lydian         = { 0, 2, 4, 6, 7, 9, 11 },
  mixolydian     = { 0, 2, 4, 5, 7, 9, 10 },
}

local CHORD_FORMULAS = {
  maj   = { 0, 4, 7 },
  [""]  = { 0, 4, 7 },
  m     = { 0, 3, 7 },
  min   = { 0, 3, 7 },
  dim   = { 0, 3, 6 },
  aug   = { 0, 4, 8 },
  sus2  = { 0, 2, 7 },
  sus4  = { 0, 5, 7 },
  ["5"] = { 0, 7 },
  ["7"] = { 0, 4, 7, 10 },
  maj7  = { 0, 4, 7, 11 },
  m7    = { 0, 3, 7, 10 },
  m7b5  = { 0, 3, 6, 10 },
  dim7  = { 0, 3, 6, 9 },
  ["9"] = { 0, 4, 7, 10, 14 },
  maj9  = { 0, 4, 7, 11, 14 },
  m9    = { 0, 3, 7, 10, 14 },
  m11   = { 0, 3, 7, 10, 14, 17 },
  add9  = { 0, 4, 7, 14 },
  madd9 = { 0, 3, 7, 14 },
}

function ProTools.note_to_midi(note_str)
  if type(note_str) == "number" then return math.floor(note_str) end
  local s = tostring(note_str or ""):match("^%s*(.-)%s*$")
  local letter, acc, oct = s:match("^([A-Ga-g])([#b]?)(%-?%d+)$")
  if not letter then return 60 end
  local key = letter:upper() .. (acc or "")
  local pc = NOTE_OFFSETS[key]
  if not pc then return 60 end
  local octave = tonumber(oct) or 4
  -- Convencion cientifica REAPER: C4 = 60 => (octave + 1) * 12 + pc
  return math.max(0, math.min(127, (octave + 1) * 12 + pc))
end

function ProTools.get_scale_notes(root_name, mode, octave)
  local root_pc = NOTE_OFFSETS[tostring(root_name or "C"):gsub("^%l", string.upper)] or 0
  local intervals = SCALE_INTERVALS[tostring(mode or "minor"):lower()] or SCALE_INTERVALS.minor
  local base = ((tonumber(octave) or 4) + 1) * 12 + root_pc
  local out = {}
  for i, iv in ipairs(intervals) do
    out[i] = base + iv
  end
  return out
end

-- Parsea simbolo de acorde (ej. "Fm9", "Dbmaj7", "C7", "Gsus4") -> pitch classes
function ProTools.parse_chord_symbol(symbol)
  local s = tostring(symbol or "C"):match("^%s*(.-)%s*$")
  local letter, acc, qual = s:match("^([A-Ga-g])([#b]?)(.*)$")
  if not letter then return 0, { 0, 4, 7 } end
  local root_key = letter:upper() .. (acc or "")
  local root_pc = NOTE_OFFSETS[root_key] or 0
  qual = (qual or ""):gsub("%s+", "")
  local formula = CHORD_FORMULAS[qual] or CHORD_FORMULAS[qual:lower()] or CHORD_FORMULAS[""]
  local pcs = {}
  for i, iv in ipairs(formula) do
    pcs[i] = (root_pc + iv) % 12
  end
  return root_pc, pcs, formula
end

-- Conduccion de voces (Voice Leading): mantiene notas comunes y minimiza saltos
function ProTools.voice_lead_chord(prev_notes, symbol, min_midi, max_midi)
  min_midi = min_midi or 48 -- C3 (rango del Manual para acordes: C3-B3 / C4)
  max_midi = max_midi or 71 -- B4
  local root_pc, pcs, formula = ProTools.parse_chord_symbol(symbol)

  if type(prev_notes) ~= "table" or #prev_notes == 0 then
    local base = min_midi + ((root_pc - (min_midi % 12)) % 12)
    local out = {}
    for _, iv in ipairs(formula) do
      local n = base + iv
      while n > max_midi do n = n - 12 end
      while n < min_midi do n = n + 12 end
      out[#out + 1] = n
    end
    table.sort(out)
    return out
  end

  local center = 0
  for _, n in ipairs(prev_notes) do center = center + n end
  center = center / #prev_notes

  local out = {}
  local used = {}
  for _, pc in ipairs(pcs) do
    -- Buscar la octava de `pc` mas cercana a cualquier nota previa (priorizando notas comunes)
    local best_n, best_cost = nil, 9999
    for oct = 0, 10 do
      local cand = oct * 12 + pc
      if cand >= min_midi and cand <= max_midi and not used[cand] then
        local min_d = 999
        for _, pn in ipairs(prev_notes) do
          local d = math.abs(cand - pn)
          if d < min_d then min_d = d end
        end
        local cost = min_d * 10 + math.abs(cand - center)
        if cost < best_cost then
          best_cost = cost
          best_n = cand
        end
      end
    end
    if best_n then
      used[best_n] = true
      out[#out + 1] = best_n
    end
  end
  table.sort(out)
  return out
end

function ProTools.create_midi_item(track_ref, start_qn, length_qn, name)
  local tr = resolve_track(track_ref)
  if not tr then error("create_midi_item: pista no encontrada", 0) end
  start_qn = tonumber(start_qn) or 0
  length_qn = tonumber(length_qn) or 16
  local t_start = reaper.TimeMap2_QNToTime(0, start_qn)
  local t_end   = reaper.TimeMap2_QNToTime(0, start_qn + length_qn)
  local item = reaper.CreateNewMIDIItemInProj(tr, t_start, t_end, false)
  if not item then error("create_midi_item: fallo al crear item MIDI", 0) end
  local take = reaper.GetActiveTake(item)
  if take and name then
    reaper.GetSetMediaItemTakeInfo_String(take, "P_NAME", tostring(name), true)
  end
  return item, take
end

-- Inserta notas MIDI con humanizacion de velocidad y micro-desplazamiento (±5..15 ms)
function ProTools.insert_notes(take, notes, humanize_opts)
  if not take then error("insert_notes: take MIDI invalido", 0) end
  humanize_opts = humanize_opts or {}
  local vel_jitter  = tonumber(humanize_opts.vel_jitter) or 0
  local timing_ms   = tonumber(humanize_opts.timing_ms) or 0
  local bpm         = reaper.Master_GetTempo() or 120
  local sec_per_qn  = 60.0 / math.max(20, bpm)

  for _, n in ipairs(notes or {}) do
    local pitch = type(n.pitch) == "string" and ProTools.note_to_midi(n.pitch)
      or math.floor(tonumber(n.pitch) or 60)
    local start_qn = tonumber(n.start_qn) or 0
    local len_qn   = math.max(0.05, tonumber(n.len_qn) or 1.0)
    local vel      = math.floor(tonumber(n.vel) or 96)
    local chan     = math.floor(tonumber(n.chan) or 0)

    if timing_ms > 0 and n.humanize ~= false then
      local offset_ms = (math.random() * 2 - 1) * timing_ms
      start_qn = math.max(0, start_qn + (offset_ms / 1000.0) / sec_per_qn)
    end
    if vel_jitter > 0 and n.humanize ~= false then
      vel = vel + math.random(-vel_jitter, vel_jitter)
    end
    vel = math.max(1, math.min(127, vel))

    local t0 = reaper.TimeMap2_QNToTime(0, start_qn)
    local t1 = reaper.TimeMap2_QNToTime(0, start_qn + len_qn)
    local ppq0 = reaper.MIDI_GetPPQPosFromProjTime(take, t0)
    local ppq1 = reaper.MIDI_GetPPQPosFromProjTime(take, t1)
    if ppq1 <= ppq0 then ppq1 = ppq0 + 120 end

    reaper.MIDI_InsertNote(take, false, false, ppq0, ppq1, chan, pitch, vel, true)
  end
  reaper.MIDI_Sort(take)
  return true
end

-- Genera una progresion de acordes con Voice Leading en rango C3-B3 (Manual Parte III)
-- Soporta bars (repite ciclicamente la progresion) y rhythm ("boom_bap"|"stab"|"pad"|"block")
function ProTools.insert_chord_progression(track_ref, opts)
  opts = opts or {}
  local chords    = opts.chords or { "Cm9", "Abmaj7", "Fm9", "G7" }
  local start_qn  = tonumber(opts.start_qn) or 0
  local beats_per = tonumber(opts.beats_per_chord) or 4
  local rhythm    = tostring(opts.rhythm or "block"):lower()
  local total_slots = opts.bars and math.max(1, math.floor((tonumber(opts.bars) * 4) / beats_per)) or #chords
  local total_qn  = total_slots * beats_per
  local item, take = ProTools.create_midi_item(track_ref, start_qn, total_qn, opts.name or "Chords")

  local prev = nil
  local notes = {}
  local min_midi = tonumber(opts.min_midi) or 48 -- C3
  local max_midi = tonumber(opts.max_midi) or 67 -- G4 (deja aire para melodia C4-C6)
  local base_vel = tonumber(opts.velocity) or 82
  local strum_qn = (tonumber(opts.strum_ms) or 12) / 1000.0 * ((reaper.Master_GetTempo() or 120) / 60.0)

  for slot = 1, total_slots do
    local sym = chords[((slot - 1) % #chords) + 1]
    local voiced = ProTools.voice_lead_chord(prev, sym, min_midi, max_midi)
    prev = voiced
    local chord_qn = start_qn + (slot - 1) * beats_per

    local hits
    if rhythm == "boom_bap" or rhythm == "boombap" or rhythm == "jazz" or rhythm == "rap" then
      -- Ritmo sincopado estilo Rhodes/sample Boom Bap: golpe principal + contratiempo + ghost chord
      hits = {
        { offset = 0.0,  len = math.min(1.6, beats_per - 0.1), vel_delta = 4 },
        { offset = 2.5,  len = math.min(0.9, beats_per - 2.55), vel_delta = -6 },
      }
      if slot % 2 == 0 and beats_per >= 4 then
        hits[#hits + 1] = { offset = 3.5, len = 0.42, vel_delta = -16 }
      end
    elseif rhythm == "stab" or rhythm == "syncopated" then
      hits = {
        { offset = 0.5, len = 0.65, vel_delta = 6 },
        { offset = 2.5, len = 0.75, vel_delta = 0 },
      }
    else
      -- "block" o "pad": acorde sostenido completo
      hits = { { offset = 0.0, len = math.max(0.25, beats_per - 0.08), vel_delta = 0 } }
    end

    for _, h in ipairs(hits) do
      if h.offset < beats_per and h.len > 0.05 then
        for vi, pitch in ipairs(voiced) do
          notes[#notes + 1] = {
            pitch = pitch,
            start_qn = chord_qn + h.offset + (vi - 1) * strum_qn,
            len_qn = h.len,
            vel = math.max(25, math.min(125, base_vel + h.vel_delta + (vi == 1 and 6 or 0))),
          }
        end
      end
    end
  end

  ProTools.insert_notes(take, notes, {
    vel_jitter = tonumber(opts.vel_jitter) or 6,
    timing_ms = tonumber(opts.timing_ms) or 10,
  })
  return item, take
end

-- Genera linea de Sub-Bajo / 808 estrictamente monofonica en C1-B2 (MIDI 24-47)
function ProTools.insert_bassline(track_ref, opts)
  opts = opts or {}
  local chords    = opts.chords or { "Cm9", "Abmaj7", "Fm9", "G7" }
  local start_qn  = tonumber(opts.start_qn) or 0
  local beats_per = tonumber(opts.beats_per_chord) or 4
  local style     = tostring(opts.style or "trap"):lower()
  local total_slots = opts.bars and math.max(1, math.floor((tonumber(opts.bars) * 4) / beats_per)) or #chords
  local total_qn  = total_slots * beats_per
  local item, take = ProTools.create_midi_item(track_ref, start_qn, total_qn, opts.name or "Bass / 808")

  local notes = {}
  for idx = 1, total_slots do
    local sym = chords[((idx - 1) % #chords) + 1]
    local root_pc = ProTools.parse_chord_symbol(sym)
    -- Rango C1-B2 (36 = C2; bajar a 28..43 segun fundamental para peso subgrave 40-70 Hz)
    local pitch = 36 + root_pc
    if pitch > 43 then pitch = pitch - 12 end -- mantener entre E1 (28) y G2 (43)
    local bar_qn = start_qn + (idx - 1) * beats_per

    if style == "reggaeton" or style == "dembow" then
      -- Patron sincronizado con dembow (1, 1.75, 3, 3.75)
      local hits = { { 0, 1.5, 112 }, { 1.75, 1.0, 96 }, { 3.0, 0.85, 108 } }
      for _, h in ipairs(hits) do
        if h[1] < beats_per then
          notes[#notes + 1] = { pitch = pitch, start_qn = bar_qn + h[1], len_qn = h[2], vel = h[3] }
        end
      end
    elseif style == "boom_bap" or style == "boombap" or style == "rap" or style == "hiphop" or style == "hip_hop" then
      -- Boom Bap clasico: fundamental profunda sincronizada con el kick + paso cromatico/5a
      notes[#notes + 1] = { pitch = pitch, start_qn = bar_qn, len_qn = 1.4, vel = 114 }
      if beats_per >= 4 then
        notes[#notes + 1] = { pitch = pitch, start_qn = bar_qn + 1.5, len_qn = 0.75, vel = 96 }
        notes[#notes + 1] = { pitch = pitch, start_qn = bar_qn + 2.5, len_qn = 0.9, vel = 110 }
        local pass_pitch = (pitch + 7 <= 47) and (pitch + 7) or (pitch - 5)
        notes[#notes + 1] = { pitch = pass_pitch, start_qn = bar_qn + 3.5, len_qn = 0.45, vel = 92 }
      end
    elseif style == "trap" or style == "808" then
      -- 808 sostenido con acento en 1 y sincopa en 2.5
      notes[#notes + 1] = { pitch = pitch, start_qn = bar_qn, len_qn = 2.4, vel = 118 }
      if beats_per >= 4 then
        notes[#notes + 1] = { pitch = pitch, start_qn = bar_qn + 2.5, len_qn = 1.35, vel = 104 }
      end
    else
      -- Pop / Rock: fundamentales + 5a puntual al final del compas
      notes[#notes + 1] = { pitch = pitch, start_qn = bar_qn, len_qn = 1.9, vel = 108 }
      if beats_per >= 4 then
        notes[#notes + 1] = { pitch = pitch, start_qn = bar_qn + 2.0, len_qn = 1.4, vel = 98 }
        notes[#notes + 1] = { pitch = pitch + 7 <= 47 and (pitch + 7) or pitch,
          start_qn = bar_qn + 3.5, len_qn = 0.45, vel = 90 }
      end
    end
  end

  ProTools.insert_notes(take, notes, { vel_jitter = 4, timing_ms = 5 })
  return item, take
end

-- Genera arpegio / pluck en rango C4-B4 (MIDI 60-71) dejando respirar la voz
function ProTools.insert_arpeggio(track_ref, opts)
  opts = opts or {}
  local chords    = opts.chords or { "Cm9", "Abmaj7", "Fm9", "G7" }
  local start_qn  = tonumber(opts.start_qn) or 0
  local beats_per = tonumber(opts.beats_per_chord) or 4
  local step_qn   = tonumber(opts.step_qn) or 0.5 -- corcheas
  local leave_vocal_space = opts.leave_vocal_space ~= false
  local total_qn  = #chords * beats_per
  local item, take = ProTools.create_midi_item(track_ref, start_qn, total_qn, opts.name or "Arp / Pluck")

  local notes = {}
  for idx, sym in ipairs(chords) do
    local voiced = ProTools.voice_lead_chord(nil, sym, 60, 71)
    if #voiced == 0 then voiced = { 60, 64, 67 } end
    local bar_qn = start_qn + (idx - 1) * beats_per
    local steps = math.floor(beats_per / step_qn)
    -- Si leave_vocal_space, escribir motivo de 4 notas y dejar silencios al final
    local active_steps = leave_vocal_space and math.min(steps, 5) or steps
    for s = 0, active_steps - 1 do
      local pitch = voiced[(s % #voiced) + 1]
      notes[#notes + 1] = {
        pitch = pitch,
        start_qn = bar_qn + s * step_qn,
        len_qn = step_qn * 0.75,
        vel = (s == 0) and 98 or 78,
      }
    end
  end

  ProTools.insert_notes(take, notes, { vel_jitter = 7, timing_ms = 9 })
  return item, take
end

-- Genera patron de bateria GM (Kick 36, Snare 38, Clap 39, CHH 42, OHH 46)
-- con acentos 110-127, notas fantasma 45-70 y micro-desplazamiento ±5-15 ms
function ProTools.insert_drum_pattern(track_ref, opts)
  opts = opts or {}
  local style    = tostring(opts.style or "trap"):lower()
  local bars     = math.max(1, math.floor(tonumber(opts.bars) or 4))
  local start_qn = tonumber(opts.start_qn) or 0
  local total_qn = bars * 4
  local item, take = ProTools.create_midi_item(track_ref, start_qn, total_qn, opts.name or ("Drums - " .. style))

  local KICK, SNARE, CLAP, CHH, OHH = 36, 38, 39, 42, 46
  local notes = {}

  for bar = 0, bars - 1 do
    local b0 = start_qn + bar * 4
    if style == "reggaeton" or style == "dembow" then
      -- Patron Dembow clasico: Kick a negras (0,1,2,3) + Snare en 0.75, 1.5, 2.75, 3.5
      for beat = 0, 3 do
        notes[#notes + 1] = { pitch = KICK, start_qn = b0 + beat, len_qn = 0.25, vel = 122, humanize = false }
      end
      for _, s_pos in ipairs({ 0.75, 1.5, 2.75, 3.5 }) do
        local is_accent = (s_pos == 0.75 or s_pos == 2.75)
        notes[#notes + 1] = { pitch = SNARE, start_qn = b0 + s_pos, len_qn = 0.2, vel = is_accent and 118 or 106 }
      end
      for s = 0, 7 do
        notes[#notes + 1] = { pitch = CHH, start_qn = b0 + s * 0.5, len_qn = 0.15, vel = (s % 2 == 0) and 88 or 58 }
      end
    elseif style == "boom_bap" or style == "boombap" or style == "rap" or style == "hiphop" or style == "hip_hop" then
      -- Boom Bap clasico (80-95 BPM): Kick sincopado, Snare firme en 2 y 4, ghost notes, HH con swing
      local kick_hits = (bar % 2 == 0) and { 0.0, 1.75, 2.5 } or { 0.0, 2.25, 2.5, 3.75 }
      for _, k_pos in ipairs(kick_hits) do
        notes[#notes + 1] = { pitch = KICK, start_qn = b0 + k_pos, len_qn = 0.25, vel = (k_pos == 0.0 or k_pos == 2.5) and 122 or 106, humanize = false }
      end
      notes[#notes + 1] = { pitch = SNARE, start_qn = b0 + 1.0, len_qn = 0.25, vel = 122 }
      notes[#notes + 1] = { pitch = SNARE, start_qn = b0 + 3.0, len_qn = 0.25, vel = 124 }
      -- Ghost notes de caja con groove
      notes[#notes + 1] = { pitch = SNARE, start_qn = b0 + 1.75, len_qn = 0.15, vel = 54 }
      notes[#notes + 1] = { pitch = SNARE, start_qn = b0 + 3.5,  len_qn = 0.15, vel = 50 }
      -- Hi-hats a corcheas con ligero swing en las contratiempos
      for s = 0, 7 do
        local swing = (s % 2 == 1) and 0.04 or 0.0
        notes[#notes + 1] = { pitch = CHH, start_qn = b0 + s * 0.5 + swing, len_qn = 0.18, vel = (s % 2 == 0) and 100 or 64 }
      end
      if bar % 2 == 1 then
        notes[#notes + 1] = { pitch = OHH, start_qn = b0 + 3.5 + 0.04, len_qn = 0.35, vel = 82 }
      end
    elseif style == "trap" then
      -- Trap moderno: Kick sincopado, Snare/Clap en tiempo 3 (half-time), HH 16os + rolls de tresillos
      for _, k_pos in ipairs({ 0.0, 2.5, (bar % 2 == 1) and 3.25 or nil }) do
        notes[#notes + 1] = { pitch = KICK, start_qn = b0 + k_pos, len_qn = 0.25, vel = 124, humanize = false }
      end
      notes[#notes + 1] = { pitch = SNARE, start_qn = b0 + 2.0, len_qn = 0.25, vel = 120 }
      notes[#notes + 1] = { pitch = CLAP,  start_qn = b0 + 2.0, len_qn = 0.25, vel = 112 }
      -- Hi-hats con notas fantasma y roll de 32avos/tresillos al final de compases pares
      for s = 0, 7 do
        local pos = b0 + s * 0.5
        if s == 7 and (bar % 2 == 1) then
          -- Roll de tresillos de semicorchea en el ultimo medio tiempo
          for r = 0, 2 do
            notes[#notes + 1] = { pitch = CHH, start_qn = pos + r * (0.5 / 3), len_qn = 0.1, vel = 62 + r * 18 }
          end
        else
          notes[#notes + 1] = { pitch = CHH, start_qn = pos, len_qn = 0.15, vel = (s % 2 == 0) and 104 or 60 }
        end
      end
      notes[#notes + 1] = { pitch = OHH, start_qn = b0 + 1.5, len_qn = 0.35, vel = 82 }
    else
      -- Pop / Rock: Acentos en 2 y 4 (tiempos 1.0 y 3.0 en 0-based QN) + notas fantasma de caja
      for _, k_pos in ipairs({ 0.0, 2.0, 2.5 }) do
        notes[#notes + 1] = { pitch = KICK, start_qn = b0 + k_pos, len_qn = 0.25, vel = 120, humanize = false }
      end
      notes[#notes + 1] = { pitch = SNARE, start_qn = b0 + 1.0, len_qn = 0.25, vel = 118 }
      notes[#notes + 1] = { pitch = SNARE, start_qn = b0 + 3.0, len_qn = 0.25, vel = 122 }
      -- Notas fantasma (45-70)
      notes[#notes + 1] = { pitch = SNARE, start_qn = b0 + 1.75, len_qn = 0.15, vel = 56 }
      notes[#notes + 1] = { pitch = SNARE, start_qn = b0 + 3.75, len_qn = 0.15, vel = 52 }
      for s = 0, 7 do
        notes[#notes + 1] = { pitch = CHH, start_qn = b0 + s * 0.5, len_qn = 0.18, vel = (s % 2 == 0) and 105 or 66 }
      end
    end
  end

  local dropout_beats = tonumber(opts.dropout_last_beats) or 0
  local variation = tostring(opts.variation or "normal"):lower()
  if variation == "chorus" or variation == "hook" then
    for bar = 0, bars - 1 do
      local b0 = start_qn + bar * 4
      notes[#notes + 1] = { pitch = CLAP, start_qn = b0 + 1.0, len_qn = 0.2, vel = 96 }
      notes[#notes + 1] = { pitch = CLAP, start_qn = b0 + 3.0, len_qn = 0.2, vel = 102 }
      notes[#notes + 1] = { pitch = OHH,  start_qn = b0 + 1.5, len_qn = 0.3, vel = 76 }
    end
  end

  if dropout_beats > 0 then
    local cutoff_qn = start_qn + total_qn - dropout_beats
    local filtered = {}
    for _, n in ipairs(notes) do
      if (n.start_qn or 0) < cutoff_qn - 0.01 then
        filtered[#filtered + 1] = n
      end
    end
    notes = filtered
  end

  ProTools.insert_notes(take, notes, {
    vel_jitter = tonumber(opts.vel_jitter) or 5,
    timing_ms = tonumber(opts.timing_ms) or 10,
  })
  return item, take
end

-- -----------------------------------------------------------------------------
-- 3. PLUGINS FX Y AJUSTE DE PARAMETROS POR NOMBRE
-- -----------------------------------------------------------------------------
function ProTools.add_fx_by_name(track_ref, fx_name, opts)
  local tr = resolve_track(track_ref)
  if not tr then error("add_fx_by_name: pista no encontrada", 0) end
  opts = opts or {}
  -- instantiate: -1 siempre crea nueva instancia, 1 reutiliza si ya existe
  local instantiate = opts.reuse_existing and 1 or -1
  local fx_idx = reaper.TrackFX_AddByName(tr, tostring(fx_name), false, instantiate)
  if fx_idx < 0 then
    -- Segundo intento eliminando prefijo de formato si el nombre completo no coincidiera
    local bare = tostring(fx_name):gsub("^[^:]+:%s*", "")
    if bare ~= fx_name then
      fx_idx = reaper.TrackFX_AddByName(tr, bare, false, instantiate)
    end
  end
  if fx_idx < 0 and not opts.optional then
    error("No se pudo insertar el plugin '" .. tostring(fx_name) .. "'", 0)
  end
  return fx_idx
end

-- Inserta el mejor plugin disponible en Linux segun la topologia del Manual
-- (prioriza VST3/LV2/CLAP instalados y respalda con Cockos/ReEQ)
function ProTools.add_best_fx_for_role(track_ref, role, opts)
  opts = opts or {}
  local candidates = (ProContext and ProContext.get_best_plugins_for_role)
    and ProContext.get_best_plugins_for_role(role)
    or { "VST: ReaEQ (Cockos)" }
  for _, name in ipairs(candidates) do
    local fx_idx = ProTools.add_fx_by_name(track_ref, name, {
      reuse_existing = opts.reuse_existing,
      optional = true,
    })
    if fx_idx and fx_idx >= 0 then
      return fx_idx, name
    end
  end
  error("No se encontro ningun plugin disponible para el rol: " .. tostring(role), 0)
end

function ProTools.get_fx_params(track_ref, fx_idx)
  local tr = resolve_track(track_ref)
  if not tr then return {} end
  local count = reaper.TrackFX_GetNumParams(tr, fx_idx) or 0
  local out = {}
  for p = 0, count - 1 do
    local _, pname = reaper.TrackFX_GetParamName(tr, fx_idx, p, "")
    local norm = reaper.TrackFX_GetParamNormalized(tr, fx_idx, p) or 0
    local _, fmt = reaper.TrackFX_GetFormattedParamValue(tr, fx_idx, p, "")
    out[#out + 1] = { idx = p, name = pname, norm = norm, formatted = fmt }
  end
  return out
end

-- Tabla de alias comunes para busqueda flexible de parametros FX (VST3 / LV2 / CLAP / Cockos)
local FX_PARAM_ALIAS_GROUPS = {
  { "thresh", "threshold", "thr", "trig", "trigger" },
  { "freq", "frequency", "cutoff", "hz", "fc", "center freq", "centre freq" },
  { "ratio", "rat", "slope", "comp ratio" },
  { "attack", "att", "atk", "attack time" },
  { "release", "rel", "release time" },
  { "gain", "makeup", "make up", "makeup gain", "output", "output gain", "out gain", "out", "trim", "boost", "level" },
  { "ceiling", "ceil", "out ceiling", "output ceiling", "max output", "true peak", "limit", "out level" },
  { "wet", "mix", "dry/wet", "dry wet", "wet/dry", "blend", "balance", "wet gain", "wet level" },
  { "dry", "dry gain", "dry level", "dry mix" },
  { "q", "bandwidth", "bw", "resonance", "res", "oct", "width" },
  { "knee", "soft knee", "knee size" },
  { "drive", "sat", "saturation", "input", "in gain", "input gain", "clip", "amount", "warmth", "grit", "preamp" },
  { "detector", "detector input", "signin", "sign in", "sidechain", "sc input", "ext sc", "aux", "key input", "key" },
  { "hpf", "hp", "high pass", "highpass", "low cut", "lowcut", "lo cut", "sub cut", "low-cut", "high-pass" },
  { "lpf", "lp", "low pass", "lowpass", "high cut", "highcut", "hi cut", "high-cut", "low-pass" },
  { "predelay", "pre-delay", "pre delay", "pre dly" },
  { "size", "room", "room size", "decay", "decay time", "reverb time", "rt60", "time", "length" },
  { "feedback", "fb", "regen", "regeneration", "repeats" },
  { "oversampling", "oversample", "os", "isp" },
  { "monomaker", "mono maker", "mono freq", "low mono", "bass mono", "mono bass" },
  { "stereo", "stereo width", "side gain", "spread", "imager", "image" },
  { "range", "max reduction", "max gr", "depth", "reduction" },
  { "rms", "rms size", "rms window" },
  { "auto", "auto release", "auto makeup", "auto make-up", "auto-release" },
}

local function normalize_param_token(s)
  local low = tostring(s or ""):lower()
  low = low:gsub("[%-%_/%.%:%,%(%)%[%]%+]", " ")
  low = low:gsub("%s+", " "):match("^%s*(.-)%s*$")
  return low or ""
end

local function expand_param_aliases(query)
  local norm_q = normalize_param_token(query)
  local list = { norm_q }
  local seen = { [norm_q] = true }
  if norm_q == "" then return list end

  for _, group in ipairs(FX_PARAM_ALIAS_GROUPS) do
    local matched = false
    for _, term in ipairs(group) do
      local nt = normalize_param_token(term)
      if nt == norm_q then
        matched = true
        break
      end
    end
    if matched then
      for _, term in ipairs(group) do
        local nt = normalize_param_token(term)
        if nt ~= "" and not seen[nt] then
          seen[nt] = true
          list[#list + 1] = nt
        end
      end
    end
  end
  return list
end

local function token_word_match(haystack, needle)
  if needle == "" then return false end
  if haystack == needle then return true end
  local padded = " " .. haystack .. " "
  return padded:find(" " .. needle .. " ", 1, true) ~= nil
end

-- Busca el mejor indice de parametro usando coincidencia exacta, palabra completa,
-- subcadena y tabla de alias comunes (thresh/threshold, freq/frequency, att/attack, etc.)
function ProTools.find_fx_param(track_ref, fx_idx, param_query)
  local tr = resolve_track(track_ref)
  if not tr then return nil, nil end
  local count = reaper.TrackFX_GetNumParams(tr, fx_idx) or 0
  if count <= 0 then return nil, nil end

  local norm_q = normalize_param_token(param_query)
  if norm_q == "" then return nil, nil end
  local aliases = expand_param_aliases(norm_q)

  local params = {}
  for p = 0, count - 1 do
    local _, raw_name = reaper.TrackFX_GetParamName(tr, fx_idx, p, "")
    params[#params + 1] = {
      idx = p,
      raw = raw_name or "",
      norm = normalize_param_token(raw_name),
    }
  end

  -- Nivel 1: Coincidencia exacta con la consulta original
  for _, item in ipairs(params) do
    if item.norm == norm_q then return item.idx, item.raw end
  end

  -- Nivel 2: Coincidencia exacta con alguno de los alias del grupo
  for ai = 2, #aliases do
    local al = aliases[ai]
    for _, item in ipairs(params) do
      if item.norm == al then return item.idx, item.raw end
    end
  end

  -- Nivel 3: Palabra completa con la consulta original (prefiriendo nombre mas corto/especifico)
  local best_idx, best_raw, best_len = nil, nil, 9999
  for _, item in ipairs(params) do
    if token_word_match(item.norm, norm_q) and #item.norm < best_len then
      best_idx, best_raw, best_len = item.idx, item.raw, #item.norm
    end
  end
  if best_idx then return best_idx, best_raw end

  -- Nivel 4: Subcadena con la consulta original (solo si tiene >= 2 caracteres)
  if #norm_q >= 2 then
    for _, item in ipairs(params) do
      if item.norm:find(norm_q, 1, true) and #item.norm < best_len then
        best_idx, best_raw, best_len = item.idx, item.raw, #item.norm
      end
    end
    if best_idx then return best_idx, best_raw end
  end

  -- Nivel 5: Palabra completa o subcadena con alias del grupo
  for ai = 2, #aliases do
    local al = aliases[ai]
    for _, item in ipairs(params) do
      local hit = token_word_match(item.norm, al) or (#al >= 3 and item.norm:find(al, 1, true) ~= nil)
      if hit and #item.norm < best_len then
        best_idx, best_raw, best_len = item.idx, item.raw, #item.norm
      end
    end
    if best_idx then return best_idx, best_raw end
  end

  return nil, nil
end

-- Busca un parametro por nombre/alias y aplica TrackFX_SetParamNormalized (0..1)
function ProTools.set_fx_param_by_name(track_ref, fx_idx, param_query, norm_value)
  local tr = resolve_track(track_ref)
  if not tr then return false, "Pista no encontrada" end
  local best_idx, matched_name = ProTools.find_fx_param(tr, fx_idx, param_query)
  if not best_idx then
    return false, "Parametro no encontrado: " .. tostring(param_query)
  end

  local clamped = math.max(0.0, math.min(1.0, tonumber(norm_value) or 0.0))
  reaper.TrackFX_SetParamNormalized(tr, fx_idx, best_idx, clamped)
  local _, fmt = reaper.TrackFX_GetFormattedParamValue(tr, fx_idx, best_idx, "")
  return true, best_idx, fmt, matched_name
end

-- -----------------------------------------------------------------------------
-- 4. EDICION DE AUDIO VOCAL (Silencios, Respiraciones y Clip Gain via D_VOL)
-- -----------------------------------------------------------------------------
-- Mide la envolvente RMS real de un MediaItem usando AudioAccessor
function ProTools.analyze_item_rms_envelope(item, window_ms)
  if not item then return nil end
  local take = reaper.GetActiveTake(item)
  if not take or reaper.TakeIsMIDI(take) then return nil end

  local src = reaper.GetMediaItemTake_Source(take)
  local sr = src and reaper.GetMediaSourceSampleRate(src) or 48000
  if sr <= 0 then sr = 48000 end
  local ch = src and reaper.GetMediaSourceNumChannels(src) or 1
  if ch <= 0 then ch = 1 end

  local item_len = reaper.GetMediaItemInfo_Value(item, "D_LENGTH") or 0
  if item_len <= 0.02 then return nil end

  local win_sec = math.max(0.015, (tonumber(window_ms) or 40) / 1000.0)
  local samples_per_win = math.max(64, math.floor(sr * win_sec))
  local accessor = reaper.CreateTakeAudioAccessor(take)
  if not accessor then return nil end

  local buf = reaper.new_array(samples_per_win * ch)
  local frames = {}
  local t = 0.0
  local total_sq, total_n = 0.0, 0

  while t < item_len do
    buf.clear()
    local ret = reaper.GetAudioAccessorSamples(accessor, sr, ch, t, samples_per_win, buf)
    if ret > 0 then
      local sum_sq = 0.0
      local peak = 0.0
      local n = samples_per_win * ch
      for i = 1, n do
        local v = buf[i]
        local av = math.abs(v)
        if av > peak then peak = av end
        sum_sq = sum_sq + v * v
      end
      local rms = math.sqrt(sum_sq / math.max(1, n))
      total_sq = total_sq + sum_sq
      total_n = total_n + n
      frames[#frames + 1] = {
        time = t,
        rms_db = lin_to_db(rms),
        peak_db = lin_to_db(peak),
      }
    end
    t = t + win_sec
  end

  reaper.DestroyAudioAccessor(accessor)
  local overall_rms_db = total_n > 0 and lin_to_db(math.sqrt(total_sq / total_n)) or -120.0
  return {
    item_pos = reaper.GetMediaItemInfo_Value(item, "D_POSITION"),
    item_len = item_len,
    win_sec = win_sec,
    overall_rms_db = overall_rms_db,
    frames = frames,
  }
end

-- Divide items de audio por frases/silencios y limpia ruido de fondo (Paso 1 Cadena Vocal)
function ProTools.split_audio_by_silence(track_ref, opts)
  local tr = resolve_track(track_ref)
  if not tr then error("split_audio_by_silence: pista no encontrada", 0) end
  opts = opts or {}
  local thresh_db   = tonumber(opts.threshold_db) or -42.0
  local min_sil_sec = tonumber(opts.min_silence_sec) or 0.22
  local pad_sec     = tonumber(opts.pad_sec) or 0.04
  local fade_sec    = tonumber(opts.fade_sec) or 0.015
  local delete_sil  = opts.delete_silence ~= false

  -- Capturar items originales antes de dividir
  local orig_items = {}
  for i = 0, reaper.CountTrackMediaItems(tr) - 1 do
    orig_items[#orig_items + 1] = reaper.GetTrackMediaItem(tr, i)
  end

  local split_count = 0
  local removed_count = 0

  for _, item in ipairs(orig_items) do
    local env = ProTools.analyze_item_rms_envelope(item, 30)
    if env and #env.frames > 0 then
      -- Identificar regiones activas vs silencio
      local cut_points = {}
      local in_silence = env.frames[1].rms_db < thresh_db
      local sil_start = in_silence and env.frames[1].time or nil

      for idx, fr in ipairs(env.frames) do
        local is_sil = fr.rms_db < thresh_db
        if is_sil and not in_silence then
          in_silence = true
          sil_start = fr.time
        elseif (not is_sil) and in_silence then
          in_silence = false
          local sil_dur = fr.time - (sil_start or fr.time)
          if sil_dur >= min_sil_sec then
            local c1 = env.item_pos + math.max(0, (sil_start or 0) + pad_sec)
            local c2 = env.item_pos + math.max(0, fr.time - pad_sec)
            if c1 > env.item_pos + 0.02 and c1 < env.item_pos + env.item_len - 0.02 then
              cut_points[#cut_points + 1] = c1
            end
            if c2 > c1 + 0.05 and c2 < env.item_pos + env.item_len - 0.02 then
              cut_points[#cut_points + 1] = c2
            end
          end
        end
      end

      -- Ejecutar cortes de derecha a izquierda
      table.sort(cut_points, function(a, b) return a > b end)
      for _, cp in ipairs(cut_points) do
        local right = reaper.SplitMediaItem(item, cp)
        if right then split_count = split_count + 1 end
      end
    end
  end

  -- Evaluar segmentos resultantes: borrar/mutear silencios y aplicar micro-fades
  local to_delete = {}
  for i = 0, reaper.CountTrackMediaItems(tr) - 1 do
    local it = reaper.GetTrackMediaItem(tr, i)
    local env = ProTools.analyze_item_rms_envelope(it, 40)
    if env then
      local max_rms = -120.0
      for _, fr in ipairs(env.frames) do
        if fr.rms_db > max_rms then max_rms = fr.rms_db end
      end
      if max_rms < thresh_db then
        if delete_sil then
          to_delete[#to_delete + 1] = it
        else
          reaper.SetMediaItemInfo_Value(it, "B_MUTE", 1)
        end
      else
        reaper.SetMediaItemInfo_Value(it, "D_FADEINLEN", fade_sec)
        reaper.SetMediaItemInfo_Value(it, "D_FADEOUTLEN", fade_sec)
      end
    end
  end
  for _, it in ipairs(to_delete) do
    reaper.DeleteTrackMediaItem(tr, it)
    removed_count = removed_count + 1
  end

  return { splits = split_count, removed_silences = removed_count }
end

-- Atenua respiraciones (segmentos cortos de nivel intermedio entre frases)
function ProTools.attenuate_breaths(track_ref, opts)
  local tr = resolve_track(track_ref)
  if not tr then error("attenuate_breaths: pista no encontrada", 0) end
  opts = opts or {}
  local min_db    = tonumber(opts.min_db) or -44.0
  local max_db    = tonumber(opts.max_db) or -24.0
  local max_dur   = tonumber(opts.max_duration_sec) or 0.65
  local cut_db    = tonumber(opts.attenuation_db) or -10.0

  local attenuated = 0
  for i = 0, reaper.CountTrackMediaItems(tr) - 1 do
    local it = reaper.GetTrackMediaItem(tr, i)
    local len = reaper.GetMediaItemInfo_Value(it, "D_LENGTH") or 0
    if len > 0.05 and len <= max_dur then
      local env = ProTools.analyze_item_rms_envelope(it, 30)
      if env and env.overall_rms_db >= min_db and env.overall_rms_db <= max_db then
        local cur_vol = reaper.GetMediaItemInfo_Value(it, "D_VOL") or 1.0
        reaper.SetMediaItemInfo_Value(it, "D_VOL", cur_vol * db_to_lin(cut_db))
        reaper.SetMediaItemInfo_Value(it, "D_FADEINLEN", 0.02)
        reaper.SetMediaItemInfo_Value(it, "D_FADEOUTLEN", 0.02)
        attenuated = attenuated + 1
      end
    end
  end
  return { attenuated_breaths = attenuated }
end

-- Nivelacion de Clip Gain (D_VOL) por frase/item vocal antes de la compresion
function ProTools.level_vocal_clip_gain(track_ref, opts)
  local tr = resolve_track(track_ref)
  if not tr then error("level_vocal_clip_gain: pista no encontrada", 0) end
  opts = opts or {}
  local target_rms_db = tonumber(opts.target_rms_db) or -18.0
  local max_boost_db  = tonumber(opts.max_boost_db) or 8.0
  local max_cut_db    = tonumber(opts.max_cut_db) or 10.0
  local min_active_db = tonumber(opts.min_active_db) or -38.0

  local leveled = 0
  for i = 0, reaper.CountTrackMediaItems(tr) - 1 do
    local it = reaper.GetTrackMediaItem(tr, i)
    if reaper.GetMediaItemInfo_Value(it, "B_MUTE") == 0 then
      local env = ProTools.analyze_item_rms_envelope(it, 40)
      if env and env.overall_rms_db > min_active_db then
        local cur_vol = reaper.GetMediaItemInfo_Value(it, "D_VOL") or 1.0
        local cur_vol_db = lin_to_db(cur_vol)
        local effective_rms = env.overall_rms_db + cur_vol_db
        local delta = target_rms_db - effective_rms
        delta = math.max(-max_cut_db, math.min(max_boost_db, delta))
        local new_vol = db_to_lin(cur_vol_db + delta)
        reaper.SetMediaItemInfo_Value(it, "D_VOL", new_vol)
        reaper.SetMediaItemInfo_Value(it, "D_FADEINLEN", 0.012)
        reaper.SetMediaItemInfo_Value(it, "D_FADEOUTLEN", 0.012)
        leveled = leveled + 1
      end
    end
  end
  return { leveled_items = leveled, target_rms_db = target_rms_db }
end

-- -----------------------------------------------------------------------------
-- 5. ENVIOS, REVERB CON SIDECHAIN (200 Hz-6 kHz) Y DELAY AUTOMATIZADO
-- -----------------------------------------------------------------------------
function ProTools.create_send(src_ref, dst_ref, opts)
  local src = resolve_track(src_ref)
  local dst = resolve_track(dst_ref)
  if not src or not dst then error("create_send: pista origen o destino no encontrada", 0) end
  opts = opts or {}
  local sidx = reaper.CreateTrackSend(src, dst)
  if sidx < 0 then error("create_send: fallo al crear envio", 0) end
  if opts.vol_db ~= nil then
    reaper.SetTrackSendInfo_Value(src, 0, sidx, "D_VOL", db_to_lin(opts.vol_db))
  end
  if opts.pan ~= nil then
    reaper.SetTrackSendInfo_Value(src, 0, sidx, "D_PAN", math.max(-1, math.min(1, tonumber(opts.pan) or 0)))
  end
  if opts.mode ~= nil then
    -- 0=Post-Fader, 1=Pre-FX, 3=Pre-Fader (Post-FX)
    reaper.SetTrackSendInfo_Value(src, 0, sidx, "I_SENDMODE", math.floor(tonumber(opts.mode) or 0))
  end
  if opts.src_chan ~= nil then
    reaper.SetTrackSendInfo_Value(src, 0, sidx, "I_SRCCHAN", math.floor(tonumber(opts.src_chan) or 0))
  end
  if opts.dst_chan ~= nil then
    -- 0=1/2, 2=3/4 (sidechain)
    reaper.SetTrackSendInfo_Value(src, 0, sidx, "I_DSTCHAN", math.floor(tonumber(opts.dst_chan) or 0))
  end
  return sidx
end

-- Helper interno: reutiliza envio existente entre src y dst con el mismo dst_chan o crea uno nuevo
local function find_or_create_send(src, dst, opts)
  opts = opts or {}
  local target_dst_chan = math.floor(tonumber(opts.dst_chan) or 0)
  local num_sends = reaper.GetTrackNumSends(src, 0) or 0
  local sidx = nil
  for i = 0, num_sends - 1 do
    local d = reaper.GetTrackSendInfo_Value(src, 0, i, "P_DESTTRACK")
    local dc = math.floor(reaper.GetTrackSendInfo_Value(src, 0, i, "I_DSTCHAN") or 0)
    if type(d) == "userdata" and d == dst and dc == target_dst_chan then
      sidx = i
      break
    end
  end
  if sidx == nil then
    sidx = reaper.CreateTrackSend(src, dst)
    if sidx < 0 then error("create_send: fallo al crear envio", 0) end
  end
  if opts.vol_db ~= nil then
    reaper.SetTrackSendInfo_Value(src, 0, sidx, "D_VOL", db_to_lin(opts.vol_db))
  end
  if opts.pan ~= nil then
    reaper.SetTrackSendInfo_Value(src, 0, sidx, "D_PAN", math.max(-1, math.min(1, tonumber(opts.pan) or 0)))
  end
  if opts.mode ~= nil then
    reaper.SetTrackSendInfo_Value(src, 0, sidx, "I_SENDMODE", math.floor(tonumber(opts.mode) or 0))
  end
  if opts.src_chan ~= nil then
    reaper.SetTrackSendInfo_Value(src, 0, sidx, "I_SRCCHAN", math.floor(tonumber(opts.src_chan) or 0))
  end
  reaper.SetTrackSendInfo_Value(src, 0, sidx, "I_DSTCHAN", target_dst_chan)
  if opts.disable_midi then
    reaper.SetTrackSendInfo_Value(src, 0, sidx, "I_MIDIFLAGS", 31)
  end
  return sidx
end

-- Helper interno: selecciona Auxiliary Input L+R (canales 3/4) en ReaComp (param 8 = SignIn)
local function set_reacomp_detector_aux_lr(track, fx_idx)
  local det_idx = ProTools.find_fx_param(track, fx_idx, "signin")
    or ProTools.find_fx_param(track, fx_idx, "detector")
    or 8
  -- Barrer valores normalizados discretos buscando texto "Auxiliary" / "3/4"
  for step = 0, 20 do
    local norm = step / 20.0
    reaper.TrackFX_SetParamNormalized(track, fx_idx, det_idx, norm)
    local _, fmt = reaper.TrackFX_GetFormattedParamValue(track, fx_idx, det_idx, "")
    local fl = tostring(fmt or ""):lower()
    if fl:find("aux", 1, true) and (fl:find("l+r", 1, true) or fl:find("stereo", 1, true) or fl:find("3/4", 1, true) or fl:find("input", 1, true)) then
      return true, fmt
    end
  end
  -- Respaldo verificado de ReaComp (SignIn param 8: 1.0 = Auxiliary Input L+R)
  reaper.TrackFX_SetParamNormalized(track, fx_idx, det_idx, 1.0)
  return true
end

-- Paso 5 Cadena Vocal: Bus de Reverb filtrado (200 Hz-6 kHz) + Compresor Sidechain 3/4
-- Configura automaticamente I_NCHAN = 4 y envio sidechain a canales 3/4 (I_DSTCHAN = 2)
function ProTools.setup_sidechain_reverb_bus(vocal_ref, opts)
  local vocal = resolve_track(vocal_ref)
  if not vocal then error("setup_sidechain_reverb_bus: pista vocal no encontrada", 0) end
  opts = opts or {}
  local bus_name = opts.bus_name or "FX - Vocal Reverb SC"
  local bus = ProTools.create_track(bus_name, {
    reuse_existing = true,
    color = "#06B6D4",
    vol_db = tonumber(opts.return_db) or -8.0,
  })
  -- Configurar automaticamente 4 canales en el bus para recibir Sidechain en 3/4
  local cur_ch = reaper.GetMediaTrackInfo_Value(bus, "I_NCHAN") or 2
  if cur_ch < 4 then
    reaper.SetMediaTrackInfo_Value(bus, "I_NCHAN", 4)
  end

  -- 1. Reverb (100% wet, 0% dry)
  local rev_idx = ProTools.add_best_fx_for_role(bus, "reverb", { reuse_existing = true })
  ProTools.set_fx_param_by_name(bus, rev_idx, "dry", 0.0)
  ProTools.set_fx_param_by_name(bus, rev_idx, "wet", 1.0)
  ProTools.set_fx_param_by_name(bus, rev_idx, "mix", 1.0)

  -- 2. EQ paso banda (Manual Integral: filtrar cola de reverb entre 200 Hz y 6 kHz)
  -- Escalas verificadas de ReaEQ: 0.2344 ~= 200 Hz (Band 1 param 0), 0.7695 ~= 6 kHz (Band 4 param 9)
  local eq_idx = ProTools.add_fx_by_name(bus, "VST: ReaEQ (Cockos)", { reuse_existing = true, optional = true })
  if eq_idx and eq_idx >= 0 then
    local ok_hp = pcall(reaper.TrackFX_SetNamedConfigParm, bus, eq_idx, "BANDTYPE0", "4")
    pcall(reaper.TrackFX_SetNamedConfigParm, bus, eq_idx, "BANDENABLED0", "1")
    reaper.TrackFX_SetParamNormalized(bus, eq_idx, 0, 0.2344) -- 200 Hz
    if not ok_hp then
      reaper.TrackFX_SetParamNormalized(bus, eq_idx, 1, 0.1250) -- -12 dB shelf si no soportara BANDTYPE
    end
    local ok_lp = pcall(reaper.TrackFX_SetNamedConfigParm, bus, eq_idx, "BANDTYPE3", "3")
    pcall(reaper.TrackFX_SetNamedConfigParm, bus, eq_idx, "BANDENABLED3", "1")
    reaper.TrackFX_SetParamNormalized(bus, eq_idx, 9, 0.7695) -- 6 kHz
    if not ok_lp then
      reaper.TrackFX_SetParamNormalized(bus, eq_idx, 10, 0.1250) -- -12 dB shelf si no soportara BANDTYPE
    end
  end

  -- 3. Compresor Sidechain (ReaComp escuchando Auxiliary Input L+R = canales 3/4)
  -- Escalas verificadas de ReaComp: Threshold lineal (10^(-24/20)=0.0631), Ratio (4-1)/99=0.0303, Attack 5ms=0.01, Release ~175ms=0.035
  local sc_idx = ProTools.add_fx_by_name(bus, "VST: ReaComp (Cockos)", { reuse_existing = true })
  set_reacomp_detector_aux_lr(bus, sc_idx)
  reaper.TrackFX_SetParam(bus, sc_idx, 0, db_to_lin(-24.0))    -- Threshold -24 dBFS
  reaper.TrackFX_SetParamNormalized(bus, sc_idx, 1, 0.030303)  -- Ratio 4:1
  reaper.TrackFX_SetParamNormalized(bus, sc_idx, 2, 0.01)      -- Attack ~5 ms
  reaper.TrackFX_SetParamNormalized(bus, sc_idx, 3, 0.035)     -- Release ~175 ms

  -- Envio principal de audio a la reverb (canales 1/2 -> 1/2, I_DSTCHAN = 0)
  local audio_send = find_or_create_send(vocal, bus, {
    vol_db = tonumber(opts.send_db) or -6.0,
    mode = 0,       -- Post-Fader
    src_chan = 0,   -- 1/2
    dst_chan = 0,   -- 1/2
    disable_midi = true,
  })
  -- Envio Sidechain desde la voz seca (canales 1/2 -> 3/4, I_DSTCHAN = 2, Pre-Fader)
  local sc_send = find_or_create_send(vocal, bus, {
    vol_db = 0.0,
    mode = 3,       -- Pre-Fader (Post-FX)
    src_chan = 0,   -- 1/2
    dst_chan = 2,   -- canales 3/4 (sidechain)
    disable_midi = true,
  })

  return {
    bus = bus,
    nchan = 4,
    audio_send = audio_send,
    sidechain_send = sc_send,
    sidechain_dst_chan = 2,
  }
end

-- Paso 5 Cadena Vocal: Bus de Delay con automatizacion en finales de frase
function ProTools.setup_vocal_delay_bus(vocal_ref, opts)
  local vocal = resolve_track(vocal_ref)
  if not vocal then error("setup_vocal_delay_bus: pista vocal no encontrada", 0) end
  opts = opts or {}
  local bus_name = opts.bus_name or "FX - Vocal Delay"
  local bus = ProTools.create_track(bus_name, {
    reuse_existing = true,
    color = "#F59E0B",
    vol_db = tonumber(opts.return_db) or -6.0,
  })

  local dly_idx = ProTools.add_best_fx_for_role(bus, "delay", { reuse_existing = true })
  ProTools.set_fx_param_by_name(bus, dly_idx, "dry", 0.0)
  ProTools.set_fx_param_by_name(bus, dly_idx, "wet", 1.0)
  ProTools.set_fx_param_by_name(bus, dly_idx, "mix", 1.0)

  local sidx = ProTools.create_send(vocal, bus, {
    vol_db = 0.0,
    mode = 0,
    src_chan = 0,
    dst_chan = 0,
  })

  -- Automatizar el envio solo en el final de cada item/frase vocal
  local env = reaper.GetTrackSendInfo_Value(vocal, 0, sidx, "P_ENV:<VOLENV")
  if type(env) ~= "userdata" and reaper.BR_GetMediaTrackSendInfo_Envelope then
    env = reaper.BR_GetMediaTrackSendInfo_Envelope(vocal, 0, sidx, 0)
  end
  local throws = 0
  if type(env) == "userdata" then
    local throw_len = tonumber(opts.throw_sec) or 0.45
    local send_peak_lin = db_to_lin(tonumber(opts.throw_db) or -3.0)
    -- Base en silencio (0.0)
    reaper.InsertEnvelopePoint(env, 0.0, 0.0, 0, 0, false, true)
    for i = 0, reaper.CountTrackMediaItems(vocal) - 1 do
      local it = reaper.GetTrackMediaItem(vocal, i)
      local pos = reaper.GetMediaItemInfo_Value(it, "D_POSITION")
      local len = reaper.GetMediaItemInfo_Value(it, "D_LENGTH")
      if len > 0.6 then
        local t_end = pos + len
        local t_in  = math.max(pos, t_end - throw_len)
        reaper.InsertEnvelopePoint(env, math.max(0, t_in - 0.04), 0.0, 0, 0, false, true)
        reaper.InsertEnvelopePoint(env, t_in, send_peak_lin, 0, 0, false, true)
        reaper.InsertEnvelopePoint(env, t_end, send_peak_lin, 0, 0, false, true)
        reaper.InsertEnvelopePoint(env, t_end + 0.08, 0.0, 0, 0, false, true)
        throws = throws + 1
      end
    end
    reaper.Envelope_SortPoints(env)
  end

  return { bus = bus, send_idx = sidx, automated_throws = throws }
end

-- -----------------------------------------------------------------------------
-- 5B. ESTRUCTURA DE CANCION COMPLETA, MELODIA, FILLS Y DISENO SONORO / PRESETS
-- -----------------------------------------------------------------------------

-- Crea regiones coloreadas en REAPER para estructurar una instrumental completa
-- sections = { { name = "Intro", start_bar = 1, bars = 4, color = "#64748B" }, ... }
function ProTools.create_section_regions(sections, beats_per_bar)
  beats_per_bar = tonumber(beats_per_bar) or 4
  local created = 0
  for _, sec in ipairs(sections or {}) do
    local start_bar = math.max(1, math.floor(tonumber(sec.start_bar) or 1))
    local bars      = math.max(1, math.floor(tonumber(sec.bars) or 4))
    local start_qn  = (start_bar - 1) * beats_per_bar
    local end_qn    = start_qn + bars * beats_per_bar
    local t0 = reaper.TimeMap2_QNToTime(0, start_qn)
    local t1 = reaper.TimeMap2_QNToTime(0, end_qn)
    local col = 0
    if type(sec.color) == "string" then
      local hex = sec.color:gsub("^#", "")
      if #hex == 6 then
        local r = tonumber(hex:sub(1, 2), 16) or 100
        local g = tonumber(hex:sub(3, 4), 16) or 120
        local b = tonumber(hex:sub(5, 6), 16) or 200
        col = reaper.ColorToNative(r, g, b) | 0x1000000
      end
    end
    reaper.AddProjectMarker2(0, true, t0, t1, tostring(sec.name or ("Seccion " .. tostring(created + 1))), -1, col)
    created = created + 1
  end
  reaper.UpdateTimeline()
  return created
end

-- Carga un preset por nombre exacto o indice numerico SIN iterar presets
-- (iterar TrackFX_SetPresetByIndex en bucle bloquea el hilo principal de REAPER en VST3 pesados)
function ProTools.select_preset(track_ref, fx_idx, name_or_index)
  local tr = resolve_track(track_ref)
  if not tr or not fx_idx or fx_idx < 0 then return false, "" end
  if type(name_or_index) == "number" then
    local ok = reaper.TrackFX_SetPresetByIndex(tr, fx_idx, math.floor(name_or_index))
    local _, pname = reaper.TrackFX_GetPreset(tr, fx_idx, "")
    return ok == true, pname or ""
  end
  local q = tostring(name_or_index or ""):match("^%s*(.-)%s*$")
  if q == "" then return false, "" end
  if reaper.TrackFX_SetPreset(tr, fx_idx, q) then
    local _, pname = reaper.TrackFX_GetPreset(tr, fx_idx, "")
    return true, pname or q
  end
  return false, ""
end

-- Mapa rapido de parametros en una sola pasada (evita miles de llamadas repetidas)
local function build_param_lookup(tr, fx_idx)
  local exact = {}
  local list = {}
  local count = reaper.TrackFX_GetNumParams(tr, fx_idx) or 0
  for p = 0, count - 1 do
    local _, raw = reaper.TrackFX_GetParamName(tr, fx_idx, p, "")
    local clean = tostring(raw or ""):match("^%s*(.-)%s*$")
    local low = clean:lower()
    if low ~= "" then
      if not exact[low] then exact[low] = p end
      list[#list + 1] = { idx = p, low = low }
    end
  end
  local function set_first(names, val)
    if val == nil then return false end
    local v = math.max(0.0, math.min(1.0, tonumber(val) or 0.0))
    for _, n in ipairs(names) do
      local q = tostring(n):lower()
      if exact[q] ~= nil then
        reaper.TrackFX_SetParamNormalized(tr, fx_idx, exact[q], v)
        return true
      end
    end
    for _, n in ipairs(names) do
      local q = tostring(n):lower()
      for _, item in ipairs(list) do
        if item.low:find(q, 1, true) then
          reaper.TrackFX_SetParamNormalized(tr, fx_idx, item.idx, v)
          return true
        end
      end
    end
    return false
  end
  return set_first
end

-- Motor de diseno sonoro desde cero sobre los parametros reales de OB-Xd, Surge XT, Dexed y ReaSynth
function ProTools.design_synth_patch(track_ref, fx_idx, spec)
  local tr = resolve_track(track_ref)
  if not tr or not fx_idx or fx_idx < 0 then return false end
  spec = spec or {}
  local set_first = build_param_lookup(tr, fx_idx)

  -- 1. Osciladores y forma de onda
  local wf = tostring(spec.waveform or ""):lower()
  if wf == "saw" or wf == "detuned_saw" then
    set_first({ "osc1saw" }, 1.0)
    set_first({ "osc1pulse" }, 0.0)
    set_first({ "osc2saw" }, 1.0)
    set_first({ "osc2pulse" }, 0.0)
    set_first({ "osc1mix", "a mixer osc 1" }, 0.85)
    set_first({ "osc2mix", "a mixer osc 2" }, wf == "detuned_saw" and 0.78 or 0.45)
  elseif wf == "pulse" or wf == "warm_square" then
    set_first({ "osc1saw" }, 0.0)
    set_first({ "osc1pulse" }, 1.0)
    set_first({ "osc2saw" }, 0.0)
    set_first({ "osc2pulse" }, 1.0)
    set_first({ "pulsewidth", "a osc 1 width" }, spec.pulse_width or 0.42)
    set_first({ "osc1mix", "a mixer osc 1" }, 0.85)
    set_first({ "osc2mix", "a mixer osc 2" }, 0.65)
  elseif wf == "sub_sine" then
    set_first({ "osc1saw" }, 0.0)
    set_first({ "osc1pulse" }, 1.0)
    set_first({ "osc2saw" }, 0.0)
    set_first({ "osc2pulse" }, 0.0)
    set_first({ "osc1mix", "a mixer osc 1" }, 0.92)
    set_first({ "osc2mix", "a mixer osc 2" }, 0.0)
    set_first({ "a mixer sub" }, 0.85)
  end

  -- NOTA CRITICA DE AFINACION EN OB-XD:
  -- Oscillator2detune es bipolar (0.50 = afinado exacto). Solo aplicar micro-detune sutil
  -- alrededor de 0.50 (0.50..0.52) para calor analogico SIN desafinar nunca las notas.
  if spec.detune ~= nil then
    local det = math.max(0.0, math.min(0.04, tonumber(spec.detune) or 0.0))
    set_first({ "oscillator2detune" }, 0.50 + det)
    set_first({ "voicedetune" }, det * 2.0)
  end
  if spec.pulse_width ~= nil then
    set_first({ "pulsewidth", "a osc 1 width", "width" }, spec.pulse_width)
  end
  if spec.sub_level ~= nil then
    set_first({ "a mixer sub", "sub" }, spec.sub_level)
  end
  if spec.noise_level ~= nil then
    set_first({ "noisemix", "a mixer noise", "noise" }, spec.noise_level)
  end
  if spec.unison ~= nil then
    set_first({ "unison" }, spec.unison and 1.0 or 0.0)
  end
  if spec.portamento ~= nil then
    set_first({ "portamento", "a portamento", "glide" }, spec.portamento)
  end

  -- 2. Filtro y caracter analogico
  if spec.cutoff ~= nil then
    set_first({ "cutoff", "a filter 1 cutoff", "filter cutoff", "freq" }, spec.cutoff)
  end
  if spec.resonance ~= nil then
    set_first({ "resonance", "a filter 1 resonance", "res" }, spec.resonance)
  end
  if spec.filter_env ~= nil then
    set_first({ "filterenvamount", "a filter 1 env", "feg", "filter env" }, spec.filter_env)
  end
  if spec.filter_warm ~= nil then
    set_first({ "filter_warm", "warm" }, spec.filter_warm and 1.0 or 0.0)
  end
  if spec.four_pole ~= nil then
    set_first({ "fourpole" }, spec.four_pole and 1.0 or 0.0)
  end
  if spec.brightness ~= nil then
    set_first({ "brightness", "tone" }, spec.brightness)
  end

  -- 3. Envolvente de filtro
  if spec.f_attack ~= nil then set_first({ "filterattack", "a filter eg attack" }, spec.f_attack) end
  if spec.f_decay ~= nil then set_first({ "filterdecay", "a filter eg decay" }, spec.f_decay) end
  if spec.f_sustain ~= nil then set_first({ "filtersustain", "a filter eg sustain" }, spec.f_sustain) end
  if spec.f_release ~= nil then set_first({ "filterrelease", "a filter eg release" }, spec.f_release) end

  -- 4. Envolvente de amplitud
  if spec.attack ~= nil then set_first({ "attack", "loudnessattack", "a amp eg attack" }, spec.attack) end
  if spec.decay ~= nil then set_first({ "decay", "loudnessdecay", "a amp eg decay" }, spec.decay) end
  if spec.sustain ~= nil then set_first({ "sustain", "loudnesssustain", "a amp eg sustain" }, spec.sustain) end
  if spec.release ~= nil then set_first({ "release", "loudnessrelease", "a amp eg release" }, spec.release) end

  -- 5. Overrides directos por nombre de parametro del plugin
  if type(spec.params) == "table" then
    for pname, pval in pairs(spec.params) do
      set_first({ pname }, pval)
    end
  end
  return true
end

-- Moldea CHOWTapeModel de forma sutil y profesional (NUNCA desafinar con wow/flutter excesivo)
-- style: "vinyl_lofi" | "glue_warm" | "cassette"
function ProTools.shape_tape_character(track_ref, fx_idx, style)
  local tr = resolve_track(track_ref)
  if not tr or not fx_idx or fx_idx < 0 then return false end
  local set_first = build_param_lookup(tr, fx_idx)
  local s = tostring(style or "glue_warm"):lower()

  if s == "vinyl_lofi" or s == "lofi" or s == "vinyl" then
    -- Calor analogico sutil sin desafinacion "mareada"
    set_first({ "wow/flutter on/off" }, 1.0)
    set_first({ "wow depth" }, 0.04)
    set_first({ "wow rate" }, 0.15)
    set_first({ "flutter depth" }, 0.03)
    set_first({ "flutter rate" }, 0.25)
    set_first({ "degrade on/off" }, 0.0)
    set_first({ "tone on/off" }, 1.0)
    set_first({ "tone bass" }, 0.53)
    set_first({ "tone treble" }, 0.44)
    set_first({ "dry/wet" }, 0.45)
  elseif s == "cassette" or s == "gritty" then
    set_first({ "wow/flutter on/off" }, 1.0)
    set_first({ "wow depth" }, 0.06)
    set_first({ "flutter depth" }, 0.05)
    set_first({ "degrade on/off" }, 0.0)
    set_first({ "tone on/off" }, 1.0)
    set_first({ "tone treble" }, 0.42)
    set_first({ "dry/wet" }, 0.50)
  else
    -- "glue_warm": cohesion analogica limpia 30ips
    set_first({ "wow/flutter on/off" }, 0.0)
    set_first({ "degrade on/off" }, 0.0)
    set_first({ "tone on/off" }, 1.0)
    set_first({ "tone bass" }, 0.52)
    set_first({ "tone treble" }, 0.49)
    set_first({ "dry/wet" }, 0.35)
  end
  return true
end

-- Disena un sonido musical afinado y limpio desde cero segun rol
-- role: "bass" | "sub" | "keys" | "piano" | "pad" | "lead" | "pluck"
function ProTools.shape_synth_sound(track_ref, fx_idx, role)
  local r = tostring(role or "keys"):lower()
  if r == "bass" or r == "sub" or r == "808" then
    return ProTools.design_synth_patch(track_ref, fx_idx, {
      waveform = (r == "sub" or r == "808") and "sub_sine" or "warm_square",
      detune = 0.0, pulse_width = 0.50, sub_level = 0.85, unison = false, portamento = 0.05,
      cutoff = (r == "sub" or r == "808") and 0.22 or 0.32,
      resonance = 0.08, filter_env = 0.28, filter_warm = true, four_pole = true, brightness = 0.35,
      f_attack = 0.005, f_decay = 0.28, f_sustain = 0.22, f_release = 0.18,
      attack = 0.005, decay = 0.42, sustain = 0.80, release = 0.20,
    })
  elseif r == "pad" or r == "atmos" or r == "atmosphere" then
    return ProTools.design_synth_patch(track_ref, fx_idx, {
      waveform = "detuned_saw",
      detune = 0.015, unison = false, portamento = 0.0, noise_level = 0.0,
      cutoff = 0.42, resonance = 0.10, filter_env = 0.18, filter_warm = true, four_pole = true, brightness = 0.45,
      f_attack = 0.42, f_decay = 0.55, f_sustain = 0.65, f_release = 0.55,
      attack = 0.45, decay = 0.55, sustain = 0.82, release = 0.58,
    })
  elseif r == "pluck" or r == "arp" then
    return ProTools.design_synth_patch(track_ref, fx_idx, {
      waveform = "pulse",
      detune = 0.008, pulse_width = 0.42, unison = false,
      cutoff = 0.34, resonance = 0.14, filter_env = 0.55, filter_warm = true, four_pole = false, brightness = 0.58,
      f_attack = 0.004, f_decay = 0.22, f_sustain = 0.06, f_release = 0.22,
      attack = 0.004, decay = 0.28, sustain = 0.10, release = 0.24,
    })
  elseif r == "lead" or r == "melody" then
    return ProTools.design_synth_patch(track_ref, fx_idx, {
      waveform = "detuned_saw",
      detune = 0.010, unison = false, portamento = 0.08,
      cutoff = 0.58, resonance = 0.14, filter_env = 0.32, filter_warm = true, four_pole = false, brightness = 0.62,
      f_attack = 0.015, f_decay = 0.35, f_sustain = 0.48, f_release = 0.25,
      attack = 0.02, decay = 0.38, sustain = 0.72, release = 0.28,
    })
  else
    -- "keys" / "piano" / "rhodes" / "ep"
    return ProTools.design_synth_patch(track_ref, fx_idx, {
      waveform = "pulse",
      detune = 0.008, pulse_width = 0.46, unison = false,
      cutoff = 0.48, resonance = 0.08, filter_env = 0.38, filter_warm = true, four_pole = true, brightness = 0.52,
      f_attack = 0.005, f_decay = 0.34, f_sustain = 0.22, f_release = 0.32,
      attack = 0.008, decay = 0.48, sustain = 0.32, release = 0.36,
    })
  end
end

-- Genera una melodia / contramelodia musical en escala con silencios y pregunta-respuesta
function ProTools.insert_melody(track_ref, opts)
  opts = opts or {}
  local root     = tostring(opts.root or "C")
  local mode     = tostring(opts.mode or "minor")
  local octave   = tonumber(opts.octave) or 4
  local bars     = math.max(1, math.floor(tonumber(opts.bars) or 8))
  local start_qn = tonumber(opts.start_qn) or 0
  local total_qn = bars * 4
  local item, take = ProTools.create_midi_item(track_ref, start_qn, total_qn, opts.name or "Melody")

  local scale_low  = ProTools.get_scale_notes(root, mode, octave)
  local scale_high = ProTools.get_scale_notes(root, mode, octave + 1)
  local pool = {}
  for _, p in ipairs(scale_low) do pool[#pool + 1] = p end
  for _, p in ipairs(scale_high) do pool[#pool + 1] = p end

  -- Fraseo musical pregunta (compas par) y respuesta con aire (compas impar)
  local motif_a = {
    { deg = 1, qn = 0.0,  len = 0.75, vel = 94 },
    { deg = 3, qn = 0.75, len = 0.50, vel = 86 },
    { deg = 5, qn = 1.50, len = 0.75, vel = 98 },
    { deg = 4, qn = 2.50, len = 0.50, vel = 84 },
    { deg = 3, qn = 3.00, len = 0.85, vel = 90 },
  }
  local motif_b = {
    { deg = 5, qn = 0.50, len = 0.50, vel = 92 },
    { deg = 6, qn = 1.00, len = 0.75, vel = 96 },
    { deg = 5, qn = 2.00, len = 0.50, vel = 88 },
    { deg = 2, qn = 2.50, len = 1.10, vel = 82 },
  }
  local motif_peak = {
    { deg = 8, qn = 0.0,  len = 0.75, vel = 104 },
    { deg = 7, qn = 0.75, len = 0.50, vel = 94 },
    { deg = 5, qn = 1.50, len = 1.00, vel = 98 },
    { deg = 3, qn = 2.75, len = 0.90, vel = 86 },
  }

  local notes = {}
  for bar = 0, bars - 1 do
    local b0 = start_qn + bar * 4
    local m
    if bar % 4 == 0 then m = motif_a
    elseif bar % 4 == 1 then m = motif_b
    elseif bar % 4 == 2 then m = motif_peak
    else m = { { deg = 1, qn = 0.0, len = 1.5, vel = 88 } } -- reposo en compas 4
    end
    for _, step in ipairs(m) do
      local pitch = pool[step.deg] or pool[1] or 60
      notes[#notes + 1] = {
        pitch = pitch,
        start_qn = b0 + step.qn,
        len_qn = step.len,
        vel = step.vel,
      }
    end
  end

  ProTools.insert_notes(take, notes, { vel_jitter = 6, timing_ms = 12 })
  return item, take
end

-- Genera un redoble / fill de bateria de 1 compas para transiciones entre secciones
function ProTools.insert_drum_fill(track_ref, opts)
  opts = opts or {}
  local start_qn = tonumber(opts.start_qn) or 0
  local item, take = ProTools.create_midi_item(track_ref, start_qn, 4, opts.name or "Drum Fill")
  local KICK, SNARE, LTOM, MTOM, HTOM, CRASH = 36, 38, 45, 47, 50, 49
  local notes = {
    { pitch = KICK,  start_qn = start_qn + 0.0,  len_qn = 0.25, vel = 120 },
    { pitch = SNARE, start_qn = start_qn + 1.0,  len_qn = 0.25, vel = 116 },
    { pitch = SNARE, start_qn = start_qn + 2.0,  len_qn = 0.2,  vel = 96 },
    { pitch = SNARE, start_qn = start_qn + 2.25, len_qn = 0.2,  vel = 104 },
    { pitch = HTOM,  start_qn = start_qn + 2.5,  len_qn = 0.2,  vel = 108 },
    { pitch = MTOM,  start_qn = start_qn + 2.75, len_qn = 0.2,  vel = 112 },
    { pitch = LTOM,  start_qn = start_qn + 3.0,  len_qn = 0.25, vel = 116 },
    { pitch = SNARE, start_qn = start_qn + 3.25, len_qn = 0.2,  vel = 118 },
    { pitch = SNARE, start_qn = start_qn + 3.5,  len_qn = 0.2,  vel = 124 },
    { pitch = KICK,  start_qn = start_qn + 3.75, len_qn = 0.2,  vel = 122 },
  }
  ProTools.insert_notes(take, notes, { vel_jitter = 4, timing_ms = 8 })
  return item, take
end

-- -----------------------------------------------------------------------------
-- 5C. CADENAS DE SONIDO CURADAS (.RfxChain / Presets), AUTOMATIZACION Y LYRIA
-- -----------------------------------------------------------------------------

-- Carga una cadena .RfxChain guardada en ReaAssist/FXChains/ o ~/.config/REAPER/FXChains/
function ProTools.load_fx_chain(track_ref, chain_name)
  local tr = resolve_track(track_ref)
  if not tr then error("load_fx_chain: pista no encontrada", 0) end
  local cname = tostring(chain_name or ""):match("^%s*(.-)%s*$")
  if cname == "" then return -1 end
  if not cname:lower():match("%.rfxchain$") then
    cname = cname .. ".RfxChain"
  end
  local sep = package.config:sub(1, 1)
  local root = rawget(_G, "REAASSISTANT_PRO_ROOT") or (RA and RA.PACKAGE_DIR) or ""
  local candidates = {}
  if root ~= "" then
    candidates[#candidates + 1] = root .. "FXChains" .. sep .. cname
  end
  local res = reaper.GetResourcePath and reaper.GetResourcePath() or ""
  if res ~= "" then
    candidates[#candidates + 1] = res .. sep .. "FXChains" .. sep .. "ReaAssistant_Pro" .. sep .. cname
    candidates[#candidates + 1] = res .. sep .. "FXChains" .. sep .. cname
  end
  for _, full_path in ipairs(candidates) do
    local f = io.open(full_path, "rb")
    if f then
      f:close()
      local idx = reaper.TrackFX_AddByName(tr, full_path, false, -1)
      if idx and idx >= 0 then return idx, full_path end
    end
  end
  return -1, nil
end

-- Aplica una cadena de sonido curada (instrumento VSTi + moldeado + caracter analogico + EQ)
-- preset_id: "boombap_drums" | "perc_top" | "boombap_bass" | "trap_808" |
--            "boombap_rhodes" | "dark_pad" | "lofi_lead" | "pluck_arp"
function ProTools.apply_sound_preset(track_ref, preset_id)
  local tr = resolve_track(track_ref)
  if not tr then error("apply_sound_preset: pista no encontrada", 0) end
  local pid = tostring(preset_id or "boombap_rhodes"):lower()

  -- 1. Si el usuario guardo una cadena .RfxChain personalizada con ese nombre, priorizarla
  local custom_idx = ProTools.load_fx_chain(tr, pid)
  if custom_idx and custom_idx >= 0 then
    return { instrument_idx = custom_idx, source = "rfxchain", preset = pid }
  end

  local function try_inst(preferred_list, fallback_role)
    for _, name in ipairs(preferred_list or {}) do
      local idx = ProTools.add_fx_by_name(tr, name, { optional = true })
      if idx and idx >= 0 then return idx, name end
    end
    return ProTools.add_best_fx_for_role(tr, fallback_role or "synth_instrument")
  end

  local inst_idx, inst_name
  if pid == "boombap_drums" or pid == "drums" then
    inst_idx, inst_name = try_inst({ "VST3i: MT-PowerDrumKit (MANDA AUDIO) (16 out)", "VSTi: Sitala (Decomposer) (32 out)", "VSTi: ReaSynDr (Cockos) (4 out)" }, "drum_instrument")
    ProTools.add_best_fx_for_role(tr, "comp_vca", { reuse_existing = true })
    local sat = ProTools.add_best_fx_for_role(tr, "saturator", { reuse_existing = true })
    ProTools.shape_tape_character(tr, sat, "glue_warm")
    ProTools.add_best_fx_for_role(tr, "clipper", { reuse_existing = true })
  elseif pid == "perc_top" or pid == "percussion" then
    inst_idx, inst_name = try_inst({ "VST3i: MT-PowerDrumKit (MANDA AUDIO) (16 out)", "VSTi: Sitala (Decomposer) (32 out)", "VSTi: ReaSynDr (Cockos) (4 out)" }, "drum_instrument")
    ProTools.add_best_fx_for_role(tr, "eq_corrective", { reuse_existing = true })
    ProTools.add_best_fx_for_role(tr, "comp_vca", { reuse_existing = true })
  elseif pid == "boombap_bass" or pid == "sub_bass" or pid == "bass" then
    inst_idx, inst_name = try_inst({ "VST3i: Odin2 (TheWaveWarden)", "VST3i: OB-Xd Legacy (discoDSP)", "VST3i: Surge XT (Surge Synth Team) (2->6ch)" }, "synth_instrument")
    ProTools.shape_synth_sound(tr, inst_idx, "bass")
    local sat = ProTools.add_best_fx_for_role(tr, "saturator", { reuse_existing = true })
    ProTools.shape_tape_character(tr, sat, "glue_warm")
    ProTools.add_best_fx_for_role(tr, "eq_corrective", { reuse_existing = true })
  elseif pid == "trap_808" or pid == "808" then
    inst_idx, inst_name = try_inst({ "VST3i: Odin2 (TheWaveWarden)", "VST3i: Surge XT (Surge Synth Team) (2->6ch)", "VST3i: OB-Xd Legacy (discoDSP)" }, "synth_instrument")
    ProTools.shape_synth_sound(tr, inst_idx, "sub")
    local sat = ProTools.add_best_fx_for_role(tr, "saturator", { reuse_existing = true })
    ProTools.shape_tape_character(tr, sat, "glue_warm")
    ProTools.add_best_fx_for_role(tr, "clipper", { reuse_existing = true })
  elseif pid == "dark_pad" or pid == "pad" then
    inst_idx, inst_name = try_inst({ "VST3i: Odin2 (TheWaveWarden)", "VST3i: OB-Xd Legacy (discoDSP)", "VST3i: Surge XT (Surge Synth Team) (2->6ch)" }, "synth_instrument")
    ProTools.shape_synth_sound(tr, inst_idx, "pad")
    local sat = ProTools.add_best_fx_for_role(tr, "saturator", { reuse_existing = true })
    ProTools.shape_tape_character(tr, sat, "vinyl_lofi")
    ProTools.add_best_fx_for_role(tr, "eq_corrective", { reuse_existing = true })
  elseif pid == "lofi_lead" or pid == "melody_lead" or pid == "lead" then
    inst_idx, inst_name = try_inst({ "VST3i: Odin2 (TheWaveWarden)", "VST3i: Dexed (Digital Suburban)", "VST3i: Surge XT (Surge Synth Team) (2->6ch)" }, "synth_instrument")
    if not tostring(inst_name or ""):lower():find("dexed", 1, true) then
      ProTools.shape_synth_sound(tr, inst_idx, "lead")
    end
    local sat = ProTools.add_best_fx_for_role(tr, "saturator", { reuse_existing = true })
    ProTools.shape_tape_character(tr, sat, "cassette")
    ProTools.add_best_fx_for_role(tr, "eq_corrective", { reuse_existing = true })
  elseif pid == "pluck_arp" or pid == "arp" or pid == "pluck" then
    inst_idx, inst_name = try_inst({ "VST3i: Dexed (Digital Suburban)", "VST3i: Odin2 (TheWaveWarden)", "VST3i: Surge XT (Surge Synth Team) (2->6ch)" }, "synth_instrument")
    if not tostring(inst_name or ""):lower():find("dexed", 1, true) then
      ProTools.shape_synth_sound(tr, inst_idx, "pluck")
    end
    local sat = ProTools.add_best_fx_for_role(tr, "saturator", { reuse_existing = true })
    ProTools.shape_tape_character(tr, sat, "vinyl_lofi")
    ProTools.add_best_fx_for_role(tr, "eq_corrective", { reuse_existing = true })
  elseif pid == "acoustic_sf2" or pid == "real_instrument" or pid == "piano" then
    inst_idx, inst_name = try_inst({ "LV2i: Fluida", "VST3i: Dexed (Digital Suburban)", "VST3i: DecentSampler (Decidedly)" }, "synth_instrument")
    local sat = ProTools.add_best_fx_for_role(tr, "saturator", { reuse_existing = true })
    ProTools.shape_tape_character(tr, sat, "vinyl_lofi")
    ProTools.add_best_fx_for_role(tr, "eq_corrective", { reuse_existing = true })
  else
    -- "boombap_rhodes" / "vintage_keys" / "keys": Dexed (E-Piano DX7 real) o Fluida + cinta vinilo
    inst_idx, inst_name = try_inst({ "VST3i: Dexed (Digital Suburban)", "LV2i: Fluida", "VST3i: Odin2 (TheWaveWarden)", "VST3i: OB-Xd Legacy (discoDSP)" }, "synth_instrument")
    if not tostring(inst_name or ""):lower():find("dexed", 1, true) and not tostring(inst_name or ""):lower():find("fluida", 1, true) then
      ProTools.shape_synth_sound(tr, inst_idx, "keys")
    end
    local sat = ProTools.add_best_fx_for_role(tr, "saturator", { reuse_existing = true })
    ProTools.shape_tape_character(tr, sat, "vinyl_lofi")
    ProTools.add_best_fx_for_role(tr, "eq_corrective", { reuse_existing = true })
  end

  return { instrument_idx = inst_idx, instrument = inst_name, source = "curated_chain", preset = pid }
end

-- Automatiza un barrido de filtro pasa-bajos (LPF) en ReaEQ entre start_bar y end_bar
-- Ideal para abrir el Intro -> Estrofa (from_norm=0.25 -> to_norm=0.95) o cerrar en el Puente
function ProTools.automate_filter_sweep(track_ref, opts)
  local tr = resolve_track(track_ref)
  if not tr then error("automate_filter_sweep: pista no encontrada", 0) end
  opts = opts or {}
  local eq_idx = ProTools.add_fx_by_name(tr, "VST: ReaEQ (Cockos)", { reuse_existing = true })
  -- Banda 4 de ReaEQ: indice de frecuencia (suele ser param 9: Freq-High Shelf / LPF)
  local param_idx = ProTools.find_fx_param(tr, eq_idx, "freq-high") or 9
  local env = reaper.GetFXEnvelope(tr, eq_idx, param_idx, true)
  if type(env) ~= "userdata" then return false end

  local start_bar = math.max(1, tonumber(opts.start_bar) or 1)
  local end_bar   = math.max(start_bar + 1, tonumber(opts.end_bar) or (start_bar + 4))
  local from_val  = tonumber(opts.from_norm) or 0.25
  local to_val    = tonumber(opts.to_norm) or 0.95

  local t0 = reaper.TimeMap2_QNToTime(0, (start_bar - 1) * 4)
  local t1 = reaper.TimeMap2_QNToTime(0, (end_bar - 1) * 4)
  reaper.InsertEnvelopePoint(env, t0, from_val, 0, 0, false, true)
  reaper.InsertEnvelopePoint(env, t1, to_val, 0, 0, false, true)
  reaper.Envelope_SortPoints(env)
  return true
end

-- Genera un sample/stem musical con Google Lyria (audio_samples.py) y lo importa en la pista
-- opts = { prompt = "dusty jazz rhodes loop, 87 bpm, C minor", start_qn = 0, name = "Sample", model = "lyria-3-clip-preview" }
function ProTools.generate_sample(track_ref, opts)
  local tr = resolve_track(track_ref)
  if not tr then error("generate_sample: pista no encontrada", 0) end
  opts = opts or {}
  local prompt = tostring(opts.prompt or ""):match("^%s*(.-)%s*$")
  if prompt == "" then return { ok = false, error = "Prompt vacio para generate_sample" } end

  local sep = package.config:sub(1, 1)
  local root = rawget(_G, "REAASSISTANT_PRO_ROOT") or (RA and RA.PACKAGE_DIR) or ""
  local data_dir = rawget(_G, "REAASSISTANT_PRO_DATA_DIR") or (root .. "Data" .. sep)
  local py_bin = root .. ".venv" .. sep .. "bin" .. sep .. "python"
  local py_f = io.open(py_bin, "rb")
  if py_f then py_f:close() else py_bin = "python3" end
  local script_path = root .. "audio_samples.py"

  local ns = (CFG and CFG.EXT_NS) or "reaassistant_pro"
  local api_key = reaper.GetExtState(ns, "api_key_google") or ""
  if api_key == "" then
    api_key = reaper.GetExtState("ReaAssist", "api_key_google") or ""
  end
  if api_key == "" then
    return { ok = false, error = "No se encontro api_key_google configurada en REAPER." }
  end

  local slug = tostring(opts.name or "lyria_sample"):lower():gsub("[^a-z0-9]+", "_"):sub(1, 32)
  local out_dir = data_dir .. "Samples"
  if reaper.RecursiveCreateDirectory then reaper.RecursiveCreateDirectory(out_dir, 0) end
  local out_path = out_dir .. sep .. slug .. "_" .. tostring(os.time()) .. ".mp3"
  local model = tostring(opts.model or "lyria-3-clip-preview")

  local function sq(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
  local cmd = "GEMINI_API_KEY=" .. sq(api_key)
    .. " " .. sq(py_bin) .. " " .. sq(script_path)
    .. " --prompt " .. sq(prompt)
    .. " --out " .. sq(out_path)
    .. " --model " .. sq(model)

  if not reaper.ExecProcess then
    return { ok = false, error = "reaper.ExecProcess no disponible." }
  end
  local raw_out = reaper.ExecProcess(cmd, 65000) or ""
  local json_str = raw_out:match("({.-})%s*$")
  local f_check = io.open(out_path, "rb")
  if not f_check then
    return { ok = false, error = "Lyria no genero el archivo de audio: " .. tostring(json_str or raw_out) }
  end
  f_check:close()

  -- Importar el archivo generado directamente en la pista en start_qn
  local start_qn = tonumber(opts.start_qn) or 0
  local t0 = reaper.TimeMap2_QNToTime(0, start_qn)
  local src = reaper.PCM_Source_CreateFromFile(out_path)
  if not src then
    return { ok = false, error = "No se pudo cargar PCM_Source de " .. out_path }
  end
  local src_len = reaper.GetMediaSourceLength(src) or 8.0
  local item = reaper.AddMediaItemToTrack(tr)
  reaper.SetMediaItemInfo_Value(item, "D_POSITION", t0)
  reaper.SetMediaItemInfo_Value(item, "D_LENGTH", src_len)
  local take = reaper.AddTakeToMediaItem(item)
  reaper.SetMediaItemTake_Source(take, src)
  reaper.GetSetMediaItemTakeInfo_String(take, "P_NAME", tostring(opts.name or "Lyria Sample"), true)
  reaper.UpdateItemInProject(item)
  return { ok = true, path = out_path, item = item, length_sec = src_len }
end

-- Selecciona un rango de tiempo (por defecto el Estribillo) para que ProEars renderice y audite la seccion principal
function ProTools.select_chorus_time_range(start_bar, bars, beats_per_bar)
  beats_per_bar = tonumber(beats_per_bar) or 4
  start_bar = math.max(1, math.floor(tonumber(start_bar) or 1))
  bars = math.max(2, math.floor(tonumber(bars) or 8))
  local t0 = reaper.TimeMap2_QNToTime(0, (start_bar - 1) * beats_per_bar)
  local t1 = reaper.TimeMap2_QNToTime(0, (start_bar - 1 + bars) * beats_per_bar)
  reaper.GetSet_LoopTimeRange2(0, true, false, t0, t1, false)
  reaper.UpdateTimeline()
  return t0, t1
end

-- Tablas exactas verificadas en REAPER 7.x para ReaEQ (de Plugin_Pack.md)
local REAEQ_FREQ_TABLE = {
  { 20, 0.0078 }, { 50, 0.0625 }, { 80, 0.1094 }, { 100, 0.1406 },
  { 150, 0.1953 }, { 200, 0.2344 }, { 250, 0.2656 }, { 300, 0.2891 },
  { 400, 0.3320 }, { 500, 0.3672 }, { 600, 0.3945 }, { 800, 0.4414 },
  { 1000, 0.4766 }, { 1500, 0.5410 }, { 2000, 0.5884 }, { 2500, 0.6250 },
  { 3000, 0.6553 }, { 4000, 0.7026 }, { 5000, 0.7393 }, { 6000, 0.7695 },
  { 8000, 0.8173 }, { 10000, 0.8542 }, { 12000, 0.8846 }, { 16000, 0.9325 },
  { 20000, 0.9696 }, { 24000, 1.0000 },
}

local REAEQ_GAIN_TABLE = {
  { -12.0, 0.1250 }, { -10.0, 0.1582 }, { -8.0, 0.1992 }, { -6.0, 0.2500 },
  { -5.0, 0.2813 }, { -4.0, 0.3164 }, { -3.0, 0.3555 }, { -2.0, 0.3984 },
  { -1.0, 0.4453 }, { 0.0, 0.5000 }, { 1.0, 0.5195 }, { 2.0, 0.5430 },
  { 3.0, 0.5684 }, { 4.0, 0.5977 }, { 5.0, 0.6289 }, { 6.0, 0.6641 },
  { 12.0, 0.9961 },
}

local function interp_table(tbl, x)
  if x <= tbl[1][1] then return tbl[1][2] end
  if x >= tbl[#tbl][1] then return tbl[#tbl][2] end
  for i = 1, #tbl - 1 do
    local x0, y0 = tbl[i][1], tbl[i][2]
    local x1, y1 = tbl[i + 1][1], tbl[i + 1][2]
    if x >= x0 and x <= x1 then
      local t = (x - x0) / math.max(1e-9, x1 - x0)
      return y0 + t * (y1 - y0)
    end
  end
  return tbl[1][2]
end

local function reaeq_hz_to_norm(hz)
  return interp_table(REAEQ_FREQ_TABLE, tonumber(hz) or 1000.0)
end

-- En ReaEQ normalizado: 0.5000 = 0.0 dB (PLANO), 0.2500 = -6.0 dB, 0.3555 = -3.0 dB, 0.5684 = +3.0 dB
local function reaeq_db_to_norm(db)
  return interp_table(REAEQ_GAIN_TABLE, tonumber(db) or 0.0)
end

-- Aplica ecualizacion real calibrada con ReaEQ usando las tablas verificadas de REAPER 7.x
-- (Band 1 = Low Shelf, Band 2 = Band, Band 3 = Band, Band 4 = High Shelf; nunca toca Band 5 desactivada)
function ProTools.apply_track_eq(track_ref, profile)
  local tr = resolve_track(track_ref)
  if not tr then return -1 end
  local eq = ProTools.add_fx_by_name(tr, "VST: ReaEQ (Cockos)", { reuse_existing = true })
  if eq < 0 then return -1 end
  local p = tostring(profile or "keys"):lower()

  local function set_band(bidx, hz, gain_db, bw_norm)
    local base = bidx * 3
    if hz ~= nil then reaper.TrackFX_SetParamNormalized(tr, eq, base + 0, reaeq_hz_to_norm(hz)) end
    if gain_db ~= nil then reaper.TrackFX_SetParamNormalized(tr, eq, base + 1, reaeq_db_to_norm(gain_db)) end
    if bw_norm ~= nil then reaper.TrackFX_SetParamNormalized(tr, eq, base + 2, bw_norm) end
  end

  if p == "drums" then
    set_band(0, 65,    1.5, 0.25) -- Low Shelf: pegada de bombo
    set_band(1, 300,  -2.0, 0.35) -- Band 2: quitar carton/caja
    set_band(2, 3000,  1.5, 0.40) -- Band 3: chasquido de caja
    set_band(3, 10000, 1.5, 0.25) -- High Shelf: brillo limpio en hats
  elseif p == "bass" then
    set_band(0, 65,    1.5, 0.25) -- Peso subgrave
    set_band(1, 250,  -2.5, 0.35) -- Limpiar bola en 250 Hz
    set_band(2, 800,   0.0, 0.50) -- Plano
    set_band(3, 1500, -6.0, 0.30) -- Atenuar zumbido agudo del sinte de bajo
  elseif p == "pad" then
    set_band(0, 160,  -8.0, 0.25) -- Despejar graves para kick y bajo
    set_band(1, 300,  -3.0, 0.40) -- Limpiar barro
    set_band(2, 2000, -2.5, 0.45) -- Hueco para la voz
    set_band(3, 6000, -4.0, 0.25) -- Suavizar agudos (pad oscuro calido)
  elseif p == "lead" then
    set_band(0, 200,  -8.0, 0.25) -- Despejar graves
    set_band(1, 350,  -2.0, 0.35) -- Limpiar medios-graves
    set_band(2, 2500,  1.5, 0.40) -- Presencia definida
    set_band(3, 10000,-1.0, 0.25) -- Suavizar aspereza
  elseif p == "perc" then
    set_band(0, 250, -10.0, 0.25) -- Solo brillo/ritmo superior
    set_band(1, 500,  -1.5, 0.35)
    set_band(2, 4000,  1.0, 0.40)
    set_band(3, 10000, 1.5, 0.25)
  elseif p == "reverb" then
    set_band(0, 250, -12.0, 0.25) -- Reverb limpia sin barro (Abbey Road)
    set_band(1, 450,  -2.0, 0.40)
    set_band(2, 2500, -1.5, 0.45)
    set_band(3, 6000, -8.0, 0.25) -- Cola sedosa sin sibilancias
  else
    -- "keys" / Rhodes / Acordes
    set_band(0, 110,  -6.0, 0.25) -- Despejar subgraves para kick/bajo
    set_band(1, 280,  -2.5, 0.38) -- Limpiar taponadoras 280 Hz
    set_band(2, 2000, -2.0, 0.42) -- Hueco vocal sutil
    set_band(3, 8000, -2.5, 0.25) -- Calidez vintage
  end
  return eq
end

-- Aplica compresion real calibrada con ReaComp usando la escala EXACTA verificada de Plugin_Pack.md:
--   Param 0 (Threshold): TrackFX_SetParam(tr, fx, 0, 10^(dB/20)) (amplitud lineal 0..2)
--   Param 1 (Ratio):     TrackFX_SetParamNormalized(tr, fx, 1, (ratio - 1) / 99) -> 4:1 = 0.0303
--   Param 2 (Attack):    ms / 500   -> 20 ms = 0.04
--   Param 3 (Release):   ms / 5000  -> 100 ms = 0.02
--   Param 8 (SignIn):    1.0 = Auxiliary Input L+R (sidechain 3/4)
--   Param 14 (Knee):     knee_dB / 24 -> 6 dB = 0.25
--   Param 15 (AutoMakeUp): 1.0 = ON
function ProTools.apply_track_comp(track_ref, profile)
  local tr = resolve_track(track_ref)
  if not tr then return -1 end
  local comp = ProTools.add_fx_by_name(tr, "VST: ReaComp (Cockos)", { reuse_existing = true })
  if comp < 0 then return -1 end
  local p = tostring(profile or "keys"):lower()

  local function set_comp(thresh_db, ratio, att_ms, rel_ms, knee_db, auto_makeup, sidechain)
    reaper.TrackFX_SetParam(tr, comp, 0, 10 ^ (thresh_db / 20.0))
    reaper.TrackFX_SetParamNormalized(tr, comp, 1, (math.max(1.0, ratio) - 1.0) / 99.0)
    reaper.TrackFX_SetParamNormalized(tr, comp, 2, math.max(0.0, math.min(1.0, att_ms / 500.0)))
    reaper.TrackFX_SetParamNormalized(tr, comp, 3, math.max(0.0, math.min(1.0, rel_ms / 5000.0)))
    reaper.TrackFX_SetParamNormalized(tr, comp, 14, math.max(0.0, math.min(1.0, (knee_db or 6.0) / 24.0)))
    reaper.TrackFX_SetParamNormalized(tr, comp, 15, auto_makeup and 1.0 or 0.0)
    reaper.TrackFX_SetParamNormalized(tr, comp, 8, sidechain and 1.0 or 0.0)
  end

  if p == "drums" then
    set_comp(-14.0, 3.5, 20.0, 90.0, 4.0, true, false)
  elseif p == "bass_sc" then
    reaper.SetMediaTrackInfo_Value(tr, "I_NCHAN", 4)
    set_comp(-18.0, 4.0, 3.0, 110.0, 4.0, false, true)
  elseif p == "glue" then
    set_comp(-10.0, 1.8, 30.0, 140.0, 6.0, false, false)
  else
    -- "keys" / nivelacion suave
    set_comp(-16.0, 2.5, 15.0, 130.0, 6.0, true, false)
  end
  return comp
end

-- Prepara la mezcla REAL pista por pista de la instrumental lista para grabar voz encima:
-- - Mezcla estatica de faders + panorama de ingeniero
-- - EQ real por pista (HPF, limpieza 280 Hz, hueco vocal 2 kHz, LPF)
-- - Compresion real por pista + Sidechain Kick -> Bajo (canales 3/4)
-- - Bus Reverb filtrado (Dragonfly 100% wet + EQ Abbey Road) + envios musicales
-- - Cadena Master (Bus Glue + Clipper + Limitador) y pista 'Voz Principal (REC)'
function ProTools.mix_instrumental_for_vocals(opts)
  opts = opts or {}
  -- 1. Cadena Master Top-Down (Bus Glue 1.8:1 + ReaLimit verificado: Thresh -3 dB, Ceiling -1 dBTP)
  local master = reaper.GetMasterTrack(0)
  if master then
    ProTools.apply_track_comp(master, "glue")
    local lim = ProTools.add_fx_by_name(master, "VST: ReaLimit (Cockos)", { reuse_existing = true })
    if lim >= 0 then
      reaper.TrackFX_SetParamNormalized(master, lim, 0, 0.7917) -- Threshold -3.0 dB
      reaper.TrackFX_SetParamNormalized(master, lim, 1, 0.9583) -- Ceiling -1.0 dBTP
      reaper.TrackFX_SetParamNormalized(master, lim, 2, 0.2581) -- Release 12.0 dB/sec
    end
  end

  -- 2. Bus de Reverb compartido (100% wet, filtrado 240 Hz - 6 kHz)
  local rev_bus = ProTools.create_track(opts.reverb_bus_name or "FX - Bus Reverb", {
    reuse_existing = true,
    color = "#8B5CF6",
    vol_db = tonumber(opts.reverb_return_db) or -8.5,
  })
  local rev_idx = ProTools.add_best_fx_for_role(rev_bus, "reverb", { reuse_existing = true })
  ProTools.set_fx_param_by_name(rev_bus, rev_idx, "dry", 0.0)
  ProTools.set_fx_param_by_name(rev_bus, rev_idx, "wet", 1.0)
  ProTools.set_fx_param_by_name(rev_bus, rev_idx, "mix", 1.0)
  ProTools.apply_track_eq(rev_bus, "reverb")

  -- 3. Mezcla real pista por pista (faders, pan, EQ real, compresion real, sidechain y envios)
  local count = reaper.CountTracks(0)
  local drums_tr, bass_tr = nil, nil
  local sends_created = 0
  local mixed_tracks = 0

  for i = 0, count - 1 do
    local tr = reaper.GetTrack(0, i)
    if tr and tr ~= rev_bus then
      local _, name = reaper.GetTrackName(tr)
      local low = tostring(name or ""):lower()
      if low:find("voz") or low:find("vocal") then
        -- No tocar pistas vocales existentes
      elseif low:find("bater") or low:find("drum") or low:find("kick") then
        drums_tr = drums_tr or tr
        ProTools.set_track_mix(tr, { vol_db = -3.0, pan = 0.0 })
        ProTools.apply_track_eq(tr, "drums")
        ProTools.apply_track_comp(tr, "drums")
        ProTools.create_send(tr, rev_bus, { vol_db = -18.0 })
        sends_created = sends_created + 1
        mixed_tracks = mixed_tracks + 1
      elseif low:find("bajo") or low:find("bass") or low:find("808") or low:find("sub") then
        bass_tr = bass_tr or tr
        ProTools.set_track_mix(tr, { vol_db = -5.5, pan = 0.0 })
        ProTools.apply_track_eq(tr, "bass")
        ProTools.apply_track_comp(tr, "bass_sc")
        mixed_tracks = mixed_tracks + 1
      elseif low:find("piano") or low:find("rhodes") or low:find("acorde") or low:find("key") then
        ProTools.set_track_mix(tr, { vol_db = -9.5, pan = -0.22 })
        ProTools.apply_track_eq(tr, "keys")
        ProTools.apply_track_comp(tr, "keys")
        ProTools.create_send(tr, rev_bus, { vol_db = -13.0 })
        sends_created = sends_created + 1
        mixed_tracks = mixed_tracks + 1
      elseif low:find("pad") or low:find("atmos") then
        ProTools.set_track_mix(tr, { vol_db = -14.0, pan = 0.24 })
        ProTools.apply_track_eq(tr, "pad")
        ProTools.create_send(tr, rev_bus, { vol_db = -9.0 })
        sends_created = sends_created + 1
        mixed_tracks = mixed_tracks + 1
      elseif low:find("melod") or low:find("lead") then
        ProTools.set_track_mix(tr, { vol_db = -10.5, pan = 0.14 })
        ProTools.apply_track_eq(tr, "lead")
        ProTools.apply_track_comp(tr, "keys")
        ProTools.create_send(tr, rev_bus, { vol_db = -11.0 })
        sends_created = sends_created + 1
        mixed_tracks = mixed_tracks + 1
      elseif low:find("arp") or low:find("pluck") or low:find("perc") then
        ProTools.set_track_mix(tr, { vol_db = -12.0, pan = -0.30 })
        ProTools.apply_track_eq(tr, "perc")
        ProTools.create_send(tr, rev_bus, { vol_db = -15.0 })
        sends_created = sends_created + 1
        mixed_tracks = mixed_tracks + 1
      end
    end
  end

  -- 4. Envio real de Sidechain (Bateria -> Bajo canales 3/4) para que el Kick abra hueco al Bajo
  local sidechain_ok = false
  if drums_tr and bass_tr then
    ProTools.create_send(drums_tr, bass_tr, {
      vol_db = 0.0,
      mode = 3, -- Pre-FX / Pre-Fader
      src_chan = 0,
      dst_chan = 2, -- Canales 3/4 (Auxiliary Input de ReaComp)
    })
    sidechain_ok = true
  end

  -- 5. Pista 'Voz Principal (REC)' lista para grabar directamente encima
  local vocal_tr = nil
  if opts.create_vocal_track ~= false then
    vocal_tr = ProTools.create_track(opts.vocal_track_name or "Voz Principal (REC)", {
      reuse_existing = true,
      color = "#EF4444",
      vol_db = 0.0,
      pan = 0.0,
    })
  end

  return {
    reverb_bus = rev_bus,
    mixed_tracks = mixed_tracks,
    sends_created = sends_created,
    kick_bass_sidechain = sidechain_ok,
    vocal_track = vocal_tr,
  }
end

-- -----------------------------------------------------------------------------
-- 6. DISPARO DEL BUCLE DE VERIFICACION ESPECTRAL DESDE EL SCRIPT DE GEMINI
-- -----------------------------------------------------------------------------
function ProTools.request_verification(opts)
  if type(ProEars) == "table" and type(ProEars.arm_verification) == "function" then
    ProEars.arm_verification(opts)
    return true
  end
  return false
end

return ProTools
