local mod = get_mod("Signal Repeater")
local Debug = mod.cue_debug
local Curves = mod.curves

local MinionPerception = require("scripts/utilities/minion_perception")

local Unit = Unit
local ScriptUnit = ScriptUnit
local Managers = Managers
local Vector3 = Vector3
local math_random = math.random
local math_huge = math.huge
local pairs = pairs
local table_remove = table.remove
local table_sort = table.sort
local pcall = pcall
local tostring = tostring

local CuePlayer = {}

local active = {}

local ramps = {}

local glob_cache = {}

local FOLLOW_THROTTLE = 0.1
local TARGET_REFRESH = 0.5

local MIN_DISTANCE = 5

local DECAY = 0

CuePlayer.MIN_DISTANCE = MIN_DISTANCE
CuePlayer.DECAY = DECAY

local VOLUME_BOOST = 10

local function cue_volume(cue)
	return (mod.settings.volume() + VOLUME_BOOST) * (cue.gain or 1) * mod.settings.group_volume(cue.setting_id)
end

local function alerted_scale(cue, unit)
	if not cue.alerted_gain then return 1 end
	local blackboards = BLACKBOARDS
	local blackboard = blackboards and blackboards[unit]
	local perception = blackboard and blackboard.perception
	if perception and perception.aggro_state ~= "passive" then
		return cue.alerted_gain
	end
	return 1
end

local DEFAULT_RANGE = 60

local function cue_max_distance(cue)
	return (cue.range or DEFAULT_RANGE) * mod.settings.range_scale()
end

local function cue_min_distance(cue)
	return cue.min_distance or MIN_DISTANCE
end

local unit_alive = mod.units.alive

local function glob_list(pattern, key)
	local list = glob_cache[key]
	if not list then
		local ok, result = pcall(mod.simple_audio.glob, pattern)
		if ok and result then
			list = result:list()
		else
			list = {}
		end
		glob_cache[key] = list
	end
	return list
end

local function minion_speed(unit)
	local ok, locomotion = pcall(ScriptUnit.has_extension, unit, "locomotion_system")
	if not ok or not locomotion then
		return 0
	end
	local got, velocity = pcall(locomotion.current_velocity, locomotion)
	if not got or not velocity then
		return 0
	end
	return Vector3.length(velocity)
end

local function minion_gait(unit, gaits)
	local speed = minion_speed(unit)
	for i = 1, #gaits do
		if speed >= gaits[i][2] then
			return gaits[i][1]
		end
	end
	return gaits[#gaits][1]
end

local function resolve_surface(cue, audio, unit)
	local surfaces = mod.footstep_surfaces[audio.surfaces]
	if not surfaces then
		return nil
	end

	local ok, material = pcall(Unit.get_data, unit, "cache_material")
	if not ok then
		material = nil
	end

	if material and surfaces.silent[material] then
		return nil
	end

	local gait = minion_gait(unit, audio.gaits)
	local for_gait = surfaces[gait]
	local set = for_gait[material or "concrete"] or for_gait.concrete
	if not set then
		return nil
	end

	local key = cue.key .. "|" .. gait .. "|" .. set
	local list = glob_list(audio.base .. "/" .. gait .. "/" .. set .. "/*.ogg", key)
	local n = #list
	if n == 0 then
		return nil
	end
	return list[math_random(n)]
end

local function resolve_audio(cue, audio_override, cache_key, unit)
	local audio = audio_override or cue.audio
	if audio.kind == "file" then
		return audio.path
	end

	if audio.kind == "surface" then
		return resolve_surface(cue, audio, unit)
	end

	local list = glob_list(audio.pattern, cache_key or cue.key)
	local n = #list
	if n == 0 then
		return nil
	end
	return list[math_random(n)]
end

local function unit_position(unit)
	return Unit.world_position(unit, 1)
end

local function ramp_interval(params, distance)
	return Curves.interval_at(params.curve, distance)
end

local function listener_distance(unit)
	local pm = Managers.player
	if not pm then return nil end
	local player = pm:local_player_safe(1)
	if not player then return nil end
	local player_unit = player.player_unit
	if not unit_alive(player_unit) or not unit_alive(unit) then return nil end
	return Vector3.distance(unit_position(unit), unit_position(player_unit))
end

local OCCLUSION_LPF = 45
local OCCLUSION_VOLUME = 0.45

local function distance_filter(cue, distance, occluded)
	if cue.filters then
		return cue.filters
	end
	if not cue.lpf or not distance then
		return nil
	end

	local lpf = Curves.piecewise(cue.lpf, distance) + OCCLUSION_LPF * (occluded or 0)
	if lpf > 100 then
		lpf = 100
	end
	return Curves.lowpass_filter(lpf)
end

local function occlusion_volume(occluded)
	return 1 - (1 - OCCLUSION_VOLUME) * (occluded or 0)
end

local function stop_constant(ramp)
	if ramp.constant_id then
		mod.simple_audio.stop_file(ramp.constant_id)
		ramp.constant_id = nil
	end
end

local TICK_HISTORY = 8

local function remember_tick(ramp, play_id)
	local ids = ramp.tick_ids
	ids[#ids + 1] = play_id
	if #ids > TICK_HISTORY then
		table_remove(ids, 1)
	end
end

local function stop_ramp_sounds(ramp)
	stop_constant(ramp)

	local ids = ramp.tick_ids
	for i = 1, #ids do
		mod.simple_audio.stop_file(ids[i])
	end
	ramp.tick_ids = {}
end

local function target_unit_of(unit)
	local state = Managers.state
	if not state then return nil end
	local session_manager = state.game_session
	local unit_spawner = state.unit_spawner
	if not session_manager or not unit_spawner then return nil end

	local game_object_id = unit_spawner:game_object_id(unit)
	if not game_object_id then return nil end

	local ok, target = pcall(MinionPerception.target_unit, session_manager:game_session(), game_object_id)
	if ok and unit_alive(target) then
		return target
	end
	return nil
end

local function local_player_position()
	local pm = Managers.player
	if not pm then return nil end
	local player = pm:local_player_safe(1)
	if not player then return nil end
	local player_unit = player.player_unit
	if not unit_alive(player_unit) then return nil end
	return unit_position(player_unit)
end

local function apply_position(entry)
	local alive = unit_alive(entry.unit)

	if alive then
		local ok, pos = pcall(unit_position, entry.unit)
		if ok and pos then
			entry.last_x, entry.last_y, entry.last_z = Vector3.x(pos), Vector3.y(pos), Vector3.z(pos)
		end
	end

	local target
	if alive then
		target = entry.unit
	elseif entry.last_x then
		target = Vector3(entry.last_x, entry.last_y, entry.last_z)
	else
		return
	end

	local min_d, max_d = cue_min_distance(entry.cue), cue_max_distance(entry.cue)
	for i = 1, #entry.play_ids do
		mod.simple_audio.set_position(entry.play_ids[i], target, DECAY, min_d, max_d)
	end
end

local function stop_entry(entry)
	local ids = entry and entry.play_ids

	if not ids then
		return
	end

	for i = 1, #ids do
		mod.simple_audio.stop_file(ids[i])
	end
end

local fading = {}

local function begin_fade(entry)
	entry.fading = true
	entry.fade_elapsed = 0
	fading[#fading + 1] = entry
end

local function fade_position(entry, remaining)
	local listener = local_player_position()
	if not listener then return nil end

	local source
	if unit_alive(entry.unit) then
		source = unit_position(entry.unit)
		entry.last_x, entry.last_y, entry.last_z = Vector3.x(source), Vector3.y(source), Vector3.z(source)
	elseif entry.last_x then
		source = Vector3(entry.last_x, entry.last_y, entry.last_z)
	else
		return nil
	end

	local min_d, max_d = cue_min_distance(entry.cue), cue_max_distance(entry.cue)
	local offset = source - listener
	local distance = Vector3.length(offset)
	local direction = distance > 0.01 and offset / distance or Vector3.up()

	local level = 1
	if distance > min_d then
		level = 1 - (distance - min_d) / (max_d - min_d)
	end
	if level < 0 then level = 0 end

	local faded_distance = min_d + (1 - level * remaining) * (max_d - min_d)
	return listener + direction * faded_distance, min_d, max_d
end

local function update_fades(dt)
	for i = #fading, 1, -1 do
		local entry = fading[i]
		entry.fade_elapsed = entry.fade_elapsed + dt

		local remaining = 1 - entry.fade_elapsed / entry.cue.fade_out
		local position, min_d, max_d
		if remaining > 0 then
			position, min_d, max_d = fade_position(entry, remaining)
		end

		if position then
			for j = 1, #entry.play_ids do
				mod.simple_audio.set_position(entry.play_ids[j], position, DECAY, min_d, max_d)
			end
		else
			stop_entry(entry)
			table_remove(fading, i)
		end
	end
end

local overlap_seq = 0
local clock = 0
local prune_clock = 0
local last_played = {}

local PRUNE_INTERVAL = 10
local PRUNE_AGE = 30

local function special_enemies()
	local side_system = Managers.state and Managers.state.side
	local pm = Managers.player
	if not side_system or not pm then return nil end
	local player = pm:local_player_safe(1)
	local player_unit = player and player.player_unit
	if not player_unit then return nil end
	local side = side_system.side_by_unit[player_unit]
	if not side then return nil end
	return side:alive_units_by_tag("enemy", "special"), player_unit
end

local function local_player_unit()
	local pm = Managers.player
	local local_player = pm and pm:local_player_safe(1)
	return local_player and local_player.player_unit, pm
end

local function is_teammate_target(target)
	if not target then return false end
	local local_unit, pm = local_player_unit()
	if not pm or target == local_unit then return false end
	return pm:player_by_unit(target) ~= nil
end

local function skip_for_teammate(cue, unit)
	if not mod.settings.teammate_skip(cue.setting_id) then return false end
	return is_teammate_target(target_unit_of(unit))
end

local function targets_local_player(unit)
	local target = target_unit_of(unit)
	if not target then return false end
	local local_unit = local_player_unit()
	return local_unit ~= nil and target == local_unit
end

local OCCLUSION_TTL = 0.15
local occlusion_cache = {}

local function occlusion_for(unit)
	local cached = occlusion_cache[unit]
	if cached and clock - cached.at < OCCLUSION_TTL then
		return cached.value
	end
	local value = mod.occlusion.fraction(unit)
	occlusion_cache[unit] = { value = value, at = clock }
	return value
end

local PACK_TTL = 0.5
local pack_sets = {}
local group_breeds_cache

local function group_breeds(group)
	if not group_breeds_cache then
		group_breeds_cache = {}
		for _, cue in ipairs(mod.catalog) do
			local cue_group = mod.cue_group and mod.cue_group[cue.setting_id]
			local breeds = cue.hook and cue.hook.breeds
			if cue_group and breeds then
				local set = group_breeds_cache[cue_group]
				if not set then
					set = {}
					group_breeds_cache[cue_group] = set
				end
				for i = 1, #breeds do
					set[breeds[i]] = true
				end
			end
		end
	end
	return group_breeds_cache[group]
end

local function pack_active_set(group, breeds, limit)
	local cached = pack_sets[group]
	if cached and cached.limit == limit and clock - cached.at < PACK_TTL then
		return cached.set
	end

	local set = {}
	local specials, player_unit = special_enemies()
	local player_pos = local_player_position()
	if specials and player_unit and player_pos then
		local candidates = {}
		for i = 1, specials.size do
			local other = specials[i]
			if unit_alive(other)
				and breeds[mod.units.breed_name(other)]
				and target_unit_of(other) == player_unit
			then
				candidates[#candidates + 1] = {
					unit = other,
					distance = Vector3.distance(unit_position(other), player_pos),
				}
			end
		end
		table_sort(candidates, function(a, b) return a.distance < b.distance end)
		for i = 1, limit do
			local candidate = candidates[i]
			if not candidate then break end
			set[candidate.unit] = true
		end
	end

	pack_sets[group] = { set = set, at = clock, limit = limit }
	return set
end

local function pack_culled(cue, unit)
	local limit = mod.settings.pack_limit(cue.setting_id)
	if not limit then return false end
	if not targets_local_player(unit) then return false end
	local group = mod.cue_group and mod.cue_group[cue.setting_id]
	if not group then return false end
	local breeds = group_breeds(group)
	if not breeds then return false end
	return not pack_active_set(group, breeds, limit)[unit]
end

function CuePlayer.silenced_by_targeting(cue, unit)
	if not unit or not unit_alive(unit) then return false end
	return skip_for_teammate(cue, unit) or pack_culled(cue, unit)
end

function CuePlayer.play(cue, unit, explicit_path)
	if not unit_alive(unit) then return end

	if cue.min_interval then
		local rate_key = cue.key .. "|" .. tostring(unit)
		local last = last_played[rate_key]
		if last and clock - last < cue.min_interval then return end
		last_played[rate_key] = clock
	end

	if skip_for_teammate(cue, unit) then return end
	if pack_culled(cue, unit) then return end

	local key
	if cue.overlap then
		overlap_seq = overlap_seq + 1
		key = cue.key .. "|" .. tostring(unit) .. "|" .. overlap_seq
	else
		key = cue.key .. "|" .. tostring(unit)
		if active[key] then return end
	end

	local layers = explicit_path and { false } or (cue.layers or { cue.audio })
	local entry = { unit = unit, cue = cue, elapsed = 0, throttle = 0, play_ids = {} }
	local first_path
	local play_distance = listener_distance(unit)
	local play_occluded

	for i = 1, #layers do
		local path = explicit_path or resolve_audio(cue, layers[i], cue.key .. "|L" .. i, unit)
		if path then
			first_path = first_path or path

			if not play_occluded then
				play_occluded = occlusion_for(unit)
			end

			local settings = {
				audio_type = mod.settings.audio_type(),
				volume = cue_volume(cue) * occlusion_volume(play_occluded) * alerted_scale(cue, unit),
				loop = cue.mode == "loop" or nil,
				filters = distance_filter(cue, play_distance, play_occluded),
			}

			if i == 1 then
				settings.on_update = function(play_id, dt)
					if entry.fading then return end
					if not unit_alive(entry.unit) then
						if not entry.detached then
							entry.detached = true
							apply_position(entry)
						end
						return
					end
					entry.throttle = entry.throttle + dt
					if entry.throttle >= FOLLOW_THROTTLE then
						entry.throttle = 0
						apply_position(entry)
					end
				end
				settings.on_finished = function()
					if active[key] == entry then
						active[key] = nil
					end
				end
			end

			local id = mod.simple_audio.play_file(
				path, settings, unit, DECAY, cue_min_distance(cue), cue_max_distance(cue)
			)
			if id then
				entry.play_ids[#entry.play_ids + 1] = id
			end
		end
	end

	if not entry.play_ids[1] then return end

	active[key] = entry
	apply_position(entry)

	if mod.settings.debug() then
		local player_pos = local_player_position()
		Debug.played(cue, first_path, player_pos and Vector3.distance(unit_position(unit), player_pos) or nil)
	end

	return true
end

function CuePlayer.play_at(cue, position)
	if not position then return false end

	local path = resolve_audio(cue, cue.audio, cue.key)
	if not path then return false end

	local player_pos = local_player_position()
	local play_distance = player_pos and Vector3.distance(position, player_pos) or nil
	local play_occluded = mod.occlusion.fraction_at(position)

	local settings = {
		audio_type = mod.settings.audio_type(),
		volume = cue_volume(cue) * occlusion_volume(play_occluded),
		filters = distance_filter(cue, play_distance, play_occluded),
	}

	local id = mod.simple_audio.play_file(
		path, settings, position, DECAY, cue_min_distance(cue), cue_max_distance(cue)
	)
	return id ~= nil
end

function CuePlayer.start_ramp(cue, unit)
	if not unit or not Unit.alive(unit) then return end
	local key = cue.key .. "|" .. tostring(unit)
	if ramps[key] then return end
	ramps[key] = {
		cue = cue,
		unit = unit,
		timer = math_huge,
		target_timer = math_huge,
		follow_timer = 0,
		tick_ids = {},
	}
	Debug.ramp(cue, "started")
end

function CuePlayer.stop_unit(cue, unit)
	if not unit or not cue or not cue.key then return end
	local key = cue.key .. "|" .. tostring(unit)

	if cue.overlap then
		for k, entry in pairs(active) do
			if entry.cue == cue and entry.unit == unit then
				stop_entry(entry)
				active[k] = nil
				Debug.stopped(cue, "stop event")
			end
		end
	else
		local entry = active[key]
		if entry then
			if cue.fade_out then
				begin_fade(entry)
			else
				stop_entry(entry)
			end
			active[key] = nil
			Debug.stopped(cue, "stop event")
		end
	end

	local ramp = ramps[key]
	if ramp then
		stop_ramp_sounds(ramp)
		ramps[key] = nil
		Debug.ramp(cue, "ended")
	end
end

function CuePlayer.stop_all()
	for key, entry in pairs(active) do
		stop_entry(entry)
		active[key] = nil
	end
	for key, ramp in pairs(ramps) do
		stop_ramp_sounds(ramp)
		ramps[key] = nil
	end
	for i = #fading, 1, -1 do
		stop_entry(fading[i])
		fading[i] = nil
	end
end

function CuePlayer.update(dt)
	local enabled = mod.settings.active()

	clock = clock + dt
	update_fades(dt)
	if clock - prune_clock >= PRUNE_INTERVAL then
		prune_clock = clock
		for rate_key, when in pairs(last_played) do
			if clock - when > PRUNE_AGE then
				last_played[rate_key] = nil
			end
		end
		for cached_unit, entry in pairs(occlusion_cache) do
			if clock - entry.at > PRUNE_AGE then
				occlusion_cache[cached_unit] = nil
			end
		end
	end

	for key, entry in pairs(active) do
		entry.elapsed = entry.elapsed + dt
		local cue = entry.cue
		local expired = cue.max_duration and entry.elapsed >= cue.max_duration
		local turned_off = not enabled or not mod.settings.cue_enabled(cue.setting_id)
		if (not unit_alive(entry.unit)) or expired or turned_off then
			stop_entry(entry)
			active[key] = nil
			Debug.stopped(cue, expired and "max_duration" or (turned_off and "disabled" or "unit dead"))
		end
	end

	local player_pos, player_pos_done = nil, false
	for key, ramp in pairs(ramps) do
		local unit = ramp.unit
		local cue = ramp.cue

		if not unit_alive(unit) then
			stop_ramp_sounds(ramp)
			ramps[key] = nil
			Debug.ramp(cue, "ended")
		elseif not enabled or not mod.settings.cue_enabled(cue.setting_id) then
			stop_ramp_sounds(ramp)
		else
			if not player_pos_done then
				player_pos = local_player_position()
				player_pos_done = true
			end

			ramp.target_timer = ramp.target_timer + dt
			if ramp.target_timer >= TARGET_REFRESH then
				ramp.target_timer = 0
				ramp.target = target_unit_of(unit)
			end
			if ramp.target and not unit_alive(ramp.target) then
				ramp.target = nil
			end

			local muted = mod.settings.teammate_skip(cue.setting_id) and is_teammate_target(ramp.target)
			if muted then
				stop_ramp_sounds(ramp)
			end

			local emitter_pos = unit_position(unit)
			local reference_pos = ramp.target and unit_position(ramp.target) or player_pos

			if reference_pos and not muted then
				local params = cue.ramp
				local d = Vector3.distance(emitter_pos, reference_pos)
				local ramp_distance = player_pos and Vector3.distance(emitter_pos, player_pos) or nil
				local ramp_occluded = occlusion_for(unit)
				local constant = params.constant

				if constant and d <= constant.distance then
					if not ramp.constant_id then
						ramp.constant_id = mod.simple_audio.play_file(
							constant.path,
							{
								audio_type = mod.settings.audio_type(),
								volume = cue_volume(cue),
								loop = true,
								filters = distance_filter(cue, ramp_distance, ramp_occluded),
							},
							unit, DECAY, cue_min_distance(cue), cue_max_distance(cue)
						)
						ramp.follow_timer = 0
					elseif ramp.constant_id then
						ramp.follow_timer = ramp.follow_timer + dt
						if ramp.follow_timer >= FOLLOW_THROTTLE then
							ramp.follow_timer = 0
							mod.simple_audio.set_position(ramp.constant_id, unit, DECAY, cue_min_distance(cue), cue_max_distance(cue))
						end
					end
				else
					stop_constant(ramp)

					ramp.timer = ramp.timer + dt
					if ramp.timer >= ramp_interval(params, d) then
						ramp.timer = 0
						local path = resolve_audio(cue)
						if path then
							local tick_id = mod.simple_audio.play_file(
								path,
								{
									audio_type = mod.settings.audio_type(),
									volume = cue_volume(cue) * occlusion_volume(ramp_occluded),
									filters = distance_filter(cue, ramp_distance, ramp_occluded),
								},
								unit, DECAY, cue_min_distance(cue), cue_max_distance(cue)
							)
							if tick_id then
								remember_tick(ramp, tick_id)
							end
						end
					end
				end
			end
		end
	end
end

return CuePlayer
