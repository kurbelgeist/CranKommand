import "CoreLibs/graphics"
import "CoreLibs/object"

local gfx = playdate.graphics
local snd = playdate.sound

playdate.display.setRefreshRate(50)

local SCREEN_WIDTH = 400
local SCREEN_HEIGHT = 240
local GROUND_Y = 228

-- Performance caps
local MAX_ACTIVE_MISSILES = 8
-- An explosion lives 58 frames, so 6 slots were full in late waves and
-- launched interceptors fizzled. 16 dithered circles is still cheap.
local MAX_EXPLOSIONS = 16
local MAX_INTERCEPTORS = 4

-- Wave tuning
local AMMO_PER_WAVE = 24
local BONUS_CITY_SCORE_STEP = 10000
local WAVE_INTRO_FRAMES = 75
local BONUS_TALLY_INTERVAL = 6
local BONUS_END_PAUSE = 40

local CITY_XS = {45, 95, 145, 255, 305, 355}
local CITY_RADIUS = 12

local turret = nil
local cities = {}
local missiles = {}
local interceptors = {}
local explosions = {}

local score = 0
local wave = 1
local highScore = 0
local newRecord = false
local gameOverFrames = 0      -- A is fire too: game over ignores it for a moment
local cityRebuilt = false
local gameState = "start"
local nextBonusCityScore = BONUS_CITY_SCORE_STEP

-- Per-wave spawn state
local quotaRemaining = 0
local spawnTimer = 0

-- waveIntro / waveBonus state
local stateTimer = 0
local bonusCitiesCounted = 0
local bonusAmmoCounted = 0
local bonusSurvivors = 0

local titleFont = nil
local gameFont = nil

local waitForARelease = false

-- Title/game-over screen decorative state
local titleStars = {}
local titleTrails = {}
local titleBlinkTimer = 0
local titleBlinkVisible = true
local cityFragments = {}

-- Wave parameter formulas
local function missileQuota(n)
    return math.min(6 + 2 * n, 24)
end

local function spawnInterval(n)
    return math.max(90 - 5 * n, 30)
end

local function missileSpeed(n)
    return math.min(0.35 + 0.1 * n, 1.8)
end

local function splitChance(n)
    if n < 4 then return 0 end
    return math.min(0.04 * n, 0.3)
end

local function scoreMultiplier(n)
    return math.min(1 + math.floor((n - 1) / 2), 6)
end

-- Sound effects
local sfx = {}

local function initializeSounds()
    sfx.fire = snd.synth.new(snd.kWaveSquare)
    sfx.fire:setADSR(0, 0.1, 0, 0.1)

    sfx.explosion = snd.synth.new(snd.kWaveNoise)
    sfx.explosion:setADSR(0, 0.25, 0, 0.15)

    sfx.cityLost = snd.synth.new(snd.kWaveSawtooth)
    sfx.cityLost:setADSR(0, 0.3, 0.2, 0.3)

    sfx.waveClear = snd.synth.new(snd.kWaveSquare)
    sfx.waveClear:setADSR(0, 0.1, 0.3, 0.2)

    sfx.tick = snd.synth.new(snd.kWaveSine)
    sfx.tick:setADSR(0, 0.03, 0, 0.03)
end

local function playSfx(name)
    if name == "fire" then
        sfx.fire:playNote(660, 0.3, 0.12)
    elseif name == "explosion" then
        sfx.explosion:playNote(180, 0.5, 0.3)
    elseif name == "cityLost" then
        sfx.cityLost:playNote(110, 0.5, 0.5)
    elseif name == "waveClear" then
        sfx.waveClear:playNote(554, 0.4, 0.35)
    elseif name == "tick" then
        sfx.tick:playNote(1320, 0.3, 0.05)
    end
end

function getDistance(x1, y1, x2, y2)
    local dx = x1 - x2
    local dy = y1 - y2
    return math.sqrt(dx * dx + dy * dy)
end

class('Turret').extends()

local TURRET_X = 200
local TURRET_Y = 224
local MAX_TURRET_ANGLE = 75
local DPAD_ANGLE_SPEED = 2.5
local RANGE_SPEED = 3
local MIN_RANGE = 60
local MAX_RANGE = 200
local DEFAULT_RANGE = 140

function Turret:init()
    Turret.super.init(self)
    self.x = TURRET_X
    self.y = TURRET_Y
    self.angle = 0
    self.range = DEFAULT_RANGE
    self.ammo = AMMO_PER_WAVE
end

function Turret:handleInput()
    if playdate.buttonIsPressed(playdate.kButtonLeft) then
        self.angle = self.angle - DPAD_ANGLE_SPEED
    end

    if playdate.buttonIsPressed(playdate.kButtonRight) then
        self.angle = self.angle + DPAD_ANGLE_SPEED
    end

    if playdate.buttonIsPressed(playdate.kButtonUp) then
        self.range = self.range + RANGE_SPEED
    end

    if playdate.buttonIsPressed(playdate.kButtonDown) then
        self.range = self.range - RANGE_SPEED
    end

    -- Crank aiming: 1:1 degrees
    local crankChange = playdate.getCrankChange()
    if crankChange ~= 0 then
        self.angle = self.angle + crankChange
    end

    self.angle = math.max(-MAX_TURRET_ANGLE, math.min(MAX_TURRET_ANGLE, self.angle))
    self.range = math.max(MIN_RANGE, math.min(MAX_RANGE, self.range))

    if waitForARelease then
        if not playdate.buttonIsPressed(playdate.kButtonA) then
            waitForARelease = false
        end
    elseif playdate.buttonJustPressed(playdate.kButtonA)
        or playdate.buttonJustPressed(playdate.kButtonB) then
        self:fire()
    end
end

function Turret:getCrosshair()
    local radians = math.rad(self.angle)
    local cx = self.x + math.sin(radians) * self.range
    local cy = self.y - math.cos(radians) * self.range
    return cx, cy
end

function Turret:getBarrelTip()
    local radians = math.rad(self.angle)
    return self.x + math.sin(radians) * 14, self.y - math.cos(radians) * 14 - 4
end

function Turret:fire()
    if self.ammo <= 0 then return end
    if #interceptors >= MAX_INTERCEPTORS then return end

    local tipX, tipY = self:getBarrelTip()
    local destX, destY = self:getCrosshair()
    table.insert(interceptors, Interceptor(tipX, tipY, destX, destY))
    self.ammo = self.ammo - 1
    playSfx("fire")
end

function Turret:draw()
    gfx.setColor(gfx.kColorWhite)

    -- Base mound
    gfx.drawLine(self.x - 15, GROUND_Y, self.x - 6, self.y - 6)
    gfx.drawLine(self.x - 6, self.y - 6, self.x + 6, self.y - 6)
    gfx.drawLine(self.x + 6, self.y - 6, self.x + 15, GROUND_Y)

    -- Barrel
    local tipX, tipY = self:getBarrelTip()
    gfx.drawLine(self.x, self.y - 4, tipX, tipY)

    -- Crosshair
    local cx, cy = self:getCrosshair()
    gfx.drawLine(cx - 5, cy, cx - 2, cy)
    gfx.drawLine(cx + 2, cy, cx + 5, cy)
    gfx.drawLine(cx, cy - 5, cx, cy - 2)
    gfx.drawLine(cx, cy + 2, cx, cy + 5)
    gfx.drawCircleAtPoint(cx, cy, 3)
end

class('City').extends()

function City:init(x)
    City.super.init(self)
    self.x = x
    self.y = GROUND_Y
    self.alive = true
    self.radius = CITY_RADIUS
end

function City:draw()
    gfx.setColor(gfx.kColorWhite)
    if self.alive then
        gfx.fillRect(self.x - 11, self.y - 7, 6, 7)
        gfx.fillRect(self.x - 4, self.y - 12, 7, 12)
        gfx.fillRect(self.x + 4, self.y - 5, 7, 5)
        gfx.drawLine(self.x - 1, self.y - 15, self.x - 1, self.y - 12)
    else
        gfx.fillRect(self.x - 10, self.y - 2, 7, 2)
        gfx.fillRect(self.x + 1, self.y - 3, 8, 3)
    end
end

class('EnemyMissile').extends()

local MISSILE_RADIUS = 2

function EnemyMissile:init(originX, originY, targetX, speed, canSplit)
    EnemyMissile.super.init(self)
    self.originX = originX
    self.originY = originY
    self.x = originX
    self.y = originY
    self.targetX = targetX
    self.radius = MISSILE_RADIUS
    self.canSplit = canSplit
    self.splitY = math.random(50, 110)
    self.speed = speed

    local dx = targetX - originX
    local dy = GROUND_Y - originY
    local dist = math.sqrt(dx * dx + dy * dy)
    self.vx = dx / dist * speed
    self.vy = dy / dist * speed
end

function EnemyMissile:update()
    self.x = self.x + self.vx
    self.y = self.y + self.vy
    return self.y < GROUND_Y
end

function EnemyMissile:draw()
    gfx.setColor(gfx.kColorWhite)
    gfx.drawLine(self.originX, self.originY, self.x, self.y)
    gfx.fillCircleAtPoint(self.x, self.y, self.radius)
end

-- Returns replacement missiles when this missile MIRVs, or nil
function EnemyMissile:trySplit()
    if not self.canSplit or self.y < self.splitY then return nil end

    local children = {}
    local count = math.random(2, 3)
    for i = 1, count do
        local child = EnemyMissile(self.x, self.y, pickTargetX(), self.speed * 1.1, false)
        table.insert(children, child)
    end
    return children
end

class('Interceptor').extends()

local INTERCEPTOR_SPEED = 6
local PROXIMITY_FUSE_RADIUS = 12

function Interceptor:init(x, y, destX, destY)
    Interceptor.super.init(self)
    self.startX = x
    self.startY = y
    self.x = x
    self.y = y
    self.destX = destX
    self.destY = destY

    local dx = destX - x
    local dy = destY - y
    local dist = math.max(math.sqrt(dx * dx + dy * dy), 0.01)
    self.vx = dx / dist * INTERCEPTOR_SPEED
    self.vy = dy / dist * INTERCEPTOR_SPEED
end

function Interceptor:update()
    if getDistance(self.x, self.y, self.destX, self.destY) <= INTERCEPTOR_SPEED then
        return false
    end
    self.x = self.x + self.vx
    self.y = self.y + self.vy
    return true
end

function Interceptor:draw()
    gfx.setColor(gfx.kColorWhite)
    gfx.drawLine(self.startX, self.startY, self.x, self.y)
    gfx.fillCircleAtPoint(self.x, self.y, 2)
end

class('Explosion').extends()

local EXPLOSION_MAX_RADIUS = 30
local EXPLOSION_GROW_FRAMES = 15
local EXPLOSION_HOLD_FRAMES = 28
local EXPLOSION_SHRINK_FRAMES = 15
local GROUND_BURST_RADIUS = 10

function Explosion:init(x, y, maxRadius, lethal)
    Explosion.super.init(self)
    self.x = x
    self.y = y
    self.maxRadius = maxRadius or EXPLOSION_MAX_RADIUS
    self.lethal = lethal ~= false
    self.radius = 0
    self.phase = "grow"
    self.timer = 0
end

function Explosion:update()
    self.timer = self.timer + 1

    if self.phase == "grow" then
        self.radius = self.maxRadius * (self.timer / EXPLOSION_GROW_FRAMES)
        if self.timer >= EXPLOSION_GROW_FRAMES then
            self.phase = "hold"
            self.timer = 0
        end
    elseif self.phase == "hold" then
        self.radius = self.maxRadius
        if self.timer >= EXPLOSION_HOLD_FRAMES then
            self.phase = "shrink"
            self.timer = 0
        end
    else
        self.radius = self.maxRadius * (1 - self.timer / EXPLOSION_SHRINK_FRAMES)
        if self.timer >= EXPLOSION_SHRINK_FRAMES then
            return false
        end
    end

    return true
end

function Explosion:isLethal()
    return self.lethal and self.radius > 4
end

function Explosion:draw()
    gfx.setDitherPattern(0.5, gfx.image.kDitherTypeBayer4x4)
    gfx.fillCircleAtPoint(self.x, self.y, self.radius)
    gfx.setColor(gfx.kColorWhite)
    gfx.drawCircleAtPoint(self.x, self.y, self.radius)
end

function pickTargetX()
    local living = {}
    for _, city in ipairs(cities) do
        if city.alive then
            table.insert(living, city.x)
        end
    end
    -- 70% aim at a living city, else random ground point
    if #living > 0 and math.random() < 0.7 then
        return living[math.random(#living)]
    end
    return math.random(20, SCREEN_WIDTH - 20)
end

function spawnEnemyMissile()
    local originX = math.random(10, SCREEN_WIDTH - 10)
    local canSplit = math.random() < splitChance(wave)
    table.insert(missiles, EnemyMissile(originX, 0, pickTargetX(), missileSpeed(wave), canSplit))
end

function countLivingCities()
    local n = 0
    for _, city in ipairs(cities) do
        if city.alive then n = n + 1 end
    end
    return n
end

function loadHighScore()
    local data = playdate.datastore.read()
    if data and data.highScore then
        highScore = data.highScore
    end
end

function saveHighScore()
    playdate.datastore.write({highScore = highScore})
end

-- Mid-run save for terminate/sleep: persist the better of record and current
-- score, but leave highScore alone so game over can still call a new record.
function persistBest()
    playdate.datastore.write({highScore = math.max(highScore, score)})
end

function saveHighScoreIfNeeded()
    if score > highScore then
        highScore = score
        saveHighScore()
    end
end

function resetGame()
    turret = Turret()
    cities = {}
    for _, x in ipairs(CITY_XS) do
        table.insert(cities, City(x))
    end
    missiles = {}
    interceptors = {}
    explosions = {}
    score = 0
    wave = 1
    nextBonusCityScore = BONUS_CITY_SCORE_STEP
end

function setupWave()
    quotaRemaining = missileQuota(wave)
    spawnTimer = spawnInterval(wave)
    turret.ammo = AMMO_PER_WAVE
    missiles = {}
    interceptors = {}
    explosions = {}

    -- Bonus city: revive one dead city per earned threshold. With all six
    -- standing the bonus waits until one is lost.
    cityRebuilt = false
    while score >= nextBonusCityScore and countLivingCities() < #cities do
        cityRebuilt = true
        nextBonusCityScore = nextBonusCityScore + BONUS_CITY_SCORE_STEP
        for _, city in ipairs(cities) do
            if not city.alive then
                city.alive = true
                break
            end
        end
    end
end

function startGame()
    resetGame()
    setupWave()
    waitForARelease = true
    stateTimer = 0
    gameState = "waveIntro"
end

function enterWaveBonus()
    bonusSurvivors = countLivingCities()
    bonusCitiesCounted = 0
    bonusAmmoCounted = 0
    stateTimer = 0
    playSfx("waveClear")
    gameState = "waveBonus"
end

function enterGameOver()
    newRecord = score > highScore
    saveHighScoreIfNeeded()
    titleBlinkTimer = 0
    titleBlinkVisible = true
    initializeCityFragments()
    gameOverFrames = 0
    gameState = "gameOver"
end

-- Title screen decorations

function initializeTitleAssets()
    titleStars = {}
    for i = 1, 40 do
        table.insert(titleStars, {
            x = math.random(0, SCREEN_WIDTH),
            y = math.random(0, SCREEN_HEIGHT - 40)
        })
    end

    titleTrails = {}
    for i = 1, 3 do
        table.insert(titleTrails, newTitleTrail())
    end
end

function newTitleTrail()
    local originX = math.random(20, SCREEN_WIDTH - 20)
    local targetX = math.random(40, SCREEN_WIDTH - 40)
    local dx = targetX - originX
    local dy = GROUND_Y - 0
    local dist = math.sqrt(dx * dx + dy * dy)
    local speed = 0.4 + math.random() * 0.4
    return {
        originX = originX, originY = 0,
        x = originX, y = 0,
        vx = dx / dist * speed,
        vy = dy / dist * speed,
    }
end

function updateTitleTrails()
    for i, trail in ipairs(titleTrails) do
        trail.x = trail.x + trail.vx
        trail.y = trail.y + trail.vy
        if trail.y >= GROUND_Y then
            titleTrails[i] = newTitleTrail()
        end
    end
end

function drawBackground()
    gfx.setColor(gfx.kColorWhite)
    for _, star in ipairs(titleStars) do
        gfx.fillRect(star.x, star.y, 1, 1)
    end

    updateTitleTrails()
    for _, trail in ipairs(titleTrails) do
        gfx.drawLine(trail.originX, trail.originY, trail.x, trail.y)
        gfx.fillCircleAtPoint(trail.x, trail.y, 1)
    end

    -- Ground line with city silhouettes
    gfx.drawLine(0, GROUND_Y, SCREEN_WIDTH, GROUND_Y)
    for _, x in ipairs(CITY_XS) do
        gfx.fillRect(x - 11, GROUND_Y - 7, 6, 7)
        gfx.fillRect(x - 4, GROUND_Y - 12, 7, 12)
        gfx.fillRect(x + 4, GROUND_Y - 5, 7, 5)
    end
end

-- Crumbling city fragments for the game-over screen

function initializeCityFragments()
    local segments = {
        {{-11, 0}, {-11, -7}},
        {{-11, -7}, {-5, -7}},
        {{-4, -12}, {3, -12}},
        {{-4, 0}, {-4, -12}},
        {{3, -12}, {3, 0}},
        {{4, -5}, {11, -5}},
        {{11, -5}, {11, 0}},
    }
    cityFragments = {}
    for _, seg in ipairs(segments) do
        table.insert(cityFragments, {
            p1 = {seg[1][1], seg[1][2]},
            p2 = {seg[2][1], seg[2][2]},
            ox = 0, oy = 0, rot = 0,
            dx = (math.random() - 0.5) * 0.8,
            dy = -0.2 + math.random() * 0.5,
            dRot = (math.random() - 0.5) * 2.5,
        })
    end
end

function updateCityFragments()
    for _, f in ipairs(cityFragments) do
        f.ox = f.ox + f.dx
        f.oy = f.oy + f.dy
        f.rot = f.rot + f.dRot
    end
end

function drawCrumbledCityGraphic(cx, cy, scale)
    for _, f in ipairs(cityFragments) do
        local rot = math.rad(f.rot)
        local cosR = math.cos(rot)
        local sinR = math.sin(rot)
        local mx = (f.p1[1] + f.p2[1]) / 2
        local my = (f.p1[2] + f.p2[2]) / 2
        local pts = {}
        for _, p in ipairs({f.p1, f.p2}) do
            local dx = p[1] - mx
            local dy = p[2] - my
            local rx = dx * cosR - dy * sinR + mx + f.ox
            local ry = dx * sinR + dy * cosR + my + f.oy
            table.insert(pts, {rx, ry})
        end
        gfx.drawLine(
            cx + pts[1][1] * scale, cy + pts[1][2] * scale,
            cx + pts[2][1] * scale, cy + pts[2][2] * scale
        )
    end
end

function drawCenteredText(text, y)
    local w = gfx.getTextSize(text)
    gfx.drawText(text, (SCREEN_WIDTH - w) / 2, y)
end

function drawTitleUnderline(text, textY)
    local w = gfx.getTextSize(text)
    local x = (SCREEN_WIDTH - w) / 2
    local lineY = textY + 20
    gfx.drawLine(x + 10, lineY, x + w - 10, lineY)
    gfx.fillCircleAtPoint(x + 10, lineY, 2)
    gfx.fillCircleAtPoint(x + w - 10, lineY, 2)
end

function drawTitleScreen()
    drawBackground()

    gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
    gfx.setFont(titleFont)

    local titleText = "CRANKOMMAND"
    drawCenteredText(titleText, 42)
    gfx.setColor(gfx.kColorWhite)
    drawTitleUnderline(titleText, 42)

    gfx.setFont(gameFont)
    gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
    drawCenteredText("Crank: Aim  Ⓐ Fire  Up/Down: Range", 105)
    drawCenteredText("Intercept the missiles. Save your cities.", 130)

    if highScore > 0 then
        drawCenteredText("High Score: " .. highScore, 160)
    end

    titleBlinkTimer = titleBlinkTimer + 1
    if titleBlinkTimer >= 30 then
        titleBlinkTimer = 0
        titleBlinkVisible = not titleBlinkVisible
    end
    if titleBlinkVisible then
        drawCenteredText("Press Ⓐ to Start", 195)
    end
end

function drawGameOverScreen()
    drawBackground()

    gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
    gfx.setFont(titleFont)

    local gameOverText = "GAME OVER"
    drawCenteredText(gameOverText, 45)
    gfx.setColor(gfx.kColorWhite)
    drawTitleUnderline(gameOverText, 45)

    updateCityFragments()
    drawCrumbledCityGraphic(SCREEN_WIDTH / 2, 105, 2.0)

    gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
    gfx.setFont(gameFont)

    drawCenteredText("Score: " .. score, 135)
    drawCenteredText("Waves survived: " .. (wave - 1), 155)

    if newRecord then
        drawCenteredText("NEW HIGH SCORE!", 175)
    elseif highScore > 0 then
        drawCenteredText("Best: " .. highScore, 175)
    end

    titleBlinkTimer = titleBlinkTimer + 1
    if titleBlinkTimer >= 30 then
        titleBlinkTimer = 0
        titleBlinkVisible = not titleBlinkVisible
    end
    if titleBlinkVisible then
        drawCenteredText("Ⓐ Go back to Start Screen", 210)
    end
end

function drawGameUI()
    gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
    gfx.setFont(gameFont)
    gfx.drawText("Score: " .. score, 10, 8)
    local mult = scoreMultiplier(wave)
    if mult > 1 then
        gfx.drawText("x" .. mult, 10, 26)
    end
    local waveText = "Wave " .. wave
    local w = gfx.getTextSize(waveText)
    gfx.drawText(waveText, SCREEN_WIDTH - w - 10, 8)

    -- Ammo tick marks under the turret
    gfx.setColor(gfx.kColorWhite)
    for i = 1, turret.ammo do
        local tx = 176 + (i - 1) * 2
        gfx.drawLine(tx, SCREEN_HEIGHT - 6, tx, SCREEN_HEIGHT - 2)
    end
end

function drawField()
    gfx.setColor(gfx.kColorWhite)
    gfx.drawLine(0, GROUND_Y, SCREEN_WIDTH, GROUND_Y)

    for _, city in ipairs(cities) do
        city:draw()
    end

    turret:draw()

    for _, interceptor in ipairs(interceptors) do
        interceptor:draw()
    end

    for _, missile in ipairs(missiles) do
        missile:draw()
    end

    for _, explosion in ipairs(explosions) do
        explosion:draw()
    end
end

--- @return boolean whether the explosion was placed
function spawnExplosion(x, y, maxRadius, lethal)
    if #explosions >= MAX_EXPLOSIONS then return false end
    table.insert(explosions, Explosion(x, y, maxRadius, lethal))
    return true
end

function missileLanded(missile)
    -- Cosmetic ground bursts leave headroom so interceptors always get a slot.
    if #explosions < MAX_EXPLOSIONS - MAX_INTERCEPTORS then
        spawnExplosion(missile.x, GROUND_Y - 2, GROUND_BURST_RADIUS, false)
    end

    local cityHit = false
    for _, city in ipairs(cities) do
        if city.alive and math.abs(missile.x - city.x) < city.radius then
            city.alive = false
            cityHit = true
            break
        end
    end

    if cityHit then
        playSfx("cityLost")
    else
        playSfx("explosion")
    end

    if countLivingCities() == 0 then
        enterGameOver()
    end
end

function updateGame()
    turret:handleInput()

    -- Spawn incoming missiles
    if quotaRemaining > 0 and #missiles < MAX_ACTIVE_MISSILES then
        spawnTimer = spawnTimer - 1
        if spawnTimer <= 0 then
            spawnEnemyMissile()
            quotaRemaining = quotaRemaining - 1
            local jitter = 0.7 + math.random() * 0.6
            spawnTimer = math.floor(spawnInterval(wave) * jitter)
        end
    end

    -- Interceptors: detonate on arrival, or early via proximity fuse. A shot
    -- is only removed once its explosion is placed; if every slot is busy it
    -- holds at its fuse point and retries next frame, so no paid shot fizzles.
    for i = #interceptors, 1, -1 do
        local interceptor = interceptors[i]
        if not interceptor:update() then
            if spawnExplosion(interceptor.destX, interceptor.destY) then
                playSfx("explosion")
                table.remove(interceptors, i)
            end
        else
            for _, missile in ipairs(missiles) do
                if getDistance(interceptor.x, interceptor.y, missile.x, missile.y)
                    < PROXIMITY_FUSE_RADIUS then
                    if spawnExplosion(interceptor.x, interceptor.y) then
                        playSfx("explosion")
                        table.remove(interceptors, i)
                    end
                    break
                end
            end
        end
    end

    -- Explosions
    for i = #explosions, 1, -1 do
        if not explosions[i]:update() then
            table.remove(explosions, i)
        end
    end

    -- Enemy missiles: MIRV, movement, landing
    for i = #missiles, 1, -1 do
        local missile = missiles[i]

        local children = missile:trySplit()
        if children then
            table.remove(missiles, i)
            for _, child in ipairs(children) do
                table.insert(missiles, child)
            end
        elseif not missile:update() then
            table.remove(missiles, i)
            missileLanded(missile)
            if gameState ~= "playing" then return end
        end
    end

    -- Explosion vs missile collisions
    local mult = scoreMultiplier(wave)
    for i = #missiles, 1, -1 do
        local missile = missiles[i]
        for _, explosion in ipairs(explosions) do
            if explosion:isLethal()
                and getDistance(explosion.x, explosion.y, missile.x, missile.y)
                    < explosion.radius + missile.radius then
                table.remove(missiles, i)
                score = score + 25 * mult
                break
            end
        end
    end

    -- Wave clear
    if quotaRemaining == 0 and #missiles == 0 and #interceptors == 0 then
        local lethalLeft = false
        for _, explosion in ipairs(explosions) do
            if explosion.lethal then
                lethalLeft = true
                break
            end
        end
        if not lethalLeft then
            enterWaveBonus()
        end
    end
end

function updateWaveIntro()
    stateTimer = stateTimer + 1
    if stateTimer >= WAVE_INTRO_FRAMES then
        waitForARelease = playdate.buttonIsPressed(playdate.kButtonA)
        gameState = "playing"
    end
end

function drawWaveIntro()
    drawField()
    drawGameUI()

    gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
    gfx.setFont(titleFont)
    drawCenteredText("WAVE " .. wave, 90)
    gfx.setFont(gameFont)
    local mult = scoreMultiplier(wave)
    drawCenteredText("Score x" .. mult, 115)
    if cityRebuilt then drawCenteredText("City rebuilt", 140) end
end

function updateWaveBonus()
    local mult = scoreMultiplier(wave)
    stateTimer = stateTimer + 1

    if stateTimer % BONUS_TALLY_INTERVAL == 0 then
        if bonusCitiesCounted < bonusSurvivors then
            bonusCitiesCounted = bonusCitiesCounted + 1
            score = score + 100 * mult
            playSfx("tick")
            stateTimer = 0
        elseif bonusAmmoCounted < turret.ammo then
            bonusAmmoCounted = bonusAmmoCounted + 1
            score = score + 5 * mult
            playSfx("tick")
            stateTimer = 0
        elseif stateTimer >= BONUS_END_PAUSE then
            wave = wave + 1
            setupWave()
            stateTimer = 0
            gameState = "waveIntro"
        end
    end
end

function drawWaveBonus()
    drawField()
    drawGameUI()

    local mult = scoreMultiplier(wave)
    gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
    gfx.setFont(titleFont)
    drawCenteredText("WAVE " .. wave .. " CLEARED", 75)
    gfx.setFont(gameFont)
    drawCenteredText("City bonus: " .. bonusCitiesCounted .. " x " .. (100 * mult), 105)
    drawCenteredText("Ammo bonus: " .. bonusAmmoCounted .. " x " .. (5 * mult), 125)
end

function playdate.update()
    gfx.clear(gfx.kColorBlack)

    -- The turret reads the crank only in play. Drain it everywhere else, or a
    -- turn made on a banner or the title slams the turret to its clamp.
    if gameState ~= "playing" then playdate.getCrankChange() end

    if gameState == "start" then
        if playdate.buttonJustPressed(playdate.kButtonA) then
            startGame()
        end
        drawTitleScreen()

    elseif gameState == "waveIntro" then
        updateWaveIntro()
        drawWaveIntro()

    elseif gameState == "playing" then
        updateGame()
        if gameState == "playing" or gameState == "waveBonus" then
            drawField()
            drawGameUI()
        end

    elseif gameState == "waveBonus" then
        updateWaveBonus()
        drawWaveBonus()

    elseif gameState == "gameOver" then
        gameOverFrames = gameOverFrames + 1
        if gameOverFrames > 40 and playdate.buttonJustPressed(playdate.kButtonA) then
            titleBlinkTimer = 0
            titleBlinkVisible = true
            gameState = "start"
        end
        drawGameOverScreen()
    end
end

-- Cranking inside the system menu piles up in getCrankChange(); discard it.
function playdate.gameWillResume()
    playdate.getCrankChange()
end
playdate.deviceDidUnlock = playdate.gameWillResume   -- unlocking does not go through resume

-- A run in progress must not lose a record to a power-off or a quit.
function playdate.gameWillTerminate()
    persistBest()
end

function playdate.deviceWillSleep()
    persistBest()
end

titleFont = gfx.getSystemFont()
gameFont = gfx.getSystemFont()
initializeSounds()
loadHighScore()
initializeTitleAssets()
