-- 奔雷矛 · 绿宝石改造
--
-- 交互完全复用本体的标签式收集器（componentactions.lua 的
-- USEITEM -> useabletargeteditem）：
--     inst.UseableTargetedItem_ValidTarget(target, doer)
-- 只要手持物品带 useabletargeteditem 组件、目标带约定标签，
-- 客户端就会显示「使用」动作，服务端由 onusefn 执行。
--
-- 不新增 prefab、不新增 UPGRADETYPES，只约定两个标签：
--     greengem_targetable  加在奔雷矛上 → 可被绿宝石改造
--     greengem_attuned     加在奔雷矛上 → 已被改造（每把武器只允许一次）
-- 改造状态记在 inst._greengem_count，读档时补回数值。
--
-- 使用门槛：古铸奔雷矛（普通 / 充能均可）可以使用绿宝石，
-- 即带古铸状态 + greengem_targetable 标签
-- （服务端看 ancient 标签，客户端看 ancientcast 模块同步的 net 标记）。
--
-- 每次使用：位面伤害 +30，永久有效，不再到期，也不需要再次使用绿宝石。
--
-- 改造状态需要让客户端也知道（客户端要隐藏「使用」动作），
-- 而标签不会同步到客户端，所以额外挂一个 net_bool 做镜像。
-- 状态本身写进存档，读档后直接恢复。

local G = require("shared/genv")
local Shared = require("shared/weapon")
local SpearName = require("shared/spearname")
local AncientConfig = require("ancient_cast/config")

local AddPrefabPostInit = G.Get("AddPrefabPostInit")
local net_bool = G.Get("net_bool")
local TheWorld = G.Lazy("TheWorld")

local GreenGem = {}

GreenGem.TAG_TARGETABLE = "greengem_targetable"
GreenGem.TAG_ATTUNED = "greengem_attuned"

-- 绿宝石提供的位面伤害（永久）
GreenGem.PLANAR_GAIN = 30

--------------------------------------------------------------------------
-- 改造状态的客户端镜像
--------------------------------------------------------------------------
local function EnsureAttunedNet(inst)
	if inst._greengem_net == nil then
		inst._greengem_net = net_bool(inst.GUID, "spear.greengem", "greengemdirty")
	end
	return inst._greengem_net
end

local function MarkAttuned(inst)
	if not TheWorld.ismastersim then
		return
	end
	inst:AddTag(GreenGem.TAG_ATTUNED)
	EnsureAttunedNet(inst):set(true)
end

local function IsAncient(ent)
	if ent == nil or ent.HasTag == nil then
		return false
	end
	if ent:HasTag(AncientConfig.ANCIENT_TAG) then
		return true
	end
	-- 客户端读不到标签，只能读古铸模块同步过来的 net 标记
	local net = ent._ancientcast_net
	return net ~= nil and net:value()
end

-- 前缀匹配，兼皮肤版 prefab（spear_wathgrithr_lightning_charged[_skin]）。
-- 当前限制已注释，普通古铸奔雷矛也能改造；如需恢复只允许充能形态，
-- 取消 IsEligibleTarget 里那段注释即可。
local function IsChargedSpearPrefab(prefab)
	return prefab ~= nil
		and prefab:sub(1, #Shared.SPEAR_CHARGED) == Shared.SPEAR_CHARGED
end

-- 绿宝石对「古铸奔雷矛」生效（普通 / 充能均可）
local function IsEligibleTarget(ent)
	if ent == nil or ent.HasTag == nil then
		return false
	end
	-- if not IsChargedSpearPrefab(ent.prefab) then
	-- 	return false
	-- end
	return ent:HasTag(GreenGem.TAG_TARGETABLE) and IsAncient(ent)
end

local function IsAttuned(ent)
	if ent == nil or ent.HasTag == nil then
		return false
	end
	if ent:HasTag(GreenGem.TAG_ATTUNED) then
		return true
	end
	local net = ent._greengem_net
	return net ~= nil and net:value()
end

local function IsUsableTarget(ent)
	return IsEligibleTarget(ent) and not IsAttuned(ent)
end

--------------------------------------------------------------------------
-- 数值：位面伤害用「增量」叠加，不要按 prefab 基准值重算
--
-- 原因：装备上可能还有别的加成（例如避雷针充能的 ×1.2，见 lightningrod.lua），
-- 按 TUNING 基准重算容易把别人的加成抹掉。增量方式天然兼容。
--------------------------------------------------------------------------
local function ApplyStacks(inst, count)
	if not TheWorld.ismastersim or count == nil or count <= 0 then
		return
	end

	if inst.components.weapon == nil then
		return
	end

	local planar = inst.components.planardamage
	if planar == nil then
		planar = inst:AddComponent("planardamage")
	end
	planar:SetBaseDamage(planar:GetBaseDamage() + GreenGem.PLANAR_GAIN * count)
	inst._greengem_bonus_applied = true
end

--------------------------------------------------------------------------
-- 名字兜底：改造后在物品名上标记「绿宝石」
--
-- 本体没有物品属性面板，悬浮物品名是最直观的提示位置。
--------------------------------------------------------------------------
local function SetupFallbackName(inst)
	if inst._greengem_fallbackname then
		return
	end
	inst._greengem_fallbackname = true

	local old = inst.displaynamefn
	inst.displaynamefn = function(i)
		local base = old ~= nil and old(i) or nil
		if base == nil then
			-- 没有月淬/古铸前缀时，回退到本体基础名
			base = SpearName.GetBaseName(i.prefab)
		end
		if base == nil then
			return nil
		end

		-- 装了 Insight 时由悬浮描述行显示，避免名字里重复
		if GreenGem.InsightRegistered then
			return base
		end

		if not IsAttuned(i) then
			return base
		end

		return string.format("%s（绿宝石）", base)
	end
end

--------------------------------------------------------------------------
-- 存档 / 读档
--
-- 本体奔雷矛没有 OnSave / OnLoad，这里沿用模组其他模块的写法：
-- 链式包装旧的 OnSave / OnLoad，并用幂等标记避免重复包装。
--------------------------------------------------------------------------
local function SetupPersist(inst)
	if not TheWorld.ismastersim then
		return
	end

	if inst._greengem_persist then
		return
	end
	inst._greengem_persist = true

	local oldOnSave = inst.OnSave
	inst.OnSave = function(i, data)
		-- 注意：EntityScript.OnSave 的返回值约定是 references（GUID 列表），
		-- 不是数据表。数据必须原地写进传进来的 data。
		-- 老包装若返回 data 本身，这里直接丢弃，避免污染 references。
		data = data or {}
		local refs = oldOnSave ~= nil and oldOnSave(i, data) or nil
		if refs == data then
			refs = nil
		end
		if IsAttuned(i) then
			data.greengem = true
		end
		return refs
	end

	local oldOnLoad = inst.OnLoad
	inst.OnLoad = function(i, data)
		if oldOnLoad ~= nil then
			oldOnLoad(i, data)
		end

		if data == nil then
			return
		end

		-- 兼容老存档：只要以前改造过，现在一律永久保留
		local was_attuned = data.greengem
			or (data.greengem_count or 0) > 0
			or data.greengem_remaining ~= nil
			or data.greengem_expire ~= nil
		if not was_attuned then
			return
		end

		i._greengem_count = data.greengem_count or 1
		MarkAttuned(i)
		-- 读档时 prefab 刚重建，planardamage 需要按层数补回
		ApplyStacks(i, i._greengem_count)
	end
end

--------------------------------------------------------------------------
-- 升级成充能矛时继承改造状态
--
-- 本体 Lightning_OnUpgraded 会 SpawnPrefab 一把新矛再把旧矛 Remove，
-- 新矛不会带上旧矛的运行时字段，所以用一个模块级临时值接力。
-- SpawnPrefab 发生在 onupgradefn 内部，此时能把值写进新矛的 PostInit。
--------------------------------------------------------------------------
local pending = nil

local function SetupUpgradeInherit(inst)
	local upgradeable = inst.components.upgradeable
	if upgradeable == nil or upgradeable.onupgradefn == nil then
		return
	end

	if inst._greengem_upgrade_inherit then
		return
	end
	inst._greengem_upgrade_inherit = true

	local oldOnUpgrade = upgradeable.onupgradefn
	upgradeable.onupgradefn = function(i, upgrader, item)
		pending = IsAttuned(i) and (i._greengem_count or 1) or nil
		local a, b, c = oldOnUpgrade(i, upgrader, item)
		pending = nil
		return a, b, c
	end
end

--------------------------------------------------------------------------
-- 使用绿宝石
--------------------------------------------------------------------------
local function OnUseGreenGem(gem, target, doer)
	if target == nil or not target:IsValid() or not IsEligibleTarget(target) then
		return false
	end

	if target.components.weapon == nil then
		return false
	end

	-- 每把武器只允许吸收一颗
	if IsAttuned(target) then
		return false, "GREENGEM_ALREADY_USED"
	end

	target._greengem_count = 1
	MarkAttuned(target)
	ApplyStacks(target, 1)

	-- 消耗一颗（绿宝石可堆叠）
	if gem.components.stackable ~= nil then
		gem.components.stackable:Get(1):Remove()
	else
		gem:Remove()
	end

	return true
end

--------------------------------------------------------------------------
-- 装配
--------------------------------------------------------------------------
function GreenGem.Setup()
	local function SetupSpear(inst)
		-- 双端都要有标签（服务端判定），net 做客户端镜像
		inst:AddTag(GreenGem.TAG_TARGETABLE)
		EnsureAttunedNet(inst)
		SetupFallbackName(inst)

		if not TheWorld.ismastersim then
			return
		end

		SetupPersist(inst)
		SetupUpgradeInherit(inst)

		-- 刚由普通矛升级而来的充能矛：接力永久改造状态
		if pending ~= nil then
			inst._greengem_count = pending
			MarkAttuned(inst)
			ApplyStacks(inst, pending)
		end
	end

	AddPrefabPostInit(Shared.SPEAR, SetupSpear)
	AddPrefabPostInit(Shared.SPEAR_CHARGED, SetupSpear)
	for _, skin in ipairs(Shared.SPEAR_SKINS) do
		AddPrefabPostInit(Shared.SPEAR .. "_" .. skin, SetupSpear)
		AddPrefabPostInit(Shared.SPEAR_CHARGED .. "_" .. skin, SetupSpear)
	end

	-- 绿宝石：挂 useabletargeteditem，纯标签判断有效目标
	AddPrefabPostInit("greengem", function(inst)
		if inst.components.useabletargeteditem == nil then
			inst:AddComponent("useabletargeteditem")
		end

		-- 注意：不要用 inst:AddTag(prefab.."_targeter") 那条通道。
		-- 那个标签是按 prefab 名固定的，没法按目标状态动态改，
		-- 结果就是武器改造完之后客户端仍然一直显示「使用」动作。
		-- 这里只走 ValidTarget，才能做到改造后客户端直接不再提示。

		-- componentactions 是点号调用（target, doer），
		-- componentutil 的 socket 包装是冒号调用（self, target, doer），
		-- 两个位置都查一遍，避免签名错位。
		inst.UseableTargetedItem_ValidTarget = function(a, b)
			return IsUsableTarget(a) or IsUsableTarget(b)
		end

		if not TheWorld.ismastersim then
			return
		end

		inst.components.useabletargeteditem:SetOnUseFn(OnUseGreenGem)
	end)
end

--------------------------------------------------------------------------
-- 供外部查询 / 施加改造状态
--
-- 改造已改为永久有效，没有剩余时间；保留 GetRemaining 仅为了兼容旧调用。
--------------------------------------------------------------------------
function GreenGem.IsAttuned(inst)
	return IsAttuned(inst)
end

-- 把永久绿宝石状态施加到一把新生成的矛上（月台换矛 / 读档重建用）。
-- 只应在刚 SpawnPrefab、尚未加成的实体上调用；
-- 内部用 _greengem_bonus_applied 防止重复加位面伤害。
function GreenGem.Apply(inst, count)
	if not TheWorld.ismastersim or inst == nil or not inst:IsValid() then
		return
	end

	count = count or inst._greengem_count or 1
	inst._greengem_count = count
	MarkAttuned(inst)

	if not inst._greengem_bonus_applied then
		ApplyStacks(inst, count)
	end
end

function GreenGem.GetRemaining(inst)
	return 0
end

return GreenGem
