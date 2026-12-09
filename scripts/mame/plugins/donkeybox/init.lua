-- DonkeyBox: draws live install progress into the cabinet panel (see artwork/dkong/default.lay).
-- Reads the plain-text status file the installer writes (path in DONKEYBOX_STATUS):
--   line 1 status, 2 label, 3 percent (-1 = unknown size), 4 detail, 5 floor, 6+ recent log lines.
-- Everything runs inside pcall so a plugin problem can never stop the game.
local exports = {
  name = "donkeybox", version = "0.2", license = "MIT", author = { name = "DonkeyBox" },
  description = "DonkeyBox install progress panel",
}
local db = exports

function db.startplugin()
  local path = os.getenv("DONKEYBOX_STATUS")
  local st = { status = "starting...", label = "", pct = 0, detail = "", floor = "-", log = {} }
  local tick = 0
  local X0, X1 = 0.505, 0.975          -- panel, as a fraction of the whole cabinet width


  local function read()
    if not path then return end
    local f = io.open(path, "r"); if not f then return end
    local l = {}
    for line in f:lines() do l[#l + 1] = line end
    f:close()
    st.status, st.label = l[1] or "", l[2] or ""
    st.pct = tonumber(l[3] or "0") or 0
    st.detail, st.floor = l[4] or "", l[5] or "-"
    st.log = {}
    for i = 6, #l do st.log[#st.log + 1] = l[i] end
  end

  -- Only draw while the cabinet view is showing (Tab > Video Options switches to "Game Only").
  local function panel_showing()
    local ok, name = pcall(function()
      local t = manager.machine.render.ui_target
      return t.view_names[t.view_index]
    end)
    if ok and type(name) == "string" then return name:find("Cabinet", 1, true) ~= nil end
    return os.getenv("DONKEYBOX_PANEL") ~= "no"
  end

  -- Text width as a fraction of the screen (MAME's UI font), or a safe guess if that call isn't there.
  local function width(t)
    local ok, w = pcall(function() return manager.ui:get_string_width(t) end)
    if ok and type(w) == "number" then return w end
    return #t * (X1 - X0) / 40
  end
  -- Word-wrap to the panel width; very long words get cut into pieces.
  local cache = {}
  local function wrap(t)
    if cache[t or ""] then return cache[t or ""] end
    local key, out, cur = t or "", {}, ""
    for w0 in (t or ""):gmatch("%S+") do
      local word = w0
      local try = (cur == "") and word or (cur .. " " .. word)
      if width(try) <= (X1 - X0) then cur = try
      else
        if cur ~= "" then out[#out + 1] = cur end
        while width(word) > (X1 - X0) and #word > 1 do
          local n = #word
          while n > 1 and width(word:sub(1, n)) > (X1 - X0) do n = n - 1 end
          out[#out + 1] = word:sub(1, n); word = word:sub(n + 1)
        end
        cur = word
      end
    end
    if cur ~= "" then out[#out + 1] = cur end
    cache[key] = out
    return out
  end
  local c_text
  local LH = 0.035                     -- line height
  local function lines(y, t, color, maxl)
    local w = wrap(t)
    for i = 1, math.min(#w, maxl or #w) do c_text(y, w[i], color); y = y + LH end
    return y
  end
  c_text = function(y, t, color) manager.machine.render.ui_container:draw_text(X0, y, t, color) end

  local function draw()
    if not panel_showing() then return end
    tick = tick + 1
    if tick % 30 == 1 then pcall(read); cache = {} end
    local c = manager.machine.render.ui_container
    local y = 0.09
    c_text(y, "ELEVATOR: FLOOR " .. st.floor, 0xffffcc00); y = y + 0.05
    y = lines(y, st.status, 0xffffffff, 3) + 0.01
    y = lines(y, st.label, 0xffffcc00, 2) + 0.005
    -- the girder progress bar, with a barrel
    c:draw_box(X0, y, X1, y + 0.03, 0xffb22222, 0xff2a0808)
    local p
    if st.pct >= 0 then
      p = math.min(st.pct, 100) / 100
      c:draw_box(X0, y, X0 + (X1 - X0) * p, y + 0.03, 0xffff4444, 0xffcc2222)
    else
      p = (tick % 240) / 120; if p > 1 then p = 2 - p end
    end
    local bx = X0 + (X1 - X0 - 0.02) * p
    c:draw_box(bx, y - 0.005, bx + 0.02, y + 0.035, 0xffffcc00, (tick % 20 < 10) and 0xff8b4513 or 0xffa0522d)
    y = y + 0.05
    local d = st.detail
    if st.pct >= 0 then d = string.format("%d%%  %s", st.pct, st.detail) end
    y = lines(y, d, 0xffdddddd, 2) + 0.03
    -- recent log, newest at the bottom, wrapped, as much as fits above the controls hint
    local bottom, rows = 0.87, {}
    for i = #st.log, 1, -1 do
      local w = wrap(st.log[i])
      for j = #w, 1, -1 do table.insert(rows, 1, w[j]) end
      if y + #rows * LH > bottom then break end
    end
    while #rows > 0 and y + #rows * LH > bottom do table.remove(rows, 1) end
    for _, r in ipairs(rows) do c_text(y, r, 0xff88bb88); y = y + LH end
    c_text(0.90, "5 = COIN   1 = START   ARROWS + CTRL = JUMP", 0xff8888aa)
  end

  if emu.register_frame_done then
    emu.register_frame_done(function() pcall(draw) end)
  else
    db.sub = emu.add_machine_frame_notifier(function() pcall(draw) end)
  end
end

return exports
