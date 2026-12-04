local QBCore = exports['qb-core']:GetCoreObject()
local G = Config.Grid

local index = {}       -- plate -> version, plates that have stickers
local cache = {}       -- plate -> { ver, list }
local asked = {}       -- plate -> time of last fetch request
local textures = {}    -- hash -> { txd, dui, last }
local texCount = 0
local drawList = {}
local nextThumb
local ed = nil         -- editor session

local function plateOf(v) return (tostring(GetVehicleNumberPlateText(v) or ''):gsub('^%s+', ''):gsub('%s+$', ''):upper()) end
local function baseUrl() return Config.PublicUrl or ('http://%s/%s'):format(GetCurrentServerEndpoint(), GetCurrentResourceName()) end
local function r3(x) return math.floor(x * 1000 + 0.5) / 1000 end

-- image textures ------------------------------------------------------------
local function tex(hash)
    local t = textures[hash]
    local now = GetGameTimer()
    if not t then
        local n, oldK, oldT = 0, nil, nil
        for k, v in pairs(textures) do
            n = n + 1
            if now - v.last > 3000 and (not oldT or v.last < oldT) then oldK, oldT = k, v.last end
        end
        if n >= Config.MaxTextures then
            if not oldK then return nil end
            DestroyDui(textures[oldK].dui)
            textures[oldK] = nil
        end
        texCount = texCount + 1
        local name = 'decal_' .. texCount
        local txd = CreateRuntimeTxd(name)
        local dui = CreateDui(baseUrl() .. '/view/' .. hash, 512, 512)
        CreateRuntimeTextureFromDuiHandle(txd, 'img', GetDuiHandle(dui))
        t = { txd = name, dui = dui }
        textures[hash] = t
    end
    t.last = now
    return t.txd
end

-- drawing -------------------------------------------------------------------
local function drawSticker(veh, st, bright, alpha, sun, day)
    alpha = math.floor((alpha or 255) * (st.o or 1.0))
    bright = bright * (st.br or 1.0)
    local lift = Config.DrawLift + (st.l or 0) / 1000.0
    local txd = tex(st.h)
    if not txd then return end
    local fwd, right, up, pos = GetEntityMatrix(veh)
    local v = st.v
    -- stickers saved with an older grid keep their own resolution
    local g = math.floor(math.sqrt(#v / 3) + 0.5) - 1
    local P, ok = {}, {}
    for i = 0, (g + 1) * (g + 1) - 1 do
        local k = i * 3
        -- 8,8,8 marks a point that found no body underneath (the sticker overhangs an edge)
        ok[i] = v[k + 1] < 7.99
        if ok[i] then P[i] = pos + right * v[k + 1] + fwd * v[k + 2] + up * v[k + 3] end
    end
    local fl = st.f
    for j = 0, g - 1 do
        for i = 0, g - 1 do
            local ia, ib = j * (g + 1) + i, j * (g + 1) + i + 1
            local ic, id = (j + 1) * (g + 1) + i, (j + 1) * (g + 1) + i + 1
            if ok[ia] and ok[ib] and ok[ic] and ok[id] then
            local a, b, c, d = P[ia], P[ib], P[ic], P[id]
            local u0, u1 = i / g, (i + 1) / g
            if fl then u0, u1 = 1.0 - u0, 1.0 - u1 end
            local v0, v1 = j / g, (j + 1) / g
            if st.fy then v0, v1 = 1.0 - v0, 1.0 - v1 end
            -- shade by how the little patch faces the sun, so it darkens round curves like the paint does
            local n = norm(cross(c - a, b - a))
            -- fine height adjustment, tuned live with /decallift
            local off = n * lift
            a, b, c, d = a + off, b + off, c + off, d + off
            local lit = math.max(0.0, dot(n, sun)) * day
            local sh = (Config.Ambient - 0.12 * day) + (1.0 - Config.Ambient + 0.12 * day) * lit
            local cc = math.floor(bright * sh)
            -- a top left, b top right, c bottom left, d bottom right
            DrawSpritePoly(a.x, a.y, a.z, d.x, d.y, d.z, b.x, b.y, b.z, cc, cc, cc, alpha, txd, 'img', u0, v0, 1.0, u1, v1, 1.0, u1, v0, 1.0)
            DrawSpritePoly(a.x, a.y, a.z, c.x, c.y, c.z, d.x, d.y, d.z, cc, cc, cc, alpha, txd, 'img', u0, v0, 1.0, u0, v1, 1.0, u1, v1, 1.0)
            if Config.DoubleSided then
                DrawSpritePoly(a.x, a.y, a.z, b.x, b.y, b.z, d.x, d.y, d.z, cc, cc, cc, alpha, txd, 'img', u0, v0, 1.0, u1, v0, 1.0, u1, v1, 1.0)
                DrawSpritePoly(a.x, a.y, a.z, d.x, d.y, d.z, c.x, c.y, c.z, cc, cc, cc, alpha, txd, 'img', u0, v0, 1.0, u1, v1, 1.0, u0, v1, 1.0)
            end
            end
        end
    end
    if ed and ed.sel == st.id and ed.veh == veh then
        local function line(x, y)
            if ok[x] and ok[y] then DrawLine(P[x].x, P[x].y, P[x].z, P[y].x, P[y].y, P[y].z, 245, 184, 46, 255) end
        end
        for i = 0, g - 1 do
            line(i, i + 1)
            line(g * (g + 1) + i, g * (g + 1) + i + 1)
            line(i * (g + 1), (i + 1) * (g + 1))
            line(i * (g + 1) + g, (i + 1) * (g + 1) + g)
        end
    end
end

CreateThread(function()
    while true do
        if #drawList == 0 and not ed then
            Wait(400)
        else
            Wait(0)
            local h = GetClockHours()
            local bright = (h >= 21 or h < 5) and 135 or ((h >= 19 or h < 7) and 200 or 255)
            -- rough sun position from the clock, east in the morning to west in the evening
            local t = (h + GetClockMinutes() / 60.0 - 6.0) / 12.0
            local ang = math.max(0.0, math.min(1.0, t)) * math.pi
            local sun = norm(vector3(math.cos(ang) * 0.9, -0.3, math.sin(ang) + 0.05))
            local day = (t > 0.0 and t < 1.0) and math.min(1.0, math.sin(ang) * 2.0) or 0.0
            for _, e in ipairs(drawList) do
                if DoesEntityExist(e.veh) and not (ed and ed.veh == e.veh) and IsEntityOnScreen(e.veh) then
                    for _, st in ipairs(e.list) do drawSticker(e.veh, st, bright, 255, sun, day) end
                end
            end
            if ed and DoesEntityExist(ed.veh) then
                for _, st in ipairs(ed.list) do drawSticker(ed.veh, st, bright, 255, sun, day) end
                if ed.ghost and (ed.pending or ed.moving) then drawSticker(ed.veh, ed.ghost, bright, 150, sun, day) end
            end
        end
    end
end)

-- which cars to draw --------------------------------------------------------
CreateThread(function()
    while true do
        Wait(800)
        local out = {}
        if next(index) then
            local me = GetEntityCoords(PlayerPedId())
            for _, veh in ipairs(GetGamePool('CVehicle')) do
                if #(GetEntityCoords(veh) - me) < Config.DrawDist and IsEntityVisible(veh) then
                    local plate = plateOf(veh)
                    local ver = index[plate]
                    if ver then
                        local c = cache[plate]
                        if c and c.ver == ver then
                            -- the same plate on a different model (fake plates, plate swaps) must not show the stickers
                            if not c.model or c.model == GetEntityModel(veh) then out[#out + 1] = { veh = veh, list = c.list } end
                        elseif not asked[plate] or GetGameTimer() - asked[plate] > 5000 then
                            asked[plate] = GetGameTimer()
                            QBCore.Functions.TriggerCallback('decal:get', function(res)
                                if res then cache[plate] = res end
                            end, plate)
                        end
                    end
                end
            end
        end
        drawList = out
    end
end)

local function loadIndex()
    QBCore.Functions.TriggerCallback('decal:index', function(res) index = res or {} end)
end
CreateThread(function() Wait(4000) loadIndex() end)
RegisterNetEvent('QBCore:Client:OnPlayerLoaded', function() Wait(3000) loadIndex() end)
RegisterNetEvent('decal:changed', function(plate, ver)
    index[plate] = ver
    cache[plate] = nil
    asked[plate] = nil
end)

-- editor --------------------------------------------------------------------
local cam
local camAngle, camDist, camHeight, camMin, camMax = 0.0, 6.0, 0.8, 3.0, 12.0
local autoSpin = false
local upId, upCb

local function placeCam()
    if not cam or not ed or not DoesEntityExist(ed.veh) then return end
    local c = GetEntityCoords(ed.veh)
    local a = math.rad(camAngle)
    local tx, ty, tz = c.x + math.sin(a) * camDist, c.y - math.cos(a) * camDist, c.z + camHeight
    local ray = StartExpensiveSynchronousShapeTestLosProbe(c.x, c.y, c.z + 0.8, tx, ty, tz, 1, ed.veh, 4)
    local _, hit, hc = GetShapeTestResult(ray)
    if hit == 1 or hit == true then
        local dx, dy, dz = c.x - hc.x, c.y - hc.y, (c.z + 0.8) - hc.z
        local len = math.sqrt(dx * dx + dy * dy + dz * dz)
        if len > 0.01 then tx, ty, tz = hc.x + dx / len * 0.35, hc.y + dy / len * 0.35, hc.z + dz / len * 0.35 end
    end
    SetCamCoord(cam, tx, ty, tz)
    PointCamAtCoord(cam, c.x, c.y, c.z + 0.3)
end

local function camRay(nx, ny)
    local pos = GetFinalRenderedCamCoord()
    local rot = GetFinalRenderedCamRot(2)
    local fov = GetFinalRenderedCamFov()
    local rx, rz = math.rad(rot.x), math.rad(rot.z)
    local fwd = vector3(-math.sin(rz) * math.cos(rx), math.cos(rz) * math.cos(rx), math.sin(rx))
    local right = vector3(math.cos(rz), math.sin(rz), 0.0)
    local up = cross(right, fwd)
    local rw, rh = GetActiveScreenResolution()
    local tv = math.tan(math.rad(fov) / 2.0)
    local th = tv * rw / rh
    local dir = norm(fwd + right * ((nx * 2.0 - 1.0) * th) + up * ((1.0 - ny * 2.0) * tv))
    local to = pos + dir * 25.0
    local h = StartExpensiveSynchronousShapeTestLosProbe(pos.x, pos.y, pos.z, to.x, to.y, to.z, 2, 0, 4)
    local _, hit, pt, nrm, ent = GetShapeTestResult(h)
    if (hit == 1 or hit == true) and ent == ed.veh then return pt, nrm, dir, up end
end

local function toLocal(w) return GetOffsetFromEntityGivenWorldCoords(ed.veh, w.x, w.y, w.z) end
local function toWorld(l) return GetOffsetFromEntityInWorldCoords(ed.veh, l.x, l.y, l.z) end

-- builds the bent grid of a sticker from its centre, normal, rotation and size
-- the sticker's frame on the body: normal, centre, and the up and right edge directions before its own rotation
local function baseFrame(st)
    local veh = ed.veh
    local o0 = GetOffsetFromEntityInWorldCoords(veh, 0.0, 0.0, 0.0)
    local cw = toWorld(st.c)
    local nw = norm(GetOffsetFromEntityInWorldCoords(veh, st.n.x, st.n.y, st.n.z) - o0)
    -- the top edge follows the car's nose on upward facing panels (roof, hood, trunk) and the roof line on the sides
    local up = norm(GetOffsetFromEntityInWorldCoords(veh, 0.0, 0.0, 1.0) - o0)
    local ref = up
    if dot(up, nw) > Config.TopFacing then ref = norm(GetOffsetFromEntityInWorldCoords(veh, 0.0, 1.0, 0.0) - o0) end
    local v0 = norm(ref - nw * dot(ref, nw))
    return cw, nw, v0, cross(v0, nw)
end

-- rotation that makes the sticker upright on screen for a camera whose up direction is camUp
local function uprightFor(st, camUp)
    local _, nw, v0, u0 = baseFrame(st)
    local want = camUp - nw * dot(camUp, nw)
    if #want < 0.05 then return 0.0 end
    want = norm(want)
    return (math.deg(math.atan(-dot(want, u0), dot(want, v0))) + 360.0) % 360.0
end

local function build(st, coarse)
    local veh = ed.veh
    local cw, nw, v0, u0 = baseFrame(st)
    local a = math.rad(st.r)
    local u = u0 * math.cos(a) + v0 * math.sin(a)
    local v = v0 * math.cos(a) - u0 * math.sin(a)
    local out = {}
    -- bigger stickers get a finer grid so the edge cut stays tidy
    local sx, sy = st.s * (st.x or 1.0), st.s
    local G = math.max(Config.Grid, math.min(Config.MaxGrid, math.ceil(math.max(sx, sy) / 0.07)))
    -- the hover ghost only needs the rough shape, the full grid is built when you click
    if coarse then G = 5 end
    for j = 0, G do
        for i = 0, G do
            local s = (i / G - 0.5) * sx
            local t = (0.5 - j / G) * sy
            local p = cw + u * s + v * t
            local from, to = p + nw * 0.3, p - nw * 0.4
            local h = StartExpensiveSynchronousShapeTestLosProbe(from.x, from.y, from.z, to.x, to.y, to.z, 2, 0, 4)
            local _, hit, pt, nrm, ent = GetShapeTestResult(h)
            local w
            if (hit == 1 or hit == true) and ent == veh then
                -- collision on hoods and glass can sit off the visible body, so keep the sticker near the aimed plane
                local dd = dot(pt - p, nw)
                if math.abs(dd) <= Config.CullDepth then
                    dd = math.max(-Config.MaxDepth, math.min(Config.MaxDepth, dd))
                    w = p + nw * (dd + Config.Lift)
                end
            end
            if w then
                local l = toLocal(w)
                out[#out + 1], out[#out + 2], out[#out + 3] = r3(l.x), r3(l.y), r3(l.z)
            else
                out[#out + 1], out[#out + 2], out[#out + 3] = 8.0, 8.0, 8.0
            end
        end
    end
    st.v = out
end

local function newId()
    local c = 'abcdefghijklmnopqrstuvwxyz0123456789'
    local s = ''
    for _ = 1, 8 do local k = math.random(1, #c) s = s .. c:sub(k, k) end
    return s
end

local function find(id)
    for i, st in ipairs(ed.list) do if st.id == id then return st, i end end
end

local function price()
    local n = 0
    for _, st in ipairs(ed.list) do if not ed.orig[st.id] then n = n + 1 end end
    return n * Config.Price
end

local function push(msg, ok)
    local out = {}
    for _, st in ipairs(ed.list) do out[#out + 1] = { id = st.id, h = st.h, s = st.s, r = st.r, f = st.f, fy = st.fy, x = st.x or 1.0, o = st.o or 1.0, br = st.br or 1.0, l = st.l or 0, new = not ed.orig[st.id] } end
    SendNUIMessage({
        action = 'state', stickers = out, sel = ed.sel, placing = ed.pending ~= nil, moving = ed.moving,
        total = price(), cash = ed.cash, bank = ed.bank, images = ed.images, thumbs = ed.thumbs, waiting = ed.waiting, base = baseUrl(),
        max = Config.Max, unit = Config.Price, msg = msg, ok = ok, minS = Config.MinSize, maxS = Config.MaxSize,
        minX = Config.MinStretch, maxX = Config.MaxStretch, minL = Config.MinLift, maxL = Config.MaxLift,
    })
end

local function close()
    if not ed then return end
    local e = ed
    ed = nil
    ClearFocus()
    if DoesEntityExist(e.veh) then FreezeEntityPosition(e.veh, e.wasFrozen) end
    if cam then
        SetCamActive(cam, false)
        RenderScriptCams(false, false, 0, true, false)
        DestroyCam(cam, false)
        cam = nil
    end
    RenderScriptCams(false, false, 0, true, false)
    if upCb then upCb({ ok = false, msg = 'Closed' }) upCb = nil end
    TriggerEvent('decal:closed')
    SetNuiFocus(false, false)
    LocalPlayer.state:set('decalEditing', false, false)
    SendNUIMessage({ action = 'close' })
end

AddEventHandler('decal:open', function(veh)
    if ed or not DoesEntityExist(veh) then return end
    local plate = plateOf(veh)
    QBCore.Functions.TriggerCallback('decal:info', function(info)
        if not info or ed or not DoesEntityExist(veh) then return TriggerEvent('decal:ready', false) end
        if not info.owned then
            TriggerEvent('decal:ready', false)
            return QBCore.Functions.Notify('You can only put stickers on your own cars.', 'error')
        end
        local orig, list = {}, info.list or {}
        for _, st in ipairs(list) do orig[st.id] = true end
        local images, thumbs, waiting = {}, {}, {}
        for _, im in ipairs(info.images or {}) do
            images[#images + 1] = im.h
            if im.a == false then waiting[im.h] = true end
            if im.t then thumbs[im.h] = im.t end
        end
        ed = {
            veh = veh, plate = plate, list = list, orig = orig, images = images, thumbs = thumbs, waiting = waiting, thumbTried = {}, cash = info.cash, bank = info.bank,
            wasFrozen = IsEntityPositionFrozen(veh),
        }
        FreezeEntityPosition(veh, true)
        local mn, mx = GetModelDimensions(GetEntityModel(veh))
        local size = math.max(mx.x - mn.x, mx.y - mn.y)
        camMin, camMax = size * 0.7 + 0.8, size * 1.6 + 2.0
        camDist = size * 1.0 + 1.2
        camHeight = 0.9
        camAngle = GetEntityHeading(veh) + 35.0
        autoSpin = false
        cam = CreateCam('DEFAULT_SCRIPTED_CAMERA', true)
        SetFocusEntity(veh)
        placeCam()
        SetCamActive(cam, true)
        RenderScriptCams(true, true, 600, true, false)
        SetNuiFocus(true, true)
        LocalPlayer.state:set('decalEditing', true, false)
        SendNUIMessage({ action = 'open', model = GetLabelText(GetDisplayNameFromVehicleModel(GetEntityModel(veh))), plate = plate })
        push()
        TriggerEvent('decal:ready', true)
        nextThumb()
    end, plate)
end)

RegisterNUICallback('close', function(_, cb) close() cb('ok') end)

RegisterNUICallback('cam', function(d, cb)
    if d.dx then camAngle = camAngle - d.dx * 0.4 end
    if d.dy then camHeight = math.max(-0.2, math.min(3.0, camHeight + d.dy * 0.01)) end
    if d.zoom then camDist = math.max(camMin, math.min(camMax, camDist + d.zoom * 0.004)) end
    if d.spin ~= nil then autoSpin = d.spin end
    cb('ok')
end)

RegisterNetEvent('decal:uploaded', function(id, ok, res, approved)
    if id ~= upId or not upCb then return end
    local cb = upCb
    upCb = nil
    if ok and ed then
        local have = false
        for _, h in ipairs(ed.images) do if h == res then have = true end end
        if not have then table.insert(ed.images, 1, res) end
        if approved == false then ed.waiting[res] = true end
    end
    cb({ ok = ok, hash = ok and res or nil, msg = not ok and res or nil })
    if ed then push() end
end)

RegisterNUICallback('upload', function(d, cb)
    if not ed or type(d.data) ~= 'string' then return cb({ ok = false, msg = 'No image' }) end
    if upCb then return cb({ ok = false, msg = 'Upload in progress' }) end
    upId, upCb = newId(), cb
    local mine = upId
    SetTimeout(25000, function()
        if upCb and upId == mine then
            local f = upCb
            upCb = nil
            f({ ok = false, msg = 'Upload timed out' })
        end
    end)
    local n = math.ceil(#d.data / 8000)
    CreateThread(function()
        for i = 1, n do
            TriggerServerEvent('decal:chunk', upId, i, n, d.data:sub((i - 1) * 8000 + 1, i * 8000))
            if i % 6 == 0 then Wait(30) end
        end
    end)
end)

RegisterNUICallback('url', function(d, cb)
    if not ed then return cb({ ok = false }) end
    QBCore.Functions.TriggerCallback('decal:fetchUrl', function(ok, res, approved)
        if ok and ed then
            if approved == false then ed.waiting[res] = true end
            local have = false
            for _, h in ipairs(ed.images) do if h == res then have = true end end
            if not have then table.insert(ed.images, 1, res) end
            push()
        end
        cb({ ok = ok, hash = ok and res or nil, msg = not ok and res or nil })
    end, d.url)
end)

-- images saved before previews existed: pull each one back and let the menu draw its preview
function nextThumb()
    if not ed then return end
    for _, h in ipairs(ed.images) do
        if not ed.thumbs[h] and not ed.thumbTried[h] then
            ed.thumbTried[h] = true
            ed.thumbBuf = { hash = h, parts = {} }
            TriggerServerEvent('decal:needimg', h)
            return
        end
    end
end

RegisterNetEvent('decal:imgpart', function(hash, i, n, part)
    local b = ed and ed.thumbBuf
    if not b or b.hash ~= hash or type(part) ~= 'string' then return end
    b.parts[i] = part
    if i == n then
        ed.thumbBuf = nil
        SendNUIMessage({ action = 'mkthumb', hash = hash, data = table.concat(b.parts) })
    end
end)

RegisterNUICallback('thumb', function(d, cb)
    cb({})
    if ed and type(d.hash) == 'string' and type(d.data) == 'string' and #d.data > 0 and #d.data <= 14000 then
        ed.thumbs[d.hash] = d.data
        TriggerServerEvent('decal:thumb', d.hash, d.data)
        push()
    end
    nextThumb()
end)

RegisterNUICallback('delimg', function(d, cb)
    if not ed or type(d.hash) ~= 'string' then return cb({ ok = false }) end
    for _, st in ipairs(ed.list) do
        if st.h == d.hash then return cb({ ok = false, msg = 'Used on this car, delete that sticker first' }) end
    end
    QBCore.Functions.TriggerCallback('decal:deleteImg', function(ok, msg)
        if ok and ed then
            for i, h in ipairs(ed.images) do if h == d.hash then table.remove(ed.images, i) break end end
            ed.thumbs[d.hash] = nil
            if ed.pending == d.hash then ed.pending, ed.ghost = nil, nil end
            push()
        end
        cb({ ok = ok, msg = msg })
    end, d.hash)
end)

RegisterNUICallback('pick', function(d, cb)
    if not ed then return cb({}) end
    if #ed.list >= Config.Max then
        push('Sticker limit reached (' .. Config.Max .. ')', false)
        return cb({})
    end
    ed.pending, ed.moving, ed.ghost = type(d.hash) == 'string' and d.hash or nil, false, nil
    ed.sel = nil
    push()
    cb({})
end)

if Config.Debug then
RegisterCommand('decallift', function(_, args)
    if args[1] == 'reset' then
        Config.DrawLift = Config.DefaultDrawLift
        return QBCore.Functions.Notify('Sticker height reset to ' .. math.floor(Config.DrawLift * 1000) .. ' mm', 'primary')
    end
    local mm = tonumber(args[1])
    if not mm then return print('decallift is ' .. math.floor(Config.DrawLift * 1000) .. ' mm') end
    Config.DrawLift = mm / 1000.0
    QBCore.Functions.Notify('Sticker height ' .. mm .. ' mm', 'primary')
end, false)
end

-- optional chat command for servers without a customs menu
if Config.Command then
    RegisterCommand(Config.Command, function()
        local ped = PlayerPedId()
        local veh = GetVehiclePedIsIn(ped, false)
        if veh ~= 0 and GetPedInVehicleSeat(veh, -1) == ped then TriggerEvent('decal:open', veh) end
    end, false)
end

exports('Open', function(veh) TriggerEvent('decal:open', veh) end)

-- the sticker as it would sit if placed (or moved) where the cursor points
local function aim(x, y, fast)
    local pt, nrm, dir, camUp = camRay(tonumber(x) or 0.5, tonumber(y) or 0.5)
    if not pt then return end
    -- collision normals can point into the car, the sticker must face the viewer
    if dot(nrm, dir) > 0 then nrm = -nrm end
    local l = toLocal(pt)
    local ln = norm(toLocal(pt + nrm) - l)
    local st
    if ed.pending then
        st = { id = newId(), h = ed.pending, s = Config.DefaultSize, r = 0.0, f = false, fy = false, x = 1.0, o = 1.0, br = 1.0, l = 0 }
    else
        local cur = find(ed.sel)
        if not cur then return end
        st = { id = cur.id, h = cur.h, s = cur.s, r = cur.r, f = cur.f, fy = cur.fy, x = cur.x, o = cur.o, br = cur.br, l = cur.l }
    end
    st.c = { x = r3(l.x), y = r3(l.y), z = r3(l.z) }
    st.n = { x = r3(ln.x), y = r3(ln.y), z = r3(ln.z) }
    -- a new sticker starts upright as you see it, wherever on the car you drop it
    if ed.pending then st.r = uprightFor(st, camUp) end
    build(st, fast)
    return st
end

RegisterNUICallback('hover', function(d, cb)
    cb({})
    if not ed or not (ed.pending or ed.moving) then return end
    ed.ghost = aim(d.x, d.y, true)
end)

RegisterNUICallback('click', function(d, cb)
    cb({})
    if not ed or not (ed.pending or ed.moving) then return end
    local st = aim(d.x, d.y)
    if not st then return push('Click on the car body', false) end
    if ed.pending then
        ed.list[#ed.list + 1] = st
        ed.sel, ed.pending = st.id, nil
    else
        local _, i = find(ed.sel)
        ed.list[i] = st
        ed.moving = false
    end
    ed.ghost = nil
    push()
end)

RegisterNUICallback('select', function(d, cb)
    if ed and find(d.id) then ed.sel, ed.moving, ed.pending, ed.ghost = d.id, false, nil, nil push() end
    cb({})
end)

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end

RegisterNUICallback('edit', function(d, cb)
    cb({})
    local st = ed and find(d.id)
    if not st then return end
    local rebuild = false
    if tonumber(d.s) then st.s, rebuild = clamp(tonumber(d.s), Config.MinSize, Config.MaxSize), true end
    if tonumber(d.r) then st.r, rebuild = (tonumber(d.r) % 360) + 0.0, true end
    if tonumber(d.x) then st.x, rebuild = clamp(tonumber(d.x), Config.MinStretch, Config.MaxStretch), true end
    if tonumber(d.o) then st.o = clamp(tonumber(d.o), 0.1, 1.0) end
    if tonumber(d.br) then st.br = clamp(tonumber(d.br), 0.3, 1.0) end
    if tonumber(d.l) then st.l = clamp(tonumber(d.l), Config.MinLift, Config.MaxLift) end
    if d.f ~= nil then st.f = d.f == true end
    if d.fy ~= nil then st.fy = d.fy == true end
    if rebuild then build(st) end
    push()
end)

-- copy the selected sticker, then click the car to put the copy somewhere
RegisterNUICallback('dup', function(_, cb)
    cb({})
    local cur = ed and ed.sel and find(ed.sel)
    if not cur then return end
    if #ed.list >= Config.Max then return push('Sticker limit reached (' .. Config.Max .. ')', false) end
    local st = {}
    for k, v in pairs(cur) do st[k] = v end
    st.id = newId()
    ed.list[#ed.list + 1] = st
    ed.sel, ed.moving, ed.pending, ed.ghost = st.id, true, nil, nil
    push()
end)

-- the same sticker on the opposite side of the car, flipped so text still reads correctly
RegisterNUICallback('otherside', function(_, cb)
    cb({})
    local cur = ed and ed.sel and find(ed.sel)
    if not cur then return end
    if #ed.list >= Config.Max then return push('Sticker limit reached (' .. Config.Max .. ')', false) end
    local st = {}
    for k, v in pairs(cur) do st[k] = v end
    st.id = newId()
    st.c = { x = -cur.c.x, y = cur.c.y, z = cur.c.z }
    st.n = { x = -cur.n.x, y = cur.n.y, z = cur.n.z }
    st.r = (360.0 - cur.r) % 360.0
    st.f = not cur.f
    build(st)
    ed.list[#ed.list + 1] = st
    ed.sel = st.id
    push()
end)


RegisterNUICallback('move', function(_, cb)
    if ed and ed.sel then ed.moving, ed.pending, ed.ghost = not ed.moving, nil, nil push() end
    cb({})
end)

RegisterNUICallback('delete', function(d, cb)
    local st, i
    if ed then st, i = find(d.id) end
    if i then
        table.remove(ed.list, i)
        if ed.sel == d.id then ed.sel = nil end
        ed.moving, ed.ghost = false, nil
        push()
    end
    cb({})
end)

RegisterNUICallback('save', function(d, cb)
    if not ed then return cb({}) end
    local out = {}
    for _, st in ipairs(ed.list) do out[#out + 1] = st end
    QBCore.Functions.TriggerCallback('decal:save', function(res)
        if not ed then return cb({}) end
        if not res then push('No response', false) return cb({}) end
        if res.cash then ed.cash, ed.bank = res.cash, res.bank end
        if res.ok then
            ed.orig = {}
            for _, st in ipairs(res.list or {}) do ed.orig[st.id] = true end
        end
        push(res.msg, res.ok)
        cb({})
    end, ed.plate, out, d.method or 'auto')
end)

CreateThread(function()
    local last = GetGameTimer()
    while true do
        if ed then
            local now = GetGameTimer()
            if autoSpin then camAngle = camAngle + (now - last) * 0.03 end
            last = now
            placeCam()
            if not DoesEntityExist(ed.veh) or IsEntityDead(PlayerPedId()) or GetVehiclePedIsIn(PlayerPedId(), false) ~= ed.veh then close() end
            Wait(0)
        else
            last = GetGameTimer()
            Wait(500)
        end
    end
end)

AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end
    close()
    for _, t in pairs(textures) do DestroyDui(t.dui) end
end)
