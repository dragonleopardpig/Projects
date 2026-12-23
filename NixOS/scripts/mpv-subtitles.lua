-- Subtitles on/off with one click or one key (v): for the button in uosc's control bar and the tick in its right-click menu.
-- They can be off in two ways: hidden, or with no track chosen in uosc's Subtitles list. Both show here, and turning on undoes both.
local utils = require("mp.utils")
local toggle = "script-binding subtitles/toggle"

local function shown()
  return mp.get_property_native("sub-visibility") and mp.get_property_native("sid") ~= false
end

-- The track last shown in this film, else its default one, else its first; nil when it has none.
local last
local function track_to_show()
  local default, first
  for _, track in ipairs(mp.get_property_native("track-list")) do
    if track.type == "sub" then
      if track.id == last then
        return last
      end
      default = default or track.default and track.id
      first = first or track.id
    end
  end
  return default or first
end

-- uosc's right-click menu, read from the #! labels in input.conf as uosc itself reads them.
local function menu_items()
  local path = mp.get_property("input-conf")
  path = mp.command_native({"expand-path", path == "" and "~~/input.conf" or path})
  local main = {items = {}, submenus = {}, commands = {}}
  for line in io.lines(path) do
    local key, command, title = line:match("^%s*(%S+)%s+([^#]-)%s*#!%s*(.-)%s*$")
    if key == "#" or key and key:sub(1, 1) ~= "#" then
      local hint = key ~= "#" and key:gsub("[Ss][Hh][Aa][Rr][Pp]", "#") or nil
      local menu = main
      while title:find(">") do
        local name, rest = title:match("^(.-) *> *(.*)$")
        if not menu.submenus[name] then
          menu.submenus[name] = {items = {}, submenus = {}, commands = {}}
          table.insert(menu.items, {title = name, items = menu.submenus[name].items})
        end
        menu, title = menu.submenus[name], rest
      end
      local same = menu.commands[command]
      if same and hint then
        same.hint = same.hint and same.hint .. ", " .. hint or hint
      elseif title:sub(1, 3) == "---" then
        if #menu.items > 0 then
          menu.items[#menu.items].separator = true
        end
      elseif command ~= "ignore" then
        local item = {title = title, hint = hint, value = command}
        if command == "" then
          item.selectable, item.muted, item.italic = false, true, true
        else
          menu.commands[command] = item
        end
        table.insert(menu.items, item)
      end
    end
  end
  return main.items
end

-- uosc keeps the menu as it first read it, so the open menu is sent again, now with the tick.
local function tell_menu()
  if mp.get_property_native("user-data/uosc/menu/type") ~= "menu" then
    return
  end
  local items = menu_items()
  for _, item in ipairs(items) do
    if item.value == toggle then
      local has = track_to_show() ~= nil
      item.icon = has and shown() and "check_box" or "check_box_outline_blank"
      item.selectable, item.muted = has, not has
    end
  end
  mp.commandv("script-message-to", "uosc", "update-menu", utils.format_json({type = "menu", search_submenus = true, items = items}))
end

local function tell()
  mp.commandv("script-message-to", "uosc", "set", "subtitles_shown", shown() and "yes" or "no")
  tell_menu()
end

local function show(on)
  if on and mp.get_property_native("sid") == false then
    mp.set_property("sid", track_to_show() or "no")
  end
  mp.set_property_bool("sub-visibility", on)
end

mp.register_script_message("set", function(name, value)
  if name == "subtitles_shown" then
    show(value == "yes")
  end
end)

mp.add_key_binding(nil, "toggle", function()
  show(not shown())
  mp.osd_message(shown() and "Subtitles on" or "Subtitles off")
end)

mp.observe_property("sub-visibility", "native", tell)
mp.observe_property("sid", "native", function(_, id)
  last = id or last
  tell()
end)
mp.observe_property("track-list", "native", tell_menu)
mp.observe_property("user-data/uosc/menu/type", "native", tell_menu)
mp.register_event("start-file", function() last = nil end)
-- uosc says this when it starts, which may be after this script.
mp.register_script_message("uosc-version", tell)
