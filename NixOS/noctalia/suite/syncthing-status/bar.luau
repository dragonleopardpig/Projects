--!nonstrict
local status = { state = "starting" }

local presentation = {
  starting = { glyph = "cloud", text = "Connecting to Syncthing" },
  unavailable = { glyph = "cloud-off", text = "Syncthing dashboard unavailable" },
  unshared = { glyph = "cloud", text = "Waiting for device pairing" },
  disconnected = { glyph = "cloud-off", text = "Waiting for peers to connect" },
  idle = { glyph = "circle-check", text = "Folders are up to date" },
  empty = { glyph = "cloud", text = "No folders configured" },
  paused = { glyph = "player-pause", text = "Folder paused" },
  scanning = { glyph = "refresh", text = "Scanning files" },
  syncing = { glyph = "refresh", text = "Syncing files" },
  ["peer-syncing"] = { glyph = "refresh", text = "Peers are still syncing" },
  ["peer-waiting"] = { glyph = "cloud-off", text = "Waiting for peers to sync" },
  pending = { glyph = "refresh", text = "Waiting for changes" },
  error = { glyph = "alert-triangle", text = "Sync error" },
}

local function percentage(value)
  if value >= 100 then
    return "100%"
  end
  return string.format("%.1f%%", math.floor(value * 10) / 10)
end

local function render()
  local look = presentation[status.state] or { glyph = "cloud", text = status.state }
  local logo = noctalia.getConfig("bar_logo")
  local hasLogo = logo ~= nil and logo ~= "" and noctalia.fileExists(logo)
  local children = {}
  if hasLogo then
    table.insert(children, ui.image({ path = logo, width = 18, height = 18, fit = "contain" }))
  end
  if not hasLogo or (status.state ~= "idle" and look.glyph ~= "cloud") then
    table.insert(children, ui.glyph({ name = look.glyph, size = hasLogo and 13 or 18 }))
  end
  if status.poweroff_armed then
    table.insert(children, ui.label({ text = "✓" }))
  end
  local stack = barWidget.isVertical() and ui.column or ui.row
  barWidget.render(stack({ gap = 3, align = "center" }, children))
  local rows = { { "Syncthing", look.text } }
  if status.poweroff_armed then
    table.insert(rows, { "Power off", "Armed · after all syncs" })
  end
  if status.peers ~= nil then
    table.insert(rows, { "Peers online", string.format("%d / %d", status.connected, status.peers) })
  end
  local folders = status.folders or {}
  if #folders > 0 then
    table.insert(rows, { "Progress", "Local / slowest peer" })
  end
  for _, folder in ipairs(folders) do
    local details = {}
    if folder.local_completion ~= nil then
      table.insert(details, percentage(folder.local_completion))
    end
    if folder.peer_completion ~= nil then
      table.insert(details, percentage(folder.peer_completion))
    end
    local folderLook = presentation[folder.state]
    local summary = #details > 0 and table.concat(details, " / ")
      or (folderLook and folderLook.text or folder.state)
    table.insert(rows, { folder.label, summary })
    local pending = (folder.pending or 0) + (folder.peer_pending or 0)
    if pending > 0 then
      table.insert(rows, { "Pending", string.format("%d items", pending) })
    end
  end
  table.insert(rows, { "Click", "Open dashboard" })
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
