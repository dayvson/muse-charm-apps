-- Pinball: a retro 90s pinball table for the round screen.
-- The whole table is one big circle. HOLD to charge the plunger,
-- release to launch; in play, tap and hold to flip BOTH flippers
-- together. Chase the moving comet, drop the three drop targets
-- to start FRENZY, and shake the gadget to nudge the ball (three
-- nudges max per ball, then TILT). Three balls a game, best
-- score kept in the store.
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

-- interactive systems
local charge = -1        -- -1 idle, 0..1 while the plunger is held
local mult = 1           -- orbit multiplier, x1..x5
local frenzy_t = 0       -- seconds of FRENZY left (double points)
local nudges = 0         -- nudges used on this ball (3 = tilt)
local nudge_cool = 0
local msg, msg_t = "", 0 -- centre announcement line
local comet_t = 0        -- comet target animation clock
local elapsed = 0        -- play clock, drives the comet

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
local GUIDE_L = {x1 = 92, y1 = 326, x2 = 156, y2 = 390}
local GUIDE_R = {x1 = 374, y1 = 326, x2 = 310, y2 = 390}
local SLING_L = {x1 = 132, y1 = 268, x2 = 172, y2 = 304,
                 ix = 132, iy = 306, flash = 0}
local SLING_R = {x1 = 334, y1 = 268, x2 = 294, y2 = 304,
                 ix = 334, iy = 306, flash = 0}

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

-- drop targets across the middle: knock all three down inside
-- their reset window to start FRENZY (20 s of double points)
local drops = {
  {x = 128, y = 240, r = 12, up = true, timer = 0, col = PINK},
  {x = 233, y = 262, r = 12, up = true, timer = 0, col = CYAN},
  {x = 338, y = 240, r = 12, up = true, timer = 0, col = YELL},
}
local DROP_RESET = 9

-- the comet: a jackpot target that circles the bumper cluster
-- in the middle of the table; worth more the faster the ball
-- is moving when it connects
local function comet_pos()
  local ang = -1.5708 + (elapsed % 12) / 12 * 6.28318
  return CX + math.cos(ang) * 76, CY + math.sin(ang) * 76
end

-- rubber posts on the orbit's left descent: a ball hugging
-- the wall clips them and deflects into the bumper field
local posts = {
  {x = 130, y = 62, r = 7, cool = 0},
  {x = 74, y = 130, r = 7, cool = 0},
}

-- flippers: pivot, length, rest and up angles in radians
-- (screen coords, y down, angle from the +x axis). The bats sit
-- low and wide, hugging the rim, so the middle of the table
-- stays open for the comet and the drop targets.
local FLIP_LEN = 54
local flippers = {
  {px = 158, py = 392, rest = 0.500, up = -0.620, ang = 0.500},
  {px = 308, py = 392, rest = 2.642, up = 3.762, ang = 2.642},
}
local FLIP_UP_W = 20.0     -- rad/s swinging up
local FLIP_DN_W = 9.0      -- rad/s falling back

local function flip_tip(f)
  return f.px + math.cos(f.ang) * FLIP_LEN,
         f.py + math.sin(f.ang) * FLIP_LEN
end

local function flip_tip_at(f, ang)
  return f.px + math.cos(ang) * FLIP_LEN,
         f.py + math.sin(ang) * FLIP_LEN
end

-- ---------- game flow ----------
local function announce(text, dur)
  msg, msg_t = text, dur or 1.6
end

local function serve_ball()
  state = "serve"
  bx, by, vx, vy = 426, 300, 0, 0
  charge = -1
  mult = 1
  nudges = 0
  nudge_cool = 0
end

local function new_game()
  score = 0
  balls_left = 3
  frenzy_t = 0
  for _, r in ipairs(rollovers) do r.lit = false end
  for _, d in ipairs(drops) do d.up = true d.timer = 0 end
  serve_ball()
end

-- release the plunger: power follows the charge meter, and a
-- release inside the lit skill band (72-88%) that then makes a
-- full orbit pays the skill-shot bonus at the orbit gate
local skill_armed = false
local gate_hot = false
local function launch()
  if state ~= "serve" then return end
  local p = charge >= 0 and charge or 0.55
  charge = -1
  state = "play"
  vy = -(520 + 880 * p)
  vx = 0
  skill_armed = p >= 0.72 and p <= 0.88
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
  score = score + n * mult * (frenzy_t > 0 and 2 or 1)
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
  -- the plunger charges while held on the serve screen
  if state == "serve" and charge >= 0 then
    charge = charge + dt / 1.15
    if charge > 1 then charge = 1 end
  end
  if state ~= "play" then return end

  -- interactive timers
  elapsed = elapsed + dt
  comet_t = comet_t + dt
  if frenzy_t > 0 then frenzy_t = frenzy_t - dt end
  if msg_t > 0 then msg_t = msg_t - dt end
  if nudge_cool > 0 then nudge_cool = nudge_cool - dt end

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
    -- orbit gate at the top of the circle: a ball crossing it
    -- on the wall has made a full orbit (latched until it
    -- leaves the top zone, so it fires once per orbit)
    if by < 44 and math.abs(bx - CX) < 30 and not gate_hot then
      gate_hot = true
      if skill_armed then
        skill_armed = false
        score = score + 1500
        announce("SKILL SHOT +1500", 1.8)
        sound.effect("win", {volume = 55})
      elseif mult < 5 then
        mult = mult + 1
        announce("ORBIT MULTIPLIER X" .. mult, 1.4)
        sound.effect("powerup", {volume = 40})
      end
    end
  end
  if by > 90 then gate_hot = false end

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

  -- drop targets: a hit knocks one down (it pops back up after
  -- the reset window); all three down together starts FRENZY
  for _, d in ipairs(drops) do
    if not d.up then
      d.timer = d.timer - dt
      if d.timer <= 0 then d.up = true end
    end
    if d.up then
      local ddx, ddy = bx - d.x, by - d.y
      local dd2 = ddx * ddx + ddy * ddy
      local drr = BR + d.r
      if dd2 < drr * drr and dd2 > 0 then
        local dd = math.sqrt(dd2)
        local nx, ny = ddx / dd, ddy / dd
        bx = d.x + nx * drr
        by = d.y + ny * drr
        local vn = vx * nx + vy * ny
        if vn < 0 then
          vx = vx - 1.8 * vn * nx
          vy = vy - 1.8 * vn * ny
        end
        d.up = false
        d.timer = DROP_RESET
        add_score(300)
        sound.effect("coin", {volume = 45})
        local all = true
        for _, q in ipairs(drops) do
          if q.up then all = false end
        end
        if all then
          frenzy_t = 20
          for _, q in ipairs(drops) do q.up = true q.timer = 0 end
          announce("FRENZY! DOUBLE POINTS", 2.2)
          sound.effect("win", {volume = 60})
        end
      end
    end
  end

  -- the comet: hit the moving target for a speed-scaled jackpot
  do
    local ex, ey = comet_pos()
    local edx, edy = bx - ex, by - ey
    local ed2 = edx * edx + edy * edy
    local err = BR + 14
    if ed2 < err * err and ed2 > 0 then
      local ed = math.sqrt(ed2)
      local nx, ny = edx / ed, edy / ed
      bx = ex + nx * err
      by = ey + ny * err
      local vn = vx * nx + vy * ny
      if vn < 0 then
        vx = vx - 1.9 * vn * nx
        vy = vy - 1.9 * vn * ny
      end
      local spd = math.sqrt(vx * vx + vy * vy)
      local pts = 400 + math.floor(spd / 4)
      add_score(pts)
      announce("COMET +" .. pts, 1.4)
      sound.effect("powerup", {volume = 55})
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

  -- shake to nudge: a sharp lateral jolt shoves the ball
  -- sideways; three nudges on one ball and the table TILTs
  -- (the ball dies). Flat on a table the sensor reads ~0.
  if motion and nudge_cool <= 0 then
    local ax, ay = motion.read()
    if ax then
      local jolt = math.sqrt(ax * ax + ay * ay)
      if jolt > 0.85 then
        if nudges >= 3 then
          announce("TILT!", 2)
          sound.effect("error", {volume = 55})
          drain()
          return
        end
        nudges = nudges + 1
        nudge_cool = 1.1
        local push = 340 * math.min(jolt, 1.6)
        vx = vx + (ax >= 0 and push or -push)
        announce(nudges == 3 and "NUDGE! LAST ONE" or "NUDGE!", 0.9)
        sound.effect("hit", {volume = 40})
      end
    end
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
      if state == "serve" then
        charge = 0 -- hold to charge the plunger
      elseif state == "over" then
        new_game()
      end
      sound.effect("click", {volume = 22})
    elseif kind == "up" then
      pressed = false
      if state == "serve" and charge >= 0 then launch() end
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
  -- repaint the background inside one rect, one row at a time:
  -- each row is sampled at its own y, so a given row always
  -- paints identically no matter which rect covered it
  local y0 = math.max(y, CY - R_PF)
  local y1 = math.min(y + h - 1, CY + R_PF)
  for yy = y0, y1 do
    -- clamp the sample inside the playfield circle: the last
    -- row (yy = CY + R_PF) has dy = R_PF and a zero chord, and
    -- anything past it would take sqrt of a negative
    local dy = yy - CY
    if dy > R_PF then dy = R_PF elseif dy < -R_PF then dy = -R_PF end
    local half = math.sqrt(R_PF * R_PF - dy * dy)
    local x0 = math.max(x, math.floor(CX - half))
    local x1 = math.min(x + w - 1, math.floor(CX + half))
    if x1 >= x0 then
      c:rect(x0, yy, x1 - x0 + 1, 1, band_color(yy), FILL)
      -- wood lane strip on the right of the rail
      if x1 >= LANE_X then
        local wx0 = math.max(x0, LANE_X + 1)
        if wx0 <= x1 then
          c:rect(wx0, yy, x1 - wx0 + 1, 1, wood_color(yy), FILL)
        end
      end
    end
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
  -- spring stack at the foot of the lane; it compresses while
  -- the player holds to charge the launch
  local squash = charge >= 0 and charge or 0
  for i = 0, 3 do
    c:rect(418, 306 + i * 7 + math.floor(squash * 6), 20, 4,
           i % 2 == 0 and CHROME or CHROME_D, FILL)
  end
  c:rect(415, 336 + math.floor(squash * 10), 22, 7, RUBBER, FILL)
end

local function draw_drop(d)
  if d.up then
    c:circle(d.x, d.y, d.r + 3, CHROME_D, FILL)
    c:circle(d.x, d.y, d.r, d.col, FILL)
    c:circle(d.x, d.y, 5, CREAM, FILL)
  else
    -- knocked down: just the dark socket shows
    c:circle(d.x, d.y, d.r + 3, 0x1B0B30, FILL)
    c:circle(d.x, d.y, 4, 0x0A0214, FILL)
  end
end

local function draw_comet()
  local ex, ey = comet_pos()
  ex = math.floor(ex + 0.5)
  ey = math.floor(ey + 0.5)
  local pulse = 12 + math.floor(3 * math.sin(comet_t * 9))
  c:circle(ex, ey, pulse + 5, 0x3D1159, FILL)      -- halo
  c:circle(ex, ey, pulse, MAG, FILL)
  c:circle(ex, ey, pulse - 5, 0xE9C6FF, FILL)
  c:circle(ex - 3, ey - 3, 3, 0xFFFFFF, FILL)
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
local hud_sub = ""
local last_score_v, last_balls_v = -1, -1
local last_mult_v, last_frenzy_v = -1, false
local last_frenzy_sec = -1
local drawn_state = ""

local function draw_hud()
  c:text(hud_score, CX, 15, PALE, 16, "center")
  if hud_sub ~= "" then
    c:text(hud_sub, CX, 36, frenzy_t > 0 and PINK or CYAN, 14, "center")
  end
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
    if charge >= 0 then
      local pct = math.floor(charge * 100 + 0.5)
      c:text("POWER " .. pct .. "%", CX, 332, CYAN, 16, "center")
      c:rect(183, 354, 100, 10, 0x3A2A55, FILL)
      c:rect(255, 354, 16, 10, 0x8A6D1F, FILL)   -- the skill band
      if charge > 0 then
        local inband = charge >= 0.72 and charge <= 0.88
        c:rect(183, 354, math.floor(100 * charge), 10,
               inband and YELL or PINK, FILL)
      end
    else
      c:text("HOLD TO CHARGE", CX, 332, CYAN, 16, "center")
      c:text("RELEASE IN THE YELLOW BAND", CX, 356, DIM, 14, "center")
    end
  elseif state == "play" then
    if msg_t > 0 then
      c:text(msg, CX, 332, YELL, 16, "center")
    end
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
  for _, d in ipairs(drops) do draw_drop(d) end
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
  -- +1: the rect must reach row/column CY + R_PF (447), the
  -- circle's last row, or the full draw leaves it unpainted
  paint_bg(CX - R_PF, CY - R_PF, 2 * R_PF + 1, 2 * R_PF + 1)
  -- playfield art: starburst behind the bumpers, table title
  c:polygon({233, 94, 258, 140, 312, 120, 282, 162, 330, 190,
             272, 196, 286, 238, 233, 208, 180, 238, 194, 196,
             136, 190, 184, 162, 154, 120, 208, 140},
            0x471A63, FILL)
  c:text("PINBALL", CX, 282, MAG, 20, "center")
  c:text("EST 1994", CX, 306, DIM, 14, "center")
  draw_comet()
  draw_statics()
  draw_hud()
  draw_state_text()
  need_full = false
end

-- per-frame bookkeeping for the movers and flashing parts
local prev_bx, prev_by = -99, -99
local prev_ex, prev_ey = -99, -99
local prev_drop = {}
local prev_msg_on = false
local prev_msg = ""
local prev_charge_q = -2
local prev_fa = {9, 9}
local prev_flash = {}
local function flip_bbox_at(f, ang)
  local tx, ty = flip_tip_at(f, ang)
  local x0 = math.min(f.px, tx) - 15
  local y0 = math.min(f.py, ty) - 15
  local x1 = math.max(f.px, tx) + 15
  local y1 = math.max(f.py, ty) + 15
  return x0, y0, x1 - x0, y1 - y0
end

-- the bat's old position is only erased if the cover spans
-- both where it was and where it is now: at full swing speed
-- the tip moves about 17 px in a frame, further than the
-- 15 px margin, so a cover drawn from the new angle alone
-- leaves a crescent of the old bat behind
local function flip_bbox_union(f, prev_ang)
  local ax, ay, aw, ah = flip_bbox_at(f, prev_ang)
  local bx, by, bw, bh = flip_bbox_at(f, f.ang)
  local x0 = math.min(ax, bx)
  local y0 = math.min(ay, by)
  local x1 = math.max(ax + aw, bx + bw)
  local y1 = math.max(ay + ah, by + bh)
  return x0, y0, x1 - x0, y1 - y0
end

local function draw()
  local frenzy_on = frenzy_t > 0
  local frenzy_sec = frenzy_on and math.ceil(frenzy_t) or 0
  local score_changed = score ~= last_score_v
                    or balls_left ~= last_balls_v
                    or mult ~= last_mult_v or frenzy_on ~= last_frenzy_v
                    or frenzy_sec ~= last_frenzy_sec
  if score_changed then
    last_score_v, last_balls_v = score, balls_left
    last_mult_v, last_frenzy_v = mult, frenzy_on
    last_frenzy_sec = frenzy_sec
    hud_score = "SCORE " .. score
    if frenzy_on then
      hud_sub = "FRENZY X2  " .. frenzy_sec .. "S"
    elseif mult > 1 then
      hud_sub = "MULTIPLIER X" .. mult
    else
      hud_sub = ""
    end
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

  local ex_now, ey_now = comet_pos()
  local dex = math.floor(ex_now + 0.5)
  local dey = math.floor(ey_now + 0.5)
  local comet_moved = state == "play"
                  and (dex ~= prev_ex or dey ~= prev_ey)
  local drop_changed = false
  for i, d in ipairs(drops) do
    if prev_drop[i] ~= nil and prev_drop[i] ~= d.up then
      drop_changed = true
    end
    prev_drop[i] = d.up
  end
  local msg_on = msg_t > 0
  -- the refresh key must quantise exactly like the displayed
  -- percent, or the shown value lags a frame behind the charge
  local charge_q = charge >= 0 and math.floor(charge * 100 + 0.5) or -1
  local charge_changed = charge_q ~= prev_charge_q
  -- a new announcement replacing one still on screen is a
  -- change too: without it the new text lands on top of the old
  local mid_dirty = msg_on ~= prev_msg_on
                or msg ~= prev_msg
                or charge_changed
  prev_msg_on = msg_on
  prev_msg = msg
  prev_charge_q = charge_q

  if need_full then
    draw_full()
  else
    if not ball_moved and not flips_moved and not score_changed
       and not flash_changed and not comet_moved and not drop_changed
       and not mid_dirty and state == drawn_state then
      return -- nothing changed: paint nothing
    end
    covers_n = 0
    if ball_moved and prev_bx > -90 then
      add_cover(prev_bx - BR - 7, prev_by - BR - 7,
                2 * BR + 14, 2 * BR + 14)
    end
    if comet_moved and prev_ex > -90 then
      add_cover(prev_ex - 24, prev_ey - 24, 48, 48)
    end
    if flips_moved then
      for i, f in ipairs(flippers) do
        if math.abs(f.ang - prev_fa[i]) > 0.001 then
          local x, y, w, h = flip_bbox_union(f, prev_fa[i])
          add_cover(x, y, w, h)
        end
      end
    end
    if score_changed then
      add_cover(120, 11, 226, 52)
      add_cover(150, 432, 166, 26)
    end
    if state ~= drawn_state then add_cover(80, 162, 306, 210) end
    -- 178 wide so RELEASE IN THE YELLOW BAND fits: at 166 a
    -- sliver of the R and the D survived the switch to the meter
    if mid_dirty then add_cover(144, 324, 178, 48) end
    -- the plunger spring compresses while charging, so its rect
    -- needs a cover too or the squash never animates: the ball
    -- sits still, so no other cover touches it (the repair pass
    -- below redraws the plunger when this cover lands on it)
    if charge_changed then add_cover(410, 300, 34, 56) end
    if drop_changed then
      for _, d in ipairs(drops) do
        add_cover(d.x - 18, d.y - 18, 36, 36)
      end
    end
    if flash_changed then
      for _, b in ipairs(bumpers) do
        add_cover(b.x - b.r - 11, b.y - b.r - 11,
                  2 * b.r + 22, 2 * b.r + 22)
      end
      add_cover(118, 254, 80, 80)
      add_cover(268, 254, 80, 80)
    end
    -- the comet rides under the bumpers: paint it right after
    -- the covers, and the statics repairs below paint over it
    if state == "play" then draw_comet() end
    -- repairs: redraw any static a cover touched
    if touched(RAIL.x1 - 8, RAIL.y1 - 2, 16, RAIL.y2 - RAIL.y1 + 4)
       then draw_chrome_rail(RAIL) end
    if touched(322, 70, 100, 146) then
      for _, s in ipairs(CURVE) do draw_chrome_rail(s) end
      c:circle(413, 206, 5, CHROME, FILL)
      c:circle(393, 146, 5, CHROME, FILL)
      c:circle(360, 103, 5, CHROME, FILL)
    end
    if touched(84, 318, 84, 84) then draw_chrome_rail(GUIDE_L) end
    if touched(298, 318, 84, 84) then draw_chrome_rail(GUIDE_R) end
    if touched(118, 254, 80, 80) then draw_sling(SLING_L) end
    if touched(268, 254, 80, 80) then draw_sling(SLING_R) end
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
    for _, d in ipairs(drops) do
      if touched(d.x - 18, d.y - 18, 36, 36) then draw_drop(d) end
    end
    if touched(410, 300, 34, 56) then draw_plunger() end
    if touched(130, 90, 206, 152) then
      -- starburst patch: repaint the art, then the parts over it
      c:polygon({233, 94, 258, 140, 312, 120, 282, 162, 330, 190,
                 272, 196, 286, 238, 233, 208, 180, 238, 194, 196,
                 136, 190, 184, 162, 154, 120, 208, 140},
                0x471A63, FILL)
      for _, b in ipairs(bumpers) do draw_bumper(b) end
      draw_target()
    end
    if touched(140, 276, 186, 48) then
      c:text("PINBALL", CX, 282, MAG, 20, "center")
      c:text("EST 1994", CX, 306, DIM, 14, "center")
    end
    if score_changed or touched(120, 11, 226, 52)
       or touched(150, 432, 166, 26) then
      draw_hud()
    end
    if state ~= drawn_state or mid_dirty then
      draw_state_text()
    elseif touched(80, 162, 306, 210)
       and (state ~= "play" or msg_t > 0) then
      draw_state_text()
    end
  end
  for _, f in ipairs(flippers) do draw_flipper(f) end
  if state ~= "over" then draw_ball() end
  prev_bx, prev_by = dbx, dby
  prev_ex, prev_ey = dex, dey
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
