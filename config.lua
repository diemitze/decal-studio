-- Decal Studio by 20fpsguy
-- Players drop their own images onto cars they own. QBCore + oxmysql. The tables are created on first start (sql/install.sql has the same schema).
-- Images are stored in the database and served by this resource's own http handler, so the game port (default 30120) must be reachable by players.
-- Open the editor with the chat command below, with exports['decal-studio']:Open(vehicle), or by triggering the client event 'decal:open' with a vehicle.
-- Integration hooks: 'decal:ready' (true when the editor opened) and 'decal:closed' fire locally, handy for a shop script that hands its camera over.
Config = {}

Config.Max = 10               -- stickers per car
Config.Price = 500            -- per new sticker
Config.Grid = 6               -- cells per side, the sticker bends over the body along this grid
Config.DrawDist = 45.0
Config.MaxTextures = 16       -- images kept loaded at once
Config.DefaultSize = 0.35     -- metres
Config.MinSize, Config.MaxSize = 0.08, 1.5
Config.ImagesPerPlayer = 30
Config.MaxImageChars = 700000 -- base64 length
Config.DoubleSided = false
Config.Lift = 0.0             -- how far the sticker floats above the hit surface
Config.MaxDepth = 0.12        -- most a bent point may leave the flat plane
Config.Ambient = 0.62         -- brightness of a sticker facing away from the sun, 1 is no shading
Config.MaxGrid = 12           -- finest grid, used for large stickers
Config.CullDepth = 0.3        -- a point whose surface is further than this from the aimed plane is left out
Config.DrawLift = -0.010      -- applied every frame along the surface, negative pulls the sticker down onto the body. Try it live with /decallift <mm>
Config.MinStretch, Config.MaxStretch = 0.25, 3.0   -- width multiplier
Config.MinLift, Config.MaxLift = -80, 40               -- per sticker height, mm
Config.DefaultDrawLift = Config.DrawLift
Config.TopFacing = 0.35       -- panels whose normal points up more than this keep the top edge towards the nose (roof, hood, trunk, sloping nose)

-- links: the server downloads the image, so only real domain names are accepted. Leave UrlHosts empty to allow any domain.
Config.AllowUrlFetch = true
Config.UrlHosts = { 'imgur.com', 'discordapp.com', 'discordapp.net', 'ibb.co', 'catbox.moe', 'wikimedia.org', 'tenor.com', 'giphy.com' }
Config.MaxImagesTotal = 500   -- stored images across all players

-- where stickers can be edited. With RequireShop the player must stand near one of these.
-- { coords = vector3(x, y, z), radius = 15.0 }
Config.RequireShop = false
Config.Locations = {}

Config.Command = 'stickers'         -- chat command that opens the editor, nil to turn it off
Config.PublicUrl = nil        -- e.g. 'http://1.2.3.4:30120/decal-studio' when the server sits behind a proxy
Config.Debug = false          -- enables /decallift <mm> for tuning the height live

-- moderation, everything here is off by default. Commands: decaladmin (server console, or ace command.decaladmin) with
-- list, plate, purgeplate, purgeimg, pending, approve, reject, ban, unban, bans.
Config.Mod = {
    RequireApproval = false,   -- new images are only visible to their owner until a moderator runs: decaladmin approve <hash>
    UploadsPerHour = 0,        -- uploads one character may make per hour, 0 for no limit
    LogWebhook = '',           -- Discord webhook url, receives a line for every upload and admin action
}
