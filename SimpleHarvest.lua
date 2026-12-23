local addon = "SimpleHarvest"
local db, panel, options, glow, probe
local events = CreateFrame("Frame")
local palette = {
    herb = { .26, 1, .42, "Herbalism", 136065 },
    ore = { .25, .63, 1, "Mining", 136248 },
    skin = { 1, .73, .25, "Skinning", 134366 },
}
local defaults = { herb = true, ore = true, skin = true, glow = true, pulse = true, sound = true, gameControls = true }
local cursorTypes = {}
local nameplates = {}
local target = {}
local session, cast, baseline
local INTERACT = "INTERACTTARGET"
local controlsPending, lastAlert, lastAlertAt = false, nil, 0
local media = "Interface\\AddOns\\SimpleHarvest\\Media\\"
local paper, leather, green = media .. "Parchment", media .. "LeatherButton", media .. "GreenButton"
local serif = media .. "PT_Serif-Web-Bold.ttf"
local ink, cream = { .025, .025, .025 }, { 1, .94, .78 }
local EXPANDED_WIDTH, EXPANDED_HEIGHT, COMPACT_WIDTH, COMPACT_HEIGHT = 330, 334, 284, 80
local locale = GetLocale and GetLocale()
if locale == "koKR" or locale == "zhCN" or locale == "zhTW" or locale == "jaJP" then
    serif = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"
end

local function readable(value)
    return not (issecretvalue and issecretvalue(value))
end

local function safe(fn, ...)
    if not fn then return end
    local ok, value = pcall(fn, ...)
    if ok and readable(value) then return value end
end

local function say(message)
    print("|cffffc64aSimpleHarvest|r " .. message)
end

local function getCVar(name)
    return safe(C_CVar and C_CVar.GetCVar or GetCVar, name)
end

local function setCVar(name, value)
    local fn = C_CVar and C_CVar.SetCVar or SetCVar
    if fn then pcall(fn, name, tostring(value)) end
end

local function bindingContext()
    return safe(C_KeyBindings and C_KeyBindings.GetBindingContextForAction, INTERACT)
end

local function currentKey()
    return safe(GetBindingKey, INTERACT, nil, bindingContext())
end

local function keyText()
    local key = currentKey()
    if db and db.interactKey and safe(GetBindingAction, db.interactKey, nil, bindingContext()) == INTERACT then
        key = db.interactKey
    end
    return key and (safe(GetBindingText, key) or key) or "Unbound"
end

-- These are the game's own controls. The addon never executes an interaction.
local function enableGameControls(announce)
    if InCombatLockdown() then
        controlsPending = true
        if announce then say("Gathering controls will be enabled after combat.") end
        return
    end
    controlsPending = false
    db.gameControls = true
    if tonumber(getCVar("SoftTargetInteract")) ~= 3 then setCVar("SoftTargetInteract", 3) end
    setCVar("SoftTargetIconGameObject", 1)
    setCVar("SoftTargetIconInteract", 1)
    setCVar("SoftTargetNameplateInteract", 1)
    setCVar("SoftTargetInteractRange", math.max(tonumber(getCVar("SoftTargetInteractRange")) or 0, 15))
    setCVar("SoftTargetInteractArc", 2)
    setCVar("SoftTargetInteractOnlyInRange", 0)
    setCVar("SoftTargetInteractRangeIsHard", 0)
    setCVar("nameplateGameObjectMaxDistance", math.max(tonumber(getCVar("nameplateGameObjectMaxDistance")) or 0, 45))
    setCVar("autoLootDefault", 1)
    if not db.interactKey then db.interactKey = currentKey() end
    local binding = db.interactKey and safe(GetBindingAction, db.interactKey, nil, bindingContext())
    if binding == "" and safe(SetBinding, db.interactKey, INTERACT, bindingContext()) then
        local save = SaveBindings or AttemptToSaveBindings
        if save and GetCurrentBindingSet then pcall(save, GetCurrentBindingSet()) end
    end
    if announce then
        if tonumber(getCVar("SoftTargetInteract")) == 3 and tonumber(getCVar("autoLootDefault")) == 1 then
            say("Interact targeting and Auto Loot enabled. Interact key: " .. keyText())
        else
            say("The game has not accepted all controls yet. Type /simpleharvest debug to inspect them.")
        end
    end
end

local function classifyCursor(value)
    if not readable(value) then return end
    if type(value) == "number" then
        local info = cursorTypes[value]
        if info then return info.kind, info.blocked end
    elseif type(value) == "string" then
        local lower = value:lower()
        local blocked = lower:find("unable", 1, true) ~= nil
        if lower:find("gather", 1, true) or lower:find("herbalism", 1, true) then return "herb", blocked end
        if lower:find("mine", 1, true) then return "ore", blocked end
        if lower:find("skin", 1, true) then return "skin", blocked end
    end
end

local function prepareCursorIDs()
    for key, names in pairs({ herb = { "GatherHerbs" }, ore = { "Mine" }, skin = { "Skin", "Skinning", "SkinningKnife" } }) do
        for _, name in ipairs(names) do
            for _, prefix in ipairs({ "", "Unable" }) do
                local path = "Interface\\Cursor\\" .. prefix .. name
                local id = safe(GetFileIDFromPath, path) or safe(GetFileIDFromPath, path .. ".blp")
                if type(id) == "number" and id > 0 then cursorTypes[id] = { kind = key, blocked = prefix ~= "" } end
            end
        end
    end
end

local function skinTooltip(unit)
    if not safe(UnitIsDead, unit) or not C_TooltipInfo then return false end
    local data = safe(C_TooltipInfo.GetUnit, unit)
    if type(data) ~= "table" or not readable(data.lines) then return false end
    for _, line in ipairs(data.lines or {}) do
        local text = line.leftText
        if readable(text) and type(text) == "string" then
            local lower = text:lower()
            if lower:find("skinnable", 1, true) or (type(SKINNABLE) == "string" and lower:find(SKINNABLE:lower(), 1, true)) then return true end
        end
    end
    return false
end

local function identify(unit)
    local kind, blocked
    if SetUnitCursorTexture then
        probe:SetTexture(nil)
        pcall(SetUnitCursorTexture, probe, unit, nil, true, false)
        kind, blocked = classifyCursor(safe(probe.GetTexture, probe))
        if not kind then kind, blocked = classifyCursor(safe(probe.GetAtlas, probe)) end
    end
    if not kind and skinTooltip(unit) then kind = "skin" end
    if not kind then return end
    local range = safe(UnitIsInInteractRange, unit)
    local ready = not blocked and (range == true or (range == nil and blocked == false))
    return kind, ready, safe(UnitName, unit) or palette[kind][4], safe(UnitGUID, unit)
end

local function resolveTarget()
    local kind, ready, name, guid = identify("softinteract")
    local plate = safe(C_NamePlate and C_NamePlate.GetNamePlateForUnit, "softinteract")
    if plate and kind then return kind, ready, name, plate, guid end
    -- Forever can expose the selected object as nameplateN while its softinteract
    -- token cannot be read. Resolve the visible plate before classifying its cursor.
    local matches, candidate = 0, nil
    local function consider(unit, frame)
        if not frame or not safe(frame.IsShown, frame) then return end
        local matchesSoft = (plate and frame == plate) or safe(UnitIsUnit, unit, "softinteract")
            or (guid and safe(UnitGUID, unit) == guid)
        local isObject = safe(UnitIsGameObject, unit)
        if not matchesSoft and not isObject then return end
        local k, r, n, id = identify(unit)
        if not k then return end
        if matchesSoft then return { k, r, n, frame, id } end
        if not kind or (k == kind and (name == n or name == palette[kind][4])) then
            matches = matches + 1
            candidate = { k, r, n, frame, id }
        end
    end
    local visited = {}
    for unit in pairs(nameplates) do
        visited[unit] = true
        local result = consider(unit, safe(C_NamePlate and C_NamePlate.GetNamePlateForUnit, unit))
        if result then return unpack(result) end
    end
    -- A reload can leave existing nameplates without a fresh ADDED event.
    for _, frame in ipairs(safe(C_NamePlate and C_NamePlate.GetNamePlates) or {}) do
        local unit = frame.namePlateUnitToken or (frame.UnitFrame and frame.UnitFrame.unit)
        if readable(unit) and type(unit) == "string" and not visited[unit] then
            local result = consider(unit, frame)
            if result then return unpack(result) end
        end
    end
    if matches == 1 then return unpack(candidate) end
    return kind, ready, name, plate, guid
end

local function font(parent, size, r, g, b)
    local text = parent:CreateFontString(nil, "OVERLAY")
    text:SetFont(STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", size, "OUTLINE")
    text:SetTextColor(r or 1, g or 1, b or 1)
    text:SetJustifyH("LEFT")
    return text
end

local function solid(parent, layer, r, g, b, a)
    local texture = parent:CreateTexture(nil, layer)
    texture:SetColorTexture(r, g, b, a)
    return texture
end

local function lightTexture(file, layer, blend)
    local texture = glow:CreateTexture(nil, layer)
    texture:SetTexture("Interface\\AddOns\\SimpleHarvest\\" .. file .. ".tga")
    texture:SetBlendMode(blend or "ADD")
    texture:SetPoint("CENTER")
    if texture.SetSnapToPixelGrid then texture:SetSnapToPixelGrid(false) end
    if texture.SetTexelSnappingBias then texture:SetTexelSnappingBias(0) end
    return texture
end

local function buildGlow()
    probe = UIParent:CreateTexture(nil, "BACKGROUND")
    probe:Hide()
    glow = CreateFrame("Frame", nil, UIParent)
    glow:SetSize(1, 1)
    glow:SetFrameStrata("HIGH")
    glow:EnableMouse(false)
    if glow.SetIgnoreParentAlpha then glow:SetIgnoreParentAlpha(true) end
    glow.shade = lightTexture("NodeAura", "BACKGROUND", "BLEND")
    glow.outer = lightTexture("NodeAura", "BACKGROUND")
    glow.ring = lightTexture("NodeHalo", "ARTWORK")
    glow.wave = lightTexture("NodeHalo", "ARTWORK")
    glow.core = lightTexture("NodeAura", "ARTWORK")
    glow.sparks = {}
    for index = 1, 6 do glow.sparks[index] = lightTexture("NodeSpark", "OVERLAY") end
    glow.icon = glow:CreateTexture(nil, "ARTWORK")
    glow.icon:SetSize(21, 21)
    glow.icon:SetPoint("CENTER", 0, 83)
    glow.icon:SetTexCoord(.07, .93, .07, .93)
    glow.name = font(glow, 13, 1, 1, 1)
    glow.name:SetPoint("BOTTOM", glow, "CENTER", 0, 56)
    glow.name:SetJustifyH("CENTER")
    glow.hint = font(glow, 10, .92, .94, .98)
    glow.hint:SetPoint("TOP", glow, "CENTER", 0, -62)
    glow.hint:SetJustifyH("CENTER")
    glow:SetScript("OnUpdate", function(self)
        if not self.color or not self.worldAnchor then return end
        local now = GetTime()
        local age = math.max(0, now - self.appeared)
        local arrive = math.min(1, age / .25)
        local breath = db.pulse and (.5 + .5 * math.sin(now * (self.ready and 5 or 2.8))) or .5
        local strength = (self.ready and (.83 + .17 * breath) or .5) * arrive
        local r, g, b = self.color[1], self.color[2], self.color[3]
        local scale = self.ready and (1 + .08 * breath) or .90
        self.shade:SetSize(188 * scale, 168 * scale)
        self.shade:SetVertexColor(0, 0, 0, .32 * arrive)
        self.outer:SetSize(185 * scale, 160 * scale)
        self.outer:SetVertexColor(r, g, b, strength)
        self.ring:SetSize(171 * scale, 145 * scale)
        self.ring:SetVertexColor(r, g, b, strength * .85)
        self.core:SetSize(104 * scale, 98 * scale)
        self.core:SetVertexColor(.45 + r * .55, .45 + g * .55, .45 + b * .55, strength * .8)
        local wave = (age / (self.ready and 1.5 or 2.7)) % 1
        local waveSize = 106 + wave * 125
        self.wave:SetSize(waveSize, waveSize * .86)
        self.wave:SetVertexColor(r, g, b, (1 - wave) * strength * (db.pulse and .65 or 0))
        for index, spark in ipairs(self.sparks) do
            local progress = (now * (self.ready and .58 or .34) + index / 6) % 1
            local angle = index * math.pi * 2 / 6 + now * .57
            local radius = 38 + progress * 36
            spark:ClearAllPoints()
            spark:SetPoint("CENTER", self, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius * .8 + progress * 14)
            spark:SetSize(16 + 12 * math.sin(progress * math.pi), 16 + 12 * math.sin(progress * math.pi))
            spark:SetVertexColor(.5 + .5 * r, .5 + .5 * g, .5 + .5 * b, strength * math.sin(progress * math.pi))
        end
    end)
    glow:Hide()
    prepareCursorIDs()
end

local function playReadySound()
    if not db.sound then return end
    if not safe(PlaySoundFile, "Interface\\AddOns\\SimpleHarvest\\Gather.ogg", "Master") then
        safe(PlaySound, SOUNDKIT and SOUNDKIT.IG_QUEST_LIST_COMPLETE or 879, "Master")
    end
end

local function refreshTarget()
    local kind, ready, name, plate, guid = resolveTarget()
    target.kind, target.ready, target.name = kind, ready, name
    if not kind or not db[kind] then
        if GetTime() - lastAlertAt > 1 then lastAlert = nil end
        glow:Hide()
        return
    end
    local alertKey = guid or (kind .. ":" .. name)
    if ready then
        if alertKey ~= lastAlert then
            lastAlert = alertKey
            playReadySound()
        end
        lastAlertAt = GetTime()
    end
    if not db.glow then
        glow:Hide()
        return
    end
    local color = palette[kind]
    local worldAnchor = plate and safe(plate.IsShown, plate) and plate or nil
    if glow.worldAnchor ~= worldAnchor or not glow:IsShown() or glow.color ~= color or glow.ready ~= ready then
        glow.appeared = GetTime()
    end
    if glow.worldAnchor ~= worldAnchor or not glow:IsShown() then
        glow:ClearAllPoints()
        if worldAnchor then
            -- The game's object nameplate is above the node. Lower the aura to
            -- the ground-level/plant model and inherit its moving world anchor.
            local attached = pcall(glow.SetParent, glow, worldAnchor)
            local level = safe(worldAnchor.GetFrameLevel, worldAnchor)
            if attached and type(level) == "number" then glow:SetFrameLevel(math.max(0, level - 1)) end
            if not attached then glow:SetParent(UIParent) end
            glow:SetPoint("CENTER", worldAnchor, "CENTER", 0, -43)
        else
            glow:SetParent(UIParent)
            glow:SetPoint("CENTER", UIParent, "CENTER", 0, 100)
        end
    end
    glow.worldAnchor, glow.color, glow.ready = worldAnchor, color, ready
    local layers = { glow.shade, glow.outer, glow.ring, glow.wave, glow.core }
    for _, layer in ipairs(layers) do layer:SetShown(worldAnchor ~= nil) end
    for _, spark in ipairs(glow.sparks) do spark:SetShown(worldAnchor ~= nil) end
    if worldAnchor then
        glow.icon:ClearAllPoints()
        glow.icon:SetPoint("CENTER", glow, "CENTER", 0, 83)
        glow.name:ClearAllPoints()
        glow.name:SetPoint("BOTTOM", glow, "CENTER", 0, 56)
        glow.hint:ClearAllPoints()
        glow.hint:SetPoint("TOP", glow, "CENTER", 0, -62)
    else
        glow.icon:ClearAllPoints()
        glow.icon:SetPoint("CENTER", glow, "CENTER", 0, 20)
        glow.name:ClearAllPoints()
        glow.name:SetPoint("TOP", glow, "CENTER", 0, 1)
        glow.hint:ClearAllPoints()
        glow.hint:SetPoint("TOP", glow, "CENTER", 0, -17)
    end
    glow.icon:SetTexture(color[5])
    glow.icon:SetAlpha(ready and 1 or .45)
    glow.name:SetText(name)
    glow.name:SetTextColor(color[1], color[2], color[3])
    glow.hint:SetText(ready and ("[" .. keyText() .. "]  Harvest") or "Approach to harvest")
    glow:Show()
end

local function bagSnapshot()
    local items = {}
    if not C_Container then return items end
    local lastBag = NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4
    for bag = 0, lastBag do
        for slot = 1, safe(C_Container.GetContainerNumSlots, bag) or 0 do
            local info = safe(C_Container.GetContainerItemInfo, bag, slot)
            if type(info) == "table" and readable(info.itemID) and readable(info.stackCount)
                and type(info.itemID) == "number" and type(info.stackCount) == "number" then
                items[info.itemID] = (items[info.itemID] or 0) + info.stackCount
            end
        end
    end
    return items
end

local function marketPrice(id)
    local api = Auctionator and Auctionator.API and Auctionator.API.v1
    local price = safe(api and api.GetAuctionPriceByItemID, addon, id)
    if type(price) == "number" and price > 0 then return price, true end
    local fn = C_Item and C_Item.GetItemInfo or GetItemInfo
    if fn then
        local ok, _, _, _, _, _, _, _, _, _, _, vendor = pcall(fn, id)
        if ok and readable(vendor) and type(vendor) == "number" then return vendor, false end
    end
    return 0, false
end

local function money(copper)
    copper = math.max(0, math.floor(copper or 0))
    return string.format("%dg %02ds", math.floor(copper / 10000), math.floor(copper / 100) % 100)
end

local function elapsedTime()
    return session.elapsed + (session.started and GetTime() - session.started or 0)
end

local function timeText(seconds)
    return string.format("%02d:%02d:%02d", math.floor(seconds / 3600), math.floor(seconds / 60) % 60, math.floor(seconds) % 60)
end

local function updateDashboard()
    if not panel or not session then return end
    local elapsed = elapsedTime()
    panel.time:SetText(timeText(elapsed))
    panel.nodes:SetText(tostring(session.nodes))
    panel.materials:SetText(tostring(session.materials))
    panel.value:SetText(money(session.value))
    panel.rate:SetText(elapsed >= 1 and money(session.value * 3600 / elapsed) or "0g 00s")
    for kind, label in pairs(panel.professionCounts) do label:SetText(tostring(session[kind])) end
    panel.sessionState:SetText(session.started and "Running" or "Stopped")
    panel.start.primary = not session.started
    panel.start:SetText(session.started and "Stop" or "Start")
    panel.compactStatus:SetText(string.format("%s  %s  |  %d %s", session.started and "Running" or "Stopped", timeText(elapsed), session.nodes, session.nodes == 1 and "harvest" or "harvests"))
    panel.source:SetText(session.market > 0 and "Auctionator + vendor fallback" or "Vendor value until market prices available")
    if target.kind and db[target.kind] then
        panel.status:SetText(target.name .. (target.ready and "  ·  Ready" or "  ·  Approach"))
        panel.statusIcon:SetTexture(palette[target.kind][5])
    else
        panel.status:SetText("Interact: " .. keyText())
        panel.statusIcon:SetTexture("Interface\\Icons\\INV_Misc_Herb_16")
    end
end

local function resetSession()
    session = { elapsed = 0, nodes = 0, materials = 0, value = 0, market = 0, herb = 0, ore = 0, skin = 0, items = {} }
    cast = nil
    baseline = bagSnapshot()
    updateDashboard()
end

local function settleHarvest(record)
    if not record or not record.success or record.session ~= session then return end
    local now = bagSnapshot()
    for id, count in pairs(now) do
        if not record.lootKnown or record.loot[id] then
            local gained = count - (record.before[id] or 0) - (record.counted[id] or 0)
            if gained > 0 then
                if record.lootKnown then gained = math.min(gained, math.max(0, record.loot[id] - (record.counted[id] or 0))) end
                if gained > 0 then
                    local price, market = marketPrice(id)
                    record.counted[id] = (record.counted[id] or 0) + gained
                    session.items[id] = (session.items[id] or 0) + gained
                    session.materials = session.materials + gained
                    session.value = session.value + price * gained
                    if market then session.market = session.market + gained end
                    if not record.nodeCounted then
                        session.nodes = session.nodes + 1
                        session[record.kind] = session[record.kind] + 1
                        record.nodeCounted = true
                    end
                end
            end
        end
    end
    baseline = now
    updateDashboard()
end

local function scheduleSettle(record)
    if not record or record.scheduled then return end
    record.scheduled = true
    C_Timer.After(.35, function()
        record.scheduled = false
        if cast == record and record.session == session then settleHarvest(record) end
    end)
end

local spellIDs = {
    [2366] = "herb", [2368] = "herb", [3570] = "herb", [11993] = "herb",
    [2575] = "ore", [2576] = "ore", [3564] = "ore", [10248] = "ore",
    [8613] = "skin", [8617] = "skin", [8618] = "skin", [10768] = "skin",
}
local spellNames = { ["herb gathering"] = "herb", herbalism = "herb", mining = "ore", skinning = "skin" }
local function spellName(id)
    if C_Spell and C_Spell.GetSpellName then return safe(C_Spell.GetSpellName, id) end
    return safe(GetSpellInfo, id)
end

local function prepareSpells()
    for id, kind in pairs(spellIDs) do
        local name = spellName(id)
        if type(name) == "string" then spellNames[name:lower()] = kind end
    end
end

local function harvestKind(spellID)
    if not readable(spellID) or type(spellID) ~= "number" then return end
    local name = spellName(spellID)
    return spellIDs[spellID] or (type(name) == "string" and spellNames[name:lower()])
end

local function beginCast(guid, spellID)
    if not session.started then return end
    local kind = harvestKind(spellID)
    if not kind then return end
    settleHarvest(cast)
    cast = { guid = readable(guid) and guid or nil, kind = kind, before = bagSnapshot(), session = session, counted = {}, loot = {}, started = GetTime() }
end

local function finishCast(guid, spellID)
    if not session.started then return end
    local kind = harvestKind(spellID)
    if not kind then return end
    if not cast or cast.kind ~= kind or (cast.guid and readable(guid) and cast.guid ~= guid) then
        settleHarvest(cast)
        cast = { guid = readable(guid) and guid or nil, kind = kind, before = baseline or bagSnapshot(), session = session, counted = {}, loot = {}, started = GetTime() }
    end
    if cast.success then return end
    cast.success = true
    cast.finished = GetTime()
    scheduleSettle(cast)
    local record = cast
    C_Timer.After(3, function()
        if cast == record then
            settleHarvest(record)
            cast = nil
        end
    end)
end

local function captureLoot()
    if not cast or (not cast.success and GetTime() - cast.started > 10) then return end
    local seen = {}
    for slot = 1, safe(GetNumLootItems) or 0 do
        local link = safe(GetLootSlotLink, slot)
        local id = type(link) == "string" and tonumber(link:match("|Hitem:(%d+)"))
        if id then
            local ok, _, _, quantity = pcall(GetLootSlotInfo, slot)
            local count = ok and readable(quantity) and type(quantity) == "number" and quantity or 1
            seen[id] = (seen[id] or 0) + count
        end
    end
    for id, count in pairs(seen) do
        cast.lootKnown = true
        cast.loot[id] = math.max(cast.loot[id] or 0, count)
    end
    if cast.success then scheduleSettle(cast) end
end

local function startStop()
    if session.started then
        settleHarvest(cast)
        session.elapsed = elapsedTime()
        session.started = nil
        cast = nil
    else
        baseline = bagSnapshot()
        session.started = GetTime()
    end
    updateDashboard()
end

local function panelFont(parent, size, color)
    local label = parent:CreateFontString(nil, "OVERLAY")
    if label:SetFont(serif, size, "") == false then label:SetFont(STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", size, "") end
    label:SetTextColor(unpack(color or ink)); label:SetJustifyH("LEFT")
    return label
end

local function paintButton(btn)
    local shade = btn:IsEnabled() and (btn.pressed and .74 or btn.hovered and 1 or .96) or .60
    local artwork = btn.primary and btn:IsEnabled() and green or leather
    for _, texture in ipairs(btn.skin) do
        texture:SetTexture(artwork); texture:SetVertexColor(shade, shade, shade, 1)
    end
    btn.caption:SetTextColor(unpack(cream))
end

local function button(parent, title, width, height, x, y, handler)
    local btn = CreateFrame("Button", nil, parent)
    btn:SetSize(width, height)
    btn:SetPoint("TOPLEFT", x, y)
    local cap = math.min(height * .32, width / 2)
    local left = btn:CreateTexture(nil, "BACKGROUND")
    left:SetPoint("TOPLEFT"); left:SetPoint("BOTTOMLEFT"); left:SetWidth(cap); left:SetTexCoord(0, .045, 0, 1)
    local right = btn:CreateTexture(nil, "BACKGROUND")
    right:SetPoint("TOPRIGHT"); right:SetPoint("BOTTOMRIGHT"); right:SetWidth(cap); right:SetTexCoord(.955, 1, 0, 1)
    local middle = btn:CreateTexture(nil, "BACKGROUND")
    middle:SetPoint("TOPLEFT", left, "TOPRIGHT"); middle:SetPoint("BOTTOMRIGHT", right, "BOTTOMLEFT")
    middle:SetTexCoord(.045, .955, 0, 1)
    btn.skin = { left, middle, right }
    btn.caption = panelFont(btn, 12, cream)
    btn.caption:SetDrawLayer("OVERLAY", 7)
    btn.caption:SetPoint("CENTER"); btn.caption:SetSize(width - 6, height - 4)
    btn.caption:SetJustifyH("CENTER"); btn.caption:SetJustifyV("MIDDLE"); btn.caption:SetWordWrap(false)
    function btn:SetText(value) self.caption:SetText(value); self.caption:Show(); paintButton(self) end
    btn:SetText(title)
    btn:SetScript("OnEnter", function(self) self.hovered = true; paintButton(self) end)
    btn:SetScript("OnLeave", function(self) self.hovered = false; self.pressed = false; paintButton(self) end)
    btn:SetScript("OnMouseDown", function(self) self.pressed = true; paintButton(self) end)
    btn:SetScript("OnMouseUp", function(self) self.pressed = false; paintButton(self) end)
    btn:SetScript("OnEnable", paintButton); btn:SetScript("OnDisable", paintButton)
    btn:SetScript("OnClick", handler)
    return btn
end

local function frameStyle(frame)
    local cuts = { 0, .18, .82, 1 }
    local pieces = {}
    for y = 1, 3 do
        for x = 1, 3 do
            local texture = frame:CreateTexture(nil, "BACKGROUND")
            texture:SetTexture(media .. "HarvestJournal")
            texture:SetTexCoord(cuts[x], cuts[x + 1], cuts[y], cuts[y + 1])
            pieces[(y - 1) * 3 + x] = texture
        end
    end
    local function resize(self, width, height)
        local edge = math.min(36, width / 3, height / 3)
        local xs, ys = { 0, edge, width - edge, width }, { 0, edge, height - edge, height }
        for y = 1, 3 do
            for x = 1, 3 do
                local texture = pieces[(y - 1) * 3 + x]
                texture:ClearAllPoints()
                texture:SetPoint("TOPLEFT", self, "TOPLEFT", xs[x], -ys[y])
                texture:SetSize(xs[x + 1] - xs[x], ys[y + 1] - ys[y])
            end
        end
    end
    frame:SetScript("OnSizeChanged", resize)
    resize(frame, frame:GetWidth(), frame:GetHeight())
end

local function inset(parent, x, y, width, height, shade)
    local frame = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    frame:SetPoint("TOPLEFT", x, y); frame:SetSize(width, height)
    frame:SetBackdrop({ bgFile = paper, edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    frame:SetBackdropColor(shade, shade * .98, shade * .90, 1)
    frame:SetBackdropBorderColor(.48, .38, .17, 1)
    return frame
end

local function closeIcon(control)
    for _, angle in ipairs({ math.pi / 4, -math.pi / 4 }) do
        local stroke = solid(control, "OVERLAY", cream[1], cream[2], cream[3], 1)
        stroke:SetSize(2, 14); stroke:SetPoint("CENTER"); stroke:SetRotation(angle)
    end
end

local function savePanelPosition()
    local x, y = panel:GetCenter()
    local cx, cy = UIParent:GetCenter()
    if x and y and cx and cy then db.x, db.y = x - cx, y - cy end
end

local function setCollapsed(collapsed)
    local left, top = panel:GetLeft(), panel:GetTop()
    db.collapsed = collapsed == true
    panel:SetSize(db.collapsed and COMPACT_WIDTH or EXPANDED_WIDTH, db.collapsed and COMPACT_HEIGHT or EXPANDED_HEIGHT)
    if left and top then
        panel:ClearAllPoints()
        panel:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
    end
    panel.body:SetShown(not db.collapsed)
    panel.compactStatus:SetShown(db.collapsed)
    panel.collapse.vertical:SetShown(db.collapsed)
    savePanelPosition()
    updateDashboard()
end

local function headerControl(tooltip, handler)
    local control = button(panel, "", 23, 23, 0, 0, handler)
    control:ClearAllPoints()
    control:SetScript("OnEnter", function(self)
        self.hovered = true; paintButton(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(type(tooltip) == "function" and tooltip() or tooltip)
        GameTooltip:Show()
    end)
    control:SetScript("OnLeave", function(self)
        self.hovered = false; self.pressed = false; paintButton(self)
        GameTooltip:Hide()
    end)
    return control
end

local function buildPanel()
    panel = CreateFrame("Frame", "SimpleHarvestPanel", UIParent, "BackdropTemplate")
    panel:SetSize(db.collapsed and COMPACT_WIDTH or EXPANDED_WIDTH, db.collapsed and COMPACT_HEIGHT or EXPANDED_HEIGHT)
    panel:SetPoint("CENTER", UIParent, "CENTER", db.x or 445, db.y or 45)
    panel:SetClampedToScreen(true)
    panel:SetFrameStrata("DIALOG")
    panel:SetMovable(true)
    panel:EnableMouse(true)
    panel:RegisterForDrag("LeftButton")
    panel:SetScript("OnDragStart", panel.StartMoving)
    panel:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        savePanelPosition()
    end)
    frameStyle(panel)
    local title = panelFont(panel, 20)
    title:SetPoint("TOPLEFT", 28, -17)
    title:SetText("SimpleHarvest")
    local close = headerControl("Close", function() panel:Hide() end)
    close:SetPoint("TOPRIGHT", -22, -16)
    closeIcon(close)
    panel.collapse = headerControl(function() return db.collapsed and "Expand" or "Minimize" end,
        function() setCollapsed(not db.collapsed) end)
    panel.collapse:SetPoint("RIGHT", close, "LEFT", -4, 0)
    local horizontal = solid(panel.collapse, "OVERLAY", cream[1], cream[2], cream[3], 1)
    horizontal:SetSize(11, 2)
    horizontal:SetPoint("CENTER")
    panel.collapse.vertical = solid(panel.collapse, "OVERLAY", cream[1], cream[2], cream[3], 1)
    panel.collapse.vertical:SetSize(2, 11)
    panel.collapse.vertical:SetPoint("CENTER")
    local gear = headerControl("Settings", function() options:Show() end)
    gear:SetPoint("RIGHT", panel.collapse, "LEFT", -4, 0)
    local gearIcon = gear:CreateTexture(nil, "OVERLAY")
    gearIcon:SetSize(16, 16)
    gearIcon:SetPoint("CENTER")
    gearIcon:SetTexture("Interface\\AddOns\\SimpleHarvest\\Gear")
    panel.compactStatus = panelFont(panel, 12)
    panel.compactStatus:SetPoint("TOPLEFT", 22, -45)
    panel.compactStatus:SetSize(COMPACT_WIDTH - 44, 22); panel.compactStatus:SetJustifyH("CENTER")
    panel.body = CreateFrame("Frame", nil, panel)
    panel.body:SetAllPoints(panel)
    local body = panel.body
    local targetBar = inset(body, 18, -48, 294, 25, .94)
    panel.statusIcon = targetBar:CreateTexture(nil, "ARTWORK")
    panel.statusIcon:SetSize(17, 17); panel.statusIcon:SetPoint("LEFT", 5, 0); panel.statusIcon:SetTexCoord(.07, .93, .07, .93)
    panel.status = panelFont(targetBar, 12)
    panel.status:SetPoint("LEFT", 29, 0); panel.status:SetSize(258, 21)
    panel.status:SetWordWrap(false)
    local timer = inset(body, 18, -79, 294, 45, .89)
    local timerLabel = panelFont(timer, 11)
    timerLabel:SetPoint("TOPLEFT", 10, -6); timerLabel:SetText("Session time")
    panel.sessionState = panelFont(timer, 13)
    panel.sessionState:SetPoint("TOPLEFT", 10, -21)
    panel.time = panelFont(timer, 24)
    panel.time:SetPoint("RIGHT", -10, 0); panel.time:SetSize(170, 32); panel.time:SetJustifyH("RIGHT")
    local metrics = { { "nodes", "Harvests" }, { "materials", "Materials" }, { "value", "Estimated value" }, { "rate", "Gold/hour" } }
    local metricFrames = {}
    for index, metric in ipairs(metrics) do
        local frame = inset(body, 18 + ((index - 1) % 2) * 150, -129 - math.floor((index - 1) / 2) * 49, 144, 43, .96)
        metricFrames[metric[1]] = frame
        local label = panelFont(frame, 11)
        label:SetPoint("TOP", 0, -5); label:SetSize(134, 14); label:SetJustifyH("CENTER"); label:SetText(metric[2])
        local value = panelFont(frame, 19)
        value:SetPoint("TOP", 0, -19); value:SetSize(134, 22); value:SetJustifyH("CENTER")
        panel[metric[1]] = value
    end
    local materials = metricFrames.materials
    materials:EnableMouse(true)
    materials:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("Collected materials", .69, .98, .42)
        local entries = {}
        for id, quantity in pairs(session.items) do
            local name = safe(C_Item and C_Item.GetItemNameByID, id)
                or safe(C_Item and C_Item.GetItemInfo or GetItemInfo, id) or ("Item #" .. id)
            entries[#entries + 1] = { name = name, qty = quantity }
        end
        table.sort(entries, function(a, b) return a.qty == b.qty and a.name < b.name or a.qty > b.qty end)
        if #entries == 0 then GameTooltip:AddLine("No materials gathered yet.", .7, .7, .7) end
        for _, entry in ipairs(entries) do GameTooltip:AddDoubleLine(entry.name, tostring(entry.qty), 1, 1, 1, .8, 1, .6) end
        GameTooltip:Show()
    end)
    materials:SetScript("OnLeave", function() GameTooltip:Hide() end)
    panel.professionCounts = {}
    for index, kind in ipairs({ "herb", "ore", "skin" }) do
        local frame = inset(body, 18 + (index - 1) * 100, -227, 94, 36, .93)
        local icon = frame:CreateTexture(nil, "ARTWORK")
        icon:SetSize(14, 14); icon:SetPoint("TOPLEFT", 25, -3); icon:SetTexture(palette[kind][5]); icon:SetTexCoord(.07, .93, .07, .93)
        local label = panelFont(frame, 11)
        label:SetPoint("LEFT", icon, "RIGHT", 4, 0)
        label:SetText(kind == "herb" and "Herb" or kind == "ore" and "Ore" or "Skin")
        local count = panelFont(frame, 15)
        count:SetPoint("TOP", 0, -18); count:SetSize(86, 18); count:SetJustifyH("CENTER")
        panel.professionCounts[kind] = count
    end
    panel.source = panelFont(body, 10)
    panel.source:SetPoint("TOPLEFT", 18, -266); panel.source:SetSize(294, 15); panel.source:SetJustifyH("CENTER")
    panel.start = button(body, "Start", 168, 28, 24, -284, startStop)
    panel.start.primary = true; paintButton(panel.start)
    button(body, "Reset", 108, 28, 198, -284, function()
        local running = session.started ~= nil
        resetSession()
        if running then session.started = GetTime() end
        updateDashboard()
    end)
    panel:Show()
    setCollapsed(db.collapsed)
end

local function buildOptions()
    options = CreateFrame("Frame", "SimpleHarvestOptions", UIParent, "BackdropTemplate")
    options:SetSize(338, 389)
    options:SetPoint("CENTER")
    options:SetClampedToScreen(true)
    options:SetFrameStrata("DIALOG")
    options:EnableMouse(true)
    options:SetMovable(true)
    options:RegisterForDrag("LeftButton")
    options:SetScript("OnDragStart", options.StartMoving)
    options:SetScript("OnDragStop", options.StopMovingOrSizing)
    frameStyle(options)
    local title = panelFont(options, 20)
    title:SetPoint("TOPLEFT", 28, -17)
    title:SetText("Harvest settings")
    local close = button(options, "", 23, 23, 0, 0, function() options:Hide() end)
    close:ClearAllPoints(); close:SetPoint("TOPRIGHT", -22, -16); closeIcon(close)
    table.insert(UISpecialFrames, "SimpleHarvestOptions")
    local checks = { {"glow", "Node highlights"}, {"pulse", "Pulse when in range"}, {"sound", "Sound when ready"}, {"herb", "Herbs"}, {"ore", "Mining nodes"}, {"skin", "Skinnable corpses"} }
    for index, setting in ipairs(checks) do
        local y = -49 - (index - 1) * 30
        local check = CreateFrame("CheckButton", nil, options, "UICheckButtonTemplate")
        check:SetSize(25, 25)
        check:SetPoint("TOPLEFT", 20, y)
        check:SetChecked(db[setting[1]])
        check:SetScript("OnClick", function(self) db[setting[1]] = self:GetChecked() == true end)
        local label = panelFont(options, 13)
        label:SetPoint("TOPLEFT", 51, y - 6)
        label:SetText(setting[2])
    end
    local hint = panelFont(options, 11)
    hint:SetPoint("TOPLEFT", 20, -233)
    hint:SetWidth(298)
    hint:SetText("Use WoW's Interact key with Auto Loot enabled. Choose an unused key below.")
    options.keyButton = button(options, "Interact: " .. keyText(), 298, 29, 20, -266, function(self)
        if InCombatLockdown() then say("Change your keybind outside combat.") return end
        self:SetText("Press an unused key (Esc cancels)")
        options:EnableKeyboard(true)
        options:SetPropagateKeyboardInput(false)
    end)
    options:SetScript("OnKeyDown", function(self, key)
        if key == "LSHIFT" or key == "RSHIFT" or key == "LCTRL" or key == "RCTRL" or key == "LALT" or key == "RALT" then return end
        if key ~= "ESCAPE" then
            local combo = (IsControlKeyDown() and "CTRL-" or "") .. (IsAltKeyDown() and "ALT-" or "") .. (IsShiftKeyDown() and "SHIFT-" or "") .. key
            local action = safe(GetBindingAction, combo, nil, bindingContext())
            if type(action) ~= "string" then
                say("The game did not expose that binding. Try another key.")
                return
            end
            if action ~= "" and action ~= INTERACT then
                say(combo .. " is already assigned. Choose an unused key.")
                return
            end
            if InCombatLockdown() then say("Keybind change blocked in combat.")
            elseif safe(SetBinding, combo, INTERACT, bindingContext()) and safe(GetBindingAction, combo, nil, bindingContext()) == INTERACT then
                db.interactKey = combo
                local save = SaveBindings or AttemptToSaveBindings
                if save and GetCurrentBindingSet then pcall(save, GetCurrentBindingSet()) end
                enableGameControls(false)
                say("Interact key set to " .. combo .. ".")
            else say("The game did not accept that key.") end
        end
        self:EnableKeyboard(false)
        self:SetPropagateKeyboardInput(true)
        self.keyButton:SetText("Interact: " .. keyText())
        updateDashboard()
    end)
    options:SetScript("OnHide", function(self)
        self:EnableKeyboard(false)
        self:SetPropagateKeyboardInput(true)
        self.keyButton:SetText("Interact: " .. keyText())
    end)
    button(options, "Enable interact + auto loot", 298, 29, 20, -305, function() enableGameControls(true) end)
    local done = button(options, "Done", 298, 29, 20, -340, function() options:Hide() end)
    done.primary = true; paintButton(done)
    options:Hide()
end

local nextUpdate, nextStats = 0, 0
events:SetScript("OnUpdate", function(_, delta)
    if not db then return end
    nextUpdate = nextUpdate - delta
    nextStats = nextStats - delta
    if nextUpdate <= 0 then
        nextUpdate = .10
        refreshTarget()
    end
    if nextStats <= 0 then
        nextStats = .5
        updateDashboard()
    end
end)

events:SetScript("OnEvent", function(self, event, ...)
    if event == "ADDON_LOADED" then
        if ... ~= addon then return end
        SimpleHarvestDB = SimpleHarvestDB or {}
        db = SimpleHarvestDB
        for key, default in pairs(defaults) do if db[key] == nil then db[key] = default end end
        buildGlow()
        prepareSpells()
        buildPanel()
        buildOptions()
        resetSession()
        if db.gameControls then C_Timer.After(.5, function() enableGameControls(false) end) end
        self:UnregisterEvent("ADDON_LOADED")
        say("Type /simpleharvest to toggle the dashboard. Open Settings to set up gathering.")
    elseif not db then return
    elseif event == "NAME_PLATE_UNIT_ADDED" then
        local unit = ...
        if readable(unit) and type(unit) == "string" then nameplates[unit] = true end
    elseif event == "NAME_PLATE_UNIT_REMOVED" then
        local unit = ...
        if readable(unit) and type(unit) == "string" then nameplates[unit] = nil end
        glow:Hide()
    elseif event == "UNIT_SPELLCAST_START" then
        local unit, guid, spellID = ...
        if readable(unit) and unit == "player" then beginCast(guid, spellID) end
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        local unit, guid, spellID = ...
        if readable(unit) and unit == "player" then finishCast(guid, spellID) end
    elseif event == "UNIT_SPELLCAST_FAILED" or event == "UNIT_SPELLCAST_INTERRUPTED" then
        local unit, guid = ...
        if readable(unit) and unit == "player" and cast and not cast.success and readable(guid) and cast.guid == guid then cast = nil end
    elseif event == "LOOT_READY" or event == "LOOT_OPENED" then captureLoot()
    elseif event == "LOOT_CLOSED" then scheduleSettle(cast)
    elseif event == "BAG_UPDATE_DELAYED" then
        if session.started then
            if cast and cast.success then scheduleSettle(cast)
            elseif not cast then baseline = bagSnapshot() end
        end
    elseif event == "PLAYER_ENTERING_WORLD" then
        if session.started then baseline = bagSnapshot() end
        cast = nil
        if db.gameControls then
            C_Timer.After(.4, function() enableGameControls(false) end)
            C_Timer.After(2, function() enableGameControls(false) end)
        end
    elseif event == "PLAYER_REGEN_ENABLED" then
        if controlsPending then enableGameControls(false) end
    end
end)

events:RegisterEvent("ADDON_LOADED")
for _, event in ipairs({ "NAME_PLATE_UNIT_ADDED", "NAME_PLATE_UNIT_REMOVED", "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_INTERRUPTED", "LOOT_READY", "LOOT_OPENED", "LOOT_CLOSED", "BAG_UPDATE_DELAYED", "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_ENABLED" }) do
    pcall(events.RegisterEvent, events, event)
end

SLASH_SIMPLEHARVEST1 = "/simpleharvest"
SLASH_SIMPLEHARVEST2 = "/sharvest"
SlashCmdList.SIMPLEHARVEST = function(message)
    if not panel then return end
    if message == "settings" then options:Show()
    elseif message == "debug" then
        local kind, ready, name, plate = resolveTarget()
        say("Interact=" .. tostring(getCVar("SoftTargetInteract")) .. ", Auto Loot=" .. tostring(getCVar("autoLootDefault")) .. ", key=" .. keyText())
        say("Target=" .. tostring(name or "none") .. ", kind=" .. tostring(kind) .. ", ready=" .. tostring(ready) .. ", nameplate=" .. tostring(plate ~= nil))
        say("Game object=" .. tostring(safe(UnitIsGameObject, "softinteract")) .. ", cursor=" .. tostring(safe(probe.GetTexture, probe)) .. ", atlas=" .. tostring(safe(probe.GetAtlas, probe)))
    elseif message == "sound" then playReadySound()
    elseif panel:IsShown() then panel:Hide()
    else panel:Show() end
end
