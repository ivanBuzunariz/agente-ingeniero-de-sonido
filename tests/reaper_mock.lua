-- =============================================================================
-- tests/reaper_mock.lua — Mock minimo de la API de REAPER para tests
-- Solo cubre lo que usan las funciones puras de ProTools.
-- =============================================================================

local M = {}

function M.new(track_names)
  local tracks = {}
  for i, name in ipairs(track_names or {}) do
    tracks[i] = { __name = name, __index = i }
  end

  local master = { __name = "__master__", __master = true }

  local reaper = {
    __tracks = tracks,
    __master = master,
  }

  function reaper.GetMasterTrack(_proj)
    return master
  end

  function reaper.CountTracks(_proj)
    return #tracks
  end

  function reaper.GetTrack(_proj, index)
    return tracks[index + 1]
  end

  function reaper.GetTrackName(tr)
    if tr and tr.__master then return "", "MASTER" end
    return "", (tr and tr.__name) or ""
  end

  return reaper
end

return M
