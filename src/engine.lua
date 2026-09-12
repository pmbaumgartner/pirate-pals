-- Engine core: state registry + shared juice (floating text, particles,
-- screen shake, banner, iris transition). Each state is a table with
-- optional enter(arg), plus update(dt) and draw(); states register
-- themselves into engine.states at require time.
local util = require 'src.util'
local palette = require 'src.palette'
local font = require 'src.font'
local CO = palette.CO
local gfx = love.graphics

local VW, VH = 320, 180

local M = {
  states = {},
  cur = 'title',
  gt = 0, -- global clock, drives all idle animation
  floaters = {},
  parts = {},
  shake = { t = 0, mag = 0 },
  trans = { on = false, t = 0, text = '', cb = nil, called = true },
  banner = { text = '', t = 9, dur = 0, color = CO.white },
  toast = { text = '', t = 9, dur = 0, color = CO.white },
}

function M.setState(name, arg)
  M.floaters = {}
  M.parts = {}
  M.banner = { text = '', t = 9, dur = 0, color = CO.white }
  M.cur = name
  local st = assert(M.states[name], 'unknown state: ' .. tostring(name))
  if st.enter then st.enter(arg) end
end

-- Iris wipe: closes, fires cb at the midpoint (swap states there), reopens.
function M.transition(text, cb)
  M.trans = { on = true, t = 0, text = text or '', cb = cb, called = false }
end

function M.showBanner(text, color, dur)
  M.banner = { text = text, t = 0, dur = dur or 1.1, color = color or CO.gold }
end

-- Small top-right corner notice for system feedback (mute toggle, dev
-- cheats) that shouldn't cover the playfield the way showBanner does.
function M.showToast(text, color, dur)
  M.toast = { text = text, t = 0, dur = dur or 1.1, color = color or CO.gold }
end

-- The backing and shadow are part of the packing footprint.  Coordinates are
-- rounded at draw time, so placement deliberately uses those rounded pixels.
local function floatBox(x, y, sc, text)
  local w = font.textWidth(text, sc)
  local rx, ry = util.round(x), util.round(y)
  local left = rx - math.floor(w / 2) - 2
  return left, ry - 1, rx - math.floor(w / 2) + math.max(w + 2, w + sc),
    ry + math.max(5 * sc + 1, 6 * sc)
end

function M.addFloat(x, y, text, color, sc, decorative)
  sc = sc or 1
  local w = font.textWidth(text, sc)
  local travel = 14 * 0.9
  -- Keep the whole upward path legal, including the final shadow pixel.
  local lo = math.ceil(travel + 1)
  local hi = math.floor(VH - math.max(5 * sc + 1, 6 * sc))
  local half = math.floor(w / 2)
  local xmin = half + 2
  local xmax = math.floor(VW - (w - half + math.max(sc, 2)))
  if xmin > xmax or lo > hi then
    if decorative then return false end
    error('gameplay feedback exceeds canvas dimensions: ' .. tostring(text))
  end
  x = util.round(util.clamp(x, xmin, xmax))
  y = util.round(util.clamp(y, lo, hi))

  local function fits(cx, candidate)
    local l, t, r, b = floatBox(cx, candidate, sc, text)
    if l < 0 or r > VW or t - travel < 0 or b > VH then return false end
    for _, f in ipairs(M.floaters) do
      local fl, ft, fr, fb = floatBox(f.x, f.y, f.sc, f.text)
      -- One spare pixel handles a live floater whose unrounded phase differs
      -- from this newly rounded spawn; both then rise at the same speed.
      if l < fr and fl < r and t < fb + 1 and ft < b + 1 then
        if decorative or f.gameplay then return false end
      end
    end
    return true
  end

  local function search(cx)
    for d = 0, math.max(y - lo, hi - y) do
      local a, b = y - d, y + d
      if a >= lo and a <= hi and fits(cx, a) then return a end
      if d > 0 and b >= lo and b <= hi and fits(cx, b) then return b end
    end
  end

  -- Try the requested column first, then bounded horizontal columns. This
  -- gives gameplay a real capacity escape without ever accepting overlap.
  local bestX, bestY = x, search(x)
  if not bestY and not decorative then
    for d = 1, math.max(x - xmin, xmax - x) do
      local a, b = x - d, x + d
      bestY = a >= xmin and search(a)
      if bestY then bestX = a; break end
      bestY = b <= xmax and search(b)
      if bestY then bestX = b; break end
    end
  end
  -- Chatter is optional. Gameplay callers do not inspect admission, so a
  -- physically full canvas must fail explicitly rather than lose feedback.
  -- Supported encounter bursts fit the vertical/horizontal search above.
  if not bestY then
    if decorative then return false end
    error('gameplay feedback exhausted canvas space: ' .. tostring(text))
  end
  if not decorative then
    local l, t, r, b = floatBox(bestX, bestY, sc, text)
    for i = #M.floaters, 1, -1 do
      local f = M.floaters[i]
      local fl, ft, fr, fb = floatBox(f.x, f.y, f.sc, f.text)
      if not f.gameplay and l < fr and fl < r and t < fb + 1 and ft < b + 1 then table.remove(M.floaters, i) end
    end
  end
  M.floaters[#M.floaters + 1] = { x = bestX, y = bestY, text = text, color = color or CO.white, sc = sc, t = 0, dur = 0.9, gameplay = not decorative }
  return true
end

function M.addParts(x, y, n, color, spd, grav)
  for _ = 1, n do
    local a = love.math.random() * math.pi * 2
    local v = (0.3 + love.math.random()) * (spd or 30)
    M.parts[#M.parts + 1] = {
      x = x, y = y, vx = math.cos(a) * v, vy = math.sin(a) * v,
      t = 0, dur = 0.35 + love.math.random() * 0.3,
      color = color or CO.gold, grav = grav or 0,
    }
  end
end

function M.shakeIt(mag, dur)
  M.shake.mag = mag
  M.shake.t = dur
end

function M.updateFx(dt)
  for i = #M.floaters, 1, -1 do
    local f = M.floaters[i]
    f.t = f.t + dt
    f.y = f.y - dt * 14
    if f.t > f.dur then table.remove(M.floaters, i) end
  end
  for i = #M.parts, 1, -1 do
    local p = M.parts[i]
    p.t = p.t + dt
    p.x = p.x + p.vx * dt
    p.y = p.y + p.vy * dt
    p.vy = p.vy + p.grav * dt
    if p.t > p.dur then table.remove(M.parts, i) end
  end
  if M.shake.t > 0 then M.shake.t = M.shake.t - dt end
  if M.banner.t < M.banner.dur + 0.4 then M.banner.t = M.banner.t + dt end
  if M.toast.t < M.toast.dur + 0.4 then M.toast.t = M.toast.t + dt end
  local tr = M.trans
  if tr.on then
    tr.t = tr.t + dt
    if tr.t >= 0.32 and not tr.called then
      tr.called = true
      if tr.cb then tr.cb() end
    end
    if tr.t >= 1.2 then tr.on = false end
  end
end

function M.drawFx()
  for _, p in ipairs(M.parts) do
    gfx.setColor(p.color)
    local s = (p.t / p.dur < 0.6) and 2 or 1
    gfx.rectangle('fill', util.round(p.x), util.round(p.y), s, s)
  end
  local FLOAT_BACKING = true -- ink strip behind floaters; toggle off if it reads too heavy
  for _, f in ipairs(M.floaters) do
    local fx, fy = util.round(f.x), util.round(f.y)
    if FLOAT_BACKING then
      local w = font.textWidth(f.text, f.sc)
      gfx.setColor(CO.ink[1], CO.ink[2], CO.ink[3], 0.5)
      gfx.rectangle('fill', fx - math.floor(w / 2) - 2, fy - 1, w + 4, 5 * f.sc + 2)
    end
    font.drawTextO(f.text, fx, fy, f.color, f.sc, 'center')
  end
end

function M.drawBanner()
  local b = M.banner
  if b.t >= b.dur then return end
  local a
  if b.t < 0.15 then a = b.t / 0.15
  elseif b.t > b.dur - 0.25 then a = (b.dur - b.t) / 0.25
  else a = 1 end
  a = util.clamp(a, 0, 1)
  gfx.setColor(CO.ink[1], CO.ink[2], CO.ink[3], a * 0.85)
  gfx.rectangle('fill', 0, 66, VW, 26)
  local c = b.color
  font.drawText(b.text, VW / 2, 74, { c[1], c[2], c[3], a }, 2, 'center')
end

function M.drawToast()
  local b = M.toast
  if b.t >= b.dur then return end
  local a
  if b.t < 0.15 then a = b.t / 0.15
  elseif b.t > b.dur - 0.25 then a = (b.dur - b.t) / 0.25
  else a = 1 end
  a = util.clamp(a, 0, 1)
  local c = b.color
  -- Ink strip behind the toast (like FLOAT_BACKING) so it stays readable
  -- over any state — the other overlay layers already paint their own.
  local w = font.textWidth(b.text, 1)
  gfx.setColor(CO.ink[1], CO.ink[2], CO.ink[3], a * 0.5)
  gfx.rectangle('fill', VW - 4 - w - 2, 21, w + 4, 7)
  font.drawTextO(b.text, VW - 4, 22, { c[1], c[2], c[3], a }, 1, 'right')
end

function M.drawTrans()
  local tr = M.trans
  if not tr.on then return end
  local t = tr.t
  local a
  if t < 0.32 then a = t / 0.32
  elseif t < 0.82 then a = 1
  else a = 1 - (t - 0.82) / 0.38 end
  a = util.clamp(a, 0, 1)
  local h = util.round(util.ease(a) * (VH / 2 + 2))
  gfx.setColor(CO.ink)
  gfx.rectangle('fill', 0, 0, VW, h)
  gfx.rectangle('fill', 0, VH - h, VW, h)
  if a > 0.9 and tr.text ~= '' then
    font.drawText(tr.text, VW / 2, VH / 2 - 5, CO.gold, 2, 'center')
  end
end

return M
