--[[
  城市经济系统扩展模组 —— 查看说明（独立脚本）
  ---------------------------------------------------------------------------
  本文件是 main.json 中第二个 script draft，与 economy.lua 并列加载。
  官方机制：一个 draft 可挂多个 script；每个 script 实例有独立的 script 回调表；
  Lua 全局变量跨脚本可见，故用 _G.TT_ECON_HELP.open 作为主菜单桥接入口。

  本页纯静态阅读，自带精简工具（clamp / 存档缩放 / 可拖动窗口），
  不复用 economy.lua 的 local 函数（local 不跨脚本共享）。
  存档 uiScale 通过固定 STORE_KEY 读取，与主脚本的界面设置保持一致。
]]

local STORE_KEY = 'ttEcon'
local UI_SCALE_MIN, UI_SCALE_MAX = 0.5, 1.5
local WIN_TITLE_H = 36

local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

-- 从当前存档读取统一缩放（与 economy.lua 的 getUiScale 同口径）
local function getUiScale()
  local bank = City.getStorage and City.getStorage() or {}
  local st = bank[STORE_KEY] or {}
  local s = tonumber(((st.settings or {}).uiScale)) or 1.0
  return clamp(s, UI_SCALE_MIN, UI_SCALE_MAX)
end

-- 递归缩放代理：所有 addXxx 的 x/y/width/height 乘以 scale
local ADD_METHODS = {
  addPanel=true, addCanvas=true, addButton=true, addLabel=true,
  addListBox=true, addSlider=true, addTextField=true, addIcon=true,
  addLayout=true, addTextFrame=true,
}
local function wrapScaled(real, scale)
  if not real then return real end
  return setmetatable({}, {
    __index = function(_, k)
      local value = real[k]
      if ADD_METHODS[k] and type(value) == 'function' then
        return function(_, a)
          a = a or {}
          local s = {}
          for key, v in pairs(a) do
            if key == 'x' or key == 'y' or key == 'width' or key == 'height' then
              s[key] = v * scale
            else
              s[key] = v
            end
          end
          return wrapScaled(value(real, s), scale)
        end
      end
      if type(value) == 'function' then
        return function(_, ...) return value(real, ...) end
      end
      return value
    end,
    __newindex = function(_, k, v) real[k] = v end,
  })
end

-- Mac 风格可拖动窗口（精简版，逻辑与 economy.lua 一致）
local function createDraggableWindow(args)
  args = args or {}
  local scale = getUiScale()
  local w = math.floor((args.width or 772) * scale)
  local h = math.floor((args.height or 510) * scale)
  local th = math.floor(WIN_TITLE_H * scale)
  local title = args.title or ''
  local root = GUI.getRoot()
  local sw = root.getWidth and root:getWidth() or 1024
  local sh = root.getHeight and root:getHeight() or 576
  local px = math.floor((sw - w) / 2)
  local py = math.floor((sh - (h + th)) / 2)
  if px < 8 then px = 8 end
  if py < 8 then py = 8 end

  local win = root:addPanel{ x=px, y=py, width=w, height=h + th }
  local content = win:addPanel{ x=0, y=th, width=w, height=h }
  local obj = { window=win, content=wrapScaled(content, scale), onClose=args.onClose }
  local closed = false
  local function doClose()
    if closed then return end
    closed = true
    if obj.onClose then obj.onClose() end
    if win:isValid() then win:delete() end
  end
  obj.close = doClose

  win:addCanvas{
    x=0, y=0, width=w, height=th,
    onDraw = function(self, x, y, cw, ch)
      Drawing.setClipping(x, y, cw, ch)
      Drawing.setColor(38, 44, 56); Drawing.drawRect(x, y, cw, ch)
      Drawing.setColor(72, 82, 98); Drawing.drawRect(x, y + ch - 1, cw, 1)
      local cy = y + ch / 2
      local d = 12 * scale
      local gap = 20 * scale
      Drawing.setColor(237, 106, 94)  Drawing.drawCircle(x+16*scale, cy-d/2, d, d, 1)
      Drawing.setColor(245, 191, 79)  Drawing.drawCircle(x+16*scale+gap, cy-d/2, d, d, 1)
      Drawing.setColor(102, 194, 102) Drawing.drawCircle(x+16*scale+gap*2, cy-d/2, d, d, 1)
      Drawing.setColor(235, 235, 235); Drawing.drawText(title, x + 80 * scale, cy - d/2)
      Drawing.resetClipping(); Drawing.reset()
    end,
    onUpdate = function(self)
      local tx, ty, fx, fy, sx, sy, time = self:getTouchPoint()
      if not time then return end
      px = px + sx; py = py + sy
      if px < 0 then px = 0 end
      if py < 0 then py = 0 end
      win:setPosition(px, py)
    end,
  }
  win:addButton{
    x=10*scale, y=(th-12*scale)/2, width=12*scale, height=12*scale,
    text='', onClick=doClose,
  }
  return obj
end

--------------------------------------------------------------------------------
-- 说明内容：集中定义，供导航标签逐页渲染
--   items 每项 = { 类型, 文本 }，类型 'h' 为小节标题，'p' 为正文
--------------------------------------------------------------------------------
local HELP_SECTIONS = {
  { name='功能总览', items={
    {'h', '▍这是什么'},
    {'p', '  城市经济系统扩展模组：为城市加入 GDP / CPI / PPI、公司、证券与需求的模内经济推演，按月联动演进。'},
    {'h', '▍数据机制'},
    {'p', '  读取官方数据 → 模内模拟 → 模组 UI 展示。不修改游戏本身的金钱与人口。'},
    {'p', '  模组每月收支净额、卖出回款统一进入模拟资金池，买入从该池扣款；首次进入注入一笔启动资金，全部仅在池内结算，可用于公司融资。'},
    {'h', '▍存档隔离'},
    {'p', '  每个存档的数据、界面缩放偏好彼此独立，切换存档互不影响。'},
    {'h', '▍八项统计指标'},
    {'p', '  GDP、CPI、PPI、基尼系数、人均收入、中位数收入、失业率、就业率。'},
    {'p', '  指标页取代原「经济指标走势页」，单图多指数叠加显示。'},
  } },
  { name='统计指标', items={
    {'h', '▍指标图表'},
    {'p', '  单图多指数叠加折线，勾选后同时显示；纵轴随当前显示指标的最大值自动变化。'},
    {'h', '▍图表缩放'},
    {'p', '  所有图表支持 ×1 / ×2 / ×4 / ×8 缩放，按钮位于图表右上；界面设置可整体缩放 0.5×–1.5×。'},
    {'p', '  页面缩放改动在下次打开页面时生效；关闭并重新打开即可看到效果。'},
    {'h', '▍居民收入模型'},
    {'p', '  工资上限由阶级决定、下限由公司盈利率决定，叠加教育与行业系数。'},
    {'p', '  就业分在职 / 休息 / 离职；在职工资 = 区间随机值 × 工时 × 在职天数 × 波动(0.95–1.20)。'},
    {'p', '  人均收入与中位数收入强制非负。'},
  } },
  { name='公司系统', items={
    {'h', '▍诞生条件'},
    {'p', '  人口 > 0、市场需求 > 0、就业需求 > 0，三者缺一不可。'},
    {'h', '▍一楼一公司'},
    {'p', '  每家公司绑定一栋真实建筑；已被占用的建筑不会被再次分配。'},
    {'h', '▍详情与操作'},
    {'p', '  公司详情可查看经营、股东与财务；「⌖ 定位到建筑」跳转地图，「⚒ 修改建筑」可改绑任意建筑（不限区域类型）。'},
    {'h', '▍关系网络 / 破产'},
    {'p', '  公司列表可打开关系网络视图，缩放查看持股关联；经营不善的公司进入破产状态并退出证券市场。'},
  } },
  { name='证券市场', items={
    {'h', '▍行情与 K 线'},
    {'p', '  个股详情绘制 K 线与 MA5 / MA10，支持 ×1 / ×2 / ×4 / ×8 缩放；股价有涨跌停约束。'},
    {'h', '▍即时金额'},
    {'p', '  输入买卖数量后，金额栏即时计算买入成本、卖出回款与收益，无需再点确定。'},
    {'h', '▍模拟资金与融资'},
    {'p', '  个股买卖为纯模拟，不触碰游戏金钱：买入从模拟资金池扣款（余额不足则拦截），卖出回款计入同一池子。首次进入注入一笔启动资金。'},
    {'p', '  在公司详情页点「▣ 融资」，用模拟资金对公司注资：资金池减少、公司净资产增加、玩家获得股份并进入股东结构；资金不足时拒绝。'},
    {'h', '▍杠杆'},
    {'p', '  滑块调整杠杆倍率，同时放大金额与盈亏（模内约定，非官方融资交易）。'},
    {'h', '▍股民言论'},
    {'p', '  按涨跌幅五档输出：大涨 ≥ +5%、上涨 > +0.5%、平盘、下跌 < −0.5%、大跌 ≤ −5%；大涨出现「赢麻了」。涨红跌绿。'},
    {'p', '  交易设置切换评论式（彩色列表）或弹幕式（自右向左滚动）；言论库存于独立 JSON 槽，可用 econ_chatter 导出。'},
  } },
  { name='需求与设定', items={
    {'h', '▍需求系统'},
    {'p', '  四类货物分区自产：工业区 → 石材 / 木材 / 金属；农业区 → 肉类 / 鱼类 / 蛋类 / 奶类 / 稻米；办公与商业区 → 电子元器件 / 软件。'},
    {'p', '  缺口货物由进口补足，需求满足度会影响人口增减。'},
    {'h', '▍设定设置导航'},
    {'p', '  顶部导航在「经济日志 / 保存与导出 / 界面设置 / 经济设定」间切换。'},
    {'h', '▍经济设定'},
    {'p', '  六项设定随本存档保存，部分设定在下次月度结算时生效。'},
    {'p', '  公司上市：必然(全部公司上市) / 随机(每20年随机放行一批) / 经营(按规模条件上市，默认)。'},
    {'p', '  经济模拟：仅支持模拟模式（真实模式暂未开放，切换时提示）。'},
    {'p', '  公司建设：允许(按行业沿道路建设并绑定子公司) / 否认(不自动建设，默认)。'},
    {'p', '  语言：中文(纯中文) / EN(英文界面) / 本土(内联翻译处理，默认)。'},
    {'p', '  工作时长：6 / 8 / 12 / 自定义(＜24h)；自定义须小于24小时、保留一位小数，工时按8小时为基准折算工资。'},
    {'p', '  每周天数：3 / 5 / 7；按周计算在职天数，天数越多工资按5天为基准比例增加。'},
  } },
  { name='操作与命令', items={
    {'h', '▍入口'},
    {'p', '  左侧工具栏经济按钮 → 主菜单：统计指标 / 公司列表 / 证券市场 / 需求系统 / 设定设置 / 查看说明。'},
    {'h', '▍控制台命令'},
    {'p', '  econ 统计 · company 公司 · network 关系网络 · market 证券 · demand 需求 · log 日志 · ui 界面 · export 导出 · settings 设定 · help 本说明。'},
    {'p', '  econ_export 完整 JSON · econ_export_summary 摘要 · econ_chatter 言论 JSON。'},
    {'h', '▍保存与导出'},
    {'p', '  数据随存档自动保存；econ_export 返回完整 JSON（长按可复制），同时写入全局存储槽兜底，重启后仍可取回。'},
    {'h', '▍模组收支与模拟资金'},
    {'p', '  每月结算把居民收入、持股分红、需求盈亏的净额转入模拟资金池，不触碰游戏金钱；资金池可在公司详情页用于融资，经济日志可查看每月明细。'},
    {'p', '  个股买卖同为纯模拟：买入扣池内资金、卖出回款入池，与月度净额共用同一个模拟资金池。真实模式暂未开放。'},
  } },
}

--------------------------------------------------------------------------------
-- 查看说明页：顶部导航切换
--------------------------------------------------------------------------------
local helpDialog = nil
local function openHelpPage()
  if helpDialog and helpDialog.content and helpDialog.content:isValid() then return end
  local dlg = createDraggableWindow{
    title='查看说明', width=772, height=510, pause=false,
    onClose=function() helpDialog = nil end,
  }
  helpDialog = dlg
  local c = dlg.content

  local tabBtns = {}
  local currentPanel = nil
  local function switchTab(idx)
    if currentPanel and currentPanel:isValid() then currentPanel:delete() end
    currentPanel = c:addPanel{ x=0, y=52, width=772, height=458 }

    local sec = HELP_SECTIONS[idx]
    local list = currentPanel:addListBox{ x=14, y=8, width=744, height=442 }
    for _, item in ipairs(sec.items) do
      local kind, text = item[1], item[2]
      local rh = (kind == 'h') and 30 or 24
      local row = list:addCanvas{ height=rh }
      local lbl = row:addLabel{ x=8, y=(kind == 'h') and 4 or 2,
                                width=724, height=(kind == 'h') and 26 or 22, text=text }
      if kind == 'h' and Font and Font.BIG then
        pcall(function() lbl:setFont(Font.BIG) end)
      end
    end

    for k, b in ipairs(tabBtns) do
      b:setText((k == idx and '◆ ' or '') .. HELP_SECTIONS[k].name)
    end
  end

  for i, sec in ipairs(HELP_SECTIONS) do
    tabBtns[i] = c:addButton{ x=14 + (i-1)*126, y=8, width=120, height=36,
      text=sec.name, onClick=function() switchTab(i) end }
  end
  switchTab(1)
end

-- 全局桥接：供 economy.lua 主菜单调用（全局变量跨脚本可见）
_G.TT_ECON_HELP = { open=openHelpPage, sections=HELP_SECTIONS }

-- 备用入口：控制台命令
if TheoTown and TheoTown.registerCommand then
  TheoTown.registerCommand('help', function()
    openHelpPage()
    return '已打开查看说明'
  end)
end
