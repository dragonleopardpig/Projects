--!nonstrict
local status = { state = "starting" }

local presentation = {
  starting = { glyph = "cloud", text = "Connecting to Syncthing" },
  unavailable = { glyph = "cloud-off", text = "Syncthing dashboard unavailable" },
  unshared = { glyph = "cloud", text = "Waiting for device pairing" },
  disconnected = { glyph = "cloud-off", text = "Waiting for peers to connect" },
  idle = { glyph = "circle-check", text = "Shared Files is up to date" },
  paused = { glyph = "player-pause", text = "Folder paused" },
  scanning = { glyph = "refresh", text = "Scanning files" },
  syncing = { glyph = "refresh", text = "Syncing files" },
  ["peer-syncing"] = { glyph = "refresh", text = "Peers are still syncing" },
  ["peer-waiting"] = { glyph = "cloud-off", text = "Waiting for peers to sync" },
  pending = { glyph = "refresh", text = "Waiting for changes" },
  error = { glyph = "alert-triangle", text = "Sync error" },
}

local function render()
  local look = presentation[status.state] or { glyph = "cloud", text = status.state }
  barWidget.setGlyph(look.glyph)
  local rows = { { "Syncthing", look.text } }
  if status.peers ~= nil then
    table.insert(rows, { "Peers online", string.format("%d / %d", status.connected, status.peers) })
  end
  if status.files ~= nil then
    table.insert(rows, { "~/Sync", string.format("%d local files", status.files) })
  end
  if status.pending ~= nil and status.pending > 0 then
    table.insert(rows, { "Pending", string.format("%d items", status.pending) })
  end
  if status.peer_pending ~= nil then
    table.insert(rows, { "Pending on peers", string.format("%d items", status.peer_pending) })
  end
  table.insert(rows, { "Click", "Open Syncthing dashboard" })
  barWidget.setTooltip(rows)
end

function onConfigChanged()
  render()
end

render()

noctalia.runStream("@statusCommand@", function(line)
  local snapshot = noctalia.json.decode(line)
  if type(snapshot) == "table" and type(snapshot.state) == "string" then
    status = snapshot
    render()
  end
end)
