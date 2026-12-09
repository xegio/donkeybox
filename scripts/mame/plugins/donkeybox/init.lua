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

  local function fit(s, n) s = s or ""; if #s > n then return s:sub(1, n - 1) .. "~" end; return s end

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

  local function draw()
    if not panel_showing() then return end
    tick = tick + 1
    if tick % 30 == 1 then pcall(read) end
    local c = manager.machine.render.ui_container
    local y = 0.09
    c:draw_text(X0, y, "ELEVATOR: FLOOR " .. st.floor, 0xffffcc00); y = y + 0.05
    c:draw_text(X0, y, fit(st.status, 52), 0xffffffff); y = y + 0.06
    c:draw_text(X0, y, fit(st.label, 52), 0xffffcc00); y = y + 0.045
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
    if st.pct >= 0 then c:draw_text(X0, y, string.format("%d%%  %s", st.pct, fit(st.detail, 44)), 0xffdddddd)
    else c:draw_text(X0, y, fit(st.detail, 52), 0xffdddddd) end
    y = y + 0.07
    for i = math.max(1, #st.log - 11), #st.log do
      c:draw_text(X0, y, fit(st.log[i], 56), 0xff88bb88); y = y + 0.04
    end
    c:draw_text(X0, 0.90, "5 = COIN   1 = START   ARROWS + CTRL = JUMP", 0xff8888aa)
  end

  -- frame_done runs right after MAME draws its UI, so our panel survives to the screen.
  -- (add_machine_frame_notifier runs earlier and the UI layer is wiped after it: nothing shows.)
  if emu.register_frame_done then
    emu.register_frame_done(function() pcall(draw) end)
  else
    db.sub = emu.add_machine_frame_notifier(function() pcall(draw) end)
  end
end

return exports
