--[[
==========================================================
 Zaka AutoTrade v2 — Adopt Me (Delta Mobile Executor)
 Nilai pet diambil dari elvebredd.com (Shark Value)

 BARU di v2:
  - LISTING SCANNER: baca listing/penawaran yang dipajang di
    layar (bukan nyari player di server), hitung untungnya,
    lalu auto-offer ke listing yang paling untung.
  - MULTI OFFER: 1 pet bisa dipakai buat nembak banyak listing.
    Kunci "In Trade" dibuka paksa + item yang di-hide di-
    reparent balik ke grid inventori trade.

 Cara pakai: buka Delta -> paste script ini -> Execute
==========================================================
]]

local CONFIG = {
    -- ---- jendela trade ----
    MinProfitPercent = 25,      -- untung minimal (%) biar auto-accept
    AutoAccept       = true,    -- auto klik Accept kalau untung
    AutoDecline      = false,   -- auto klik Decline kalau rugi
    AutoAcceptReq    = false,   -- auto terima trade request yang masuk
    SwapSides        = false,   -- balik kiri/kanan kalau sisi offer kebalik
    LiveFetch        = true,    -- ambil value langsung dari elvebredd.com
    Interval         = 0.6,     -- jeda scan (detik)
    ClickCooldown    = 0.35,    -- jeda minimal antar klik (detik)
    CacheFile        = "ZakaAutoTrade_values.json",
    VariantMult      = { Neon = 2.0, Mega = 3.0 },

    -- ---- LISTING SCANNER ----
    ListingEnabled   = true,
    ListingMinProfit = 30,      -- listing dianggap untung kalau >= ini (%)
    ListingInterval  = 2.0,     -- jeda antar scan listing (detik)
    ListingTimeout   = 25,      -- kalau jendela trade gak kebuka setelah ini, batal (detik)
    ListingCooldown  = 30,      -- listing yang sama gak ditawar lagi selama ini (detik)
    WantWords        = { "want", "wants", "wanting", "looking for", "looking", "lf", "cari", "minta", "need", "butuh", "searching" },
    GiveWords        = { "offering", "offer", "giving", "give", "provide", "kasih" },
    OfferBtnWords    = { "offer", "trade", "tawaran", "tawar", "nego", "swap", "kirim" },

    -- ---- MULTI OFFER ----
    MultiOffer       = true,    -- 1 pet bisa dipakai ke banyak listing
    MultiOfferPet    = "",      -- nama pet yang mau dipakai berulang ("" = otomatis)
    MultiOfferMax    = 10,      -- batas berapa listing per pet (0 = tanpa batas)
}

local Players      = game:GetService("Players")
local HttpService  = game:GetService("HttpService")
local LP           = Players.LocalPlayer

local Values   = {}   -- [namaLower] = angka shark  | false = gagal/unknown
local Fetching = {}
local Logs     = {}
local UI       = {}
local LastClick = 0
local TradeRoot = nil

local PetRefs      = {}   -- [name|variant] = { inst, parent, name, value, variant }
local AutoMultiPet = nil
local MultiCount   = 0
local PendingListing = nil
local OfferedListings = {}
local LastListingScan = 0
local LastListingLog  = 0

--==================== LOG ====================
local function addLog(msg)
    local line = ("[%s] %s"):format(os.date("%H:%M:%S"), msg)
    table.insert(Logs, 1, line)
    if #Logs > 60 then table.remove(Logs) end
    if UI.log then
        pcall(function()
            local out = {}
            for i = 1, math.min(#Logs, 12) do out[i] = Logs[i] end
            UI.log.Text = table.concat(out, "\n")
        end)
    end
end

--==================== HTTP ====================
local HEADERS = {
    ["User-Agent"]      = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36",
    ["Accept"]          = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
    ["Accept-Language"] = "en-US,en;q=0.9",
}

local function httpGet(url)
    -- 1) request() (Delta / Synapse / Wave)
    if type(request) == "function" then
        local ok, body = pcall(function()
            local r = request({ Url = url, Method = "GET", Headers = HEADERS })
            if r and r.StatusCode == 200 then return r.Body end
        end)
        if ok and type(body) == "string" and #body > 0 then return body end
    end
    -- 2) syn.request
    if syn and type(syn.request) == "function" then
        local ok, body = pcall(function()
            local r = syn.request({ Url = url, Method = "GET", Headers = HEADERS })
            if r and r.StatusCode == 200 then return r.Body end
        end)
        if ok and type(body) == "string" and #body > 0 then return body end
    end
    -- 3) http_request
    if type(http_request) == "function" then
        local ok, body = pcall(function()
            local r = http_request({ Url = url, Method = "GET", Headers = HEADERS })
            if r and r.StatusCode == 200 then return r.Body end
        end)
        if ok and type(body) == "string" and #body > 0 then return body end
    end
    -- 4) game:HttpGet
    local ok, body = pcall(function() return game:HttpGet(url) end)
    if ok and type(body) == "string" and #body > 0 then return body end
    return nil
end

--==================== CACHE ====================
local function loadCache()
    if type(isfile) == "function" and type(readfile) == "function" then
        local ok, data = pcall(function()
            if isfile(CONFIG.CacheFile) then
                return HttpService:JSONDecode(readfile(CONFIG.CacheFile))
            end
        end)
        if ok and type(data) == "table" then
            for k, v in pairs(data) do
                if type(v) == "number" then Values[k] = v end
            end
        end
    end
end

local function saveCache()
    if type(writefile) == "function" then
        local clean = {}
        for k, v in pairs(Values) do
            if type(v) == "number" then clean[k] = v end
        end
        pcall(function()
            writefile(CONFIG.CacheFile, HttpService:JSONEncode(clean))
        end)
    end
end

--==================== VALUE ENGINE ====================
local function slugify(name)
    local s = name:lower()
    s = s:gsub("'", "")
    s = s:gsub("[^%w]+", "-")
    s = s:gsub("^%-+", ""):gsub("%-+$", "")
    return s
end

local function parseSharkValue(body)
    if type(body) ~= "string" then return nil end
    local v = body:match("Shark Value%s*([%d%.]+)")
    if not v then v = body:match("worth%s*([%d%.]+)%s*Sharks") end
    if not v then v = body:match('"sharkValue"%s*:%s*([%d%.]+)') end
    if not v then v = body:match('"value"%s*:%s*([%d%.]+)') end
    if v then
        local n = tonumber(v)
        if n and n > 0 then return n end
    end
    return nil
end

local function fetchValue(name)
    local slug = slugify(name)
    local body = httpGet("https://elvebredd.com/pets/" .. slug)
    if not body then
        body = httpGet("https://r.jina.ai/https://elvebredd.com/pets/" .. slug)
    end
    return parseSharkValue(body)
end

local FetchQueue = {}
local ActiveFetch = 0
local MAX_PARALLEL_FETCH = 3

local function pumpQueue()
    while #FetchQueue > 0 and ActiveFetch < MAX_PARALLEL_FETCH do
        local name = table.remove(FetchQueue, 1)
        local key = name:lower()
        if Values[key] == nil and not Fetching[key] then
            Fetching[key] = true
            ActiveFetch = ActiveFetch + 1
            task.spawn(function()
                local ok, v = pcall(fetchValue, name)
                Fetching[key] = nil
                ActiveFetch = ActiveFetch - 1
                if ok and type(v) == "number" then
                    Values[key] = v
                    saveCache()
                    addLog(("Nilai %s = %s shark"):format(name, tostring(v)))
                else
                    Values[key] = false
                    addLog("Gagal ambil nilai: " .. name)
                end
                pumpQueue()
            end)
        end
    end
end

local function requestValue(name)
    local key = name:lower()
    if Values[key] ~= nil or Fetching[key] or not CONFIG.LiveFetch then return end
    table.insert(FetchQueue, name)
    pumpQueue()
end

local function getValue(name)
    local key = name:lower()
    local v = Values[key]
    if v == nil then requestValue(name); return nil end
    if v == false then return nil end
    return v
end

--==================== TEXT PARSING ====================
local IGNORE_WORDS = {
    "accept", "decline", "confirm", "trade", "offer", "offering", "value", "shark", "cancel",
    "close", "ready", "request", "add", "remove", "your", "their", "you", "them",
    "give", "giving", "wants", "want", "wanting", "fair", "win", "lose", "total", "pets", "pet", "item",
    "items", "inventory", "search", "friends", "player", "players", "send", "back",
    "looking", "need", "butuh", "cari", "minta", "trade offer", "make offer",
}

local function isIgnorable(txt)
    local t = txt:lower():gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    if #t < 2 or #t > 40 then return true end
    if t:match("^[%d%.,%%%s%-%+]+$") then return true end
    if t:match("^[%(%[%{%})%]}%s]+$") then return true end
    for _, w in ipairs(IGNORE_WORDS) do
        if t == w then return true end
    end
    if t:find("shark") or t:find("http") then return true end
    return false
end

local function stripVariantWords(text)
    local t = text
    t = t:gsub("%b()", " ")
    t = t:lower()
    t = t:gsub("%f[%a]mega%f[%A]", " ")
    t = t:gsub("%f[%a]neon%f[%A]", " ")
    t = t:gsub("%f[%a]flyable%f[%A]", " ")
    t = t:gsub("%f[%a]rideable%f[%A]", " ")
    t = t:gsub("%f[%a]fly%f[%A]", " ")
    t = t:gsub("%f[%a]ride%f[%A]", " ")
    t = t:gsub("%f[%a]no%f[%A]", " ")
    t = t:gsub("%f[%a]potion%f[%A]", " ")
    t = t:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    return t
end

local function detectVariant(inst, text)
    local mega, neon = false, false
    local s = (text or ""):lower()
    local p = inst
    for _ = 1, 4 do
        if not p then break end
        if p:IsA("TextLabel") or p:IsA("TextButton") then
            local t = p.Text
            if type(t) == "string" and #t < 60 then s = s .. " " .. t:lower() end
        end
        p = p.Parent
    end
    if s:find("mega") then mega = true end
    if s:find("neon") then neon = true end
    if mega then return "Mega" end
    if neon then return "Neon" end
    return "Default"
end

local function petValueFromText(inst, rawText)
    local name = stripVariantWords(rawText)
    if name == "" or isIgnorable(name) then return nil end
    local base = getValue(name)
    local variant = detectVariant(inst, rawText)
    local mult = 1
    if variant == "Mega" and CONFIG.VariantMult.Mega then mult = CONFIG.VariantMult.Mega end
    if variant == "Neon" and CONFIG.VariantMult.Neon then mult = CONFIG.VariantMult.Neon end
    if base then
        return base * mult, name, variant, base
    end
    return nil, name, variant
end

--==================== UI SCAN ====================
local function getRoots()
    local roots = {}
    local pg = LP:FindFirstChild("PlayerGui")
    if pg then table.insert(roots, pg) end
    local ok, hui = pcall(function() return gethui and gethui() or nil end)
    if ok and hui then table.insert(roots, hui) end
    if #roots == 0 then
        local ok2, cg = pcall(function() return game:GetService("CoreGui") end)
        if ok2 and cg then table.insert(roots, cg) end
    end
    return roots
end

local function collectButtons()
    local acceptBtn, declineBtn, confirmBtn, reqBtn = nil, nil, nil, nil
    for _, root in ipairs(getRoots()) do
        local ok, desc = pcall(function() return root:GetDescendants() end)
        if ok and desc then
            for _, d in ipairs(desc) do
                if (d:IsA("TextButton") or d:IsA("ImageButton")) and d.Visible then
                    local t = ""
                    if d:IsA("TextButton") then
                        local ok2, tx = pcall(function() return d.Text end)
                        if ok2 and type(tx) == "string" then t = tx:lower() end
                    end
                    if t ~= "" then
                        if t:find("confirm") or t:find("konfirmasi") then
                            if confirmBtn == nil then confirmBtn = d end
                        elseif t:find("send") and (t:find("request") or t:find("trade") or t:find("offer")) then
                            if confirmBtn == nil then confirmBtn = d end
                        elseif t == "accept" or t == "terima" or t:find("accept trade") or t:find("terima trade") then
                            if acceptBtn == nil then acceptBtn = d end
                        elseif t:find("decline") or t:find("tolak") or t:find("cancel") or t:find("batal") then
                            if declineBtn == nil then declineBtn = d end
                        end
                    end
                end
            end
        end
    end
    return acceptBtn, declineBtn, confirmBtn, reqBtn
end

local function commonAncestor(a, b)
    local p = a
    for _ = 1, 16 do
        if not p then break end
        if b:IsDescendantOf(p) then return p end
        p = p.Parent
    end
    return a.Parent
end

local function computeTotals(container)
    local centerX = container.AbsolutePosition.X + container.AbsoluteSize.X / 2
    local totals = { mine = 0, theirs = 0 }
    local known  = { mine = true, theirs = true }
    local seen   = {}
    local count  = { mine = 0, theirs = 0 }

    local ok, desc = pcall(function() return container:GetDescendants() end)
    if not ok or not desc then return totals, known, count end

    for _, d in ipairs(desc) do
        local txt = nil
        if d:IsA("TextLabel") or d:IsA("TextButton") then
            local ok2, tx = pcall(function() return d.Text end)
            if ok2 and type(tx) == "string" then txt = tx end
        end
        if txt and txt ~= "" then
            local val, name, variant = petValueFromText(d, txt)
            if name and name ~= "" and not isIgnorable(name) then
                local side
                local px = d.AbsolutePosition.X + d.AbsoluteSize.X / 2
                side = (px < centerX) and "mine" or "theirs"
                if CONFIG.SwapSides then
                    side = (side == "mine") and "theirs" or "mine"
                end
                local dedupKey = name .. "|" .. side .. "|" .. tostring(math.floor(d.AbsolutePosition.X / 12)) .. "|" .. tostring(math.floor(d.AbsolutePosition.Y / 12))
                if not seen[dedupKey] then
                    seen[dedupKey] = true
                    if val then
                        totals[side] = totals[side] + val
                        count[side] = count[side] + 1
                    else
                        known[side] = false
                    end
                end
            end
        end
    end
    return totals, known, count
end

--==================== CLICK ====================
local function fireClick(btn)
    if not btn then return false end
    local fired = false
    if type(firesignal) == "function" then
        fired = pcall(function() firesignal(btn.MouseButton1Click) end)
    end
    if not fired and type(getconnections) == "function" then
        pcall(function()
            local conns = getconnections(btn.MouseButton1Click)
            if conns then
                for _, c in ipairs(conns) do
                    pcall(function() c:Fire() end)
                end
            end
        end)
        fired = true
    end
    if not fired then
        pcall(function() btn.MouseButton1Click:Fire() end)
    end
    pcall(function()
        if btn.Activated then btn:Activated("MouseButton1") end
    end)
    return true
end

local function clickButton(btn)
    if not btn then return false end
    local now = os.clock()
    if now - LastClick < CONFIG.ClickCooldown then return false end
    LastClick = now
    local ok = pcall(function()
        if type(firesignal) == "function" then
            firesignal(btn.MouseButton1Click)
            return
        end
        if type(getconnections) == "function" then
            local conns = getconnections(btn.MouseButton1Click)
            if conns and #conns > 0 then
                for _, c in ipairs(conns) do pcall(function() c:Fire() end) end
                return
            end
        end
        pcall(function() btn.MouseButton1Click:Fire() end)
        pcall(function()
            if type(firetouchinterest) == "function" and LP.Character and LP.Character:FindFirstChild("HumanoidRootPart") then
                firetouchinterest(btn, LP.Character.HumanoidRootPart, 0)
                task.wait(0.05)
                firetouchinterest(btn, LP.Character.HumanoidRootPart, 1)
            else
                btn:Activated("MouseButton1")
            end
        end)
    end)
    return ok
end

--==================== LISTING SCANNER (BARU) ====================
local function getButtonText(d)
    if d:IsA("TextButton") then
        local ok, t = pcall(function() return d.Text end)
        if ok and type(t) == "string" and t ~= "" then return t end
    end
    local ok, desc = pcall(function() return d:GetDescendants() end)
    if ok and desc then
        for _, c in ipairs(desc) do
            if c:IsA("TextLabel") then
                local ok2, t = pcall(function() return c.Text end)
                if ok2 and type(t) == "string" and #t > 1 then return t end
            end
        end
    end
    return ""
end

local function isOfferBtn(text)
    if type(text) ~= "string" then return false end
    local t = text:lower():gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    if #t == 0 or #t > 24 then return false end
    for _, w in ipairs(CONFIG.OfferBtnWords) do
        if t == w then return true end
    end
    return false
end

local function isLabelKeyword(low)
    for _, w in ipairs(CONFIG.WantWords) do
        if low == w or low == w .. ":" then return true end
    end
    for _, w in ipairs(CONFIG.GiveWords) do
        if low == w or low == w .. ":" then return true end
    end
    return false
end

local function parseListingRow(row)
    local res = { giveVal = 0, wantVal = 0, giveNames = {}, wantNames = {},
                  petCount = 0, knownGive = true, knownWant = true }
    local ok, desc = pcall(function() return row:GetDescendants() end)
    if not ok or not desc then return nil end
    local labels = {}
    for _, d in ipairs(desc) do
        if (d:IsA("TextLabel") or d:IsA("TextButton")) and d.Visible then
            local ok2, t = pcall(function() return d.Text end)
            if ok2 and type(t) == "string" and #t > 1 and #t < 80 then
                table.insert(labels, { inst = d, text = t,
                    y = d.AbsolutePosition.Y, x = d.AbsolutePosition.X })
            end
        end
    end
    if #labels == 0 then return nil end
    table.sort(labels, function(a, b)
        if math.abs(a.y - b.y) < 14 then return a.x < b.x end
        return a.y < b.y
    end)

    local side = "give"
    for _, L in ipairs(labels) do
        local low = L.text:lower():gsub("%s+", " ")
        local switched = false
        for _, w in ipairs(CONFIG.WantWords) do
            if low:find(w, 1, true) then side = "want"; switched = true; break end
        end
        if not switched then
            for _, w in ipairs(CONFIG.GiveWords) do
                if low:find(w, 1, true) then side = "give"; switched = true; break end
            end
        end
        if not isLabelKeyword(low) then
            local val, name = petValueFromText(L.inst, L.text)
            if name and name ~= "" and not isIgnorable(name) then
                res.petCount = res.petCount + 1
                if val then
                    if side == "want" then
                        res.wantVal = res.wantVal + val
                        table.insert(res.wantNames, name)
                    else
                        res.giveVal = res.giveVal + val
                        table.insert(res.giveNames, name)
                    end
                else
                    if side == "want" then res.knownWant = false else res.knownGive = false end
                end
            end
        end
    end
    return res
end

local function scanListings()
    local out = {}
    local seenRow = {}
    for _, root in ipairs(getRoots()) do
        local ok, desc = pcall(function() return root:GetDescendants() end)
        if ok and desc then
            for _, d in ipairs(desc) do
                if (d:IsA("TextButton") or d:IsA("ImageButton")) and d.Visible then
                    local bt = getButtonText(d)
                    if bt ~= "" and isOfferBtn(bt) then
                        local p = d.Parent
                        for _ = 1, 6 do
                            if not p or p == root then break end
                            local pr = parseListingRow(p)
                            if pr and pr.petCount > 0 then
                                if not seenRow[p] then
                                    seenRow[p] = true
                                    pr.btn = d
                                    pr.btnText = bt
                                    table.insert(out, pr)
                                end
                                break
                            end
                            p = p.Parent
                        end
                    end
                end
            end
        end
    end
    return out
end

local function listingKey(p)
    return table.concat(p.giveNames, ",") .. ">" .. table.concat(p.wantNames, ",")
end

local function scoreListing(p)
    if p.petCount == 0 or not p.knownGive then return nil end
    if p.wantVal > 0 then
        if not p.knownWant then return nil end
        p.profitPct = (p.giveVal - p.wantVal) / math.max(p.wantVal, 0.01) * 100
        p.target = p.wantVal * 0.95
        p.mode = "match"
    else
        p.profitPct = CONFIG.ListingMinProfit
        p.target = p.giveVal * (1 - CONFIG.ListingMinProfit / 100) * 0.95
        p.mode = "under"
    end
    return p
end

local function doListingOffer(p)
    if not p or not p.btn then return false end
    fireClick(p.btn)
    LastClick = os.clock()
    PendingListing = {
        at = os.clock(),
        wantVal = p.wantVal,
        giveVal = p.giveVal,
        target = p.target,
        mode = p.mode,
        names = p.giveNames,
        filled = false,
    }
    local key = listingKey(p)
    OfferedListings[key] = os.clock()
    addLog(("Listing untung %d%% -> OFFER (dikasih: %s | diminta: %s)"):format(
        math.floor(p.profitPct),
        #p.giveNames > 0 and table.concat(p.giveNames, ",") or "-",
        #p.wantNames > 0 and table.concat(p.wantNames, ",") or "-"))
    return true
end

--==================== MULTI OFFER (BARU) ====================
local function unlockPetInst(inst)
    if not inst then return end
    pcall(function() inst.Visible = true end)
    pcall(function() if inst:IsA("GuiObject") then inst.Active = true end end)
    pcall(function()
        if inst:IsA("TextButton") or inst:IsA("ImageButton") then
            inst.AutoButtonColor = true
            inst.Selectable = true
        end
    end)
    pcall(function()
        if inst.SetAttribute then
            inst:SetAttribute("InTrade", nil)
            inst:SetAttribute("inTrade", nil)
            inst:SetAttribute("Locked", nil)
            inst:SetAttribute("Disabled", false)
        end
    end)
    local ok, desc = pcall(function() return inst:GetDescendants() end)
    if ok and desc then
        for _, d in ipairs(desc) do
            if d:IsA("TextLabel") then
                local ok2, t = pcall(function() return d.Text end)
                local s = (ok2 and type(t) == "string") and t:lower() or ""
                if s:find("in trade") or s:find("trade") or s:find("locked") or s:find("terpakai") or s:find("digunakan") then
                    d.Visible = false
                end
            end
            if d:IsA("GuiObject") then
                pcall(function() d.Active = true end)
            end
        end
    end
end

local function rememberPetRef(item)
    local key = item.name .. "|" .. tostring(item.variant)
    local inst = item.btn or item.label
    local ref = PetRefs[key]
    if not ref then
        PetRefs[key] = {
            key = key,
            name = item.name,
            value = item.value,
            variant = item.variant,
            inst = inst,
            parent = inst.Parent,
        }
        ref = PetRefs[key]
    else
        ref.inst = inst
        ref.parent = inst.Parent or ref.parent
    end
    if CONFIG.MultiOfferPet ~= "" then
        if item.name:lower() == CONFIG.MultiOfferPet:lower() then AutoMultiPet = ref end
    elseif not AutoMultiPet or item.value < AutoMultiPet.value then
        AutoMultiPet = ref
    end
end

local function forceReusePet(targetName)
    local ref = nil
    if targetName and targetName ~= "" then
        for _, r in pairs(PetRefs) do
            if r.name:lower() == targetName:lower() then ref = r; break end
        end
    end
    if not ref then ref = AutoMultiPet end
    if not ref or not ref.inst then return false end
    local inst = ref.inst
    if not inst.Parent and ref.parent then
        pcall(function() inst.Parent = ref.parent end)
    end
    unlockPetInst(inst)
    fireClick(inst)
    return true
end

--==================== TRADE WINDOW FILL ====================
local function collectSideItems(root)
    local centerX = root.AbsolutePosition.X + root.AbsoluteSize.X / 2
    local mine, theirs = {}, {}
    local seen = {}
    local ok, desc = pcall(function() return root:GetDescendants() end)
    if not ok or not desc then return mine, theirs end
    for _, d in ipairs(desc) do
        if d:IsA("TextLabel") and d.Visible then
            local ok2, t = pcall(function() return d.Text end)
            if ok2 and type(t) == "string" and #t > 1 and #t < 60 then
                local val, name, variant = petValueFromText(d, t)
                if val and name and not isIgnorable(name) then
                    local cx = d.AbsolutePosition.X + d.AbsoluteSize.X / 2
                    local side = (cx < centerX) and "mine" or "theirs"
                    if CONFIG.SwapSides then side = (side == "mine") and "theirs" or "mine" end
                    local key = name .. "|" .. tostring(math.floor(d.AbsolutePosition.X / 14)) .. "|" .. tostring(math.floor(d.AbsolutePosition.Y / 14))
                    if not seen[key] then
                        seen[key] = true
                        local btn = d:FindFirstAncestorWhichIsA("GuiButton")
                        local item = { label = d, btn = btn or d, name = name, value = val, variant = variant, text = t }
                        if side == "mine" then table.insert(mine, item) else table.insert(theirs, item) end
                    end
                end
            end
        end
    end
    return mine, theirs
end

local function pickOfferItems(mine, target)
    local list = {}
    for _, it in ipairs(mine) do table.insert(list, it) end
    table.sort(list, function(a, b) return a.value > b.value end)
    local chosen, sum = {}, 0
    for _, it in ipairs(list) do
        if sum + it.value <= target then
            table.insert(chosen, it)
            sum = sum + it.value
        end
    end
    if sum < target * 0.5 then
        return {}, 0
    end
    return chosen, sum
end

local function multiAllowed()
    if not CONFIG.MultiOffer then return false end
    if CONFIG.MultiOfferMax > 0 and MultiCount >= CONFIG.MultiOfferMax then return false end
    return true
end

local function fillOfferSide(pending)
    local root = TradeRoot
    if not root then return false end
    local mine = collectSideItems(root)
    if #mine == 0 then return false end

    -- [MULTI OFFER] kalau udah ada pet yang kepakai, coba pakai pet yang SAMA lagi
    if multiAllowed() and AutoMultiPet then
        local ref = AutoMultiPet
        local found = nil
        for _, it in ipairs(mine) do
            if it.name:lower() == ref.name:lower() and it.variant == ref.variant then
                found = it
                break
            end
        end
        if found then
            unlockPetInst(found.btn)
            rememberPetRef(found)
            fireClick(found.btn)
            MultiCount = MultiCount + 1
            pending.filled = found.value
            addLog(("Multi-offer #%d: pakai ulang %s (%.1f shark)"):format(MultiCount, found.name, found.value))
            return true
        end
        -- pet-nya gak ada di grid (disembunyiin karena "In Trade") -> paksa balikin
        if forceReusePet(ref.name) then
            MultiCount = MultiCount + 1
            pending.filled = ref.value
            addLog(("Multi-offer #%d: paksa pakai ulang %s (%.1f shark)"):format(MultiCount, ref.name, ref.value))
            return true
        end
    end

    local chosen, sum = pickOfferItems(mine, pending.target)
    if #chosen == 0 then
        addLog("Stok kita kurang buat listing ini, skip.")
        pending.filled = -1
        return false
    end
    for _, it in ipairs(chosen) do
        if CONFIG.MultiOffer then unlockPetInst(it.btn) end
        rememberPetRef(it)
        fireClick(it.btn)
        task.wait(0.12)
    end
    MultiCount = MultiCount + 1
    pending.filled = sum
    addLog(("Tawarin %d pet (%.1f shark) -> untung. MultiOffer #%d"):format(#chosen, sum, MultiCount))
    return true
end

--==================== MAIN LOOP ====================
local function findRequestAcceptButtons()
    local found = {}
    for _, root in ipairs(getRoots()) do
        local ok, desc = pcall(function() return root:GetDescendants() end)
        if ok and desc then
            for _, d in ipairs(desc) do
                if d:IsA("TextButton") and d.Visible then
                    local ok2, tx = pcall(function() return d.Text end)
                    if ok2 and type(tx) == "string" then
                        local t = tx:lower()
                        if t == "accept" or t == "terima" or t:find("accept request") or t:find("terima permintaan") then
                            local ctx, p = "", d
                            for _ = 1, 4 do
                                if not p then break end
                                if p:IsA("TextLabel") then
                                    local ok3, ct = pcall(function() return p.Text end)
                                    if ok3 and type(ct) == "string" then
                                        ctx = ctx .. " " .. ct:lower()
                                    end
                                end
                                p = p.Parent
                            end
                            if ctx:find("request") or ctx:find("permintaan") or t:find("request") then
                                table.insert(found, d)
                            end
                        end
                    end
                end
            end
        end
    end
    return found
end

local function tryListings()
    local now = os.clock()
    if now - LastListingScan < CONFIG.ListingInterval then return false end
    LastListingScan = now

    if CONFIG.MultiOffer and CONFIG.MultiOfferMax > 0 and MultiCount >= CONFIG.MultiOfferMax then
        if now - LastListingLog > 30 then
            LastListingLog = now
            addLog(("MultiOfferMax (%d) tercapai — berhenti nawar."):format(CONFIG.MultiOfferMax))
        end
        return false
    end

    local rows = scanListings()
    if #rows == 0 then
        if now - LastListingLog > 15 then
            LastListingLog = now
            addLog("Listing belum kebaca — buka panel listing/trade board dulu.")
        end
        return false
    end

    local best = nil
    for _, p in ipairs(rows) do
        local ok = scoreListing(p)
        if ok then
            local key = listingKey(p)
            local cd = OfferedListings[key]
            if cd and (now - cd) < CONFIG.ListingCooldown then
                -- listing yang sama, baru saja ditawar
            elseif p.profitPct >= CONFIG.ListingMinProfit then
                if not best or p.profitPct > best.profitPct then best = p end
            end
        end
    end

    if not best then
        if now - LastListingLog > 15 then
            LastListingLog = now
            addLog(("Scan %d listing — belum ada yang untung >= %d%%"):format(#rows, CONFIG.ListingMinProfit))
        end
        return false
    end
    return doListingOffer(best)
end

local function step()
    local acceptBtn, declineBtn, confirmBtn = collectButtons()
    if not acceptBtn and not confirmBtn then
        TradeRoot = nil
        if PendingListing and (os.clock() - PendingListing.at) > CONFIG.ListingTimeout then
            PendingListing = nil
            addLog("Jendela trade listing gak kebuka — timeout.")
        end
        if CONFIG.AutoAcceptReq then
            local ok, reqs = pcall(findRequestAcceptButtons)
            if ok and reqs and #reqs > 0 then
                clickButton(reqs[1])
                addLog("Trade request masuk -> dibuka")
            end
        end
        if CONFIG.ListingEnabled and not PendingListing then
            local ok2, err = pcall(tryListings)
            if not ok2 then
                -- diamkan error scan listing
            end
        end
        return
    end

    local target = acceptBtn or confirmBtn
    local root = target.Parent
    if declineBtn then root = commonAncestor(acceptBtn or declineBtn, declineBtn) end
    if not root then return end

    -- kalau container-nya kekecilan (item pet gak kebaca), naik 3 level
    local m0, t0 = collectSideItems(root)
    if #m0 + #t0 == 0 then
        local bigger = root
        for _ = 1, 3 do
            if not bigger.Parent then break end
            bigger = bigger.Parent
            local m1, t1 = collectSideItems(bigger)
            if #m1 + #t1 > 0 then root = bigger; break end
        end
    end

    TradeRoot = root

    if PendingListing then
        if (os.clock() - PendingListing.at) > CONFIG.ListingTimeout then
            PendingListing = nil
        elseif PendingListing.filled == false then
            local okFill = fillOfferSide(PendingListing)
            if okFill then
                PendingListing.filledAt = os.clock()
                return
            elseif PendingListing.filled == -1 then
                PendingListing = nil
                if CONFIG.AutoDecline then clickButton(declineBtn) end
                return
            end
        end
    end

    local totals, known, count = computeTotals(root)
    local mine, theirs = totals.mine, totals.theirs

    if not known.mine or not known.theirs then
        return
    end
    if mine <= 0 or count.theirs == 0 then
        if PendingListing and PendingListing.filled and PendingListing.filled ~= false then
            PendingListing.tries = (PendingListing.tries or 0) + 1
            if PendingListing.tries <= 2 and PendingListing.filledAt and os.clock() - PendingListing.filledAt > 1.2 then
                PendingListing.filled = false
            elseif PendingListing.tries > 2 then
                if CONFIG.AutoDecline then clickButton(declineBtn) end
                addLog("Gagal isi offer — batalin listing ini.")
                PendingListing = nil
            end
        end
        return
    end

    local profitPct = ((theirs - mine) / mine) * 100

    if theirs >= mine * (1 + CONFIG.MinProfitPercent / 100) then
        if CONFIG.AutoAccept then
            clickButton(acceptBtn or confirmBtn)
            addLog(("+%d%% untung -> ACCEPT (kita %.1f | mereka %.1f)"):format(profitPct, mine, theirs))
            PendingListing = nil
        end
    elseif CONFIG.AutoDecline and theirs < mine then
        clickButton(declineBtn)
        addLog(("Rugi %d%% -> DECLINE (kita %.1f | mereka %.1f)"):format(-profitPct, mine, theirs))
    end
end

--==================== INVENTORY SCAN ====================
local function scanInventory()
    local total, known, pets = 0, 0, {}
    for _, root in ipairs(getRoots()) do
        local ok, desc = pcall(function() return root:GetDescendants() end)
        if ok and desc then
            for _, d in ipairs(desc) do
                if d:IsA("TextLabel") and d.Visible then
                    local ok2, txt = pcall(function() return d.Text end)
                    if ok2 and type(txt) == "string" and txt ~= "" then
                        local val, name, variant = petValueFromText(d, txt)
                        if name and not isIgnorable(name) then
                            if val then
                                total = total + val
                                known = known + 1
                                table.insert(pets, { name = name, variant = variant, value = val })
                            end
                        end
                    end
                end
            end
        end
    end
    table.sort(pets, function(a, b) return a.value > b.value end)
    local out = {}
    for i = 1, math.min(#pets, 10) do
        out[#out + 1] = ("%s (%s) = %.1f"):format(pets[i].name, pets[i].variant, pets[i].value)
    end
    addLog(("Inventori: %d pet terbaca, total %.1f shark"):format(known, total))
    if #out > 0 then
        addLog("Top: " .. table.concat(out, ", "))
    end
end

--==================== DUMP UI ====================
local function dumpUI()
    local lines = {}
    for _, root in ipairs(getRoots()) do
        local ok, desc = pcall(function() return root:GetDescendants() end)
        if ok and desc then
            for _, d in ipairs(desc) do
                if (d:IsA("TextButton") or d:IsA("TextLabel") or d:IsA("ImageButton")) and d.Visible then
                    local t = ""
                    if d:IsA("TextButton") or d:IsA("TextLabel") then
                        local ok2, tx = pcall(function() return d.Text end)
                        if ok2 and type(tx) == "string" then t = tx end
                    end
                    if t ~= "" then
                        table.insert(lines, ("%s | %s | %s"):format(d.ClassName, d:GetFullName(), (t:gsub("\n", " "))))
                    end
                end
            end
        end
    end
    local data = table.concat(lines, "\n")
    if type(writefile) == "function" then
        pcall(function() writefile("ZakaAutoTrade_ui.txt", data) end)
    end
    addLog(("Dump UI: %d elemen -> ZakaAutoTrade_ui.txt"):format(#lines))
end

--==================== GUI ====================
local function buildUI()
    local sg = Instance.new("ScreenGui")
    sg.Name = "ZakaAutoTradeUI"
    sg.ResetOnSpawn = false
    sg.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

    local main = Instance.new("Frame")
    main.Size = UDim2.new(0, 300, 0, 470)
    main.Position = UDim2.new(0, 12, 0, 80)
    main.BackgroundColor3 = Color3.fromRGB(20, 22, 28)
    main.BorderSizePixel = 0
    main.Active = true
    main.Draggable = true
    main.Parent = sg

    local title = Instance.new("TextLabel")
    title.Size = UDim2.new(1, 0, 0, 32)
    title.BackgroundColor3 = Color3.fromRGB(35, 38, 48)
    title.Text = "  Zaka AutoTrade v2 — Adopt Me"
    title.TextColor3 = Color3.fromRGB(240, 240, 245)
    title.TextXAlignment = Enum.TextXAlignment.Left
    title.Font = Enum.Font.GothamBold
    title.TextSize = 14
    title.Parent = main

    local function addToggle(text, key, y)
        local b = Instance.new("TextButton")
        b.Size = UDim2.new(1, -16, 0, 28)
        b.Position = UDim2.new(0, 8, 0, y)
        b.BackgroundColor3 = Color3.fromRGB(45, 48, 60)
        b.TextSize = 13
        b.Font = Enum.Font.Gotham
        b.TextColor3 = Color3.fromRGB(230, 230, 235)
        b.Text = text .. ": " .. (CONFIG[key] and "ON" or "OFF")
        b.Parent = main
        b.MouseButton1Click:Connect(function()
            CONFIG[key] = not CONFIG[key]
            b.Text = text .. ": " .. (CONFIG[key] and "ON" or "OFF")
        end)
        return b
    end

    addToggle("Auto Accept", "AutoAccept", 36)
    addToggle("Auto Decline", "AutoDecline", 66)
    addToggle("Terima Request", "AutoAcceptReq", 96)
    addToggle("Tukar Sisi", "SwapSides", 126)
    addToggle("Scanner Listing", "ListingEnabled", 156)
    addToggle("Multi Offer", "MultiOffer", 186)

    local lbl = Instance.new("TextLabel")
    lbl.Size = UDim2.new(1, -16, 0, 24)
    lbl.Position = UDim2.new(0, 12, 0, 220)
    lbl.BackgroundTransparency = 1
    lbl.Text = "Min Profit: " .. CONFIG.MinProfitPercent .. "%  |  Listing: " .. CONFIG.ListingMinProfit .. "%"
    lbl.TextColor3 = Color3.fromRGB(200, 255, 200)
    lbl.Font = Enum.Font.Gotham
    lbl.TextSize = 12
    lbl.TextXAlignment = Enum.TextXAlignment.Left
    lbl.Parent = main

    local function addBtn(text, x, y, w, fn)
        local b = Instance.new("TextButton")
        b.Size = UDim2.new(0, w, 0, 26)
        b.Position = UDim2.new(0, x, 0, y)
        b.BackgroundColor3 = Color3.fromRGB(60, 90, 160)
        b.Text = text
        b.TextColor3 = Color3.new(1, 1, 1)
        b.Font = Enum.Font.GothamBold
        b.TextSize = 12
        b.Parent = main
        b.MouseButton1Click:Connect(fn)
        return b
    end

    addBtn("-10", 8, 246, 60, function()
        CONFIG.MinProfitPercent = math.max(0, CONFIG.MinProfitPercent - 10)
        lbl.Text = "Min Profit: " .. CONFIG.MinProfitPercent .. "%  |  Listing: " .. CONFIG.ListingMinProfit .. "%"
    end)
    addBtn("+10", 74, 246, 60, function()
        CONFIG.MinProfitPercent = math.min(200, CONFIG.MinProfitPercent + 10)
        lbl.Text = "Min Profit: " .. CONFIG.MinProfitPercent .. "%  |  Listing: " .. CONFIG.ListingMinProfit .. "%"
    end)
    addBtn("List -10", 140, 246, 70, function()
        CONFIG.ListingMinProfit = math.max(0, CONFIG.ListingMinProfit - 10)
        lbl.Text = "Min Profit: " .. CONFIG.MinProfitPercent .. "%  |  Listing: " .. CONFIG.ListingMinProfit .. "%"
    end)
    addBtn("List +10", 216, 246, 70, function()
        CONFIG.ListingMinProfit = math.min(300, CONFIG.ListingMinProfit + 10)
        lbl.Text = "Min Profit: " .. CONFIG.MinProfitPercent .. "%  |  Listing: " .. CONFIG.ListingMinProfit .. "%"
    end)

    addBtn("Scan Inventori", 8, 278, 138, function() pcall(scanInventory) end)
    addBtn("Scan Listing", 152, 278, 134, function()
        pcall(function()
            local rows = scanListings()
            addLog(("Scan manual: %d listing kebaca"):format(#rows))
            for i = 1, math.min(#rows, 3) do
                local p = scoreListing(rows[i])
                if p then
                    addLog(("-> %s | untung %d%%"):format(table.concat(p.giveNames, ","), math.floor(p.profitPct)))
                end
            end
        end)
    end)

    addBtn("Dump UI (buat debug)", 8, 310, 278, function() pcall(dumpUI) end)

    local log = Instance.new("TextLabel")
    log.Size = UDim2.new(1, -16, 0, 118)
    log.Position = UDim2.new(0, 8, 0, 342)
    log.BackgroundColor3 = Color3.fromRGB(12, 14, 18)
    log.Text = "Log siap..."
    log.TextColor3 = Color3.fromRGB(180, 220, 180)
    log.Font = Enum.Font.Code
    log.TextSize = 11
    log.TextXAlignment = Enum.TextXAlignment.Left
    log.TextYAlignment = Enum.TextYAlignment.Top
    log.TextWrapped = true
    log.Parent = main

    UI.log = log
    sg.Parent = (gethui and gethui()) or LP:WaitForChild("PlayerGui")
end

--==================== BOOT ====================
loadCache()
buildUI()
addLog("Zaka AutoTrade v2 aktif. Cache nilai: " .. tostring((function()
    local n = 0
    for _, v in pairs(Values) do if type(v) == "number" then n = n + 1 end end
    return n
end)()))

task.spawn(function()
    while true do
        local ok, err = pcall(step)
        if not ok then
            -- swallow scan errors (UI belum siap)
        end
        task.wait(CONFIG.Interval)
    end
end)
