fx_version 'cerulean'
game 'gta5'
lua54 'yes'
author '20fpsguy'
version '1.0.0'
description 'Decal Studio: image stickers on owned cars: place, scale and rotate your own pictures on the body'

ui_page 'ui/index.html'
files { 'ui/index.html', 'ui/style.css', 'ui/script.js' }

shared_script 'config.lua'
client_script 'client.lua'
server_scripts { '@oxmysql/lib/MySQL.lua', 'server.lua' }
dependencies { 'qb-core', 'oxmysql' }
