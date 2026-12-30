fx_version 'cerulean'
game 'gta5'
lua54 'yes'

name 'gem_police'
author 'GoPostal / GEM Dev'
description 'GTA 6-inspired police & heat system: 6-state wanted stars, 7 crimson evidence badges, hybrid Vanilla/Custom NPC cops, and player-cop handoff (EWE job integration)'
version '1.3.0'

ui_page 'html/index.html'

files {
    'html/index.html',
    'html/style.css',
    'html/app.js',
}

shared_scripts {
    'config.lua',
}

server_scripts {
    'server/main.lua',
}

client_scripts {
    'client/main.lua',
    'client/vanilla_cops.lua',
    'client/npc_cops.lua',
    'client/busted.lua',
}
