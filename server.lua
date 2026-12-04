local QBCore = exports['qb-core']:GetCoreObject()

local ver = {}        -- plate -> version, only plates that have stickers
local imgMime = {}    -- hash -> mime of every stored image (the data itself stays in the database)
local rawCache = {}   -- hash -> decoded bytes, a small LRU for the http handler
local rawOrder = {}
local imgOk = {}      -- hash -> approved (only matters when Config.Mod.RequireApproval is on)
local banned = {}     -- citizenid -> true
local uploadLog = {}  -- citizenid -> upload times, for Config.Mod.UploadsPerHour
local busy = {}
local pending = {}    -- src -> chunk upload in progress
local last = {}       -- src -> { event name -> time of last use }

local function cooldown(src, name, ms)
    local t = GetGameTimer()
    local l = last[src]
    if not l then l = {} last[src] = l end
    if l[name] and t - l[name] < ms then return false end
    l[name] = t
    return true
end

-- schema -------------------------------------------------------------------
local function ensureColumn(tbl, col, def)
    local n = MySQL.scalar.await('SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? AND COLUMN_NAME = ?', { tbl, col })
    if (n or 0) == 0 then MySQL.query.await(('ALTER TABLE %s ADD COLUMN %s %s'):format(tbl, col, def)) end
end

MySQL.query.await([[CREATE TABLE IF NOT EXISTS decal_images (
    hash VARCHAR(24) PRIMARY KEY, citizenid VARCHAR(50), mime VARCHAR(20), data MEDIUMTEXT, thumb TEXT, created TIMESTAMP DEFAULT CURRENT_TIMESTAMP)]])
MySQL.query.await([[CREATE TABLE IF NOT EXISTS decal_stickers (
    plate VARCHAR(12) PRIMARY KEY, citizenid VARCHAR(50), data MEDIUMTEXT, ver INT DEFAULT 1, model INT)]])
ensureColumn('decal_images', 'thumb', 'TEXT')
ensureColumn('decal_stickers', 'model', 'INT')
ensureColumn('decal_images', 'approved', 'TINYINT DEFAULT 1')
MySQL.query.await('CREATE TABLE IF NOT EXISTS decal_bans (citizenid VARCHAR(50) PRIMARY KEY, reason VARCHAR(200), created TIMESTAMP DEFAULT CURRENT_TIMESTAMP)')

-- loaded before any handler can run, so an early request never sees empty tables
for _, r in ipairs(MySQL.query.await('SELECT hash, mime, approved FROM decal_images') or {}) do
    imgMime[r.hash] = r.mime
    imgOk[r.hash] = r.approved ~= 0
end
for _, r in ipairs(MySQL.query.await('SELECT citizenid FROM decal_bans') or {}) do banned[r.citizenid] = true end
for _, r in ipairs(MySQL.query.await('SELECT plate, ver, data FROM decal_stickers') or {}) do
    local d = json.decode(r.data or '[]')
    if type(d) == 'table' and #d > 0 then ver[r.plate] = r.ver end
end

local function normPlate(p) return (tostring(p or ''):gsub('^%s+', ''):gsub('%s+$', ''):upper()) end

-- base64 -------------------------------------------------------------------
local B = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
local dec = {}
for i = 1, #B do dec[B:byte(i)] = i - 1 end

local function b64decode(s)
    local out, n = {}, 0
    s = s:gsub('=+$', '')
    for i = 1, #s - 3, 4 do
        local a, b, c, d = s:byte(i, i + 3)
        local v = (dec[a] << 18) | (dec[b] << 12) | (dec[c] << 6) | dec[d]
        n = n + 1
        out[n] = string.char((v >> 16) & 255, (v >> 8) & 255, v & 255)
    end
    local r = #s % 4
    local i = #s - r + 1
    if r == 2 then
        local a, b = s:byte(i, i + 1)
        n = n + 1
        out[n] = string.char((((dec[a] << 6) | dec[b]) >> 4) & 255)
    elseif r == 3 then
        local a, b, c = s:byte(i, i + 2)
        local v = (dec[a] << 12) | (dec[b] << 6) | dec[c]
        n = n + 1
        out[n] = string.char((v >> 10) & 255, (v >> 2) & 255)
    end
    return table.concat(out)
end

local function b64encode(s)
    local out = {}
    for i = 1, #s, 3 do
        local a, b, c = s:byte(i, i + 2)
        local v = (a << 16) | ((b or 0) << 8) | (c or 0)
        local c1, c2, c3, c4 = (v >> 18) & 63, (v >> 12) & 63, (v >> 6) & 63, v & 63
        out[#out + 1] = B:sub(c1 + 1, c1 + 1) .. B:sub(c2 + 1, c2 + 1)
            .. (b and B:sub(c3 + 1, c3 + 1) or '=') .. (c and B:sub(c4 + 1, c4 + 1) or '=')
    end
    return table.concat(out)
end

local function sniff(raw)
    if raw:sub(1, 4) == '\137PNG' then return 'image/png' end
    if raw:sub(1, 3) == '\255\216\255' then return 'image/jpeg' end
    if raw:sub(1, 4) == 'RIFF' and raw:sub(9, 12) == 'WEBP' then return 'image/webp' end
    if raw:sub(1, 4) == 'GIF8' then return 'image/gif' end
end

-- moderation log: console always, plus a Discord webhook when Config.Mod.LogWebhook is set
local function modLog(text)
    print('[decal-studio] ' .. text)
    local url = Config.Mod.LogWebhook
    if url and url ~= '' then
        PerformHttpRequest(url, function() end, 'POST', json.encode({ username = 'Stickers', content = text:sub(1, 1900) }), { ['Content-Type'] = 'application/json' })
    end
end

-- images -------------------------------------------------------------------
local function storeImage(P, b64)
    local cid0 = P.PlayerData.citizenid
    if banned[cid0] then return nil, 'Stickers are disabled for your account' end
    local perHour = Config.Mod.UploadsPerHour or 0
    if perHour > 0 then
        local now, keep = os.time(), {}
        for _, t in ipairs(uploadLog[cid0] or {}) do if now - t < 3600 then keep[#keep + 1] = t end end
        uploadLog[cid0] = keep
        if #keep >= perHour then return nil, 'Upload limit reached, try again later' end
    end
    if #b64 > Config.MaxImageChars or #b64 < 40 or not b64:match('^[A-Za-z0-9+/]+=?=?$') then return nil, 'Image is too large or invalid' end
    local mime = sniff(b64decode(b64:sub(1, 24)))
    if not mime then return nil, 'Use a PNG, JPG, WebP or GIF' end
    local cid = P.PlayerData.citizenid
    -- the owner is part of the id, so two players never share (or delete) each other's copy
    local hash = ('%08x%x%08x'):format(GetHashKey(b64) & 0xFFFFFFFF, #b64, GetHashKey(cid) & 0xFFFFFFFF)
    if not imgMime[hash] then
        local n = MySQL.scalar.await('SELECT COUNT(*) FROM decal_images WHERE citizenid = ?', { cid }) or 0
        if n >= Config.ImagesPerPlayer then return nil, 'Image library full' end
        local total = MySQL.scalar.await('SELECT COUNT(*) FROM decal_images') or 0
        if total >= Config.MaxImagesTotal then return nil, 'The server image library is full' end
        local approved = not Config.Mod.RequireApproval
        MySQL.insert.await('INSERT INTO decal_images (hash, citizenid, mime, data, approved) VALUES (?, ?, ?, ?, ?)', { hash, cid, mime, b64, approved and 1 or 0 })
        imgMime[hash], imgOk[hash] = mime, approved
        local l = uploadLog[cid] or {}
        l[#l + 1] = os.time()
        uploadLog[cid] = l
        modLog(('upload %s (%s) hash %s %d KB%s'):format(cid, GetPlayerName(P.PlayerData.source) or '?', hash, #b64 // 1024, approved and '' or ', waiting for approval'))
    end
    return hash
end

local function userImages(P)
    local out = {}
    for _, r in ipairs(MySQL.query.await('SELECT hash, thumb, approved FROM decal_images WHERE citizenid = ? ORDER BY created DESC', { P.PlayerData.citizenid }) or {}) do
        out[#out + 1] = { h = r.hash, t = r.thumb, a = r.approved ~= 0 }
    end
    return out
end

RegisterNetEvent('decal:chunk', function(id, i, n, part)
    local src = source
    local P = QBCore.Functions.GetPlayer(src)
    if not P or type(id) ~= 'string' or #id > 16 or type(part) ~= 'string' or #part > 12000 then return end
    if math.type(i) ~= 'integer' or math.type(n) ~= 'integer' or n < 1 or n > 100 or i < 1 or i > n then return end
    local u = pending[src]
    if not u or u.id ~= id then
        if i ~= 1 or not cooldown(src, 'upload', 2000) then return end
        u = { id = id, n = n, parts = {}, got = 0, size = 0 }
        pending[src] = u
    end
    if u.n ~= n or u.parts[i] then return end
    u.parts[i] = part
    u.got = u.got + 1
    u.size = u.size + #part
    if u.size > Config.MaxImageChars + 100 then pending[src] = nil return TriggerClientEvent('decal:uploaded', src, id, false, 'Image is too large') end
    if u.got < u.n then return end
    pending[src] = nil
    local data = table.concat(u.parts)
    local b64 = data:match('^data:image/[%w%+%.%-]+;base64,(.+)$')
    local hash, err = storeImage(P, b64 or '')
    TriggerClientEvent('decal:uploaded', src, id, hash ~= nil, hash or err, hash and imgOk[hash] or false)
end)

-- the menu cannot load images from the http server itself, so small previews travel with the library list
RegisterNetEvent('decal:thumb', function(hash, data)
    local src = source
    local P = QBCore.Functions.GetPlayer(src)
    if not P or type(hash) ~= 'string' or type(data) ~= 'string' or #data > 14000 or not cooldown(src, 'thumb', 150) then return end
    if not data:match('^data:image/[%w]+;base64,[A-Za-z0-9+/=]+$') then return end
    MySQL.update('UPDATE decal_images SET thumb = ? WHERE hash = ? AND citizenid = ? AND thumb IS NULL', { data, hash, P.PlayerData.citizenid })
end)

-- sends one of the player's images to the menu in small pieces so it can build a preview
RegisterNetEvent('decal:needimg', function(hash)
    local src = source
    local P = QBCore.Functions.GetPlayer(src)
    if not P or type(hash) ~= 'string' or not imgMime[hash] or not cooldown(src, 'needimg', 1500) then return end
    local row = MySQL.single.await('SELECT mime, data FROM decal_images WHERE hash = ? AND citizenid = ?', { hash, P.PlayerData.citizenid })
    if not row then return end
    local full = ('data:%s;base64,%s'):format(row.mime, row.data)
    local n = math.ceil(#full / 8000)
    for i = 1, n do
        TriggerLatentClientEvent('decal:imgpart', src, 250000, hash, i, n, full:sub((i - 1) * 8000 + 1, i * 8000))
    end
end)

QBCore.Functions.CreateCallback('decal:deleteImg', function(src, cb, hash)
    local P = QBCore.Functions.GetPlayer(src)
    if not P or type(hash) ~= 'string' or not hash:match('^%x+$') then return cb(false, 'Invalid image') end
    if busy[src] then return cb(false, 'Please wait') end
    busy[src] = true
    local ok, res, msg = pcall(function()
        local cid = P.PlayerData.citizenid
        if not MySQL.scalar.await('SELECT 1 FROM decal_images WHERE hash = ? AND citizenid = ?', { hash, cid }) then return false, 'Not your image' end
        -- a sticker on any car still needs it
        local used = MySQL.scalar.await('SELECT 1 FROM decal_stickers WHERE data LIKE ? LIMIT 1', { '%"h":"' .. hash .. '"%' })
        if used then return false, 'Used on a car, delete that sticker and save first' end
        MySQL.query.await('DELETE FROM decal_images WHERE hash = ? AND citizenid = ?', { hash, cid })
        imgMime[hash], imgOk[hash], rawCache[hash] = nil, nil, nil
        return true
    end)
    busy[src] = nil
    if not ok then print('[decal-studio] delete error: ' .. tostring(res)) return cb(false, 'Server error') end
    cb(res, msg)
end)

-- links ----------------------------------------------------------------------
-- only real domain names are accepted (no IP literals, ports or credentials), optionally narrowed to Config.UrlHosts
local function urlAllowed(url)
    local host = url:match('^https?://([^/%?#]+)')
    if not host then return false end
    host = host:lower()
    if host:find('[@:%[%]]') or not host:match('^[a-z0-9%-%.]+$') or not host:find('.', 1, true) then return false end
    if not host:match('%.[a-z][a-z]+$') or host == 'localhost' or host:match('%.local$') or host:match('%.internal$') or host:match('%.lan$') then return false end
    if #Config.UrlHosts == 0 then return true end
    for _, h in ipairs(Config.UrlHosts) do
        if host == h or host:sub(-(#h + 1)) == '.' .. h then return true end
    end
    return false
end

local fetching = {}
QBCore.Functions.CreateCallback('decal:fetchUrl', function(src, cb, url)
    local P = QBCore.Functions.GetPlayer(src)
    if not P or not Config.AllowUrlFetch then return cb(false, 'Links are turned off on this server') end
    if type(url) ~= 'string' or #url > 400 or not urlAllowed(url) then return cb(false, 'That link is not allowed') end
    if fetching[src] or not cooldown(src, 'fetch', 8000) then return cb(false, 'Please wait a moment') end
    fetching[src] = true
    PerformHttpRequest(url, function(code, body)
        fetching[src] = nil
        if code ~= 200 or type(body) ~= 'string' or #body < 30 or #body > (Config.MaxImageChars * 3 // 4) or not sniff(body) then
            return cb(false, 'Could not use that image (PNG, JPG, WebP or GIF under 500 KB)')
        end
        local hash, err = storeImage(P, b64encode(body))
        cb(hash ~= nil, hash or err, hash and imgOk[hash] or false)
    end, 'GET', '', { ['User-Agent'] = 'Mozilla/5.0' })
end)

-- http -----------------------------------------------------------------------
local function rawOf(hash)
    local raw = rawCache[hash]
    if raw then return raw end
    local data = MySQL.scalar.await('SELECT data FROM decal_images WHERE hash = ?', { hash })
    if not data then return nil end
    raw = b64decode(data)
    rawCache[hash] = raw
    rawOrder[#rawOrder + 1] = hash
    if #rawOrder > 12 then rawCache[table.remove(rawOrder, 1)] = nil end
    return raw
end

SetHttpHandler(function(req, res)
    local hash = req.path:match('^/img/(%x+)$')
    local view = req.path:match('^/view/(%x+)$')
    local h = hash or view
    if not h or not imgMime[h] then
        res.writeHead(404, { ['Content-Type'] = 'text/plain' })
        return res.send('no')
    end
    if view then
        res.writeHead(200, { ['Content-Type'] = 'text/html', ['Cache-Control'] = 'max-age=86400', ['X-Content-Type-Options'] = 'nosniff' })
        return res.send(('<body style="margin:0;background:transparent;overflow:hidden"><img src="/%s/img/%s" style="width:100vw;height:100vh;object-fit:contain"></body>'):format(GetCurrentResourceName(), view))
    end
    local raw = rawOf(h)
    if not raw then
        res.writeHead(404, { ['Content-Type'] = 'text/plain' })
        return res.send('no')
    end
    res.writeHead(200, { ['Content-Type'] = imgMime[h], ['Cache-Control'] = 'max-age=86400', ['X-Content-Type-Options'] = 'nosniff', ['Access-Control-Allow-Origin'] = '*' })
    res.send(raw)
end)

-- stickers -----------------------------------------------------------------
local function isNum(v, lo, hi) return type(v) == 'number' and v == v and v >= lo and v <= hi end

local function vec3ok(t, lim)
    return type(t) == 'table' and isNum(t.x, -lim, lim) and isNum(t.y, -lim, lim) and isNum(t.z, -lim, lim)
end

-- allowed: hashes this player may use, either their own images or ones already on this car
local function clean(list, allowed)
    if type(list) ~= 'table' or #list > Config.Max then return nil, 'Too many stickers' end
    local out, seen = {}, {}
    for _, s in ipairs(list) do
        if type(s) ~= 'table' or type(s.id) ~= 'string' or not s.id:match('^%w+$') or #s.id > 12 or seen[s.id] then return nil, 'Bad sticker' end
        seen[s.id] = true
        if type(s.h) ~= 'string' or not imgMime[s.h] or not allowed[s.h] then return nil, 'Missing image' end
        if not isNum(s.s, Config.MinSize, Config.MaxSize) or not isNum(s.r, 0, 360) or not vec3ok(s.c, 8) or not vec3ok(s.n, 1.01) then return nil, 'Bad sticker' end
        local sx, so, sb, sl = s.x == nil and 1.0 or s.x, s.o == nil and 1.0 or s.o, s.br == nil and 1.0 or s.br, s.l == nil and 0 or s.l
        if not isNum(sx, Config.MinStretch, Config.MaxStretch) or not isNum(so, 0.1, 1.0) or not isNum(sb, 0.3, 1.0) or not isNum(sl, Config.MinLift, Config.MaxLift) then return nil, 'Bad sticker' end
        if type(s.v) ~= 'table' then return nil, 'Bad sticker' end
        local count = #s.v
        local side = math.sqrt(count / 3)
        if count % 3 ~= 0 or side ~= math.floor(side) or side < 5 or side > Config.MaxGrid + 1 then return nil, 'Bad sticker' end
        local v = {}
        for i = 1, count do
            if not isNum(s.v[i], -8, 8) then return nil, 'Bad sticker' end
            v[i] = math.floor(s.v[i] * 1000 + 0.5) / 1000
        end
        out[#out + 1] = {
            id = s.id, h = s.h, s = s.s, r = s.r, f = s.f == true, fy = s.fy == true, x = sx, o = so, br = sb, l = sl, v = v,
            c = { x = s.c.x, y = s.c.y, z = s.c.z }, n = { x = s.n.x, y = s.n.y, z = s.n.z },
        }
    end
    return out
end

local function getOwned(P, plate)
    local rows = MySQL.query.await('SELECT plate FROM player_vehicles WHERE citizenid = ?', { P.PlayerData.citizenid }) or {}
    for _, r in ipairs(rows) do
        if normPlate(r.plate) == plate then return true end
    end
end

-- shop locations come from Config.Locations
local function shopLocations()
    if #Config.Locations > 0 then return Config.Locations end
    return {}
end

local function nearShop(src)
    if not Config.RequireShop then return true end
    local ped = GetPlayerPed(src)
    if ped == 0 then return false end
    local c = GetEntityCoords(ped)
    for _, l in ipairs(shopLocations()) do
        local p = l.coords or l
        local dx, dy = c.x - p.x, c.y - p.y
        if (dx * dx + dy * dy) ^ 0.5 <= (l.radius or 15.0) then return true end
    end
    return false
end

local function load(plate)
    local r = MySQL.single.await('SELECT data, model, citizenid FROM decal_stickers WHERE plate = ?', { plate })
    local d = r and json.decode(r.data or '[]')
    return type(d) == 'table' and d or {}, r and r.model, r and r.citizenid
end

QBCore.Functions.CreateCallback('decal:index', function(src, cb) cb(ver) end)

QBCore.Functions.CreateCallback('decal:get', function(src, cb, plate)
    plate = normPlate(plate)
    if not ver[plate] then return cb(nil) end
    local list, model, owner = load(plate)
    -- with approval on, other players only see stickers whose image a moderator has approved
    if Config.Mod.RequireApproval then
        local P = QBCore.Functions.GetPlayer(src)
        if not P or P.PlayerData.citizenid ~= owner then
            local shown = {}
            for _, s in ipairs(list) do if imgOk[s.h] then shown[#shown + 1] = s end end
            list = shown
        end
    end
    cb({ ver = ver[plate], list = list, model = model })
end)

QBCore.Functions.CreateCallback('decal:info', function(src, cb, plate)
    local P = QBCore.Functions.GetPlayer(src)
    if not P then return cb(nil) end
    plate = normPlate(plate)
    cb({
        owned = plate ~= '' and getOwned(P, plate) or false,
        cash = P.PlayerData.money.cash, bank = P.PlayerData.money.bank,
        list = plate ~= '' and (load(plate)) or {}, images = userImages(P),
    })
end)

QBCore.Functions.CreateCallback('decal:save', function(src, cb, plate, list, method)
    local P = QBCore.Functions.GetPlayer(src)
    if not P then return cb(nil) end
    if busy[src] then return cb({ ok = false, msg = 'Please wait' }) end
    busy[src] = true
    local ok, res = pcall(function()
        plate = normPlate(plate)
        if banned[P.PlayerData.citizenid] then return { ok = false, msg = 'Stickers are disabled for your account' } end
        if not nearShop(src) then return { ok = false, msg = 'You are not at a customs shop' } end
        if plate == '' or not getOwned(P, plate) then return { ok = false, msg = 'Not your vehicle' } end
        local ped = GetPlayerPed(src)
        local veh = GetVehiclePedIsIn(ped, false)
        if veh == 0 or normPlate(GetVehicleNumberPlateText(veh)) ~= plate or GetPedInVehicleSeat(veh, -1) ~= ped then
            return { ok = false, msg = 'Sit in the vehicle you are editing' }
        end
        local oldList = load(plate)
        local old, allowed = {}, {}
        for _, s in ipairs(oldList) do old[s.id] = s.h allowed[s.h] = true end
        for _, r in ipairs(MySQL.query.await('SELECT hash FROM decal_images WHERE citizenid = ?', { P.PlayerData.citizenid }) or {}) do allowed[r.hash] = true end
        local new, why = clean(list, allowed)
        if not new then return { ok = false, msg = why } end
        -- a sticker is new when its id is new, or when an old id was pointed at a different image
        local added = 0
        for _, s in ipairs(new) do if old[s.id] ~= s.h then added = added + 1 end end
        local price = added * Config.Price
        local cash, bank = P.PlayerData.money.cash, P.PlayerData.money.bank
        local fromCash, fromBank = 0, 0
        if price > 0 then
            if method == 'cash' then fromCash = price
            elseif method == 'bank' then fromBank = price
            else
                fromCash = math.min(cash, price)
                fromBank = price - fromCash
            end
            if fromCash > cash then return { ok = false, msg = 'Not enough cash' } end
            if fromBank > bank then return { ok = false, msg = 'Not enough money' } end
            if fromCash > 0 and not P.Functions.RemoveMoney('cash', fromCash, 'stickers') then return { ok = false, msg = 'Payment failed' } end
            if fromBank > 0 and not P.Functions.RemoveMoney('bank', fromBank, 'stickers') then
                if fromCash > 0 then P.Functions.AddMoney('cash', fromCash, 'stickers-refund') end
                return { ok = false, msg = 'Payment failed' }
            end
        end
        local v = os.time()
        local saved = pcall(function()
            MySQL.query.await('INSERT INTO decal_stickers (plate, citizenid, data, ver, model) VALUES (?, ?, ?, ?, ?) ON DUPLICATE KEY UPDATE data = VALUES(data), ver = VALUES(ver), model = VALUES(model)',
                { plate, P.PlayerData.citizenid, json.encode(new), v, GetEntityModel(veh) })
        end)
        if not saved then
            if fromCash > 0 then P.Functions.AddMoney('cash', fromCash, 'stickers-refund') end
            if fromBank > 0 then P.Functions.AddMoney('bank', fromBank, 'stickers-refund') end
            return { ok = false, msg = 'Could not save, you were not charged' }
        end
        ver[plate] = #new > 0 and v or nil
        TriggerClientEvent('decal:changed', -1, plate, ver[plate])
        return {
            ok = true, msg = price > 0 and ('Paid $' .. price) or 'Saved',
            cash = P.PlayerData.money.cash, bank = P.PlayerData.money.bank, list = new,
        }
    end)
    busy[src] = nil
    if not ok then
        print('[decal-studio] save error: ' .. tostring(res))
        return cb({ ok = false, msg = 'Server error' })
    end
    cb(res)
end)

AddEventHandler('playerDropped', function()
    local src = source
    busy[src], pending[src], last[src], fetching[src] = nil, nil, nil, nil
end)

-- admin: run from the server console or with the command ace -------------------
-- decaladmin list <citizenid> | plate <plate> | purgeplate <plate> | purgeimg <hash>
--          pending | approve <hash> | reject <hash> | ban <citizenid> [reason] | unban <citizenid> | bans
local function refreshPlatesUsing(hash)
    for _, r in ipairs(MySQL.query.await('SELECT plate FROM decal_stickers WHERE data LIKE ?', { '%"h":"' .. hash .. '"%' }) or {}) do
        TriggerClientEvent('decal:changed', -1, r.plate, ver[r.plate])
    end
end

local function purgeImage(b)
    -- takes the image off every car that uses it, then deletes it
    for _, r in ipairs(MySQL.query.await('SELECT plate, data FROM decal_stickers WHERE data LIKE ?', { '%"h":"' .. b .. '"%' }) or {}) do
        local keep = {}
        for _, s in ipairs(json.decode(r.data) or {}) do if s.h ~= b then keep[#keep + 1] = s end end
        local nv = os.time()
        MySQL.query.await('UPDATE decal_stickers SET data = ?, ver = ? WHERE plate = ?', { json.encode(keep), nv, r.plate })
        ver[r.plate] = #keep > 0 and nv or nil
        TriggerClientEvent('decal:changed', -1, r.plate, ver[r.plate])
    end
    MySQL.query.await('DELETE FROM decal_images WHERE hash = ?', { b })
    imgMime[b], imgOk[b], rawCache[b] = nil, nil, nil
end

RegisterCommand('decaladmin', function(src, args)
    local function say(m) if src == 0 then print(m) else TriggerClientEvent('chat:addMessage', src, { args = { 'stickers', m } }) end end
    local a, b = args[1], args[2]
    if a == 'list' and b then
        for _, r in ipairs(MySQL.query.await('SELECT hash, mime, LENGTH(data) AS size, approved, created FROM decal_images WHERE citizenid = ?', { b }) or {}) do
            say(('%s %s %d KB %s %s'):format(r.hash, r.mime, r.size // 1024, r.approved ~= 0 and 'ok' or 'PENDING', tostring(r.created)))
        end
    elseif a == 'plate' and b then
        local plate = normPlate(b)
        local list = load(plate)
        say(('%s has %d stickers'):format(plate, #list))
        for _, s in ipairs(list) do say(('  %s image %s'):format(s.id, s.h)) end
    elseif a == 'purgeplate' and b then
        local plate = normPlate(b)
        MySQL.query.await('DELETE FROM decal_stickers WHERE plate = ?', { plate })
        ver[plate] = nil
        TriggerClientEvent('decal:changed', -1, plate, nil)
        modLog(('admin cleared stickers on %s'):format(plate))
        say('cleared ' .. plate)
    elseif (a == 'purgeimg' or a == 'reject') and b and b:match('^%x+$') then
        purgeImage(b)
        modLog(('admin removed image %s'):format(b))
        say('deleted image ' .. b)
    elseif a == 'pending' then
        for _, r in ipairs(MySQL.query.await('SELECT hash, citizenid, LENGTH(data) AS size FROM decal_images WHERE approved = 0') or {}) do
            say(('%s by %s %d KB  (%s)'):format(r.hash, r.citizenid, r.size // 1024, Config.PublicUrl or ('/' .. GetCurrentResourceName()) .. '/img/' .. r.hash))
        end
    elseif a == 'approve' and b and b:match('^%x+$') then
        MySQL.update.await('UPDATE decal_images SET approved = 1 WHERE hash = ?', { b })
        imgOk[b] = true
        refreshPlatesUsing(b)
        say('approved ' .. b)
    elseif a == 'ban' and b then
        local reason = table.concat(args, ' ', 3):sub(1, 200)
        MySQL.query.await('INSERT INTO decal_bans (citizenid, reason) VALUES (?, ?) ON DUPLICATE KEY UPDATE reason = VALUES(reason)', { b, reason })
        banned[b] = true
        modLog(('admin banned %s from stickers %s'):format(b, reason))
        say('banned ' .. b)
    elseif a == 'unban' and b then
        MySQL.query.await('DELETE FROM decal_bans WHERE citizenid = ?', { b })
        banned[b] = nil
        say('unbanned ' .. b)
    elseif a == 'bans' then
        for _, r in ipairs(MySQL.query.await('SELECT citizenid, reason FROM decal_bans') or {}) do say(r.citizenid .. ' ' .. (r.reason or '')) end
    else
        say('decaladmin list <citizenid> | plate <plate> | purgeplate <plate> | purgeimg <hash> | pending | approve <hash> | reject <hash> | ban <citizenid> [reason] | unban <citizenid> | bans')
    end
end, true)
