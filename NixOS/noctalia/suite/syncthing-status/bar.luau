--!nonstrict
local status = { state = "starting" }

local statusLogos = {
  notify = "@notifyLogo@",
  pause = "@pauseLogo@",
  sync = "@syncLogo@",
}

local presentation = {
  starting = { glyph = "cloud", text = "Connecting to Syncthing" },
  unavailable = { glyph = "cloud-off", logo = "notify", text = "Syncthing dashboard unavailable" },
  unshared = { glyph = "cloud", text = "Waiting for device pairing" },
  disconnected = { glyph = "cloud-off", logo = "notify", text = "Waiting for peers to connect" },
  idle = { glyph = "circle-check", text = "Folders are up to date" },
  empty = { glyph = "cloud", text = "No folders configured" },
  paused = { glyph = "player-pause", logo = "pause", text = "Folder paused" },
  scanning = { glyph = "refresh", logo = "sync", text = "Scanning files" },
  syncing = { glyph = "refresh", logo = "sync", text = "Syncing files" },
  ["peer-syncing"] = { glyph = "refresh", logo = "sync", text = "Peers are still syncing" },
  ["peer-waiting"] = { glyph = "cloud-off", logo = "notify", text = "Waiting for peers to sync" },
  pending = { glyph = "refresh", logo = "sync", text = "Waiting for changes" },
  error = { glyph = "alert-triangle", logo = "notify", text = "Sync error" },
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
  if logo == "@defaultLogo@" then
    logo = statusLogos[look.logo] or logo
  end
  local armedColor = status.poweroff_armed and "tertiary" or nil
  if logo ~= nil and logo ~= "" and noctalia.fileExists(logo) then
    barWidget.render(ui.image({
      path = logo, width = 18, height = 18, fit = "contain",
      border = armedColor, borderWidth = 1, radius = status.poweroff_armed and 3 or nil,
    }))
  else
    barWidget.render(ui.glyph({ name = look.glyph, size = 18, color = armedColor }))
  end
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
