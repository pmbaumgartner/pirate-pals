-- Plain-Lua unit tests for bark data shape (src/data.lua) and delivery
-- (src/barks.lua). barks.lua's transitive requires (audio/engine/font) only
-- touch love.* inside function bodies, so a stub table is enough to load
-- them. Run from the project root: `lua tests/barks_test.lua`.
package.path = './?.lua;' .. package.path
love = {
  graphics = {},
  math = { random = function() return 0.5 end },
  audio = { newSource = function() return { play = function() end } end },
  sound = { newSoundData = function(len, rate, bits, ch)
    return { setSample = function() end }
  end },
}
local data = require 'src.data'
local barks = require 'src.barks'
local engine = require 'src.engine'
local font = require 'src.font'
local readability = require 'src.dev.readability'

local fails = 0
local function ok(cond, msg)
  if not cond then
    fails = fails + 1
    print('FAIL: ' .. msg)
  end
end

-- Every player role + king has every trigger; every line is a short,
-- non-empty, ALL-CAPS floater (allowing digits/punctuation).
local ROLES = { 'captain', 'deckhand', 'strongman', 'sharpshooter', 'medic', 'grandma', 'king' }
for _, role in ipairs(ROLES) do
  local tbl = data.BARKS[role]
  ok(tbl ~= nil, role .. ' has a BARKS table')
  for _, trigger in ipairs(data.BARK_TRIGGERS) do
    local lines = tbl and tbl[trigger]
    ok(lines ~= nil and #lines >= 2 and #lines <= 4,
      role .. '.' .. trigger .. ' has 2-4 lines')
    for _, line in ipairs(lines or {}) do
      ok(#line > 0 and #line <= 14, role .. '.' .. trigger .. ' line fits a floater: ' .. line)
      ok(line == line:upper(), role .. '.' .. trigger .. ' line is ALL-CAPS: ' .. line)
    end
  end
end

-- barks.say resolves name overrides before the role table.
local gully = { id = 1, role = 'strongman', name = 'GULLY' }
local seen = {}
local origAddFloat = engine.addFloat
engine.addFloat = function(x, y, text) seen[#seen + 1] = text; return true end
engine.gt = 0
barks.say(gully, 0, 0, 'battleStart')
ok(#seen == 1 and seen[1] == 'SMASH SMASH!', 'name override wins over the role table')

-- A generic strongman (no override) gets the role table's battleStart line.
seen = {}
engine.gt = 10 -- fresh unit id, no throttle history
local grunt = { id = 2, role = 'strongman', name = 'BRUNO' }
barks.say(grunt, 0, 0, 'battleStart')
ok(#seen == 1, 'role table used when no name override exists')

-- Throttling: a second bark from the same unit within 0.9s is suppressed.
seen = {}
engine.gt = 20
barks.say(grunt, 0, 0, 'perfect')
engine.gt = 20.5
barks.say(grunt, 0, 0, 'perfect')
ok(#seen == 1, 'a bark within 0.9s of the last one is throttled')

-- ...but the same unit can bark again once the throttle window passes.
engine.gt = 21.5
barks.say(grunt, 0, 0, 'perfect')
ok(#seen == 2, 'a bark after 0.9s is allowed through')

-- Suppressed entirely while a banner is active, so boss beats stay readable.
seen = {}
engine.gt = 30
engine.banner = { t = 0, dur = 1 }
barks.say(grunt, 0, 0, 'perfect')
ok(#seen == 0, 'barks are suppressed while a banner is active')
engine.banner = { t = 9, dur = 0 }
barks.say(grunt, 0, 0, 'perfect')
ok(#seen == 1, 'barks resume once the banner has expired')

-- Units with no role (or an unknown role) are silently skipped, not errors.
ok(pcall(barks.say, { name = 'NOBODY' }, 0, 0, 'battleStart'), 'a roleless unit is a no-op, not an error')
ok(pcall(barks.say, nil, 0, 0, 'battleStart'), 'a nil unit is a no-op, not an error')

-- An undelivered outfit bark must not play audio, unlock its secret, or
-- throttle a successful retry.
local audio = require 'src.audio'
local game = require 'src.game'
local originalMotif, originalSecret = audio.motif, game.foundSecret
local motifs, secrets = 0, 0
audio.motif = function() motifs = motifs + 1 end
game.foundSecret = function(id)
  ok(id == 'hatbark', 'delivered outfit bark discovers its secret')
  secrets = secrets + 1
end
local admit = false
engine.addFloat = function(x, y, text, color, sc, decorative)
  ok(decorative == true, 'barks request decorative admission')
  seen[#seen + 1] = text
  return admit
end
local crowded = { id = 99, role = 'medic', name = 'DOC', out = 'crown' }
engine.gt = 40
seen = {}
barks.say(crowded, 0, 0, 'perfect')
ok(#seen == 1, 'a candidate bark was attempted')
ok(motifs == 0 and secrets == 0, 'suppressed outfit bark has no delivery side effects')
engine.gt = 40.1
admit = true
barks.say(crowded, 0, 0, 'perfect')
ok(#seen == 2, 'suppressed delivery does not advance bark throttle')
ok(motifs == 1 and secrets == 1, 'successful retry plays motif and grants outfit secret')
engine.gt = 40.2
barks.say(crowded, 0, 0, 'perfect')
ok(#seen == 2 and motifs == 1 and secrets == 1, 'successful delivery starts the throttle')

engine.addFloat = origAddFloat
audio.motif, game.foundSecret = originalMotif, originalSecret

local function records()
  local out = {}
  for i, f in ipairs(engine.floaters) do
    local w = font.textWidth(f.text, f.sc)
    out[i] = { x = math.floor(f.x + .5) - math.floor(w / 2), y = math.floor(f.y + .5),
      w = math.ceil(w + f.sc), h = math.ceil(6 * f.sc), sc = f.sc, s = f.text,
      shadowed = true, layer = 'floaters', unit = i, color = { 1, 1, 1 } }
  end
  return out
end
local function checkRendered()
  local drawn = records()
  ok(#readability.checkOverlaps(drawn) == 0, 'feedback pixels remain nonoverlapping')
  for _, r in ipairs(drawn) do
    ok(r.x >= 0 and r.y >= 0 and r.x + r.w <= 320 and r.y + r.h <= 180,
      'feedback glyphs and shadows stay on canvas')
  end
end

-- Both arrival orders retain damage; an earlier obstructing bark is evicted,
-- while later chatter is either admitted elsewhere or suppressed.
for _, barkFirst in ipairs({ true, false }) do
  engine.floaters = {}
  if barkFirst then engine.addFloat(119, 16, 'ALL HANDS!', nil, 1, true) end
  engine.addFloat(119, 24, '-3', nil, 1)
  ok(engine.addFloat(125, 16, 'SPLASH! -7', nil, 1), 'damage is admitted')
  if barkFirst then
    ok(#engine.floaters == 2, 'damage evicts an obstructing bark')
  else
    engine.addFloat(119, 16, 'ALL HANDS!', nil, 1, true)
  end
  ok(engine.floaters[1].text == '-3' and engine.floaters[2].text == 'SPLASH! -7',
    'both gameplay messages survive either bark arrival order')
  checkRendered()
  engine.updateFx(0.2)
  checkRendered()
end

-- A burst larger than a single column can hold exercises horizontal packing.
-- Staggering admission also tests differing subpixel phases during upward
-- travel, alongside the scales used by damage/status callers.
engine.floaters = {}
for i = 1, 18 do
  if i == 2 then engine.updateFx(0.03) end
  local sc = ({ 2, 1, 1.5 })[(i - 1) % 3 + 1]
  ok(engine.addFloat(40, -10, 'SPLASH! -' .. i, nil, sc), 'crowded gameplay burst admitted')
end
ok(#engine.floaters == 18, 'all simultaneous gameplay messages survive')
for _ = 1, 85 do
  checkRendered()
  engine.updateFx(0.01)
end

-- Decorative admission really can fail without disturbing existing feedback.
engine.floaters = {}
for y = 14, 174, 8 do
  engine.addFloat(160, y, string.rep('W', 50), nil, 1)
end
ok(not engine.addFloat(160, 16, 'ALL HANDS!', nil, 1, true),
  'chatter is suppressed when every legal row is occupied')
ok(#engine.floaters == 21, 'suppression retains all gameplay feedback')
checkRendered()

if fails > 0 then
  print(fails .. ' FAILURES')
  os.exit(1)
end
print('barks_test OK')
