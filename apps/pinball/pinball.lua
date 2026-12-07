-- Pinball: a retro 90s pinball table for the round screen.
-- The whole table is one big circle. Tap and hold to flip BOTH
-- flippers together; tap with the ball in the plunger lane to
-- launch it. Three balls a game, best score kept in the store.
-- Cover-based partial canvas drawing; physics on elapsed time.

local CX, CY = 233, 233
local R_OUT = 230          -- chrome rim outer edge
local R_PF = 214           -- playfield wall radius
local BR = 9               -- ball radius
local GRAV = 1050          -- px per second squared
local MAXV = 1500

-- palette: neon on deep purple, chrome rails, cream bats
local CHROME_D = 0x565B63
local CHROME = 0x9AA0A8
local CHROME_L = 0xE8EAED
local CREAM = 0xF2EDE4
local RUBBER = 0xE5484D
local PALE = 0xD8D5CC
local DIM = 0x8E8CA8
local INK = 0x14041F
local PINK = 0xFF2E88
local CYAN = 0x00C2FF
local YELL = 0xFFC400
local MAG = 0xB04DFF

local score = 0
local best = store.get("best") or 0
local balls_left = 3
local state = "serve" -- serve, play, over
local bx, by, vx, vy = 426, 300, 0, 0
local pressed = false
local settle_t = 0
local last_tick_snd = 0

-- ---------- background: a pure function of position ----------
-- horizontal bands (gradient plus a magenta glow band) with a
-- wood-plank plunger lane on the right, so any patch of it can
-- be repainted exactly by the cover pass
local function lerp(a, b, t)
  local ar, ag, ab = (a >> 16) & 255, (a >> 8) & 255, a & 255
  local br, bg, bb = (b >> 16) & 255, (b >> 8) & 255, b & 255
  local r = math.floor(ar + (br - ar) * t + 0.5)
  local g = math.floor(ag + (bg - ag) * t + 0.5)
  local bl = math.floor(ab + (bb - ab) * t + 0.5)
  return (r << 16) | (g << 8) | bl
end

local function band_color(y)
  local t = (y - (CY - R_PF)) / (2 * R_PF)
  if t < 0 then t = 0 elseif t > 1 then t = 1 end
  local col = lerp(0x341058, 0x0D0620, t)
  local d = math.abs(y - 172)
  if d < 95 then -- glow behind the bumper cluster
    col = lerp(col, 0x5C1660, (1 - d / 95) * 0.45)
  end
  return col
end

local WOOD = {0x8A5A2B, 0x7C4E22, 0x96662F, 0x835523}
local function wood_color(y)
  return WOOD[(math.floor(y / 26) % 4) + 1]
end

-- deterministic speckle stars, fixed at start-up
local stars = {}
do
  local s = 1234567
  local function rnd()
    s = (s * 1103515245 + 12345) & 0x7FFFFFFF
    return s / 0x7FFFFFFF
  end
  local cols = {0xBFEFFF, 0xFFFFFF, 0xFFB3D1, 0xFFE9A8}
  for i = 1, 110 do
    local a = rnd() * 6.28318
    local r = math.sqrt(rnd()) * (R_PF - 12)
    local x = CX + math.floor(math.cos(a) * r)
    local y = CY + math.floor(math.sin(a) * r)
    if x < 408 then -- keep the lane wood clean
      stars[#stars + 1] = {x = x, y = y, c = cols[(i % 4) + 1]}
    end
  end
end

-- ---------- table geometry ----------
-- the plunger lane runs up the right side and curves around
-- the top as an orbit rail at radius ~182 from the centre, so
-- the launched ball follows the wall all the way around
local LANE_X = 413                       -- plunger rail x
local RAIL = {x1 = LANE_X, y1 = 206, x2 = LANE_X, y2 = 330}
local CURVE = {
  {x1 = 413, y1 = 206, x2 = 393, y2 = 146},
  {x1 = 393, y1 = 146, x2 = 360, y2 = 103},
  {x1 = 360, y1 = 103, x2 = 331, y2 = 80},
}
local GUIDE_L = {x1 = 104, y1 = 316, x2 = 172, y2 = 368}
local GUIDE_R = {x1 = 362, y1 = 316, x2 = 294, y2 = 368}
local SLING_L = {x1 = 146, y1 = 262, x2 = 186, y2 = 300,
                 ix = 146, iy = 302, flash = 0}
local SLING_R = {x1 = 320, y1 = 262, x2 = 280, y2 = 300,
                 ix = 320, iy = 302, flash = 0}

local bumpers = {
  {x = 168, y = 148, r = 25, col = PINK, cap = 0xFF7AB3, flash = 0},
  {x = 298, y = 148, r = 25, col = CYAN, cap = 0x7ADEFF, flash = 0},
  {x = 233, y = 210, r = 25, col = YELL, cap = 0xFFDE6B, flash = 0},
}

local rollovers = {
  {x = 185, y = 53, ch = "P", lit = false, out = true},
  {x = 233, y = 47, ch = "I", lit = false, out = true},
  {x = 281, y = 53, ch = "N", lit = false, out = true},
}

local target = {x = 94, y = 208, r = 13, cool = 0}

-- rubber posts on the orbit's left descent: a ball hugging
-- the wall clips them and deflects into the bumper field
local posts = {
  {x = 130, y = 62, r = 7, cool = 0},
  {x = 74, y = 130, r = 7, cool = 0},
}

-- flippers: pivot, length, rest and up angles in radians
-- (screen coords, y down, angle from the +x axis)
local FLIP_LEN = 50
local flippers = {
  {px = 180, py = 376, rest = 0.576, up = -0.576, ang = 0.576},
  {px = 286, py = 376, rest = 2.566, up = 3.717, ang = 2.566},
}
local FLIP_UP_W = 20.0     -- rad/s swinging up
local FLIP_DN_W = 9.0      -- rad/s falling back

local function flip_tip(f)
  return f.px + math.cos(f.ang) * FLIP_LEN,
         f.py + math.sin(f.ang) * FLIP_LEN
end

-- ---------- game flow ----------
local function serve_ball()
  state = "serve"
  bx, by, vx, vy = 426, 300, 0, 0
end

local function new_game()
  score = 0
  balls_left = 3
  for _, r in ipairs(rollovers) do r.lit = false end
  serve_ball()
end

local function launch()
  if state ~= "serve" then return end
  state = "play"
  vy = -(1180 + math.random(0, 90))
  vx = 0
  sound.effect("powerup", {volume = 45})
end

local function drain()
  balls_left = balls_left - 1
  if balls_left <= 0 then
    state = "over"
    if score > best then
      best = score
      store.set("best", best)
    end
    sound.effect("lose", {volume = 55})
  else
    sound.effect("explosion", {volume = 45})
    serve_ball()
  end
end

local function add_score(n)
  score = score + n
end

-- ---------- physics ----------
local function collide_segment(s, rad, rest)
  local dx, dy = s.x2 - s.x1, s.y2 - s.y1
  local len2 = dx * dx + dy * dy
  local t = ((bx - s.x1) * dx + (by - s.y1) * dy) / len2
  if t < 0 then t = 0 elseif t > 1 then t = 1 end
  local qx, qy = s.x1 + dx * t, s.y1 + dy * t
  local nx, ny = bx - qx, by - qy
  local d2 = nx * nx + ny * ny
  local rr = BR + rad
  if d2 >= rr * rr or d2 == 0 then return nil end
  local d = math.sqrt(d2)
  nx, ny = nx / d, ny / d
  bx = qx + nx * rr
  by = qy + ny * rr
  local vn = vx * nx + vy * ny
  if vn < 0 then
    vx = vx - (1 + rest) * vn * nx
    vy = vy - (1 + rest) * vn * ny
  end
  return nx, ny
end

local function collide_flipper(f)
  local tx, ty = flip_tip(f)
  local dx, dy = tx - f.px, ty - f.py
  local len2 = dx * dx + dy * dy
  local t = ((bx - f.px) * dx + (by - f.py) * dy) / len2
  if t < 0 then t = 0 elseif t > 1 then t = 1 end
  local qx, qy = f.px + dx * t, f.py + dy * t
  local nx, ny = bx - qx, by - qy
  local d2 = nx * nx + ny * ny
  local rr = BR + 9
  if d2 >= rr * rr or d2 == 0 then return end
  local d = math.sqrt(d2)
  nx, ny = nx / d, ny / d
  bx = qx + nx * rr
  by = qy + ny * rr
  -- surface velocity of the bat at the contact point
  local w = f.w or 0
  local rx, ry = qx - f.px, qy - f.py
  local svx, svy = -w * ry, w * rx
  local rvx, rvy = vx - svx, vy - svy
  local vn = rvx * nx + rvy * ny
  if vn < 0 then
    rvx = rvx - 1.35 * vn * nx
    rvy = rvy - 1.35 * vn * ny
    vx, vy = rvx + svx, rvy + svy
    if w ~= 0 then sound.effect("hit", {volume = 35}) end
  end
end

local function physics(dt)
  -- flippers chase their target angle
  for _, f in ipairs(flippers) do
    local goal = pressed and f.up or f.rest
    if f.ang < goal then
      local w = pressed and FLIP_UP_W or FLIP_DN_W
      f.ang = math.min(f.ang + w * dt, goal)
      f.w = w
    elseif f.ang > goal then
      local w = pressed and FLIP_UP_W or FLIP_DN_W
      f.ang = math.max(f.ang - w * dt, goal)
      f.w = -w
    else
      f.w = 0
    end
  end
  if state ~= "play" then return end

  vy = vy + GRAV * dt
  local sp2 = vx * vx + vy * vy
  if sp2 > MAXV * MAXV then
    local s = MAXV / math.sqrt(sp2)
    vx, vy = vx * s, vy * s
  end
  bx = bx + vx * dt
  by = by + vy * dt

  -- circular wall, with the drain gap at the bottom
  local dx, dy = bx - CX, by - CY
  local dist = math.sqrt(dx * dx + dy * dy)
  local ang = math.atan(dy, dx)
  local in_drain = ang > 1.08 and ang < 2.06 and dist > 148
  if dist > R_PF - BR and not in_drain then
    local nx, ny = dx / dist, dy / dist
    bx = CX + nx * (R_PF - BR)
    by = CY + ny * (R_PF - BR)
    local vn = vx * nx + vy * ny
    if vn > 0 then
      vx = vx - 1.5 * vn * nx
      vy = vy - 1.5 * vn * ny
      local now = time.now()
      if now - last_tick_snd > 0.07 and vn > 120 then
        last_tick_snd = now
        sound.effect("tick", {volume = 10})
      end
    end
  end

  collide_segment(RAIL, 4, 0.45)
  for _, s in ipairs(CURVE) do collide_segment(s, 4, 0.45) end
  collide_segment(GUIDE_L, 4, 0.4)
  collide_segment(GUIDE_R, 4, 0.4)

  -- slingshots: a hit on the face kicks the ball away
  for _, s in ipairs({SLING_L, SLING_R}) do
    if s.flash > 0 then s.flash = s.flash - dt end
    local nx, ny = collide_segment(s, 5, 0.5)
    if nx then
      -- kick away from the triangle interior
      local kx, ky = bx - s.ix, by - s.iy
      local kd = math.sqrt(kx * kx + ky * ky)
      if kd > 0 then
        vx = vx + (kx / kd) * 300
        vy = vy + (ky / kd) * 300
      end
      if s.flash <= 0 then
        add_score(50)
        sound.effect("hit", {volume = 32})
      end
      s.flash = 0.13
    end
  end

  -- pop bumpers
  for _, b in ipairs(bumpers) do
    if b.flash > 0 then b.flash = b.flash - dt end
    local bdx, bdy = bx - b.x, by - b.y
    local bd = math.sqrt(bdx * bdx + bdy * bdy)
    local rr = BR + b.r
    if bd < rr and bd > 0 then
      local nx, ny = bdx / bd, bdy / bd
      bx = b.x + nx * rr
      by = b.y + ny * rr
      local tvx, tvy = vx - 2 * (vx * nx + vy * ny) * nx,
                       vy - 2 * (vx * nx + vy * ny) * ny
      local ts = math.sqrt(tvx * tvx + tvy * tvy)
      local out = math.max(ts, 540)
      vx, vy = nx * out + (tvx - (tvx * nx + tvy * ny) * nx) * 0.3,
               ny * out + (tvy - (tvx * nx + tvy * ny) * ny) * 0.3
      if b.flash <= 0 then
        add_score(100)
        sound.effect("coin", {volume = 42})
      end
      b.flash = 0.13
    end
  end

  -- rollover sensors
  for _, r in ipairs(rollovers) do
    local rdx, rdy = bx - r.x, by - r.y
    local rd2 = rdx * rdx + rdy * rdy
    if rd2 < 13 * 13 then
      if r.out and not r.lit then
        r.lit = true
        add_score(250)
        sound.effect("coin", {volume = 38})
        local all = true
        for _, q in ipairs(rollovers) do
          if not q.lit then all = false end
        end
        if all then
          add_score(5000)
          for _, q in ipairs(rollovers) do q.lit = false end
          sound.effect("win", {volume = 55})
        end
      end
      r.out = false
    elseif rd2 > 24 * 24 then
      r.out = true
    end
  end

  -- wall target
  if target.cool > 0 then target.cool = target.cool - dt end
  local tdx, tdy = bx - target.x, by - target.y
  if tdx * tdx + tdy * tdy < (BR + target.r) * (BR + target.r) then
    local td = math.sqrt(tdx * tdx + tdy * tdy)
    if td > 0 then
      local nx, ny = tdx / td, tdy / td
      bx = target.x + nx * (BR + target.r)
      by = target.y + ny * (BR + target.r)
      local vn = vx * nx + vy * ny
      if vn < 0 then
        vx = vx - 1.8 * vn * nx
        vy = vy - 1.8 * vn * ny
      end
      if target.cool <= 0 then
        target.cool = 0.35
        add_score(150)
        sound.effect("coin", {volume = 45})
      end
    end
  end

  -- rubber posts
  for _, p in ipairs(posts) do
    if p.cool > 0 then p.cool = p.cool - dt end
    local pdx, pdy = bx - p.x, by - p.y
    local pd2 = pdx * pdx + pdy * pdy
    local prr = BR + p.r
    if pd2 < prr * prr and pd2 > 0 then
      local pd = math.sqrt(pd2)
      local nx, ny = pdx / pd, pdy / pd
      bx = p.x + nx * prr
      by = p.y + ny * prr
      local vn = vx * nx + vy * ny
      if vn < 0 then
        vx = vx - 1.75 * vn * nx
        vy = vy - 1.75 * vn * ny
        if p.cool <= 0 then
          p.cool = 0.2
          add_score(10)
          sound.effect("tick", {volume = 22})
        end
      end
    end
  end

  for _, f in ipairs(flippers) do collide_flipper(f) end

  -- a ball that finds its way back into the plunger lane and
  -- settles there is auto-plunged back into play
  if bx > LANE_X + 2 and by > 258 then
    if vx * vx + vy * vy < 45 * 45 then
      settle_t = settle_t + dt
      if settle_t > 0.6 then
        settle_t = 0
        vx = 0
        vy = -1220
        sound.effect("powerup", {volume = 40})
      end
    else
      settle_t = 0
    end
  else
    settle_t = 0
  end

  if by > 472 then drain() end
end

-- launcher icon: a bumper trio and a ball over a flipper
do
  local ic = ui.canvas{w = 96, h = 96, color = 0x1A0830}
  ic:circle(48, 48, 45, 0x9AA0A8, {fill = true})
  ic:circle(48, 48, 40, 0x2A0A4A, {fill = true})
  ic:circle(32, 34, 11, PINK, {fill = true})
  ic:circle(64, 34, 11, CYAN, {fill = true})
  ic:circle(48, 52, 11, YELL, {fill = true})
  ic:circle(66, 66, 7, 0xEDEFF2, {fill = true})
  ic:rect(18, 78, 26, 7, CREAM, {fill = true, radius = 3})
  ic:rect(52, 78, 26, 7, CREAM, {fill = true, radius = 3})
  app.icon(ic)
  ic:delete()
end

ui.background(0x0B0518)

-- ---------- drawing ----------
local raw = ui.canvas{
  w = 466, h = 466, color = 0x0B0518,
  on_touch = function(kind, x, y)
    if kind == "down" then
      pressed = true
      if state == "serve" then launch()
      elseif state == "over" then new_game() end
      sound.effect("click", {volume = 22})
    elseif kind == "up" then
      pressed = false
    end
  end,
}
raw:partial(true)
local c = raw

local FILL = {fill = true}
local need_full = true

-- covers: patches of background repainted this frame; the
-- repair pass redraws any static a patch touched
local covers = {}
local covers_n = 0

local function paint_bg(x, y, w, h)
  -- repaint the background inside one rect, row by row
  local y0 = math.max(y, CY - R_PF)
  local y1 = math.min(y + h - 1, CY + R_PF)
  local yy = y0
  while yy <= y1 do
    -- sample the band's middle row for chord and colour, so
    -- the stepped edge overhangs the circle by a pixel or two
    -- instead of a full band height
    local band_end = yy + 2
    if band_end > y1 then band_end = y1 end
    local my = yy + 1
    if my > band_end then my = band_end end
    local dy = my - CY
    local half = math.sqrt(R_PF * R_PF - dy * dy)
    local x0 = math.max(x, math.floor(CX - half))
    local x1 = math.min(x + w - 1, math.floor(CX + half))
    if x1 >= x0 then
      c:rect(x0, yy, x1 - x0 + 1, band_end - yy + 1,
             band_color(my), FILL)
      -- wood lane strip on the right of the rail
      if x1 >= LANE_X then
        local wx0 = math.max(x0, LANE_X + 1)
        if wx0 <= x1 then
          c:rect(wx0, yy, x1 - wx0 + 1, band_end - yy + 1,
                 wood_color(my), FILL)
        end
      end
    end
    yy = band_end + 1
  end
  for _, st in ipairs(stars) do
    if st.x >= x and st.x < x + w and st.y >= y and st.y < y + h then
      c:rect(st.x, st.y, 2, 2, st.c, FILL)
    end
  end
end

local function add_cover(x, y, w, h)
  covers_n = covers_n + 1
  local cv = covers[covers_n]
  if not cv then cv = {} covers[covers_n] = cv end
  cv.x, cv.y, cv.w, cv.h = x, y, w, h
  paint_bg(x, y, w, h)
end

local function touched(x, y, w, h)
  for i = 1, covers_n do
    local cv = covers[i]
    if x < cv.x + cv.w + 1 and cv.x < x + w + 1
       and y < cv.y + cv.h + 1 and cv.y < y + h + 1 then
      return true
    end
  end
  return false
end

local function draw_chrome_rail(s)
  c:line(s.x1, s.y1, s.x2, s.y2, CHROME_D, 9)
  c:line(s.x1, s.y1, s.x2, s.y2, CHROME, 6)
  c:line(s.x1 - 1, s.y1 - 1, s.x2 - 1, s.y2 - 1, CHROME_L, 2)
end

local function draw_bumper(b)
  if b.flash > 0 then
    c:circle(b.x, b.y, b.r + 9, b.cap, FILL)
  end
  c:circle(b.x, b.y, b.r + 4, 0x2A2D33, FILL)      -- skirt
  c:circle(b.x, b.y, b.r, b.flash > 0 and 0xFFFFFF or b.col, FILL)
  c:circle(b.x, b.y, b.r - 8, b.cap, FILL)          -- cap
  c:circle(b.x - 6, b.y - 7, 4, 0xFFFFFF, FILL)     -- sheen
  c:text("100", b.x, b.y - 8, INK, 14, "center")
end

local function draw_sling(s)
  local col = s.flash > 0 and PINK or 0x7A1C46
  c:polygon({s.x1, s.y1, s.x2, s.y2, s.ix, s.iy}, col, FILL)
  c:line(s.x1, s.y1, s.x2, s.y2, CHROME_L, 2)
  c:circle(s.x1, s.y1, 6, CHROME, FILL)
  c:circle(s.x2, s.y2, 6, CHROME, FILL)
end

local function draw_rollover(r)
  c:circle(r.x, r.y, 13, r.lit and YELL or 0x3A2A55, FILL)
  c:circle(r.x, r.y, 10, r.lit and 0xFFDE6B or 0x241238, FILL)
  c:text(r.ch, r.x, r.y - 8, r.lit and INK or DIM, 16, "center")
end

local function draw_target()
  c:circle(target.x, target.y, target.r + 3, CHROME_D, FILL)
  c:circle(target.x, target.y, target.r, RUBBER, FILL)
  c:circle(target.x, target.y, 8, CREAM, FILL)
  c:circle(target.x, target.y, 4, RUBBER, FILL)
end

local function draw_post(p)
  c:circle(p.x, p.y, p.r + 3, CHROME_D, FILL)
  c:circle(p.x, p.y, p.r, RUBBER, FILL)
  c:circle(p.x, p.y, 3, CHROME_L, FILL)
end

local function draw_plunger()
  -- spring stack at the foot of the lane
  for i = 0, 3 do
    c:rect(418, 306 + i * 7, 20, 4, i % 2 == 0 and CHROME or CHROME_D,
           FILL)
  end
  c:rect(415, 336, 22, 7, RUBBER, FILL)
end

local function draw_flipper(f)
  local tx, ty = flip_tip(f)
  local dx, dy = tx - f.px, ty - f.py
  local dl = math.sqrt(dx * dx + dy * dy)
  local ux, uy = -dy / dl, dx / dl
  c:polygon({
    f.px + ux * 11, f.py + uy * 11,
    tx + ux * 6, ty + uy * 6,
    tx - ux * 6, ty - uy * 6,
    f.px - ux * 11, f.py - uy * 11,
  }, CREAM, FILL)
  c:line(f.px + ux * 11, f.py + uy * 11, tx + ux * 6, ty + uy * 6,
         RUBBER, 2)
  c:line(f.px - ux * 11, f.py - uy * 11, tx - ux * 6, ty - uy * 6,
         RUBBER, 2)
  c:circle(tx, ty, 6, CREAM, FILL)
  c:circle(f.px, f.py, 8, CHROME_D, FILL)
  c:circle(f.px, f.py, 4, CHROME_L, FILL)
end

local function draw_ball()
  local x = math.floor(bx + 0.5)
  local y = math.floor(by + 0.5)
  c:circle(x + 3, y + 4, BR - 1, 0x0A0214, FILL)   -- shadow
  c:circle(x, y, BR, 0x9BA1A9, FILL)               -- steel rim
  c:circle(x - 1, y - 2, BR - 2, 0xD7DBE0, FILL)   -- body
  c:circle(x - 3, y - 4, 3, 0xFFFFFF, FILL)         -- specular
end

local hud_score = ""
local last_score_v, last_balls_v = -1, -1
local drawn_state = ""

local function draw_hud()
  c:text(hud_score, CX, 15, PALE, 16, "center")
  -- balls remaining as a row of steel balls along the rim
  for i = 1, 3 do
    local x = CX + (i - 2) * 27
    if i <= balls_left then
      c:circle(x, 443, 6, 0x9BA1A9, FILL)
      c:circle(x - 1, 442, 4, 0xD7DBE0, FILL)
      c:circle(x - 2, 441, 1, 0xFFFFFF, FILL)
    else
      c:circle(x, 443, 6, 0x2A2D33, FILL)
    end
  end
end

local function draw_state_text()
  if state == "serve" then
    c:text("TAP TO LAUNCH", CX, 342, CYAN, 16, "center")
  elseif state == "over" then
    c:rect(88, 170, 290, 128, 0x180A2A, {fill = true, radius = 10})
    c:text("GAME OVER", CX, 190, PINK, 28, "center")
    c:text("SCORE " .. score, CX, 234, PALE, 16, "center")
    c:text("BEST " .. best, CX, 258, DIM, 14, "center")
    c:text("TAP TO PLAY AGAIN", CX, 280, DIM, 14, "center")
  end
  drawn_state = state
end

local function draw_statics()
  draw_chrome_rail(RAIL)
  for _, s in ipairs(CURVE) do draw_chrome_rail(s) end
  c:circle(413, 206, 5, CHROME, FILL)
  c:circle(393, 146, 5, CHROME, FILL)
  c:circle(360, 103, 5, CHROME, FILL)
  draw_chrome_rail(GUIDE_L)
  draw_chrome_rail(GUIDE_R)
  draw_sling(SLING_L)
  draw_sling(SLING_R)
  for _, b in ipairs(bumpers) do draw_bumper(b) end
  for _, r in ipairs(rollovers) do draw_rollover(r) end
  draw_target()
  for _, p in ipairs(posts) do draw_post(p) end
  draw_plunger()
end

local function draw_full()
  c:clear(0x0B0518)
  -- chrome rim: stacked filled circles leave metal annuli
  c:circle(CX, CY, R_OUT, CHROME_D, FILL)
  c:circle(CX, CY, R_OUT - 5, CHROME, FILL)
  c:circle(CX, CY, R_OUT - 11, CHROME_L, FILL)
  c:circle(CX, CY, R_OUT - 15, 0x22242A, FILL)
  paint_bg(CX - R_PF, CY - R_PF, 2 * R_PF, 2 * R_PF)
  -- playfield art: starburst behind the bumpers, table title
  c:polygon({233, 94, 258, 140, 312, 120, 282, 162, 330, 190,
             272, 196, 286, 238, 233, 208, 180, 238, 194, 196,
             136, 190, 184, 162, 154, 120, 208, 140},
            0x471A63, FILL)
  c:text("PINBALL", CX, 288, MAG, 20, "center")
  c:text("EST 1994", CX, 312, DIM, 14, "center")
  draw_statics()
  draw_hud()
  draw_state_text()
  need_full = false
end

-- per-frame bookkeeping for the movers and flashing parts
local prev_bx, prev_by = -99, -99
local prev_fa = {9, 9}
local prev_flash = {}
local function flip_bbox(f)
  local tx, ty = flip_tip(f)
  local x0 = math.min(f.px, tx) - 15
  local y0 = math.min(f.py, ty) - 15
  local x1 = math.max(f.px, tx) + 15
  local y1 = math.max(f.py, ty) + 15
  return x0, y0, x1 - x0, y1 - y0
end

local function draw()
  local score_changed = score ~= last_score_v
                    or balls_left ~= last_balls_v
  if score_changed then
    last_score_v, last_balls_v = score, balls_left
    hud_score = "SCORE " .. score
  end
  local dbx = math.floor(bx + 0.5)
  local dby = math.floor(by + 0.5)
  local ball_moved = dbx ~= prev_bx or dby ~= prev_by
  local flips_moved = false
  for i, f in ipairs(flippers) do
    if math.abs(f.ang - prev_fa[i]) > 0.001 then flips_moved = true end
  end
  local flash_changed = false
  for i, b in ipairs(bumpers) do
    local fl = b.flash > 0
    if prev_flash[i] ~= nil and prev_flash[i] ~= fl then
      flash_changed = true
    end
    prev_flash[i] = fl
  end
  local sling_flash = (SLING_L.flash > 0) ~= (prev_flash.l1 or false)
                   or (SLING_R.flash > 0) ~= (prev_flash.r1 or false)
  prev_flash.l1 = SLING_L.flash > 0
  prev_flash.r1 = SLING_R.flash > 0
  if sling_flash then flash_changed = true end

  if need_full then
    draw_full()
  else
    if not ball_moved and not flips_moved and not score_changed
       and not flash_changed and state == drawn_state then
      return -- nothing changed: paint nothing
    end
    covers_n = 0
    if ball_moved and prev_bx > -90 then
      add_cover(prev_bx - BR - 7, prev_by - BR - 7,
                2 * BR + 14, 2 * BR + 14)
    end
    if flips_moved then
      for i, f in ipairs(flippers) do
        if math.abs(f.ang - prev_fa[i]) > 0.001 then
          local x, y, w, h = flip_bbox(f)
          add_cover(x, y, w, h)
        end
      end
    end
    if score_changed then
      add_cover(120, 11, 226, 26)
      add_cover(150, 432, 166, 26)
    end
    if state ~= drawn_state then add_cover(80, 162, 306, 196) end
    if flash_changed then
      for _, b in ipairs(bumpers) do
        add_cover(b.x - b.r - 11, b.y - b.r - 11,
                  2 * b.r + 22, 2 * b.r + 22)
      end
      add_cover(132, 248, 80, 80)
      add_cover(268, 248, 80, 80)
    end
    -- repairs: redraw any static a cover touched
    if touched(RAIL.x1 - 8, RAIL.y1 - 2, 16, RAIL.y2 - RAIL.y1 + 4)
       then draw_chrome_rail(RAIL) end
    if touched(322, 70, 100, 146) then
      for _, s in ipairs(CURVE) do draw_chrome_rail(s) end
      c:circle(413, 206, 5, CHROME, FILL)
      c:circle(393, 146, 5, CHROME, FILL)
      c:circle(360, 103, 5, CHROME, FILL)
    end
    if touched(96, 308, 84, 68) then draw_chrome_rail(GUIDE_L) end
    if touched(286, 308, 84, 68) then draw_chrome_rail(GUIDE_R) end
    if touched(132, 248, 80, 80) then draw_sling(SLING_L) end
    if touched(268, 248, 80, 80) then draw_sling(SLING_R) end
    for _, b in ipairs(bumpers) do
      if touched(b.x - b.r - 11, b.y - b.r - 11,
                 2 * b.r + 22, 2 * b.r + 22) then
        draw_bumper(b)
      end
    end
    for _, r in ipairs(rollovers) do
      if touched(r.x - 15, r.y - 15, 30, 30) then draw_rollover(r) end
    end
    if touched(target.x - 18, target.y - 18, 36, 36) then
      draw_target()
    end
    for _, p in ipairs(posts) do
      if touched(p.x - 14, p.y - 14, 28, 28) then draw_post(p) end
    end
    if touched(410, 300, 34, 48) then draw_plunger() end
    if touched(130, 90, 206, 152) then
      -- starburst patch: repaint the art, then the parts over it
      c:polygon({233, 94, 258, 140, 312, 120, 282, 162, 330, 190,
                 272, 196, 286, 238, 233, 208, 180, 238, 194, 196,
                 136, 190, 184, 162, 154, 120, 208, 140},
                0x471A63, FILL)
      for _, b in ipairs(bumpers) do draw_bumper(b) end
      draw_target()
    end
    if touched(140, 282, 186, 52) then
      c:text("PINBALL", CX, 288, MAG, 20, "center")
      c:text("EST 1994", CX, 312, DIM, 14, "center")
    end
    if score_changed or touched(120, 11, 226, 26)
       or touched(150, 432, 166, 26) then
      draw_hud()
    end
    if state ~= drawn_state then
      draw_state_text()
    elseif touched(80, 162, 306, 196)
       and (state == "serve" or state == "over") then
      draw_state_text()
    end
  end
  for _, f in ipairs(flippers) do draw_flipper(f) end
  if state ~= "over" then draw_ball() end
  prev_bx, prev_by = dbx, dby
  for i, f in ipairs(flippers) do prev_fa[i] = f.ang end
end

-- ---------- main loop ----------
local last_t = 0
ui.every(16, function()
  local now = time.now()
  local dt = now - last_t
  last_t = now
  if dt <= 0 or dt > 0.25 then dt = 0.02 end
  local steps = math.ceil(dt / 0.004)
  if steps > 8 then steps = 8 end
  local sdt = dt / steps
  for _ = 1, steps do physics(sdt) end
  draw()
end)

new_game()
last_t = time.now()
print("pinball ready, best " .. best)
local gfx_used, gfx_avail = gfx.memory()
print("pinball gfx memory: used " .. tostring(gfx_used) ..
      ", available " .. tostring(gfx_avail))
