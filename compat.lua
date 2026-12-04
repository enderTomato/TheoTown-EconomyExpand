--[[
  城市经济系统扩展模组 —— TTEE 兼容检测（独立脚本）
  ---------------------------------------------------------------------------
  第三个 script draft，与 economy.lua / help.lua 并列加载。

  背景：TheoTown 官方 Lua API 无法读取其他模组的 plugin.manifest，也无法
  读取建筑 draft 的顶层自定义字段（getContent 仅 data draft 可用）。因此
  采用「注册脚本方案」：

    · 兼容本模组（TTEE）的第三方模组随包附带一个极小注册脚本，在加载时把
      自己的 manifest 信息 + 带 TTEE 标签的建筑 id/方向写入全游戏共享存储
      TheoTown.getFileStorage()[REG_KEY]。
    · 本脚本从该共享存储读取登记信息，规整后暴露给 economy.lua 的
      「兼容管理」页面与需求系统使用。

  封面：官方无法从文件路径加载 PNG，故用兼容模组建筑 draft 的预览帧
  （draft:getPreviewFrame / getFrame）作为封面绘制，效果等同 manifest 缩略图。

  跨脚本桥接：_G.TT_ECON_COMPAT（Lua 全局跨 script draft 可见）。
]]

local REG_KEY = 'ttEconCompat'

local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

local function num(v)
  local n = tonumber(v)
  return n or 0
end

-- 读取共享存储中的原始登记表（容错：API 缺失 / 结构异常均返回空表）
local function rawRegistry()
  if not (TheoTown and TheoTown.getFileStorage) then return {} end
  local ok, fs = pcall(TheoTown.getFileStorage)
  if not ok or type(fs) ~= 'table' then return {} end
  local ok2, reg = pcall(function() return fs[REG_KEY] end)
  if not ok2 or type(reg) ~= 'table' then return {} end
  return reg
end

-- 方向白名单：TTEE 建筑 JSON 中的方向值。未知方向保留但不参与需求映射。
local DIRECTIONS = {
  Farm=true, livestock=true, agriculture=true, crops=true,
  metal=true, stone=true, wood=true, timber=true,
  electronic=true, software=true, fish=true,
}

local function normDir(v)
  if type(v) ~= 'string' then return nil end
  local d = v:gsub('^%s+', ''):gsub('%s+$', '')
  if d == '' then return nil end
  -- 统一常见别名
  if d:lower() == 'crops' then d = 'Farm' end
  if d:lower() == 'agriculture' then d = 'Farm' end
  if d:lower() == 'timber' then d = 'wood' end
  return d
end

local M = {}

M.regKey = REG_KEY

-- 返回规整后的兼容模组列表：
-- { {id,title,text,author,version,coverDraftId,buildings={{id,ttee},...}}, ... }
-- 排序按 id，保证每次打开页面顺序稳定。
function M.scan()
  local reg = rawRegistry()
  local list = {}
  for id, m in pairs(reg) do
    if type(m) == 'table' then
      local item = {
        id = tostring(m.id or id),
        title = tostring(m.title or '未命名模组'),
        text = tostring(m.text or ''),
        author = tostring(m.author or ''),
        version = num(m.version),
        coverDraftId = m.coverDraftId and tostring(m.coverDraftId) or nil,
        buildings = {},
      }
      local blds = m.buildings
      if type(blds) == 'table' then
        for _, b in pairs(blds) do
          if type(b) == 'table' then
            local bid = b.id and tostring(b.id) or nil
            local dir = normDir(b.ttee or b.TTEE or b.direction)
            if bid then
              item.buildings[#item.buildings + 1] = {
                id = bid,
                ttee = dir,
                w = num(b.w),
                h = num(b.h),
                level = num(b.level),
              }
            end
          elseif type(b) == 'string' then
            -- 兼容简写：buildings = {'id1','id2'}（方向不明）
            item.buildings[#item.buildings + 1] = { id = b, ttee = nil }
          end
        end
      end
      list[#list + 1] = item
    end
  end
  table.sort(list, function(a, b) return a.id < b.id end)
  return list
end

-- 取建筑 draft 的封面帧：优先预览帧，回退普通帧，最后回退 draft 本身
-- （Drawing.drawImage 接受 frame 或含至少一帧的 draft）。
function M.getCoverFrame(draftId)
  if not draftId or not (Draft and Draft.getDraft) then return nil end
  local ok, d = pcall(Draft.getDraft, tostring(draftId))
  if not ok or not d then return nil end
  local ok2, frame = pcall(function()
    local pf = d.getPreviewFrame and d:getPreviewFrame(1)
    if pf then return pf end
    return d.getFrame and d:getFrame(1) or nil
  end)
  if ok2 and frame then return frame end
  return d
end

-- 取建筑 draft 的尺寸/等级（供需求系统计算影响量；读不到则回退注册值）。
function M.getBuildingInfo(draftId, fallback)
  local info = { w = num(fallback and fallback.w), h = num(fallback and fallback.h),
                 level = num(fallback and fallback.level) }
  if not draftId or not (Draft and Draft.getDraft) then return info end
  local ok, d = pcall(Draft.getDraft, tostring(draftId))
  if not ok or not d then return info end
  pcall(function()
    local w = d.getWidth and d:getWidth()
    local h = d.getHeight and d:getHeight()
    local lv = d.getLevel and d:getLevel()
    if num(w) > 0 then info.w = num(w) end
    if num(h) > 0 then info.h = num(h) end
    if num(lv) > 0 then info.level = num(lv) end
  end)
  return info
end

-- 构建 id -> 方向 的映射（供需求系统按建筑查询 TTEE 方向）。
-- onlyEnabled: true 时只纳入当前存档启用的模组（由 economy.lua 传入过滤后的列表）。
function M.buildDirectionMap(mods)
  local map = {}
  for _, m in ipairs(mods or {}) do
    for _, b in ipairs(m.buildings or {}) do
      if b.id and b.ttee then map[b.id] = b.ttee end
    end
  end
  return map
end

_G.TT_ECON_COMPAT = M
