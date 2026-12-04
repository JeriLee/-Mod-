-- 奔雷矛 · Insight 描述扩展
--
-- 参考 Insight（workshop 2189004162）的写法：
--   scripts/prefab_descriptors/*.lua 里
--       return { Describe = function(inst, context) ... end }
--   对外注册入口是 Insight.API.V1.AddPrefabDescriptor(name, descriptor, { modname = "..." })
--   （见 A2189004162/modmain.lua:993-1032，_G.Insight 在 modmain 顶部就已导出）
--
-- 本文件只做一件事：当武器上有绿宝石改造时，在 Insight 的悬浮信息里
-- 多加一行「绿宝石：永久有效」。

local G = require("shared/genv")
local Shared = require("shared/weapon")
local GreenGem = require("lightning_spear/greengem")

local AddSimPostInit = G.Get("AddSimPostInit")
local AddPlayerPostInit = G.Get("AddPlayerPostInit")

local InsightDesc = {}

-- Insight 的 metadata.modname 只用于标识来源
local MODNAME = "3068206095"
local LINE_NAME = "greengem_attunement"

--------------------------------------------------------------------------
-- 描述本体
--
-- 返回 nil 表示不显示这一行（没有绿宝石改造时）。
--------------------------------------------------------------------------
local function Describe(inst, context)
	if not GreenGem.IsAttuned(inst) then
		return
	end

	return {
		name = LINE_NAME,
		-- Insight 的 SortDescriptors 是 priority 越大越靠前
		priority = 20,
		description = "绿宝石：永久有效",
	}
end

--------------------------------------------------------------------------
-- 注册
--
-- 注意时机：本模组可能比 Insight 先加载，所以先同步试一次，
-- 失败再挂到 AddSimPostInit 上重试（此时所有 modmain 都已执行完）。
--------------------------------------------------------------------------
local registered = false

function InsightDesc.Register()
	if registered then
		return true
	end

	local Insight = G.Global("Insight")
	if Insight == nil or Insight.API == nil or Insight.API.V1 == nil then
		return false
	end

	local add = Insight.API.V1.AddPrefabDescriptor
	if type(add) ~= "function" then
		return false
	end

	-- 不要用 Insight.prefab_descriptors[name] 做存在性检查：
	-- 那张表带 __index 元表，读未知名字会去 import 并缓存一个占位描述。
	-- 普通 / 充能奔雷矛（含皮肤 prefab）都注册，
	-- 和当前“古铸奔雷矛均可改造”的判定保持一致。
	local function AddSpearDescriptor(prefab)
		add(prefab, { Describe = Describe }, { modname = MODNAME })
		for _, suffix in ipairs(Shared.SPEAR_SKINS) do
			add(prefab .. "_" .. suffix, { Describe = Describe }, { modname = MODNAME })
		end
	end
	AddSpearDescriptor(Shared.SPEAR)
	AddSpearDescriptor(Shared.SPEAR_CHARGED)

	-- 告诉 greengem：悬浮行已接管，名字里不必再重复拼一遍
	GreenGem.InsightRegistered = true

	registered = true
	return true
end

function InsightDesc.Setup()
	if InsightDesc.Register() then
		return
	end

	-- Insight 后加载时兜底重试；两个钩子都挂上，覆盖客户端/服务端不同时机
	AddSimPostInit(function()
		InsightDesc.Register()
	end)
	AddPlayerPostInit(function()
		InsightDesc.Register()
	end)
end

return InsightDesc
