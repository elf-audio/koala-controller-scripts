--[[koala-controller
{
	-- Which devices this script is for: Koala reads this block (and only
	-- this block) to decide, before the script itself ever runs. A port
	-- belongs to the device if its name contains `match`. The Pocket has the
	-- big SMC-PAD's port scheme: it plays on "Master", and is configured
	-- (pad colours) on "Private", which echoes the pads too.
	match = "SMC-PAD Pocket-",
	port = "Pocket-Master",       -- the input pair to use
	alsoListen = "Pocket-Private", -- another input the script hears
	outPort = "Pocket-Private",    -- where the script's MIDI goes
}
]]

-- M-VAVE SMC-PAD Pocket: sixteen pads and nothing else.
--
-- This is the small one of the controller scripts, meant to be read: a 4x4
-- grid that plays one Koala bank and shows that bank's colours. Start here if
-- you are writing a script for another pad controller. The full contract is
-- at https://koalasampler.com/developer/lua/; the short version:
--
--   * the script returns a table; Koala calls the functions in it
--   * `koala.*` is how the script asks Koala things and talks to the device
--   * pad notes never pass through the script: Koala routes them on the audio
--     thread with the note -> pad table the script hands it (koala.setPadMap),
--     so timing and velocity are as good as any MIDI input
--   * everything else (lights here) is ordinary Lua on the main thread
--
-- The device's side of it:
--
--   * the pads send notes on its "Master" port
--   * a pad's colour is one of its settings: red, green, blue, three bytes in
--     the device's memory, next to the note it sends. Write them (SysEx, on
--     the "Private" port) and the pad changes colour at once. So lighting a
--     pad is "write three bytes at the right address", and most of this file
--     is finding that address: which preset the device is on, and which 16
--     of the preset's pad settings are under the pads.
--   * the writes only touch the device's RAM, and closing() puts back what
--     was there.
--
-- A device whose lights answer plain notes is simpler still: its repaint()
-- sends a Note On per pad and "the device's memory" below goes away.

local pocket = {}
pocket.tickInterval = 0.5 -- seconds between tick()s: the blink of a recording pad

pocket.name = "M-VAVE SMC-PAD Pocket"

-------------------------------------------------------------------------------
-- the grid
-------------------------------------------------------------------------------

-- Koala counts pads from the top-left, row by row. The device counts from the
-- bottom-left, row by row upwards. This turns one into the other (both ways).
local function flip(i) return (3 - i // 4) * 4 + i % 4 end

local notes = {}    -- [device pad 0..15] = the note that pad sends
local ready = false -- we know where the pads' settings are: we can light them

-- Tell Koala which note is which pad. Called whenever that changes: once the
-- device has told us its notes, and when the bank changes.
local function update_pad_map()
	local pad_map, keyboard_map = {}, {}
	for d = 0, 15 do
		if notes[d] then
			pad_map[notes[d]] = koala.sampleBank() * 16 + flip(d)
			keyboard_map[notes[d]] = 60 + d -- KEYS: sixteen semitones up from C4
		end
	end
	koala.setPadMap(pad_map)
	koala.setKeyboardMap(keyboard_map)
end

-------------------------------------------------------------------------------
-- lights: what each pad should show
-------------------------------------------------------------------------------

local FULL = 250 -- the brightest the device's own presets use
local OFF, WHITE, GREY = { 0, 0, 0 }, { FULL, FULL, FULL }, { 30, 30, 30 }
local ARMED = { 150, 0, 0 } -- an empty pad that hitting it would record into
local RECORDING = { FULL, 0, 0 } -- the pad being recorded into: this, blinking (see tick)
local blink = true

-- what Koala draws a pad in when nobody has picked a colour, per bank
local BANK_COLOUR = { { 0, 186, 250 }, { 0, 118, 250 }, { 127, 59, 250 }, { 0, 250, 167 } }

-- a Koala pad's own colour as { red, green, blue }; nil if the pad is empty
local function pad_colour(pad)
	local r, g, b, a = koala.padColour(pad) -- 0..1 each; a == 0: no colour picked
	if not r then return nil end
	if a == 0 then return BANK_COLOUR[pad // 16 + 1] end
	return { math.floor(r * FULL), math.floor(g * FULL), math.floor(b * FULL) }
end

local sounding = {} -- [koala pad] = true while it plays
local SHARP = { [1] = true, [3] = true, [6] = true, [8] = true, [10] = true }

-- what device pad d should show right now
local function colour_of(d)
	if koala.keyboardMode() then
		-- a little keyboard: C white, sharps dim, the rest in the pad's colour
		local selected = koala.selectedPads()[1]
		if d % 12 == 0 then return WHITE end
		if SHARP[d % 12] then return GREY end
		return (selected and pad_colour(selected)) or WHITE
	end
	local pad = koala.sampleBank() * 16 + flip(d)
	if koala.recordingPad() == pad then return blink and RECORDING or OFF end
	if sounding[pad] then return WHITE end
	local colour = pad_colour(pad)
	if colour then return colour end
	-- empty. On the SAMPLE page with "MIDI can record pads" on, hitting it records: say so in red
	if koala.section() == koala.SECTION_SAMPLE and koala.midiCanRecord() then return ARMED end
	return OFF
end

-------------------------------------------------------------------------------
-- the device's memory
-------------------------------------------------------------------------------

-- A message is  00 59 command length:3 payload checksum , and the whole of it
-- is then repacked eight bits into seven (MIDI data bytes can't have the top
-- bit set) between F0 and F7.
local function to_seven_bits(data)
	local out, bits, count = {}, 0, 0
	for i = 1, #data do
		bits = bits | (data[i] << count)
		count = count + 8
		while count >= 7 do
			out[#out + 1] = bits & 0x7F
			bits, count = bits >> 7, count - 7
		end
	end
	if count > 0 then out[#out + 1] = bits & 0x7F end
	return out
end

local function from_seven_bits(data, from, to)
	local out, bits, count = {}, 0, 0
	for i = from, to do
		bits = bits | (data[i] << count)
		count = count + 7
		if count >= 8 then
			out[#out + 1] = bits & 0xFF
			bits, count = bits >> 8, count - 8
		end
	end
	return out
end

local function checksum(payload)
	local sum = 0
	for i = 1, #payload do sum = sum + payload[i] end
	return ~sum & 0xFF
end

local function message(command, payload)
	local packet = { 0x00, 0x59, command, #payload & 0xFF, #payload >> 8, 0 }
	for i = 1, #payload do packet[#packet + 1] = payload[i] end
	packet[#packet + 1] = checksum(payload)
	local msg = { 0xF0 }
	for _, byte in ipairs(to_seven_bits(packet)) do msg[#msg + 1] = byte end
	msg[#msg + 1] = 0xF7
	return msg
end

local READ, WRITE = 0x23, 0x22
local STATUS = 0x00 -- what a write is answered with (a read is answered with a READ)
local SETTINGS, PRESETS = 4, 5 -- the two memories we touch

-- "this memory, from this offset, this many bytes": the start of every read and write
local function where(memory, offset, length)
	return { memory, offset & 0xFF, offset >> 8, 0, 0, length & 0xFF, length >> 8, 0 }
end

-- The device answers one request at a time: send one, and name the function
-- that takes the answer.
local waiting_for = nil     -- that function, while a request is out
local waiting_command = nil -- READ or STATUS: the answer it gets. Another kind isn't ours
local waiting_where = nil   -- a read's "where", which its answer repeats
local seconds_waiting = 0   -- how long this one request has been out (see tick)

local function request(command, payload, answered_with, place, answer)
	waiting_for, waiting_command, waiting_where, seconds_waiting = answer, answered_with, place, 0
	koala.sendMidi(message(command, payload))
end

local function read(memory, offset, length, answer)
	local place = where(memory, offset, length)
	request(READ, place, READ, place, answer)
end

local function write(offset, data, answer)
	local payload = where(PRESETS, offset, #data)
	for i = 1, #data do payload[#payload + 1] = data[i] end
	request(WRITE, payload, STATUS, nil, answer)
end

-- where the Pocket keeps things
local PRESET_SIZE = 2931       -- 112 pad records of 26 bytes, then 19 bytes of settings
local RECORD_SIZE = 26
local NOTE_AT, COLOUR_AT = 2, 5 -- within a pad record: its note; red, green, blue
local OCTAVE_AT = 2912 + 16    -- within a preset: which 16 records are under the pads

local records_at = nil     -- where our 16 records are, once found
local records = nil        -- what is in them now (our copy: the colours are ours to change)
local records_before = nil -- what was in them when we first looked, to put back
local put_back_at = nil    -- and where that was
local shown = {}          -- [d] = the colour the device has for pad d

-- Put right whichever pads show the wrong colour. The device's answer brings
-- us back here, for the next pad or for whatever changed in the meantime.
--
-- A pad or two (one flashing as it is hit): a write each, three bytes.
-- More than that (another bank, another kit): all sixteen at once, the whole of
-- our records in one write. A write per pad is sixteen answers to wait for, and
-- over Bluetooth that was half a second of pads changing one by one. But the
-- big write is some 430 bytes, and sending that for every pad hit was more than
-- the Pocket's Bluetooth could take: played fast, it dropped the connection.
local FEW = 2
local function repaint()
	if not ready or waiting_for then return end
	local wanted, wrong = {}, {}
	for d = 0, 15 do
		local want, have = colour_of(d), shown[d]
		wanted[d] = want
		if want[1] ~= have[1] or want[2] ~= have[2] or want[3] ~= have[3] then wrong[#wrong + 1] = d end
	end
	if #wrong == 0 then return end

	if #wrong <= FEW then
		local d = wrong[1]
		local at = d * RECORD_SIZE + COLOUR_AT
		records[at + 1], records[at + 2], records[at + 3] = wanted[d][1], wanted[d][2], wanted[d][3]
		write(records_at + at, wanted[d], function()
			shown[d] = wanted[d]
			repaint()
		end)
		return
	end

	for d = 0, 15 do
		local at = d * RECORD_SIZE + COLOUR_AT
		records[at + 1], records[at + 2], records[at + 3] = wanted[d][1], wanted[d][2], wanted[d][3]
	end
	write(records_at, records, function()
		shown = wanted
		repaint()
	end)
end

local function set_up()
	ready, waiting_for = false, nil
	-- 1. which preset is the device on?
	read(SETTINGS, 0, 12, function(settings)
		local preset_at = settings[11] * PRESET_SIZE
		-- 2. which sixteen of its pad records are under the pads?
		read(PRESETS, preset_at + OCTAVE_AT, 1, function(octave)
			records_at = preset_at + octave[1] * 16 * RECORD_SIZE
			-- 3. read them (the device answers 256 bytes at a time at most):
			--    the note each pad sends, and the colours to put back later
			read(PRESETS, records_at, 256, function(a)
				read(PRESETS, records_at + 256, 16 * RECORD_SIZE - 256, function(b)
					for i = 1, #b do a[#a + 1] = b[i] end
					if not records_before then records_before, put_back_at = a, records_at end
					records = { table.unpack(a) } -- a copy: records_before stays as it was found
					for d = 0, 15 do
						local record = d * RECORD_SIZE
						notes[d] = a[record + NOTE_AT + 1]
						shown[d] = { a[record + COLOUR_AT + 1], a[record + COLOUR_AT + 2], a[record + COLOUR_AT + 3] }
					end
					ready = true
					update_pad_map()
					repaint()
				end)
			end)
		end)
	end)
end

-- a SysEx from the device: the answer to the request that is out
local function answer_received(bytes)
	local packet = from_seven_bits(bytes, 2, #bytes - 1)
	if packet[1] ~= 0x00 or packet[2] ~= 0x59 or not waiting_for then return end
	-- Is it the answer to the request that is out? After tick() has given up on a request and
	-- started again, the old request's answer can still turn up, and handing it to the function
	-- waiting for something else is an error (which would silence this script for good).
	if packet[3] ~= waiting_command then return end
	if waiting_where then
		for i = 1, 8 do
			if packet[6 + i] ~= waiting_where[i] then return end
		end
	end
	local answer = waiting_for
	waiting_for = nil
	if packet[3] == READ then
		-- the payload starts at byte 7 and repeats the eight "where" bytes first
		local length = packet[4] | (packet[5] << 8)
		local data = {}
		for i = 7 + 8, 6 + length do data[#data + 1] = packet[i] end
		answer(data)
	else
		answer() -- a write is answered with a status
	end
end

-------------------------------------------------------------------------------
-- what Koala calls
-------------------------------------------------------------------------------

-- the device has just been plugged in (or Koala has just started)
function pocket.connected()
	set_up()
end

-- once a second. An answer that never came would leave us waiting for ever:
-- after three seconds of that, start again. Three seconds of the one request:
-- request() starts the count afresh, so a long run of requests, each answered
-- (sixteen colours after a bank change, say), isn't taken for a stuck one.
function pocket.tick()
	-- the pad being recorded into blinks: with "Hold to record" off nothing else says that
	-- Koala is still recording, and that the pad wants hitting again
	if koala.recordingPad() then
		blink = not blink
		repaint()
	end
	if not waiting_for then return end
	seconds_waiting = seconds_waiting + pocket.tickInterval
	if seconds_waiting >= 3 then set_up() end
end

-- Koala is closing, or the device is going: leave it as we found it
function pocket.closing()
	if not records_before then return end
	local payload = where(PRESETS, put_back_at, #records_before)
	for i = 1, #records_before do payload[#payload + 1] = records_before[i] end
	koala.sendMidi(message(WRITE, payload))
end

-- anything the device sends that isn't a pad note. The Pocket has no buttons
-- or knobs, so that is only the answers to our requests.
function pocket.midiReceived(bytes)
	if bytes[1] == 0xF0 then answer_received(bytes) end
end

-- a pad started or stopped sounding: from the device, the screen or the sequencer
function pocket.noteOn(pad)
	sounding[pad] = true
	repaint()
end

function pocket.noteOff(pad)
	sounding[pad] = nil
	repaint()
end

-- something changed in Koala: `what` says what. Here only the bank needs
-- more than a repaint.
function pocket.changed(what)
	if what == "padRecording" then blink = true end
	if what == "sampleBank" or what == "song" then update_pad_map() end
	if what == "keyboardMode" or what == "song" then sounding = {} end
	repaint()
end

return pocket
