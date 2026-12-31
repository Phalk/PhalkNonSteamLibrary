if jit and jit.off then jit.off() end
local millennium = require('millennium')
require('PhalkLibrary')
require('HomePlaytime')
require('GOGAchievements')
require('LocalAchievements')
require('EpicAchievements')
require('RetroAchievements')
local music = require('GameMusic')
local gogLoaded, gogLibrary = pcall(require, 'GOGLibrary')
local epicGamesModule
do
  local ok, module = pcall(require, 'EpicGamesLibrary')
  if ok and type(module) == 'table' then epicGamesModule = module end
end

return {
  on_load = function() millennium.ready() end,
  on_frontend_loaded = function() end,
  on_unload = function()
    ShutdownSteamGridDB()
    music.shutdown()
    if gogLoaded and type(gogLibrary) == 'table' then gogLibrary.shutdown() end
    if epicGamesModule then epicGamesModule.shutdown() end
  end,
}
