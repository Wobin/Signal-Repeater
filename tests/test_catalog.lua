-- standalone luajit test: catalog integrity. Catches the class of bug that is INVISIBLE at
-- runtime -- a cue that silently never fires, or plays nothing -- without needing the game.
local fake_store = { enabled = true, breed_selector = "grp_retired_enemy" }
local fake_mod = {
	localize = function(_, k) return k end,
	get = function(_, id) return fake_store[id] end,
	set = function(_, id, value) fake_store[id] = value end,
}
_G.get_mod = function() return fake_mod end

local ROOT = "mods/Signal Repeater/scripts/mods/Signal Repeater/"
local Catalog = dofile(ROOT .. "cues/CueCatalog.lua")
local Surfaces = dofile(ROOT .. "cues/FootstepSurfaces.lua")
local Data = dofile(ROOT .. "Signal Repeater_data.lua")
local Loc = dofile(ROOT .. "Signal Repeater_localization.lua")

local KINDS = {
	effect_template = true, sound_event = true, inventory = true, breed_spawn = true,
	vo_event = true, utility = true, rpc_wwise = true, template_event = true,
}

local function exists(path)
	local f = io.open(path, "rb")
	if f then f:close() return true end
	return false
end

-- List the .ogg files in the folder of a "mods/..." pattern (cmd.exe, so `dir /b`).
local function glob_names(dir)
	local win = dir:gsub("/", "\\")
	local names = {}
	local p = io.popen('dir /b "' .. win .. '" 2>nul')
	if not p then return names end
	for line in p:lines() do
		if line:match("%.ogg$") then names[#names + 1] = line end
	end
	p:close()
	return names
end

local function glob_count(pattern)
	return #glob_names(pattern:match("^(.*)/[^/]*$"))
end

assert(#Catalog == 65, "expected 65 cues, got " .. #Catalog)

local seen_keys = {}
for _, cue in ipairs(Catalog) do
	local key = cue.key
	assert(key and key ~= "", "cue missing key")
	assert(not seen_keys[key], "duplicate cue key: " .. key)
	seen_keys[key] = true

	assert(cue.setting_id, key .. ": missing setting_id")
	assert(KINDS[cue.hook.kind], key .. ": unknown hook kind " .. tostring(cue.hook.kind))

	-- Every Wwise event string must be a FULL resource path. The trapper cue silently never
	-- fired for hours because it was keyed on the bare event name. VO cues are the exception:
	-- they key on a dialogue `loc_` line prefix, not a wwise event path.
	local is_vo = cue.hook.kind == "vo_event"
	local function check_event(ev, what)
		if is_vo then
			assert(ev:match("^loc_"), key .. ": " .. what .. " is not a loc_ key: " .. ev)
		else
			assert(ev:match("^%^?wwise/events/"), key .. ": " .. what .. " is not a full wwise path: " .. ev)
		end
	end
	if is_vo then
		assert(cue.hook.loc_prefix, key .. ": vo_event without a loc_prefix")
		check_event(cue.hook.loc_prefix, "hook.loc_prefix")
	end
	if cue.hook.event then check_event(cue.hook.event, "hook.event") end
	if cue.hook.stop_event then check_event(cue.hook.stop_event, "hook.stop_event") end
	if cue.hook.pattern then check_event(cue.hook.pattern, "hook.pattern") end
	if cue.hook.events then
		for _, ev in ipairs(cue.hook.events) do check_event(ev, "hook.events entry") end
	end
	for _, ev in ipairs(cue.suppress_events or {}) do check_event(ev, "suppress_events entry") end

	-- Audio must actually exist on disk, or the cue is a silent no-op.
	local function check_audio(audio, what)
		if audio.kind == "file" then
			assert(exists(audio.path), key .. ": " .. what .. " file missing: " .. audio.path)
		elseif audio.kind == "vo" then
			-- A VO cue plays the EXACT line the game chose, by filename. So the directory must
			-- hold files named for the loc keys, and every one must belong to this cue's prefix.
			local n = glob_count(audio.dir .. "/x")
			assert(n > 0, key .. ": vo dir holds no lines: " .. audio.dir)
			for _, name in ipairs(glob_names(audio.dir)) do
				assert(name:find(cue.hook.loc_prefix, 1, true) == 1,
					key .. ": vo dir holds a line from another cue: " .. name)
			end
		elseif audio.kind == "surface" then
			-- The game picks footstep audio through a Wwise switch on `surface_material`, per gait.
			-- We mirror that switch, so every material the bank gives audio for must resolve to a
			-- populated folder, or the enemy goes silent on that floor.
			local surfaces = Surfaces[audio.surfaces]
			assert(surfaces, key .. ": no surface table named " .. tostring(audio.surfaces))

			-- Every gait the cue can infer must be one the bank actually shipped audio for, and the
			-- thresholds must descend -- the resolver takes the first match, so an out-of-order
			-- entry would shadow every gait below it.
			local previous
			for _, entry in ipairs(audio.gaits) do
				local gait, min_speed = entry[1], entry[2]
				assert(surfaces[gait], key .. ": gait '" .. gait .. "' has no table in " .. audio.surfaces)
				assert(previous == nil or min_speed < previous,
					key .. ": gait thresholds are not in descending order at '" .. gait .. "'")
				previous = min_speed
			end
			assert(previous == 0, key .. ": slowest gait must have a threshold of 0, got " .. tostring(previous))
			for gait in pairs(surfaces) do
				if gait ~= "silent" then
					local reachable = false
					for _, entry in ipairs(audio.gaits) do
						if entry[1] == gait then reachable = true end
					end
					assert(reachable, key .. ": bank has gait '" .. gait .. "' the cue can never select")
				end
			end

			for gait, for_gait in pairs(surfaces) do
				if gait ~= "silent" then
					for material, set in pairs(for_gait) do
						assert(not surfaces.silent[material],
							key .. ": " .. material .. " is both mapped and silent")
						local dir = audio.base .. "/" .. gait .. "/" .. set
						assert(glob_count(dir .. "/x") > 0,
							key .. ": no audio for " .. gait .. "/" .. material .. " -> " .. dir)
					end
				end
			end
		else
			assert(glob_count(audio.pattern) > 0, key .. ": " .. what .. " glob matches nothing: " .. audio.pattern)
		end
	end
	-- A cue has either a single audio source, or `layers` played simultaneously (the plasma
	-- event fires two actions at once: a charge tone plus an overlay).
	assert(cue.audio or cue.layers, key .. ": has neither audio nor layers")
	assert(not (cue.audio and cue.layers), key .. ": has both audio and layers")
	if cue.audio then
		check_audio(cue.audio, "audio")
	else
		assert(#cue.layers >= 2, key .. ": layers needs at least 2 entries")
		for i, layer in ipairs(cue.layers) do
			check_audio(layer, "layer " .. i)
		end
	end
	if cue.ramp and cue.ramp.constant then
		assert(exists(cue.ramp.constant.path), key .. ": constant loop missing: " .. cue.ramp.constant.path)
	end

	-- Every cue needs its options labels, or it is unreachable in the UI.
	for _, suffix in ipairs({ "_enabled", "_suppress" }) do
		assert(Loc[cue.setting_id .. suffix], key .. ": missing localization for " .. cue.setting_id .. suffix)
	end

	-- Every cue's range is the attenuation radius extracted from the game's own soundbank, so a cue
	-- carries exactly as far as the game carries it. The audible_range setting scales all of them.
	-- A missing range would silently fall back to a default and misrepresent that enemy's reach.
	assert(type(cue.range) == "number" and cue.range > 0,
		key .. ": missing range (must be the game's attenuation radius, in metres)")
	assert(cue.max_distance == nil,
		key .. ": max_distance is obsolete, use range (the game's own radius)")
	if cue.min_distance then
		assert(cue.min_distance < cue.range,
			key .. ": min_distance (" .. cue.min_distance .. ") is not inside range (" .. cue.range .. ")")
	end

	-- A ramped cue needs a curve; a non-ramped one must not carry ramp settings by accident.
	if cue.mode == "ramped_tick" then
		assert(cue.ramp and cue.ramp.curve, key .. ": ramped_tick without a curve")
	else
		assert(cue.ramp == nil, key .. ": non-ramped cue carries a ramp table")
	end

	assert(cue.crowd_gain == nil,
		key .. ": crowd_gain is obsolete, the pack_limit cull replaced it")
end

-- CueHooks dispatches effect_template / inventory / breed_spawn cues through single-slot lookup
-- tables, so two cues claiming the same key means the second silently REPLACES the first. Shared
-- wwise EVENTS are fine (HookRegistry fans one hook_sound out over a list of cues), which is why
-- only these three kinds are checked. Without this, four footstep cues were silently dead.
local claimed = {}
local function claim(what, key, cue_key)
	local slot = what .. "|" .. tostring(key)
	assert(not claimed[slot], "two cues claim the same " .. what .. " '" .. tostring(key) .. "': "
		.. tostring(claimed[slot]) .. " and " .. cue_key)
	claimed[slot] = cue_key
end
for _, cue in ipairs(Catalog) do
	local hook = cue.hook
	if hook.kind == "breed_spawn" then
		claim("breed_spawn breed", hook.breed, cue.key)
	elseif hook.kind == "inventory" then
		for _, ev in ipairs(hook.events) do claim("inventory event", ev, cue.key) end
	elseif hook.kind == "effect_template" then
		if hook.template then claim("effect template", hook.template, cue.key) end
		for _, name in ipairs(hook.templates or {}) do claim("effect template", name, cue.key) end
	end
end

-- suppress_events is only consumed by Suppression.lua, which skips sound_event and vo_event cues
-- (they derive their mute list from the hook itself). Declaring it on those kinds is dead data that
-- reads as authoritative and does nothing.
for _, cue in ipairs(Catalog) do
	if cue.hook.kind == "template_event" then
		assert(cue.hook.template, cue.key .. ": template_event without a template to take the unit from")
		assert(cue.hook.event, cue.key .. ": template_event without an event to fire on")
	end
	if cue.hook.kind == "sound_event" or cue.hook.kind == "vo_event" or cue.hook.kind == "template_event" then
		assert(cue.suppress_events == nil, cue.key .. ": " .. cue.hook.kind ..
			" cues must not declare suppress_events (never read; suppression comes from the hook)")
	end
end

-- Options layout
local real_cue = {}
for _, cue in ipairs(Catalog) do real_cue[cue.setting_id] = true end

-- Mod-wide settings
local GLOBALS = {
	volume = true, audible_range = true, repeat_all = true,
	mute_all = true, sound_test = true, isolate_cues = true, debug = true,
	disable_in_psykhanium = true,
}

assert(Data.is_togglable == true, "the mod must be togglable: DMF's toggle is the master switch")
assert(fake_store.enabled == nil, "the retired `enabled` setting was not cleared on load")
assert(fake_store.breed_selector == "none", "a stored enemy selection that no longer exists was not reset")

local options_group, selector
for _, w in ipairs(Data.options.widgets) do
	if w.setting_id == "grp_options" then
		assert(w.type == "group", "grp_options is not a group")
		options_group = w
	elseif w.setting_id == "breed_selector" then
		assert(w.type == "dropdown", "breed_selector is not a dropdown")
		selector = w
	else
		error("unexpected top-level widget: " .. tostring(w.setting_id))
	end
end
assert(options_group, "no Options group")
assert(selector, "no enemy dropdown")
assert(Loc.grp_options, "missing localization for options group grp_options")
assert(Loc.breed_selector, "missing localization for the enemy dropdown")

local seen_widget, seen_global, group_settings = {}, {}, {}

assert(#options_group.sub_widgets > 0, "grp_options: empty options group")
for _, sw in ipairs(options_group.sub_widgets) do
	local id = sw.setting_id
	assert(GLOBALS[id], "grp_options: widget for a setting nothing reads: " .. tostring(id))
	assert(not seen_global[id], "duplicate widget: " .. id)
	assert(Loc[id], "missing localization for widget " .. id)
	seen_global[id] = true
end

local enemy_groups = selector.sub_widgets
local n_groups = #enemy_groups
assert(n_groups > 0, "the enemy dropdown has no groups")
assert(#selector.options == n_groups + 1, "the enemy dropdown needs one option per group plus the empty one")
assert(selector.default_value == "none", "the enemy dropdown must default to nothing selected")

local empty_option = selector.options[1]
assert(empty_option.value == "none" and #empty_option.show_widgets == 0, "option 1 must be the empty selection")
assert(Loc[empty_option.text], "missing localization for the empty selection: " .. tostring(empty_option.text))

local seen_group = {}
for i, w in ipairs(enemy_groups) do
	assert(w.type == "group", "enemy dropdown sub-widget is not a group: " .. tostring(w.setting_id))
	assert(not seen_group[w.setting_id], "duplicate enemy group: " .. w.setting_id)
	seen_group[w.setting_id] = true
	assert(Loc[w.setting_id], "missing localization for options group " .. w.setting_id)
	assert(w.sub_widgets and #w.sub_widgets > 0, w.setting_id .. ": empty options group")

	local option = selector.options[i + 1]
	assert(option.value == w.setting_id and option.text == w.setting_id,
		"enemy dropdown option " .. (i + 1) .. " does not name group " .. w.setting_id)
	assert(#option.show_widgets == 1 and option.show_widgets[1] == i,
		"enemy dropdown option for " .. w.setting_id .. " does not show its own group")

	for _, sw in ipairs(w.sub_widgets) do
		local id = sw.setting_id
		assert(not seen_widget[id] and not seen_global[id], "duplicate widget: " .. id)

		if id == w.setting_id .. "_volume" or id == w.setting_id .. "_teammate_skip"
			or id == w.setting_id .. "_pack_limit" then
			-- per-breed group setting: shares one localized title across all groups
			assert(sw.title and Loc[sw.title],
				w.setting_id .. ": group setting " .. id .. " has no shared title loc: " .. tostring(sw.title))
			group_settings[id] = true
			seen_widget[id] = true
		else
			assert(Loc[id], "missing localization for widget " .. id)
			local cue_id = id:gsub("_enabled$", ""):gsub("_suppress$", "")
			assert(real_cue[cue_id], w.setting_id .. ": widget for a cue that does not exist: " .. id)
			assert(fake_mod.cue_group[cue_id] == w.setting_id,
				w.setting_id .. ": cue " .. cue_id .. " is not registered to this group")
			seen_widget[id] = true
		end
	end
end

-- Every enemy group must carry both a volume slider and a teammate-skip toggle.
for _, w in ipairs(enemy_groups) do
	assert(group_settings[w.setting_id .. "_volume"], w.setting_id .. ": missing per-breed volume slider")
	assert(group_settings[w.setting_id .. "_teammate_skip"], w.setting_id .. ": missing per-breed teammate-skip toggle")
end

-- The pack cull is only meaningful for breeds that arrive in packs; every cue it can gate must
-- resolve back to a group that actually carries the slider.
local PACK_GROUPS = { grp_hound = true, grp_mutant = true }
for _, w in ipairs(enemy_groups) do
	local has_pack = group_settings[w.setting_id .. "_pack_limit"] or false
	assert(has_pack == (PACK_GROUPS[w.setting_id] or false),
		w.setting_id .. ": pack_limit slider presence does not match the pack-breed list")
	assert((fake_mod.group_pack[w.setting_id] or false) == has_pack,
		w.setting_id .. ": group_pack registration does not match its pack_limit slider")
end

-- The cull pools every variant of a breed under one limit (6 hounds means 6, not 6 of each), which
-- it does by unioning hook.breeds across the group. A group whose cues declare no breeds would
-- resolve to an empty set and the cull would silently never apply.
for group in pairs(PACK_GROUPS) do
	local breeds, n = {}, 0
	for _, cue in ipairs(Catalog) do
		if fake_mod.cue_group[cue.setting_id] == group and cue.hook and cue.hook.breeds then
			for _, breed in ipairs(cue.hook.breeds) do
				if not breeds[breed] then
					breeds[breed] = true
					n = n + 1
				end
			end
		end
	end
	assert(n > 0, group .. ": pack cull has no breeds to pool (no cue in the group declares hook.breeds)")
end

for id in pairs(GLOBALS) do
	assert(seen_global[id], "mod-wide setting '" .. id .. "' has no widget (unreachable in the UI)")
end

for _, cue in ipairs(Catalog) do
	for _, suffix in ipairs({ "_enabled", "_suppress" }) do
		assert(seen_widget[cue.setting_id .. suffix],
			cue.key .. ": no options widget for " .. cue.setting_id .. suffix .. " (unreachable in the UI)")
	end
end

print("test_catalog OK (" .. #Catalog .. " cues in " .. n_groups ..
	" enemy groups + Options, audio present, events well-formed, UI wired)")
