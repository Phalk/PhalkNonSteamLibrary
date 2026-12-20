if jit and jit.off then jit.off() end
local millennium = require('millennium')
require('PhalkLibrary')
require('HomePlaytime')
require('GOGAchievements')
require('LocalAchievements')
require('EpicAchievements')
require('RetroAchievements')
local music = require('GameMusic')

return {
  on_load = function() millennium.ready() end,
  on_frontend_loaded = function() end,
  on_unload = music.shutdown,
}
