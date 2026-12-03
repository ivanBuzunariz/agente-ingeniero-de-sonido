-- =============================================================================
-- tests/test_protools.lua — Tests de las funciones puras de ProTools
--
-- Ejecutar desde la raiz del repo:
--   lua tests/test_protools.lua
-- =============================================================================

package.path = "./tests/?.lua;" .. package.path

local mock = require("reaper_mock")

local passed, failed = 0, 0

local function check(label, actual, expected)
  if actual == expected then
    passed = passed + 1
  else
    failed = failed + 1
    io.stderr:write(("FALLO %s\n  esperado: %s\n  obtenido: %s\n")
      :format(label, tostring(expected), tostring(actual)))
  end
end

local function check_true(label, value)
  check(label, value and true or false, true)
end

-- ProTools usa `reaper` como global en tiempo de ejecucion.
reaper = mock.new({ "Bateria Principal", "Bajo / Sub", "Voz Principal (REC)" })
dofile("ReaAssist/App/Resources/ProTools.lua")

-- ---------------------------------------------------------------------------
-- note_to_midi
-- ---------------------------------------------------------------------------
check("C4 = 60", ProTools.note_to_midi("C4"), 60)
check("A4 = 69", ProTools.note_to_midi("A4"), 69)
check("C#4 = 61", ProTools.note_to_midi("C#4"), 61)
check("Db4 = 61 (bemol)", ProTools.note_to_midi("Db4"), 61)
check("C-1 = 0 (minimo MIDI)", ProTools.note_to_midi("C-1"), 0)
check("G9 = 127 (maximo MIDI)", ProTools.note_to_midi("G9"), 127)
check("numero pasa tal cual", ProTools.note_to_midi(64), 64)
check("nota invalida cae a C4", ProTools.note_to_midi("H4"), 60)

-- ---------------------------------------------------------------------------
-- get_scale_notes
-- ---------------------------------------------------------------------------
local c_minor = ProTools.get_scale_notes("C", "minor", 4)
local expected_c_minor = { 60, 62, 63, 65, 67, 68, 70 }
check("C menor tiene 7 notas", #c_minor, 7)
for i = 1, 7 do
  check("C menor grado " .. i, c_minor[i], expected_c_minor[i])
end

local a_major = ProTools.get_scale_notes("A", "major", 4)
local expected_a_major = { 69, 71, 73, 74, 76, 78, 80 }
for i = 1, 7 do
  check("A mayor grado " .. i, a_major[i], expected_a_major[i])
end

-- ---------------------------------------------------------------------------
-- parse_chord_symbol
-- ---------------------------------------------------------------------------
local root, pcs = ProTools.parse_chord_symbol("Fm9")
check("Fm9 root = 5", root, 5)
check("Fm9 tiene 5 notas", #pcs, 5)
local function contains(t, v)
  for _, x in ipairs(t) do if x == v then return true end end
  return false
end
for _, pc in ipairs({ 5, 8, 0, 3, 7 }) do
  check_true("Fm9 contiene pc " .. pc, contains(pcs, pc))
end

-- ---------------------------------------------------------------------------
-- voice_lead_chord
-- ---------------------------------------------------------------------------
local prev = { 60, 64, 67 } -- C mayor
local vl = ProTools.voice_lead_chord(prev, "Fm9", 48, 71)
check("voice_lead Fm9 tiene 5 notas", #vl, 5)
local sorted = true
for i = 2, #vl do
  if vl[i] < vl[i - 1] then sorted = false end
end
check_true("voice_lead devuelve notas ordenadas", sorted)
local in_range = true
for _, n in ipairs(vl) do
  if n < 48 or n > 71 then in_range = false end
end
check_true("voice_lead respeta rango C3-B4", in_range)
local pcs_ok = true
for _, n in ipairs(vl) do
  if not contains({ 5, 8, 0, 3, 7 }, n % 12) then pcs_ok = false end
end
check_true("voice_lead usa pitch classes de Fm9", pcs_ok)

-- Sin notas previas debe construir el acorde en posicion fundamental.
local fresh = ProTools.voice_lead_chord(nil, "C", 48, 71)
check("acorde nuevo C tiene 3 notas", #fresh, 3)
check("acorde nuevo C empieza en 48", fresh[1], 48)

-- ---------------------------------------------------------------------------
-- find_track
-- ---------------------------------------------------------------------------
check("find_track exacto", ProTools.find_track("Bateria Principal").__name, "Bateria Principal")
check("find_track por subcadena", ProTools.find_track("bajo").__name, "Bajo / Sub")
check("find_track indice base-1", ProTools.find_track(1).__name, "Bateria Principal")
check("find_track 0 = master", ProTools.find_track(0).__master, true)
check("find_track 'master'", ProTools.find_track("master").__master, true)
check("find_track inexistente = nil", ProTools.find_track("No existe"), nil)

-- ---------------------------------------------------------------------------
print(("OK: %d tests, %d fallos"):format(passed, failed))
if failed > 0 then os.exit(1) end
