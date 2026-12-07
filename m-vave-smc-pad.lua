--[[koala-controller
{
	-- Three USB port pairs: "SMC-PAD-Master" carries the pads, buttons and
	-- knobs; the configuration SysEx that lets the pads take colours is only
	-- answered on "SMC-PAD-Private", which takes the colour notes too. The
	-- third (Mackie) is left alone. The device repeats every pad, button and
	-- knob on Private, so that port is off by default as an ordinary input;
	-- the script still hears it.
	-- "SMC-PAD-" with the hyphen: the SMC-PAD Pocket ("SMC-PAD Pocket-Master")
	-- is another device with a script of its own.
	{
		match = "SMC-PAD-",
		port = "SMC-PAD-Master",
		alsoListen = "SMC-PAD-Private",
		outPort = "SMC-PAD-Private",
	},
	-- Over Bluetooth: one port, "SMC-PAD Bluetooth", which doesn't answer
	-- the configuration SysEx. The script notices and runs without colours:
	-- pads and buttons only.
	{ match = "SMC-PAD Bluetooth" },
}
]]

-- M-VAVE SMC-PAD controller script for Koala (stock firmware, seen on 004 and 005).
--
-- The device has three USB ports. Its pads, buttons and knobs talk on
-- "SMC-PAD-Master"; the configuration SysEx is only answered on
-- "SMC-PAD-Private", which also takes the notes that colour the pads. So
-- Koala listens to Master (the pads are real notes, routed on the audio thread
-- through padMap), sends everything to Private and hears the replies there.
--
-- Pad colours. A pad only takes a colour over MIDI once its record in the
-- device's current preset has an "LED feedback note"; after that a Note On
-- with that note picks one of 71 fixed colours by velocity (0 = off). The
-- factory presets have no feedback notes, so on connect we:
--   1. read the globals: which preset, pad bank, octave and transpose are
--      current, which says which 16 of the preset's 128 pad records are under
--      the pads
--   2. read those 16 records: what note each pad sends (-> padMap)
--   3. write them back with feedback note = record number, in one write
-- All of it in the device's RAM only: nothing is saved to its flash, and
-- closing() puts the records back as they were. tick() re-reads the globals
-- once a second, because the device's own bank / octave / preset buttons move
-- the window and it doesn't say so.
--
-- Over Bluetooth the device is one port and doesn't answer the SysEx at all, so
-- none of that can happen: after two tries the script gives up on colours and
-- runs "blind", with the factory notes (36..51, and 52..67 for pad bank B) on
-- the pads and the buttons as usual. It asks again now and then.
--
-- What it does:
--   pads        one Koala bank in the pads' colours (the nearest of the 71),
--               white while sounding, off when empty (red on the SAMPLE page
--               when MIDI can record pads). In KEYS: sixteen semitones
--               from C, C white, naturals in the pad's colour, sharps grey.
--   CC 25 / 26  previous / next Koala bank        (channel 1, the five buttons
--   CC 27 / 28  play / stop                        as the factory presets send them)
--   CC 29       record
--   the knobs   (CC 30..45) are left to the user: they aren't in `ownedCCs`,
--               so Koala's MIDI learn sees them like any other controller's

local smc = {}

smc.name = "M-VAVE SMC-PAD"

-------------------------------------------------------------------------------
-- device numbers
-------------------------------------------------------------------------------

local CMD_WRITE = 0x22
local CMD_READ = 0x23
local CMD_STATUS = 0x00 -- what a write is answered with

local STORE_GLOBALS = 4
local STORE_PRESETS = 5

local PRESET_SIZE = 3539
local PADS_AT = 211      -- pad records start here within a preset
local RECORD_SIZE = 26
local REC_NOTE = 2       -- offsets within a pad record
local REC_FEEDBACK = 8
local NO_FEEDBACK = 0xFF

local CC_PREV_BANK, CC_NEXT_BANK = 25, 26
local CC_PLAY, CC_STOP, CC_RECORD = 27, 28, 29

-- the CCs this script handles. Every other CC the device sends (its knobs) is
-- the user's to map in Koala's MIDI settings.
smc.ownedCCs = { CC_PREV_BANK, CC_NEXT_BANK, CC_PLAY, CC_STOP, CC_RECORD }

local PLAY = "/sequencer/play/toggle"
local RECORD = "/sequencer/record/toggle"

-- the 71 colours a velocity picks (each channel 0..90)
local PALETTE = {
	{ 90, 57, 14 }, { 90, 67, 17 }, { 90, 88, 45 }, { 69, 90, 0 }, { 9, 90, 15 }, { 13, 90, 59 },
	{ 32, 90, 81 }, { 49, 69, 90 }, { 33, 51, 90 }, { 51, 59, 90 }, { 85, 42, 90 }, { 90, 32, 63 },
	{ 90, 90, 90 }, { 90, 19, 19 }, { 90, 38, 1 }, { 90, 67, 44 }, { 90, 84, 18 }, { 48, 90, 36 },
	{ 28, 90, 0 }, { 0, 90, 81 }, { 8, 83, 90 }, { 6, 62, 90 }, { 0, 60, 90 }, { 53, 42, 90 },
	{ 82, 54, 90 }, { 90, 20, 75 }, { 70, 70, 70 }, { 90, 40, 35 }, { 90, 57, 41 }, { 90, 73, 48 },
	{ 89, 96, 65 }, { 83, 90, 60 }, { 81, 90, 50 }, { 71, 90, 65 }, { 75, 90, 80 }, { 74, 88, 90 },
	{ 73, 77, 90 }, { 81, 74, 90 }, { 68, 59, 90 }, { 90, 86, 88 }, { 60, 60, 60 }, { 90, 66, 63 },
	{ 90, 64, 42 }, { 90, 76, 62 }, { 90, 87, 49 }, { 79, 90, 0 }, { 65, 90, 39 }, { 63, 90, 86 },
	{ 71, 82, 90 }, { 62, 77, 90 }, { 58, 65, 90 }, { 82, 74, 90 }, { 90, 75, 90 }, { 90, 54, 72 },
	{ 50, 50, 50 }, { 90, 26, 26 }, { 90, 43, 26 }, { 70, 48, 39 }, { 90, 79, 0 }, { 66, 74, 15 },
	{ 39, 74, 22 }, { 4, 74, 67 }, { 18, 53, 70 }, { 13, 24, 76 }, { 23, 41, 81 }, { 48, 37, 86 },
	{ 81, 37, 87 }, { 90, 20, 49 }, { 40, 40, 40 }, { 80, 80, 80 },
	-- 71 is { 0, 1, 2 }: not a colour anyone wants
}
local VEL_OFF, VEL_WHITE, VEL_GREY = 0, 13, 69
local VEL_ARMED = 14 -- red: an empty pad that hitting it would record into
local SHARP = { [1] = true, [3] = true, [6] = true, [8] = true, [10] = true }

-- Koala's bank colours, for pads nobody has coloured
local BANK_RGB = { { 0, 190, 255 }, { 0, 120, 255 }, { 130, 60, 255 }, { 0, 255, 170 } }

-- the pads as Koala counts them (0 = top-left, row by row) <-> as the device
-- does (0 = bottom-left, row by row upwards). The flip is its own inverse.
local function pos_of(d) return (3 - d // 4) * 4 + d % 4 end

-------------------------------------------------------------------------------
-- wire codec: 00 59 command length:3 payload checksum, the whole of it packed
-- eight bits into seven as one continuous stream, low bits first
-------------------------------------------------------------------------------

local function pack7(data)
	local out, acc, bits = {}, 0, 0
	for i = 1, #data do
		acc = acc | (data[i] << bits)
		bits = bits + 8
		while bits >= 7 do
			out[#out + 1] = acc & 0x7F
			acc = acc >> 7
			bits = bits - 7
		end
	end
	if bits > 0 then out[#out + 1] = acc & 0x7F end
	return out
end

local function unpack7(data, from, to)
	local out, acc, bits = {}, 0, 0
	for i = from, to do
		acc = acc | (data[i] << bits)
		bits = bits + 7
		if bits >= 8 then
			out[#out + 1] = acc & 0xFF
			acc = acc >> 8
			bits = bits - 8
		end
	end
	return out
end

local function checksum(payload)
	local sum = 0
	for i = 1, #payload do sum = sum + payload[i] end
	return ~sum & 0xFF
end

local function message(cmd, payload)
	local n = #payload
	local packet = { 0x00, 0x59, cmd, n & 0xFF, (n >> 8) & 0xFF, (n >> 16) & 0xFF }
	for i = 1, n do packet[#packet + 1] = payload[i] end
	packet[#packet + 1] = checksum(payload)
	local msg = { 0xF0 }
	local body = pack7(packet)
	for i = 1, #body do msg[#msg + 1] = body[i] end
	msg[#msg + 1] = 0xF7
	return msg
end

-- a whole SysEx as it arrived -> command, payload; nil if it isn't one of these
local function decode(bytes)
	local packet = unpack7(bytes, 2, #bytes - 1)
	if #packet < 7 or packet[1] ~= 0x00 or packet[2] ~= 0x59 then return nil end
	local n = packet[4] | (packet[5] << 8) | (packet[6] << 16)
	if #packet < n + 7 then return nil end
	local payload = {}
	for i = 1, n do payload[i] = packet[6 + i] end
	if packet[7 + n] ~= checksum(payload) then return nil end
	return packet[3], payload
end

-- store, offset:4, length:3: how reads and writes say where
local function address(store, offset, length)
	return {
		store, offset & 0xFF, (offset >> 8) & 0xFF, (offset >> 16) & 0xFF, (offset >> 24) & 0xFF,
		length & 0xFF, (length >> 8) & 0xFF, (length >> 16) & 0xFF,
	}
end

-------------------------------------------------------------------------------
-- requests: the device wants one at a time, each answered before the next
-------------------------------------------------------------------------------

local queue = {}      -- { msg, expect, done }, oldest first
local in_flight = nil
local stalled = 0     -- ticks gone by with a request unanswered
local start_over      -- defined below

local function pump()
	if in_flight or #queue == 0 then return end
	in_flight = table.remove(queue, 1)
	stalled = 0
	koala.sendMidi(in_flight.msg)
end

-- done(data): the bytes read
local function read(store, offset, length, done)
	queue[#queue + 1] = { msg = message(CMD_READ, address(store, offset, length)), expect = CMD_READ, done = done }
	pump()
end

-- done(): the device took it
local function write(offset, data, done)
	local payload = address(STORE_PRESETS, offset, #data)
	for i = 1, #data do payload[#payload + 1] = data[i] end
	queue[#queue + 1] = { msg = message(CMD_WRITE, payload), expect = CMD_STATUS, done = done }
	pump()
end

local function reply_received(cmd, payload)
	local request = in_flight
	if not request or cmd ~= request.expect then return end
	in_flight = nil
	if cmd == CMD_STATUS then
		if payload[1] ~= 0 then
			koala.log("the device refused a write; starting over")
			start_over()
			return
		end
		request.done()
	else
		-- a read comes back with its eight address bytes in front
		local data = {}
		for i = 9, #payload do data[#data + 1] = payload[i] end
		request.done(data)
	end
	pump()
end

-------------------------------------------------------------------------------
-- the window: which 16 pad records are under the pads right now
-------------------------------------------------------------------------------

local window = nil   -- { key, at, first, original = {bytes}, notes = {[d] = note} } once set up
local syncing = false
local on_pads = {}   -- koala pads sounding
local have = {}      -- [d] = velocity last sent to pad d
local refresh        -- defined below

local function bank() return koala.sampleBank() end

-- globals -> preset index, first visible record; nil if they make no sense
local function window_of(g)
	if #g < 12 then return nil end
	local preset, pad_bank, octave, transpose = g[11], g[12], g[7], g[8]
	if transpose > 127 then transpose = transpose - 256 end
	local first = (pad_bank ~= 0) and 112 or (octave * 16 + transpose)
	if preset > 7 or first < 0 or first > 112 then return nil end
	return preset, first
end

local blind = false -- the device doesn't answer (Bluetooth): no colours, factory notes

local function apply_maps()
	local pad_map, keyboard_map = {}, {}
	if window then
		for d = 0, 15 do
			local note = window.notes[d]
			pad_map[note] = bank() * 16 + pos_of(d)
			keyboard_map[note] = 60 + d
		end
	elseif blind then
		-- what the factory presets send: pad bank A, then pad bank B
		for d = 0, 15 do
			for _, note in ipairs({ 36 + d, 52 + d }) do
				pad_map[note] = bank() * 16 + pos_of(d)
				keyboard_map[note] = 60 + d
			end
		end
	end
	koala.setPadMap(pad_map)
	koala.setKeyboardMap(keyboard_map)
end

-- the 16 records with the feedback notes we want (record number), or as they were
local function records(ours)
	local data = {}
	for i = 1, #window.original do data[i] = window.original[i] end
	for d = 0, 15 do
		local at = d * RECORD_SIZE + REC_FEEDBACK + 1
		local record = window.first + d
		if ours then
			data[at] = record
		elseif data[at] == record then
			-- ours from a Koala that never got to put it back: the factory value
			data[at] = NO_FEEDBACK
		end
	end
	return data
end

local function sync()
	syncing = true
	read(STORE_GLOBALS, 0, 12, function(g)
		local preset, first = window_of(g)
		if not preset then
			koala.log("globals make no sense; leaving the pads alone")
			syncing = false
			return
		end
		local at = preset * PRESET_SIZE + PADS_AT + first * RECORD_SIZE
		-- 416 bytes in two reads: 256 at a time is what's known to work
		read(STORE_PRESETS, at, 256, function(a)
			read(STORE_PRESETS, at + 256, 16 * RECORD_SIZE - 256, function(b)
				for i = 1, #b do a[#a + 1] = b[i] end
				if #a ~= 16 * RECORD_SIZE then
					syncing = false
					return
				end
				window = { key = preset * 1000 + first, at = at, first = first, original = a, notes = {} }
				for d = 0, 15 do
					window.notes[d] = a[d * RECORD_SIZE + REC_NOTE + 1] & 0x7F
				end
				write(at, records(true), function()
					syncing, blind = false, false
					koala.log(string.format("pads: preset %d, records %d..%d", preset + 1, first, first + 15))
					have = {}
					apply_maps()
					refresh()
				end)
			end)
		end)
	end)
end

start_over = function()
	queue, in_flight, syncing = {}, nil, false
	window, have = nil, {}
	apply_maps()
end

-- the device's own buttons may have moved the window: look, and follow
local function check_window()
	read(STORE_GLOBALS, 0, 12, function(g)
		local preset, first = window_of(g)
		if not window or not preset or preset * 1000 + first == window.key then return end
		-- hand the old records back, then set up the new ones
		local old = window
		write(old.at, records(false), function() end)
		window, have = nil, {}
		apply_maps()
		sync()
	end)
end

-------------------------------------------------------------------------------
-- lights
-------------------------------------------------------------------------------

local nearest_cache = {}

-- r, g, b 0..255 -> the velocity of the closest palette colour. Only the hue
-- is matched: every palette colour is about as bright as the next.
local function nearest(r, g, b)
	local key = (r << 16) | (g << 8) | b
	local hit = nearest_cache[key]
	if hit then return hit end
	local top = math.max(r, g, b, 1)
	r, g, b = r * 90 / top, g * 90 / top, b * 90 / top
	local best, best_d = VEL_WHITE, math.huge
	for v = 1, #PALETTE do
		local p = PALETTE[v]
		local d = (p[1] - r) ^ 2 + (p[2] - g) ^ 2 + (p[3] - b) ^ 2
		if d < best_d then best, best_d = v, d end
	end
	nearest_cache[key] = best
	return best
end

local function pad_velocity(pad)
	local r, g, b, a = koala.padColour(pad)
	if not r then return nil end
	if a == 0 then
		local c = BANK_RGB[pad // 16 + 1]
		return nearest(c[1], c[2], c[3])
	end
	return nearest(math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5), math.floor(b * 255 + 0.5))
end

local function velocity_for(d)
	if koala.keyboardMode() then
		-- sixteen semitones up from C, laid out like a keyboard so it doesn't
		-- read as "every pad is this sample": C white, the other naturals in
		-- the playing pad's colour, sharps grey
		local semitone = d % 12
		if semitone == 0 then return VEL_WHITE end
		if SHARP[semitone] then return VEL_GREY end
		local sel = koala.selectedPads()[1]
		return (sel and pad_velocity(sel)) or VEL_WHITE
	end
	local pad = bank() * 16 + pos_of(d)
	if on_pads[pad] then return VEL_WHITE end
	local v = pad_velocity(pad)
	if v then return v end
	-- empty. On the SAMPLE page with "MIDI can record pads" on, hitting it records: say so in red
	if koala.section() == koala.SECTION_SAMPLE and koala.midiCanRecord() then return VEL_ARMED end
	return VEL_OFF
end

refresh = function()
	if not window then return end
	for d = 0, 15 do
		local v = velocity_for(d)
		if have[d] ~= v then
			have[d] = v
			-- Note On, velocity 0 for off: the device ignores Note Off here
			koala.sendMidi(0x90, window.first + d, v)
		end
	end
end

-------------------------------------------------------------------------------
-- input
-------------------------------------------------------------------------------

local function control_change(cc, value)
	if value == 0 then return end -- a button coming up
	if cc == CC_PREV_BANK then
		koala.trigger("/sample/bank/prev")
		apply_maps()
	elseif cc == CC_NEXT_BANK then
		koala.trigger("/sample/bank/next")
		apply_maps()
	elseif cc == CC_PLAY then
		if not koala.isPlaying() then koala.trigger(PLAY) end
	elseif cc == CC_STOP then
		if koala.isPlaying() then koala.trigger(PLAY) end
	elseif cc == CC_RECORD then
		koala.trigger(RECORD)
	end
end

function smc.midiReceived(bytes, port)
	local first = bytes[1]
	if first == 0xF0 then
		local cmd, payload = decode(bytes)
		if cmd then reply_received(cmd, payload) end
		return
	end
	-- the device says everything on Master and again on Private: one press,
	-- two messages. Private is only listened to for the SysEx replies.
	if port and port:find("Private", 1, true) then return end
	if #bytes == 3 and first == 0xB0 then
		control_change(bytes[2], bytes[3])
		refresh()
	end
end

-------------------------------------------------------------------------------
-- callbacks from Koala
-------------------------------------------------------------------------------

function smc.connected()
	sync()
end

-- once a second: follow the device's own bank / octave / preset buttons, try
-- again if the setup never finished, and don't wait for ever on a lost reply
local unanswered = 0 -- set-ups in a row that got no reply
local idle = 0       -- ticks since the last try, while blind

function smc.tick()
	if in_flight then
		stalled = stalled + 1
		if stalled < 3 then return end
		start_over()
		unanswered = unanswered + 1
		if unanswered >= 2 and not blind then
			koala.log("the device doesn't answer (Bluetooth?): pads and buttons only, no colours")
			blind = true
			apply_maps()
		end
	end
	if window then
		unanswered = 0
		check_window()
	elseif blind then
		-- it may be on USB next time: ask again every half minute
		idle = idle + 1
		if idle >= 30 then
			idle = 0
			sync()
		end
	elseif not syncing then
		sync()
	end
end

-- Koala is closing or the port is going: the records as we found them, so the
-- pads show the preset's own colours again. One message, nothing to wait for.
function smc.closing()
	if not window then return end
	local data = records(false)
	local payload = address(STORE_PRESETS, window.at, #data)
	for i = 1, #data do payload[#payload + 1] = data[i] end
	koala.sendMidi(message(CMD_WRITE, payload))
	window = nil
end

function smc.noteOn(pad, pitch)
	on_pads[pad] = true
	refresh()
end

function smc.noteOff(pad, pitch)
	on_pads[pad] = nil
	refresh()
end

function smc.changed(what, detail)
	if what == "sampleBank" or what == "song" then apply_maps() end
	if what == "keyboardMode" or what == "song" then on_pads = {} end
	refresh()
end

return smc
