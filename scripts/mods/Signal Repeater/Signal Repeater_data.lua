local mod = get_mod("Signal Repeater")

mod.cue_group = {}
mod.group_teammate_default = {}
mod.group_pack = {}

local function breed_group(id, cues, teammate_default, pack_cull)
	local tq_default = teammate_default ~= false
	mod.group_teammate_default[id] = tq_default
	local sub_widgets = {
		{ setting_id = id .. "_volume", type = "numeric", default_value = 100, range = { 0, 200 }, title = "breed_volume", tooltip = "breed_volume_description" },
		{ setting_id = id .. "_teammate_skip", type = "checkbox", default_value = tq_default, title = "teammate_skip", tooltip = "teammate_skip_description" },
	}
	if pack_cull then
		mod.group_pack[id] = true
		sub_widgets[#sub_widgets + 1] = { setting_id = id .. "_pack_limit", type = "numeric", default_value = 4, range = { 1, 10 }, title = "pack_limit", tooltip = "pack_limit_description" }
	end
	for _, cue in ipairs(cues) do
		mod.cue_group[cue] = id
		sub_widgets[#sub_widgets + 1] = { setting_id = cue .. "_enabled", type = "checkbox", default_value = true, tooltip = "cue_enabled_tooltip" }
		sub_widgets[#sub_widgets + 1] = { setting_id = cue .. "_suppress", type = "checkbox", default_value = false, tooltip = "cue_suppress_tooltip" }
	end
	return { setting_id = id, type = "group", sub_widgets = sub_widgets }
end

local breed_blocks = {
	breed_group("grp_trapper", { "trapper_windup", "trapper_interrupted", "trapper_reload", "trapper_proximity", "trapper_footsteps", "trapper_laugh" }),
	breed_group("grp_hound", { "hound_leap", "hound_approach", "hound_growl", "hound_footsteps" }, nil, true),
	breed_group("grp_mutant", { "mutant_charge", "mutant_breath", "mutant_rattle", "mutant_footsteps" }, nil, true),
	breed_group("grp_poxburster", { "poxburster_beep", "poxburster_footsteps" }, false),
	breed_group("grp_spewer", { "spewer_approach", "spewer_vomit", "spewer_spew", "spewer_footsteps" }),
	breed_group("grp_flamer", { "flamer_tank", "flamer_aim", "flamer_ignite", "flamer_flame_dreg", "flamer_flame_scab", "dreg_flamer_footsteps", "scab_flamer_footsteps" }),
	breed_group("grp_bomber", { "bomber_throw", "bomber_footsteps" }),
	breed_group("grp_sniper", { "sniper_flash", "sniper_aim", "sniper_shot", "sniper_foley", "sniper_footsteps" }),
	breed_group("grp_plasma", { "plasma_charge" }),
	breed_group("grp_beast", { "beast_tongue", "beast_vomit", "beast_attack" }, false),
	breed_group("grp_spawn", { "spawn_leap", "spawn_attack" }, false),
	breed_group("grp_plague_ogryn", { "plague_charge" }, false),
	breed_group("grp_houndmaster", { "houndmaster_charge", "houndmaster_melee" }, false),
	breed_group("grp_daemonhost", { "daemonhost_aggro" }),
	breed_group("grp_reaper", { "reaper_vo_alerted", "reaper_vo_shooting", "reaper_ready", "reaper_fire", "reaper_melee", "reaper_footsteps" }),
	breed_group("grp_crusher", { "crusher_vo_alerted", "crusher_vo_assault", "crusher_special", "crusher_melee", "crusher_swing", "crusher_footsteps" }),
	breed_group("grp_bulwark", { "bulwark_ready", "bulwark_special", "bulwark_swing", "bulwark_melee", "bulwark_footsteps" }),
	breed_group("grp_mauler", { "mauler_special", "mauler_swing", "mauler_melee", "mauler_footsteps" }),
}

table.sort(breed_blocks, function(a, b)
	return mod:localize(a.setting_id) < mod:localize(b.setting_id)
end)

local breed_options = {
	{ text = "select_breed", value = "none", show_widgets = {} },
}

for i = 1, #breed_blocks do
	breed_options[i + 1] = {
		text = breed_blocks[i].setting_id,
		value = breed_blocks[i].setting_id,
		show_widgets = { i },
	}
end

if mod:get("enabled") ~= nil then
	mod:set("enabled", nil)
end

local stored_breed = mod:get("breed_selector")

if stored_breed ~= nil then
	local known = false

	for i = 1, #breed_options do
		if breed_options[i].value == stored_breed then
			known = true
			break
		end
	end

	if not known then
		mod:set("breed_selector", "none")
	end
end

return {
	name = mod:localize("mod_name"),
	description = mod:localize("mod_description"),
	is_togglable = true,
	options = {
		widgets = {
			{
				setting_id = "grp_options",
				type = "group",
				sub_widgets = {
					{ setting_id = "volume", type = "numeric", default_value = 100, range = { 0, 200 } },
					{ setting_id = "audible_range", type = "numeric", default_value = 100, range = { 25, 300 } },
					{ setting_id = "repeat_all", type = "button", button_text = "repeat_all_button", function_name = "toggle_repeat_all" },
					{ setting_id = "mute_all", type = "button", button_text = "mute_all_button", function_name = "toggle_mute_all" },
					{ setting_id = "sound_test", type = "checkbox", default_value = false },
					{ setting_id = "isolate_cues", type = "checkbox", default_value = false },
					{ setting_id = "disable_in_psykhanium", type = "checkbox", default_value = true },
					{ setting_id = "debug", type = "checkbox", default_value = false },
				},
			},

			{
				setting_id = "breed_selector",
				type = "dropdown",
				default_value = "none",
				options = breed_options,
				sub_widgets = breed_blocks,
			},
		},
	},
}
