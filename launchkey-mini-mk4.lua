--[[koala-controller
{
	-- Novation Launchkey Mini MK4 25. Port pairs "... DAW In/Out" and
	-- "... MIDI In/Out" on macOS; the DAW pair carries the controller
	-- protocol (pad LEDs, transport, display), the MIDI pair is plain
	-- keys/knobs that Koala handles as an ordinary MIDI input.
	match = "Launchkey Mini MK4",
	port = "DAW",
	alsoListen = "MIDI",
	enabled = false, -- switched off for now
}
]]

-- Novation Launchkey Mini MK4 25 controller script for Koala.
--
-- Programmer's reference (v3.0, covers the whole MK4 range):
-- https://fael-downloads-prod.focusrite.com/customer/prod/downloads/launchkey_mk4_programmer_s_reference_guide-pdf-en_0.pdf
-- Novation's own Logic controller script for the device was the other
-- source (Novation_Launchkey_MK4_Logic_Controller_Scripts).
--
-- This script lives on the device's DAW port and also listens to its MIDI
-- port. The keys and the bend / mod strips come out of the MIDI port as
-- ordinary MIDI, which Koala plays like any keyboard; the script only
-- mirrors bend and mod on the screen.
--
-- In DAW mode (9F 0C 7F) the pads report on the DAW port as notes on
-- channel 1, top row 96..103, bottom row 112..119, and take their LED colour
-- from a note-on with the same number (channel 1 solid, 2 flashing, 3
-- pulsing; same palette as the Launchpad). The buttons report as CCs:
--
--   Play 115   Record 117
--   pad bank up 106 / down 107 (the arrows left of the pads)
--   scene launch 104 (arrow right of the top pad row)
--   function 105 (arrow right of the bottom pad row)
--   encoder page up 51 / down 52 (the arrows by the encoders)
--
-- The reference says channel 16 for those; this unit sends them on channel
-- 1, so the channel is ignored. Monochrome button LEDs take a brightness on
-- channel 4 at the button's CC number. The 8 encoders are endless; in
-- Plugin mode they send absolute CC 21..28, and with the "DAW Encoder
-- Relative output" feature switched on (B6 45 01) they send CC 85..92 on
-- channel 16 instead, relative around 64 (65 = one step up, 63 = one down,
-- further out when spun fast), which Koala steps with the same feel as a
-- relative-mapped encoder in MIDI learn. Each encoder has its own temporary
-- screen (target = 21..28) that pops up when it moves; we put a name and a
-- value in it. The device's Scale and Arp buttons stay its own (Novation's
-- Logic script leaves them alone too): in those modes the encoders edit
-- scale / arp settings and send nothing to us.
--
-- Everything that changes Koala goes through its control addresses, the
-- same ones MIDI learn uses: /currPad/volume for a knob, /perform/fx/reverse
-- for a perform pad, /sequencer/play/toggle for a button.
--
-- The device follows Koala's three sections, and the encoder arrows step
-- them (/section/next, /section/prev), so the screen and the device always
-- show the same page:
--
-- SAMPLE
--   pads            one Koala bank; the pad bank arrows step A..D
--                   (/sample/bank/next, /sample/bank/prev)
--   scene launch ▶  KEYS (/keyboard/toggle): pick a pad, then the keys play
--                   it; in keyboard mode a pad tap plays that pad and makes
--                   it the one the keys play; press ▶ again to leave
--   encoders 1-5    VOL, PITCH, PAN, START, END of the selected pad (/currPad/...)
--
-- SEQUENCE
--   pads            pattern select, 16 at a time: patterns 1-16 or 17-32
--   scene launch ▶  the other sixteen (two Koala sequence banks at a time,
--                   /sequencer/bank/next and /prev)
--   function ▶      DOUBLE UP, twice: the first press asks on the screen,
--                   the second does it (/currSequence/numBars/*2); any other
--                   button cancels
--   encoders 1-5    BPM, BEATS/BAR, QUANTIZE, SWING, LENGTH (bars)
--
-- PERFORM
--   pads            punch the perform effects in and out: top row the first
--                   eight (CRUSH .. FILTER), bottom row the second (CUTTER ..
--                   COMPRESSOR). While a pad is held, the encoder above it
--                   sets the value the effect runs at; that value is
--                   remembered per effect and saved with the song
--                   (mappings/Launchkey Mini MK4-defaults.json), so the next
--                   press recalls it. The encoder keeps editing the last
--                   effect pressed in its column after the release too: live
--                   if the effect is still in, otherwise just the remembered
--                   value, so you can dial a value in without triggering anything.
--   scene launch ▶  Koala's HOLD (/perform/hold/toggle): effects stay in
--                   after the pad is released (red); pressing a red pad
--                   takes just that effect out again (/perform/fx/<name>/toggle)
--   keys            each key is a fixed random mix of effects: a weighted
--                   roll per effect (see MIX_CHANCE), then a value for the
--                   ones that came up, all from a small LCG seeded with the
--                   note number, so the same key always gives the same mix.
--                   In while held, out on the last key up (HOLD latches them
--                   like the pads). The keys still play the selected pad,
--                   that's Koala's own routing.
--
-- All pages: play / record like the on-screen buttons; the screen shows the
-- page, bank and pattern, plus name + value while an encoder moves.

local lk = {}

lk.name = "Launchkey Mini MK4"

-------------------------------------------------------------------------------
-- device numbers
-------------------------------------------------------------------------------

local PAD_NOTE = {} -- pad position 0..15 -> note
for i = 0, 7 do
	PAD_NOTE[i] = 96 + i
	PAD_NOTE[8 + i] = 112 + i
end
local NOTE_PAD = {} -- note -> pad position
for p, n in pairs(PAD_NOTE) do
	NOTE_PAD[n] = p
end

local CC_PLAY = 115
local CC_RECORD = 117
local CC_BANK_UP = 106
local CC_BANK_DOWN = 107
local CC_SCENE = 104
local CC_FUNCTION = 105
local CC_ENC_UP = 51
local CC_ENC_DOWN = 52

local ENCODER_ABS_CC = 21 -- + index - 1, absolute 0..127
local ENCODER_REL_CC = 85 -- + index - 1, relative around 64
local function encoder_screen(i) return 20 + i end

local SYSEX_HEADER = { 0xF0, 0x00, 0x20, 0x29, 0x02, 0x13 } -- Mini SKUs

-- Koala addresses
local PLAY = "/sequencer/play/toggle"
local RECORD = "/sequencer/record/toggle"
local HOLD = "/perform/hold/toggle"
local KEYS = "/keyboard/toggle"
local SECTION_NEXT, SECTION_PREV = "/section/next", "/section/prev"
local SAMPLE_BANK_NEXT, SAMPLE_BANK_PREV = "/sample/bank/next", "/sample/bank/prev"
local SEQ_BANK_NEXT, SEQ_BANK_PREV = "/sequencer/bank/next", "/sequencer/bank/prev"
local DOUBLE_UP = "/currSequence/numBars/*2"

-------------------------------------------------------------------------------
-- view state
-------------------------------------------------------------------------------

-- the page is Koala's section: koala.SECTION_SAMPLE / SEQUENCE / PERFORM
local page = koala.SECTION_SAMPLE
local PAGE_NAME = { [0] = "SAMPLE", "SEQUENCE", "PERFORM" }

local function bank() return koala.sampleBank() end          -- 0..3, pads page
local function seq_first() return (koala.sequenceBank() // 2) * 16 end -- 0 or 16, patterns page

local double_up_pending = false -- function arrow pressed once on the sequence page

-- perform page: the 16 effects by position (from koala.controls()), the value
-- each runs at when its pad is pressed (0..1, saved with the song), which pads
-- are down, and the last effect pressed per column
local perform_fx = {}
local perform_values = {}
local perform_held = {}
local perform_last = {}
local perform_unlatching = {} -- pads down to take a latched effect out, not to play it

-------------------------------------------------------------------------------
-- sample page: encoders
-------------------------------------------------------------------------------

local function db_text(v)
	-- /currPad/volume is curved: gain = v^1.8 * 1.995 (PadDataParams)
	local gain = (v ^ 1.8) * 1.995
	if gain < 0.001 then return "-inf dB" end
	return string.format("%.1f dB", 20 * math.log(gain, 10))
end
local function pitch_text(v)
	return string.format("%+.1f st", v * 24 - 12)
end
local function pan_text(v)
	local p = math.floor((v * 2 - 1) * 50 + 0.5)
	if p == 0 then return "centre" end
	return (p < 0) and ("L " .. -p) or ("R " .. p)
end
local function percent_text(v)
	return string.format("%d%%", math.floor(v * 100 + 0.5))
end

-- keyed by encoder index 1..8
local PAD_ENCODERS = {
	{ name = "VOL", address = "/currPad/volume", text = db_text },
	{ name = "PITCH", address = "/currPad/pitch", text = pitch_text },
	{ name = "PAN", address = "/currPad/pan", text = pan_text },
	{ name = "START", address = "/currPad/sample/start", text = percent_text },
	{ name = "END", address = "/currPad/sample/length", text = percent_text },
}

-------------------------------------------------------------------------------
-- sequence page: encoders
-------------------------------------------------------------------------------

-- integer controls mapped linearly over lo..hi on a 0..1 address
local function int_of(v, lo, hi) return math.floor(v * (hi - lo) + 0.5) + lo end

-- /sequencer/quantize is an index into Koala's quantize list
local QUANTIZE_NAMES = { "OFF", "1/64", "1/32 T", "1/32", "1/16 T", "1/16", "1/8 T", "1/8", "1/4" }

-- each: name, how to read the value as text, how to apply detents
local SEQ_ENCODERS = {
	{
		name = "BPM",
		text = function() return string.format("%d bpm", int_of(koala.control("/sequencer/bpm") or 0, 50, 200)) end,
		step = function(d)
			for _ = 1, math.abs(d) do
				koala.trigger(d > 0 and "/sequencer/bpm/++" or "/sequencer/bpm/--")
			end
		end,
	},
	{
		name = "BEATS/BAR",
		text = function() return tostring(koala.get("/sequencer/beatsPerBar") + 1) end,
		step = function(d) koala.set("/sequencer/beatsPerBar", koala.get("/sequencer/beatsPerBar") + d) end,
	},
	{
		name = "QUANTIZE",
		text = function() return QUANTIZE_NAMES[koala.get("/sequencer/quantize") + 1] end,
		step = function(d) koala.set("/sequencer/quantize", koala.get("/sequencer/quantize") + d) end,
	},
	{
		name = "SWING",
		text = function() return percent_text(koala.control("/sequencer/swing") or 0) end,
		step = function(d) koala.stepControl("/sequencer/swing", d) end,
	},
	{
		name = "LENGTH",
		text = function()
			local bars = int_of(koala.control("/currSequence/numBars") or 0, 1, 128)
			return bars .. (bars == 1 and " bar" or " bars")
		end,
		step = function(d)
			for _ = 1, math.abs(d) do
				koala.trigger(d > 0 and "/currSequence/numBars/++" or "/currSequence/numBars/--")
			end
		end,
	},
}

-------------------------------------------------------------------------------
-- note tables
-------------------------------------------------------------------------------

local function build_pad_map()
	local map = {}
	for p = 0, 15 do
		if page == koala.SECTION_SAMPLE then
			map[PAD_NOTE[p]] = bank() * 16 + p
		else
			map[PAD_NOTE[p]] = koala.DO_NOT_MAP
		end
	end
	return map
end

lk.padMap = build_pad_map()

-- in keyboard mode the keys do the playing; pad taps are handled here
lk.keyboardMap = {}
for p = 0, 15 do
	lk.keyboardMap[PAD_NOTE[p]] = koala.DO_NOT_MAP
end

-------------------------------------------------------------------------------
-- colours (Novation palette, shared with the Launchpad)
-------------------------------------------------------------------------------

local OFF = 0
local WHITE = 3
local DIM_WHITE = 2
local ARMED_RED = 120
local SEQUENCE_BLUE = 45 -- a pattern with notes and no colour of its own
local BANK_COLOUR = { 37, 41, 49, 33 }
-- Koala's buses: vanilla (straw yellow, top row) and strawberry (pink, bottom
-- row), nearest palette entries, dimmed while the effect is out
local PERFORM_ROW_COLOUR = { on = { 12, 72 }, off = { 15, 7 } }

local SOLID = 0
local FLASHING = 1
local PULSING = 2

local palette = {
	{0x61,0x61,0x61}, {0xB3,0xB3,0xB3}, {0xDD,0xDD,0xDD}, {0xFF,0xFF,0xFF},
	{0xFF,0xB3,0xB3}, {0xFE,0x61,0x62}, {0xDD,0x61,0x61}, {0xB3,0x62,0x61},
	{0xFE,0xF3,0xD5}, {0xFF,0xB2,0x62}, {0xDE,0x8B,0x63}, {0xB2,0x75,0x62},
	{0xFF,0xEE,0xA0}, {0xFF,0xFF,0x63}, {0xDD,0xDD,0x61}, {0xB5,0xB2,0x61},
	{0xDC,0xFF,0xA1}, {0xC2,0xFF,0x61}, {0xA1,0xDC,0x64}, {0x82,0xB3,0x60},
	{0xC0,0xFF,0xB2}, {0x5F,0xFF,0x5F}, {0x63,0xDC,0x61}, {0x61,0xB2,0x63},
	{0xC1,0xFF,0xBE}, {0x60,0xFF,0x89}, {0x60,0xDD,0x73}, {0x62,0xB2,0x69},
	{0xC0,0xFF,0xCC}, {0x61,0xFF,0xCC}, {0x60,0xDD,0xA1}, {0x61,0xB3,0x81},
	{0xC2,0xFE,0xF2}, {0x61,0xFE,0xE9}, {0x61,0xDD,0xC1}, {0x62,0xB2,0x95},
	{0xC2,0xF2,0xFF}, {0x62,0xEC,0xFE}, {0x60,0xC6,0xDC}, {0x62,0xA1,0xB2},
	{0xC3,0xDD,0xFF}, {0x61,0xC7,0xFF}, {0x60,0xA0,0xDD}, {0x60,0x81,0xB4},
	{0xA0,0x8C,0xFF}, {0x61,0x5F,0xFE}, {0x61,0x60,0xDF}, {0x60,0x61,0xB3},
	{0xCB,0xB3,0xFE}, {0xA1,0x61,0xFF}, {0x80,0x60,0xDF}, {0x74,0x61,0xB3},
	{0xFD,0xB3,0xFE}, {0xFF,0x60,0xFF}, {0xDD,0x61,0xDB}, {0xB4,0x61,0xB3},
	{0xFD,0xB3,0xD4}, {0xFE,0x61,0xC0}, {0xDB,0x61,0xA2}, {0xB3,0x60,0x8C},
	{0xFF,0x76,0x62}, {0xEA,0xB3,0x61}, {0xDE,0xC2,0x5F}, {0xA1,0xA1,0x61},
	{0x60,0xB3,0x61}, {0x62,0xB2,0x8B}, {0x63,0x8A,0xD5}, {0x60,0x60,0xFF},
	{0x61,0xB2,0xB5}, {0x8D,0x62,0xF1}, {0xCD,0xB2,0xC1}, {0x8B,0x76,0x7F},
	{0xFE,0x60,0x64}, {0xF3,0xFE,0xA0}, {0xF0,0xFB,0x61}, {0xCC,0xFD,0x63},
	{0x78,0xDC,0x62}, {0x60,0xFF,0xCC}, {0x60,0xEA,0xFE}, {0x64,0x9E,0xFF},
	{0x8D,0x60,0xFF}, {0xCE,0x61,0xFC}, {0xEB,0x8D,0xDD}, {0xA0,0x76,0x60},
	{0xFF,0xA1,0x63}, {0xDC,0xF9,0x5F}, {0xD4,0xFF,0x8B}, {0x5F,0xFE,0x63},
	{0xB0,0xFF,0x9F}, {0xCB,0xFB,0xD4}, {0xB3,0xFF,0xF5}, {0xCB,0xE5,0xFE},
	{0xA1,0xC2,0xF5}, {0xD4,0xC1,0xF8}, {0xF9,0x8B,0xFF}, {0xFC,0x62,0xC8},
	{0xF9,0xC5,0x62}, {0xF4,0xED,0x5F}, {0xE4,0xFF,0x64}, {0xDD,0xCA,0x61},
	{0xB4,0xA0,0x63}, {0x61,0xBA,0x78}, {0x74,0xC3,0x8A}, {0x81,0x82,0xA1},
	{0x81,0x8C,0xCC}, {0xCB,0xAA,0x81}, {0xDD,0x61,0x61}, {0xF7,0xB3,0xA0},
	{0xF9,0xBA,0x77}, {0xFF,0xF4,0x8B}, {0xEA,0xF9,0xA4}, {0xD5,0xEE,0x76},
	{0x81,0x82,0xA1}, {0xF9,0xF9,0xD7}, {0xDB,0xFD,0xE4}, {0xE9,0xEA,0xFE},
	{0xE4,0xD3,0xFF}, {0xB6,0xB6,0xB6}, {0xD5,0xD5,0xD5}, {0xF9,0xFF,0xFF},
	{0xE9,0x60,0x60}, {0xAB,0x5F,0x61}, {0x83,0xF5,0x60}, {0x5F,0xB2,0x60},
	{0xF3,0xEE,0x5E}, {0xB5,0xA0,0x61}, {0xED,0xC3,0x61}, {0xC0,0x75,0x60},
}

local nearest_cache = {}
local function nearest_colour(r, g, b)
	local r8 = math.floor(r * 255 + 0.5)
	local g8 = math.floor(g * 255 + 0.5)
	local b8 = math.floor(b * 255 + 0.5)
	local key = (r8 << 16) | (g8 << 8) | b8
	local hit = nearest_cache[key]
	if hit then return hit end
	local best, best_d = 0, math.huge
	for i = 1, #palette do
		local p = palette[i]
		local dr, dg, db = r8 - p[1], g8 - p[2], b8 - p[3]
		local d = dr * dr + dg * dg + db * db
		if d < best_d then
			best_d = d
			best = i - 1
		end
	end
	nearest_cache[key] = best
	return best
end

local function pad_display_colour(pad)
	local r, g, b, a = koala.padColour(pad)
	if not r then return nil end
	if a == 0 then return BANK_COLOUR[pad // 16 + 1] end
	return nearest_colour(r, g, b)
end

-------------------------------------------------------------------------------
-- LEDs and screen
-------------------------------------------------------------------------------

local on_pads = {}
local led_cache = {}

local function send_pad_led(p, colour, effect)
	effect = effect or SOLID
	local state = colour * 4 + effect
	if led_cache[p] == state then return end
	led_cache[p] = state
	koala.sendMidi(0x90 + effect, PAD_NOTE[p], colour)
end

-- monochrome button: brightness 0..127 via channel 4 at the button's CC
local function send_button_led(cc, brightness)
	local key = "cc" .. cc
	if led_cache[key] == brightness then return end
	led_cache[key] = brightness
	koala.sendMidi(0xB3, cc, brightness)
end

local function sysex(...)
	local msg = {}
	for i, b in ipairs(SYSEX_HEADER) do msg[i] = b end
	for _, b in ipairs({ ... }) do msg[#msg + 1] = b end
	msg[#msg + 1] = 0xF7
	koala.sendMidi(msg)
end

-- the screen: stationary display, arrangement 1 = two text lines
local STATIONARY = 0x20
local GLOBAL_TEMP = 0x21 -- a temporary display we trigger ourselves
local function screen_text(target, field, text)
	local bytes = { 0x06, target, field }
	for i = 1, math.min(#text, 16) do
		local c = string.byte(text, i)
		if c < 0x20 or c > 0x7E then c = 0x20 end
		bytes[#bytes + 1] = c
	end
	sysex(table.unpack(bytes))
end

-- show two lines for a moment (the device's display timeout)
local function flash_screen(line1, line2)
	screen_text(GLOBAL_TEMP, 0, line1)
	screen_text(GLOBAL_TEMP, 1, line2)
	sysex(0x04, GLOBAL_TEMP, 0x7F) -- bring it up with its current contents
end

local function bank_name() return string.char(string.byte("A") + bank()) end

local function selected_pad_text()
	local sel = koala.selectedPads()[1]
	if not sel then return "no pad" end
	return "pad " .. string.char(string.byte("A") + sel // 16) .. (sel % 16 + 1)
end

-- an encoder's own screen: name on line 1, value on line 2
local function encoder_value_text(i, text)
	if led_cache["enc" .. i] == text then return end
	led_cache["enc" .. i] = text
	screen_text(encoder_screen(i), 1, text)
end

local function encoder_name(i, name)
	if led_cache["encname" .. i] == name then return end
	led_cache["encname" .. i] = name
	screen_text(encoder_screen(i), 0, name)
end

local refresh_perform_encoder -- defined with the perform page below

local function refresh_pad_encoder(i)
	local e = PAD_ENCODERS[i]
	encoder_name(i, e.name)
	local v = koala.control(e.address)
	encoder_value_text(i, v and e.text(v) or "--")
end

local function refresh_seq_encoder(i)
	local e = SEQ_ENCODERS[i]
	encoder_name(i, e.name)
	encoder_value_text(i, e.text())
end

local function refresh_encoders()
	if page == koala.SECTION_SAMPLE then
		for i = 1, #PAD_ENCODERS do refresh_pad_encoder(i) end
	elseif page == koala.SECTION_SEQUENCE then
		for i = 1, #SEQ_ENCODERS do refresh_seq_encoder(i) end
	else
		for i = 1, 8 do refresh_perform_encoder(i) end
	end
end

local function refresh_screen()
	local seq = koala.sequence()
	if page == koala.SECTION_PERFORM then
		screen_text(STATIONARY, 0, "KOALA  PERFORM")
		screen_text(STATIONARY, 1, "pad + knob above")
	elseif page == koala.SECTION_SEQUENCE then
		local first = seq_first()
		screen_text(STATIONARY, 0, "SEQUENCE " .. (first + 1) .. "-" .. (first + 16))
		screen_text(STATIONARY, 1, "pattern " .. (seq + 1) .. "  " .. SEQ_ENCODERS[1].text())
	else
		screen_text(STATIONARY, 0, "KOALA  bank " .. bank_name())
		if koala.keyboardMode() then
			screen_text(STATIONARY, 1, "keys  pat " .. (seq + 1))
		else
			screen_text(STATIONARY, 1, "pattern " .. (seq + 1))
		end
	end
end

-- pad p (0..15) on the sample page
local function pad_led(p)
	local pad = bank() * 16 + p
	if koala.keyboardMode() then
		-- the keys play the selected pad: white; the others keep their
		-- colours, and a tap on one plays it and makes it the selected pad
		if on_pads[pad] or koala.padSelected(pad) then return WHITE, SOLID end
		return pad_display_colour(pad) or OFF, SOLID
	end
	if on_pads[pad] then return WHITE, SOLID end
	local c = pad_display_colour(pad)
	if c then
		if koala.padChooseMode() == "keyboard" then return c, PULSING end
		return c, SOLID
	end
	if koala.midiCanRecord() then return ARMED_RED, SOLID end
	return OFF, SOLID
end

-- pad p (0..15) on the sequence page: pattern seq_first() + p, in its own
-- colour (the one picked on screen, else blue), off when empty
local function pattern_led(p)
	local i = seq_first() + p
	if i == koala.sequence() then return WHITE, SOLID end
	if koala.sequencePending(i) then return WHITE, FLASHING end
	if not koala.sequenceHasNotes(i) then return OFF, SOLID end
	local r, g, b, a = koala.sequenceColour(i)
	if r and a > 0 then return nearest_colour(r, g, b), SOLID end
	return SEQUENCE_BLUE, SOLID
end

-- pad p (0..15) on the perform page: effect position p (top row 0..7, bottom 8..15)
local function perform_led(p)
	local row = (p < 8) and 1 or 2
	local fx = perform_fx[p]
	if perform_held[p] then return WHITE, SOLID end
	if fx and koala.controlActive(fx.address) then
		-- in with no finger on it: latched by HOLD, a dimmer white
		if koala.controlActive(HOLD) then return DIM_WHITE, SOLID end
		return PERFORM_ROW_COLOUR.on[row], SOLID
	end
	return PERFORM_ROW_COLOUR.off[row], SOLID
end

local function refresh_pads()
	for p = 0, 15 do
		if page == koala.SECTION_PERFORM then
			send_pad_led(p, perform_led(p))
		elseif page == koala.SECTION_SEQUENCE then
			send_pad_led(p, pattern_led(p))
		else
			send_pad_led(p, pad_led(p))
		end
	end
end

local function refresh_pad(pad)
	if page ~= koala.SECTION_SAMPLE or pad // 16 ~= bank() then return end
	local p = pad % 16
	send_pad_led(p, pad_led(p))
end

local function refresh_buttons()
	send_button_led(CC_PLAY, koala.controlActive(PLAY) and 127 or 20)
	send_button_led(CC_RECORD, koala.controlActive(RECORD) and 127 or 20)
	send_button_led(CC_ENC_UP, page < koala.SECTION_PERFORM and 60 or 10)
	send_button_led(CC_ENC_DOWN, page > koala.SECTION_SAMPLE and 60 or 10)
	if page == koala.SECTION_SAMPLE then
		send_button_led(CC_BANK_UP, bank() < 3 and 60 or 10)
		send_button_led(CC_BANK_DOWN, bank() > 0 and 60 or 10)
		send_button_led(CC_FUNCTION, 10)
		if koala.keyboardMode() then
			send_button_led(CC_SCENE, 127)
		elseif koala.padChooseMode() == "keyboard" then
			send_button_led(CC_SCENE, 70)
		else
			send_button_led(CC_SCENE, 20)
		end
	elseif page == koala.SECTION_SEQUENCE then
		send_button_led(CC_BANK_UP, 10)
		send_button_led(CC_BANK_DOWN, 10)
		send_button_led(CC_SCENE, seq_first() > 0 and 127 or 20)
		send_button_led(CC_FUNCTION, double_up_pending and 127 or 40)
	else
		send_button_led(CC_BANK_UP, 10)
		send_button_led(CC_BANK_DOWN, 10)
		send_button_led(CC_SCENE, koala.controlActive(HOLD) and 127 or 20)
		send_button_led(CC_FUNCTION, 10)
	end
end

local function refresh_all()
	refresh_pads()
	refresh_buttons()
	refresh_screen()
	refresh_encoders()
end

-------------------------------------------------------------------------------
-- perform page: values remembered per effect, saved with the song
-------------------------------------------------------------------------------

local function load_perform_fx()
	perform_fx = {}
	for _, c in ipairs(koala.controls()) do
		if c.group == "perform" then perform_fx[c.position] = c end
	end
end

local function default_perform_value(p)
	local fx = perform_fx[p]
	-- bidirectional effects (PITCH...) sit at 0.5 when idle; start them well away from it
	if fx and fx.bidirectional then return 0.85 end
	return 1.0
end

local function load_perform_values()
	perform_values = {}
	local data = koala.songData()
	local saved = data.perform and data.perform.values
	for p = 0, 15 do
		local v = saved and saved[p + 1]
		perform_values[p] = (type(v) == "number") and math.max(0, math.min(1, v)) or default_perform_value(p)
	end
end

local function save_perform_values()
	local data = koala.songData()
	data.perform = data.perform or {}
	local values = {}
	for p = 0, 15 do
		values[p + 1] = perform_values[p]
	end
	data.perform.values = values
	koala.setSongData(data)
end

local function perform_value_text(p)
	local fx = perform_fx[p]
	local v = perform_values[p]
	if fx and fx.bidirectional then
		return string.format("%+d%%", math.floor((v * 2 - 1) * 100 + 0.5))
	end
	return string.format("%d%%", math.floor(v * 100 + 0.5))
end

local function perform_name(p)
	local fx = perform_fx[p]
	return fx and fx.name or ("FX " .. (p + 1))
end

-- what encoder i (1..8) edits: the effect whose pad is down in its column
-- (top row first), else the last one pressed there, else nothing
local function perform_encoder_target(i)
	if perform_held[i - 1] then return i - 1 end
	if perform_held[8 + i - 1] then return 8 + i - 1 end
	return perform_last[i]
end

refresh_perform_encoder = function(i)
	local p = perform_encoder_target(i)
	if p then
		encoder_name(i, perform_name(p))
		encoder_value_text(i, perform_value_text(p))
	else
		encoder_name(i, "FX " .. i)
		encoder_value_text(i, "hold a pad")
	end
end

local function perform_pad_down(p)
	local fx = perform_fx[p]
	if not fx then return end
	if koala.controlActive(HOLD) and koala.controlActive(fx.address) then
		-- latched by HOLD: this press takes it out, nothing else
		perform_unlatching[p] = true
		koala.trigger(fx.address .. "/toggle")
		send_pad_led(p, perform_led(p))
		flash_screen(perform_name(p), "off")
		return
	end
	perform_held[p] = true
	perform_last[p % 8 + 1] = p
	koala.touchDown(fx.address, perform_values[p])
	send_pad_led(p, perform_led(p))
	flash_screen(perform_name(p), perform_value_text(p))
	refresh_perform_encoder(p % 8 + 1)
end

local perform_dirty = false
local function perform_pad_up(p)
	local fx = perform_fx[p]
	if not fx then return end
	if perform_unlatching[p] then
		perform_unlatching[p] = nil
		send_pad_led(p, perform_led(p))
		return
	end
	perform_held[p] = nil
	koala.touchUp(fx.address)
	send_pad_led(p, perform_led(p))
	if perform_dirty then
		save_perform_values()
		perform_dirty = false
	end
	refresh_perform_encoder(p % 8 + 1)
end

local function perform_encoder(i, detents)
	local p = perform_encoder_target(i)
	local fx = p and perform_fx[p]
	if not fx then
		encoder_value_text(i, "hold a pad")
		return
	end
	local v = perform_values[p] + detents / 100
	v = math.max(0.01, math.min(1, v))
	if v ~= perform_values[p] then
		perform_values[p] = v
		if perform_held[p] then
			koala.touchMove(fx.address, v)
			perform_dirty = true
		else
			-- no finger on it: change it live only if it's in (HOLD), either
			-- way remember it for the next press
			if koala.controlActive(fx.address) then koala.setControl(fx.address, v) end
			save_perform_values()
		end
	end
	encoder_value_text(i, perform_value_text(p))
	flash_screen(perform_name(p), perform_value_text(p))
end

-------------------------------------------------------------------------------
-- perform page: keys = seeded random mixes
-------------------------------------------------------------------------------

local key_fx = {}   -- position -> value, the mix the keys currently have in
local keys_down = 0

-- a 32-bit linear congruential generator (Numerical Recipes constants); the
-- low bits of an LCG barely change, so callers read the high ones
local function lcg(seed)
	local x = (seed * 2654435761 + 1) % 4294967296
	return function()
		x = (x * 1664525 + 1013904223) % 4294967296
		return x >> 8
	end
end

-- how likely each effect is to be in a key's mix (percent); anything not
-- listed gets 50
local MIX_CHANCE = {
	CRUSH = 25, PITCH = 25, COMB = 10, RING = 10,
	REVERB = 25, STUTTER = 25, GATE = 15, FILTER = 25,
	CUTTER = 10, REVERSE = 10, DUB = 10, ["TEMPO DELAY"] = 10,
	TALKBOX = 20, VIBROFLANGE = 20, DIRTY = 25, COMPRESSOR = 25,
}

-- the value an effect comes in at: uniform over its range, except PITCH,
-- which leans to the ends (cube root of the distance from the middle, so
-- a lot of mass near 0 and 1 and little near the no-shift centre)
local function mix_value(name, u)
	if name == "PITCH" then
		local d = 2 * u - 1
		local sign = d < 0 and -1 or 1
		return 0.5 + 0.5 * sign * (math.abs(d) ^ (1 / 3))
	end
	return math.max(0.05, u)
end

-- the mix for a note: each effect's own chance, then a value for each that's in.
-- Every effect always draws the same two numbers so a chance tweak on one
-- doesn't reshuffle the others
local function mix_for_note(note)
	local next = lcg(note)
	local mix = {}
	for p = 0, 15 do
		local roll, u = next() % 100, (next() % 1000) / 1000
		local fx = perform_fx[p]
		if fx then
			local chance = MIX_CHANCE[fx.name] or 50
			if roll < chance then mix[p] = mix_value(fx.name, u) end
		end
	end
	return mix
end

local function keys_note_on(note)
	local mix = mix_for_note(note)
	-- effects of the previous key that this one leaves out go out first
	for p in pairs(key_fx) do
		if not mix[p] and not perform_held[p] then koala.touchUp(perform_fx[p].address) end
	end
	local count = 0
	for p, v in pairs(mix) do
		count = count + 1
		if not perform_held[p] then -- a finger on the pad wins
			if key_fx[p] then
				koala.touchMove(perform_fx[p].address, v)
			else
				koala.touchDown(perform_fx[p].address, v)
			end
		end
	end
	key_fx = mix
	keys_down = keys_down + 1
	refresh_pads()
	flash_screen("RANDOM " .. note, count .. " fx in")
end

local function keys_note_off()
	if keys_down == 0 then return end
	keys_down = keys_down - 1
	if keys_down > 0 then return end
	for p in pairs(key_fx) do
		if not perform_held[p] then koala.touchUp(perform_fx[p].address) end
	end
	key_fx = {}
	refresh_pads()
end

local function release_all_perform()
	for p in pairs(perform_held) do
		local fx = perform_fx[p]
		if fx then koala.touchUp(fx.address) end
	end
	perform_held = {}
	perform_unlatching = {}
	for p in pairs(key_fx) do
		koala.touchUp(perform_fx[p].address)
	end
	key_fx = {}
	keys_down = 0
end

-------------------------------------------------------------------------------
-- pages
-------------------------------------------------------------------------------

-- the page follows Koala's section, whoever changed it (the encoder arrows
-- here, or a tap on screen)
local function sync_page()
	local section = koala.section()
	if section == page then return end
	if page == koala.SECTION_PERFORM then release_all_perform() end
	page = section
	double_up_pending = false
	koala.setPadMap(build_pad_map())
	led_cache = {} -- everything changes meaning
	refresh_all()
	if page == koala.SECTION_PERFORM then
		flash_screen("PERFORM", "pad + knob above")
	elseif page == koala.SECTION_SEQUENCE then
		flash_screen("SEQUENCE", "pads pick pattern")
	else
		flash_screen("SAMPLE", "bank " .. bank_name())
	end
end

local function cancel_double_up()
	if not double_up_pending then return end
	double_up_pending = false
	refresh_buttons()
end

-------------------------------------------------------------------------------
-- callbacks from Koala
-------------------------------------------------------------------------------

function lk.connected()
	koala.sendMidi(0x9F, 0x0C, 0x7F) -- DAW mode on
	koala.sendMidi(0xB6, 0x1D, 0x02) -- pads: DAW layout
	-- encoders: Plugin mode (reports on the DAW port; a Custom mode would go
	-- out of the MIDI port instead) and relative output
	koala.sendMidi(0xB6, 0x1E, 0x02)
	koala.sendMidi(0xB6, 0x45, 0x01)
	-- global temporary screen: two lines, for pitch bend and the like
	sysex(0x04, GLOBAL_TEMP, 0x61)
	-- screen: two text lines, let the device still show its own temporary
	-- displays when a control moves (bits 5 and 6)
	sysex(0x04, STATIONARY, 0x61)
	-- one temporary screen per encoder: name on the first line, our value text
	-- on the second, shown by the device whenever that encoder moves
	for i = 1, 8 do
		sysex(0x04, encoder_screen(i), 0x61)
	end
	load_perform_fx()
	load_perform_values()
	page = koala.section()
	koala.setPadMap(build_pad_map())
	led_cache = {}
	refresh_all()
end

function lk.noteOn(pad, pitch)
	on_pads[pad] = true
	refresh_pad(pad)
end

function lk.noteOff(pad, pitch)
	on_pads[pad] = nil
	refresh_pad(pad)
end

-- anything else: one callback, the name says what

-- a control the user mapped themselves (MIDI learn) just moved: say so on the
-- screen. The name is the last word of its address, the value a percentage.
local function mapped_name(address) return (address:match("([^/]+)$") or address):upper() end
local function mapped_value(address)
	local v = koala.control(address)
	return v, v and string.format("%d%%", math.floor(v * 100 + 0.5)) or ""
end

local on_changed = {
	mapped = function(address)
		local _, text = mapped_value(address)
		flash_screen(mapped_name(address), text)
	end,
	pads = function()
		refresh_pads()
		refresh_encoders()
	end,
	section = sync_page,
	sampleBank = function()
		koala.setPadMap(build_pad_map())
		refresh_all()
	end,
	sequenceBank = function()
		refresh_pads()
		refresh_buttons()
		refresh_screen()
	end,
	midiCanRecord = refresh_pads,
	selection = function()
		-- the encoders follow the selected pad; in keyboard mode so do the pad LEDs
		refresh_encoders()
		if page == koala.SECTION_SAMPLE and koala.keyboardMode() then
			refresh_pads()
			flash_screen("KEYS", selected_pad_text())
		end
	end,
	chooseMode = function()
		refresh_pads()
		refresh_buttons()
	end,
	keyboardMode = function()
		on_pads = {}
		refresh_all()
		if page == koala.SECTION_SAMPLE then
			-- replaces the "pick a pad" flash once a pad is chosen
			flash_screen("KEYS", koala.keyboardMode() and selected_pad_text() or "off")
		end
	end,
	sequence = function()
		refresh_pads()
		refresh_screen()
	end,
	sequences = function()
		if page == koala.SECTION_SEQUENCE then
			refresh_pads()
			refresh_encoders() -- LENGTH
		end
	end,
	transport = refresh_buttons,
	hold = function()
		if page ~= koala.SECTION_PERFORM then return end
		refresh_pads()
		refresh_buttons()
		refresh_encoders()
		flash_screen("HOLD", koala.controlActive(HOLD) and "on" or "off")
	end,
	song = function()
		load_perform_values()
		sync_page()
		koala.setPadMap(build_pad_map())
		refresh_all()
	end,
}

function lk.changed(what, detail)
	local handler = on_changed[what]
	if handler then handler(detail) end
end

-------------------------------------------------------------------------------
-- buttons
-------------------------------------------------------------------------------

-- KEYS (the scene arrow on the sample page)
local function keys_pressed()
	koala.trigger(KEYS)
	-- say what happened on the screen
	if koala.padChooseMode() == "keyboard" then
		flash_screen("KEYS", "pick a pad")
	elseif koala.keyboardMode() then
		flash_screen("KEYS", "on")
	else
		flash_screen("KEYS", "off")
	end
end

-- DOUBLE UP (the function arrow on the sequence page): asks first
local function double_up_pressed()
	if double_up_pending then
		double_up_pending = false
		koala.trigger(DOUBLE_UP)
		refresh_buttons()
		refresh_encoders()
		flash_screen("DOUBLE UP", SEQ_ENCODERS[5].text())
	else
		double_up_pending = true
		refresh_buttons()
		flash_screen("DOUBLE UP?", "press again: ok")
	end
end

-- the two sequence banks on the pads: 1-16 or 17-32
local function flip_sequence_half()
	local target = seq_first() == 0 and SEQ_BANK_NEXT or SEQ_BANK_PREV
	koala.trigger(target)
	koala.trigger(target)
	refresh_pads()
	refresh_buttons()
	refresh_screen()
	local first = seq_first()
	flash_screen("PATTERNS", (first + 1) .. " - " .. (first + 16))
end

-- sample page encoder i: relative detents, or an absolute 0..127 position
local function pad_encoder(i, detents, absolute)
	local e = PAD_ENCODERS[i]
	if not e then return end
	if absolute then
		koala.setControl(e.address, absolute / 127)
	else
		koala.stepControl(e.address, detents)
	end
	refresh_pad_encoder(i)
end

-- sequence page encoder i
local function seq_encoder(i, detents)
	local e = SEQ_ENCODERS[i]
	if not e or detents == 0 then return end
	e.step(detents)
	refresh_seq_encoder(i)
	if i == 1 then refresh_screen() end
	flash_screen(e.name, e.text())
end

-- any button or pad press other than the function arrow drops a pending DOUBLE UP
local function other_press()
	cancel_double_up()
end

function lk.midiReceived(bytes, port)
	if #bytes ~= 3 then return end
	local status, data, value = bytes[1] & 0xF0, bytes[2], bytes[3]

	-- the keyboard's MIDI port: Koala already plays it; on the PERFORM page
	-- the keys also pick random effect mixes, otherwise we only mirror
	-- things on the screen
	if port:find("MIDI", 1, true) then
		if page == koala.SECTION_PERFORM and (status == 0x90 or status == 0x80) then
			if status == 0x90 and value > 0 then keys_note_on(data) else keys_note_off() end
		elseif status == 0xE0 then
			-- pitch bend, 14 bit, 8192 = centre
			local bend = (value << 7 | data) - 8192
			local pct = math.floor(bend / 8192 * 100 + 0.5)
			flash_screen("PITCH BEND", pct == 0 and "centre" or string.format("%+d%%", pct))
		elseif status == 0xB0 and data == 1 then
			flash_screen("MOD", string.format("%d%%", math.floor(value / 127 * 100 + 0.5)))
		end
		return
	end

	-- encoders, relative (85..92) or absolute (21..28)
	if status == 0xB0 then
		local rel = data - ENCODER_REL_CC + 1
		local abs = data - ENCODER_ABS_CC + 1
		local detents, index
		if rel >= 1 and rel <= 8 then
			index, detents = rel, koala.relativeCCDetents(value, "binaryOffset")
		elseif abs >= 1 and abs <= 8 then
			-- relative output didn't take: treat the move as detents
			local last = led_cache["abs" .. abs] or value
			led_cache["abs" .. abs] = value
			index, detents = abs, value - last
		end
		if index then
			if page == koala.SECTION_PERFORM then
				perform_encoder(index, detents)
			elseif page == koala.SECTION_SEQUENCE then
				seq_encoder(index, detents)
			elseif rel >= 1 then
				pad_encoder(index, detents)
			else
				pad_encoder(index, 0, value)
			end
			return
		end
	end

	-- pads
	if status == 0x90 then
		local p = NOTE_PAD[data]
		if not p then return end
		if value > 0 then other_press() end
		if page == koala.SECTION_PERFORM then
			if value > 0 then perform_pad_down(p) else perform_pad_up(p) end
		elseif page == koala.SECTION_SEQUENCE then
			if value > 0 then
				koala.selectSequence(seq_first() + p)
				refresh_pads()
			end
		elseif koala.keyboardMode() then
			-- in keyboard mode the keys own the note routing, so a pad tap is
			-- played from here: it sounds at its root and becomes the pad the
			-- keys play
			local pad = bank() * 16 + p
			if value > 0 then
				koala.setSelectedPad(pad)
				koala.padPressed(pad, value)
			else
				koala.padReleased(pad)
			end
		end
		return
	end

	if value == 0 then return end -- button releases

	if status == 0xB0 then
		if data ~= CC_FUNCTION then other_press() end
		if data == CC_PLAY then
			koala.trigger(PLAY)
		elseif data == CC_RECORD then
			koala.trigger(RECORD)
		elseif data == CC_ENC_UP then
			koala.trigger(SECTION_NEXT)
			sync_page()
		elseif data == CC_ENC_DOWN then
			koala.trigger(SECTION_PREV)
			sync_page()
		elseif page == koala.SECTION_PERFORM then
			if data == CC_SCENE then
				koala.trigger(HOLD)
			end
		elseif page == koala.SECTION_SEQUENCE then
			if data == CC_SCENE then
				flip_sequence_half()
			elseif data == CC_FUNCTION then
				double_up_pressed()
			end
		else -- sample page
			if data == CC_BANK_UP then
				koala.trigger(SAMPLE_BANK_NEXT)
				koala.setPadMap(build_pad_map())
				refresh_all()
			elseif data == CC_BANK_DOWN then
				koala.trigger(SAMPLE_BANK_PREV)
				koala.setPadMap(build_pad_map())
				refresh_all()
			elseif data == CC_SCENE then
				keys_pressed()
			end
		end
	end
end

return lk
