-- DonkeyBox: draws live install progress into the cabinet panel (see artwork/dkong/default.lay).
-- DONKEYBOX_THEME=pacman (the bigsad switch): the same panel in maze colors, with dots and a chomper.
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
  local pause_path = os.getenv("DONKEYBOX_PAUSE")   -- the all-in-one window asks for a pause through this file
  local pause_why = nil
  local st = { status = "starting...", label = "", pct = 0, detail = "", floor = "-", log = {} }
  local tick = 0
  local pac = os.getenv("DONKEYBOX_THEME") == "pacman"
  -- draw_* uses fractions of the whole window, but the cabinet (1600 x 1000) keeps its shape: in a wider or taller
  -- window it sits between black bars. CX/CY turn a place in the cabinet into a place in the window.
  local OX, SX, OY, SY = 0, 1, 0, 1
  local function CX(f) return OX + SX * f end
  local function CY(f) return OY + SY * f end
  local X0, X1 = 0.505, 0.975          -- panel text, left and right edge (set for real in fit())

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
  local function read_pause()
    pause_why = nil
    if not pause_path then return end
    local f = io.open(pause_path, "r"); if not f then return end
    pause_why = f:read("l") or "PAUSED"; f:close()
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
  local fitted = 0
  local function fit()
    local ok, w, h, pa = pcall(function()
      local t = manager.machine.render.ui_target
      return t.width, t.height, t.pixel_aspect
    end)
    OX, SX, OY, SY = 0, 1, 0, 1
    if ok and type(w) == "number" and type(h) == "number" and w > 0 and h > 0 then
      if type(pa) ~= "number" or pa <= 0 then pa = 1 end
      local a = (w * pa / h) / 1.6      -- window shape against cabinet shape
      if a > 1 then SX = 1 / a; OX = (1 - SX) / 2 else SY = a; OY = (1 - SY) / 2 end
    end
    X0, X1 = CX(0.505), CX(0.975)
    if fitted ~= X1 - X0 then fitted = X1 - X0; cache = {} end   -- other width, other line breaks
  end
  local c_text
  local LH = 0.035                     -- line height (the font follows the window, not the cabinet)
  local function lines(y, t, color, maxl)
    local w = wrap(t)
    for i = 1, math.min(#w, maxl or #w) do c_text(y, w[i], color); y = y + LH end
    return y
  end
  c_text = function(y, t, color) manager.machine.render.ui_container:draw_text(X0, y, t, color) end

  -- The installer needs you in the terminal: pause the game, resume when you're done.
  local paused_by_us = false
  local function auto_pause()
    local m = manager.machine
    local why = pause_why
    if st.status:find("WAITING FOR YOU", 1, true) then why = why or "ANSWER IN THE TERMINAL" end
    local waiting = why ~= nil
    -- MAME 0.264 has emu.pause()/emu.unpause(); machine:pause() doesn't exist there.
    if waiting and not m.paused then
      if emu.pause then emu.pause() else m:pause() end
      paused_by_us = true
    elseif not waiting and paused_by_us then
      if m.paused then if emu.unpause then emu.unpause() else m:resume() end end
      paused_by_us = false
    end
    if waiting then
      local cc = m.render.ui_container
      cc:draw_box(CX(0.04), 0.44, CX(0.44), 0.56, 0xffffcc00, 0xdd000000)
      local gx = CX(0.24)   -- middle of the game screen
      if tick % 60 < 40 then cc:draw_text(gx - width("PAUSED") / 2, 0.46, "PAUSED", 0xffffcc00) end
      cc:draw_text(gx - width(why) / 2, 0.50, why, 0xffffffff)
    end
  end

  local function draw()
    tick = tick + 1
    if tick % 30 == 1 then pcall(read); cache = {} end
    if tick % 10 == 1 then pcall(read_pause) end
    pcall(fit)
    pcall(auto_pause)
    if not panel_showing() then return end
    local c = manager.machine.render.ui_container
    local y = CY(0.09)
    c_text(y, (pac and "LEVEL " or "ELEVATOR: FLOOR ") .. st.floor, 0xffffcc00); y = y + 0.05
    y = lines(y, st.status, 0xffffffff, 3) + 0.01
    y = lines(y, st.label, 0xffffcc00, 2) + 0.005
    local p
    if st.pct >= 0 then p = math.min(st.pct, 100) / 100
    else p = (tick % 240) / 120; if p > 1 then p = 2 - p end end
    local bw = 0.02 * SX
    local bx = X0 + (X1 - X0 - bw) * p
    if pac then
      -- a maze lane: dots ahead of the chomper, eaten lane behind it; the chomper's mouth opens and shuts
      c:draw_box(X0, y, X1, y + 0.03, 0xff2121ff, 0xff000022)
      local n = 24
      for i = 0, n - 1 do
        local dx = X0 + (X1 - X0) * (i + 0.5) / n
        if dx > bx + bw then c:draw_box(dx - 0.003 * SX, y + 0.012, dx + 0.003 * SX, y + 0.018, 0xffffb8ae, 0xffffb8ae) end
      end
      c:draw_box(bx, y - 0.005, bx + bw, y + 0.035, 0xffffd800, 0xffffd800)
      if tick % 20 < 10 then c:draw_box(bx + bw * 0.5, y + 0.010, bx + bw, y + 0.020, 0xff000022, 0xff000022) end
    else
      -- the girder progress bar, with a barrel
      c:draw_box(X0, y, X1, y + 0.03, 0xffb22222, 0xff2a0808)
      if st.pct >= 0 then c:draw_box(X0, y, X0 + (X1 - X0) * p, y + 0.03, 0xffff4444, 0xffcc2222) end
      c:draw_box(bx, y - 0.005, bx + bw, y + 0.035, 0xffffcc00, (tick % 20 < 10) and 0xff8b4513 or 0xffa0522d)
    end
    y = y + 0.05
    local d = st.detail
    if st.pct >= 0 then d = string.format("%d%%  %s", st.pct, st.detail) end
    y = lines(y, d, 0xffdddddd, 2) + 0.03
    -- recent log in a little terminal window, newest at the bottom, wrapped to fit
    local ty, bottom = y, CY(0.875)
    local L, R = X0 - 0.008 * SX, X1 + 0.006 * SX
    c:draw_box(L, ty, R, bottom, 0xff33cc33, 0xff000000)
    c:draw_box(L, ty, R, ty + 0.032, 0xff33cc33, 0xff123012)
    c_text(ty + 0.002, "donkeybox@laptop: tail -f donkeybox.log", 0xffbbffbb)
    y = ty + 0.04
    local rows = {}
    for i = #st.log, 1, -1 do
      local w = wrap(st.log[i])
      for j = #w, 1, -1 do table.insert(rows, 1, w[j]) end
      if y + #rows * LH > bottom - 0.005 then break end
    end
    while #rows > 0 and y + #rows * LH > bottom - 0.005 do table.remove(rows, 1) end
    for _, r in ipairs(rows) do c_text(y, r, 0xff33ff33); y = y + LH end
    if tick % 60 < 30 then c_text(y, "_", 0xff33ff33) end   -- blinking cursor
    local keys = pac and "5 = COIN   1 = START   ARROWS = MOVE" or "5 = COIN   1 = START   ARROWS + CTRL = JUMP"
    if width(keys) > X1 - X0 then keys = pac and "5=COIN 1=START ARROWS=MOVE" or "5=COIN 1=START ARROWS+CTRL=JUMP" end
    c_text(CY(0.90), keys, 0xff8888aa)
  end

  if emu.register_frame_done then
    emu.register_frame_done(function() pcall(draw) end)
  else
    db.sub = emu.add_machine_frame_notifier(function() pcall(draw) end)
  end
end

return exports
