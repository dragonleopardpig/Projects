--!nonstrict
local portrait = false

local function render()
  if portrait then
    barWidget.setGlyph("device-mobile")
    barWidget.setTooltip("Portrait · click to restore landscape")
  else
    barWidget.setGlyph("device-desktop")
    barWidget.setTooltip("Landscape · click to rotate 90°")
  end
end

function onConfigChanged()
  render()
end

render()

noctalia.runStream("umbriel subscribe outputs", function(line)
  local event = noctalia.json.decode(line)
  if type(event) ~= "table" or type(event.data) ~= "table" then
    return
  end

  for _, output in ipairs(event.data) do
    if output.enabled and output.focused then
      local transform = output.transform
      portrait = transform == "90" or transform == "270"
        or transform == "flipped-90" or transform == "flipped-270"
      render()
      return
    end
  end
end)
