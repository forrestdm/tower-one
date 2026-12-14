# Tower One local operator engine (Liquidsoap 2.4).


settings.server.telnet.set(true)
settings.server.telnet.port.set(1236)
settings.server.telnet.bind_addr.set("127.0.0.1")
settings.harbor.bind_addrs.set(["127.0.0.1"])

settings.frame.duration := 0.1

# --- METADATA TRACKING ---
meta_title  = ref("")
meta_artist = ref("")

# --- SOURCES ---
program_url = environment.get(default="http://127.0.0.1:8100/program.mp3", "PROGRAM_URL")
live_url = environment.get(default="http://127.0.0.1:8100/live.mp3", "LIVE_URL")
automation_src = input.http(id="automation", timeout=3., program_url)
stream_src = input.http(id="live", timeout=3., live_url)

# Register metadata callbacks via .on_metadata method (Liquidsoap 2.x API)
automation_src.on_metadata(synchronous=false, fun(m) -> begin
  meta_title.set(list.assoc(default="", "title", m));
  meta_artist.set(list.assoc(default="", "artist", m))
end)
stream_src.on_metadata(synchronous=false, fun(m) -> begin
  meta_title.set(list.assoc(default="", "title", m));
  meta_artist.set(list.assoc(default="", "artist", m))
end)

emergency_queue    = request.queue(id="emergency_queue")
# No fallback playlist — if the queue is empty, it stays silent.
# BENCH: crossfade consecutive queue tracks (kills between-track gaps)
emergency_xf       = crossfade(fade_out=1.5, fade_in=1.5, duration=2., emergency_queue)
emergency_src      = mksafe(emergency_xf)

data_dir = environment.get(default=".tower-data", "TOWER_DATA_DIR")
emergency_auto_pl = playlist(id="emergency_auto", mode="random", reload_mode="watch",
  "#{data_dir}/playlists/emergency_playlist.m3u")
backup = fallback(track_sensitive=false, [emergency_auto_pl, sine(880.)])

# --- CONTROL REFS ---
selected_source = ref("automation")
stream_label    = ref("NONE")
volume          = ref(1.0)

# --- TWO-LAYER GAIN: TRIM (fader) + BUS (routing) ---
# TRIM: level control (0.0–1.5). Fader-controlled. Cannot route a silent source.
# BUS:  routing gate (0.0=off, 1.0=on, floats allowed for crossfade).
# Combined output = trim * bus * source — moving the trim fader alone cannot unmute.
automation_trim = ref(1.0)
live_trim       = ref(1.0)
emergency_trim  = ref(1.0)

automation_bus = ref(1.0)
live_bus       = ref(0.0)
emergency_bus  = ref(0.0)

# Short silence window for the local bench.
automation_max_blank = ref(5.)

automation_watched = blank.strip(id="automation_blank", track_sensitive=false,
  max_blank={ automation_max_blank() }, threshold=-65.,
  buffer(buffer=2., max=10., automation_src))
automation_avail = fallback(track_sensitive=false, [automation_watched, backup])

# BENCH: server-side crossfade. Dashboard contract unchanged — JS writes bus
# targets (0.0/1.0) via audio.bus; the server ramps real gain toward the
# target over xfade_time seconds. A browser dying mid-crossfade can no longer
# strand a partial gain: both buses always converge to their targets.
xfade_time = ref(3.0)

def smooth_bus(target) =
  cur  = ref(target())
  last = ref(time())
  fun () -> begin
    now = time()
    dt = now - last()
    last.set(now)
    t = target()
    c = cur()
    step = if xfade_time() <= 0.05 then 1.0 else dt / xfade_time() end
    c =
      if abs(t - c) <= step then t
      elsif t > c then c + step
      else c - step end
    cur.set(c)
    c
  end
end

automation_bus_s = smooth_bus({ automation_bus() })
live_bus_s       = smooth_bus({ live_bus() })
emergency_bus_s  = smooth_bus({ emergency_bus() })

automation = amplify(automation_bus_s, amplify({ automation_trim() }, automation_avail))
stream     = amplify(live_bus_s,       amplify({ live_trim() },       buffer(stream_src)))
emergency  = amplify(emergency_bus_s,  amplify({ emergency_trim() },  emergency_src))

# --- ROUTING ---
# add() mixes all sources simultaneously. Routing = setting bus to 0.0 or 1.0.
# mksafe() per-source: a disconnected stream produces silence rather than blocking.
radio = add(normalize=false, [mksafe(automation), mksafe(stream), mksafe(emergency)])

dsp_norm_on = ref(false)
dsp_norm_target = ref(-23.)
dsp_norm_window = ref(60.)
dsp_norm_up = ref(120.)
dsp_norm_down = ref(90.)

# 1) LUFS normalizer: slow AGC, live-tunable via telnet `dsp.*`
# 2) fastlookaheadlimiter: brick-wall -2 dBFS, always active
#    (LADSPA internal lookahead — does NOT stall self_sync ALSA clock)
# ══════════════════════════════════════════════════════════════════
dsp_norm_on     = ref(true)     # LUFS normalizer: enabled at startup
dsp_norm_target = ref(-23.0)    # target loudness (LUFS)
# 2026-07-05 review (DSP-NORMALIZER-REVIEW-2026-07-05.md): the 07-02 gentle
# profile (15s/20s/20s) fixed "harsh" but its reaction time still sat on top
# of musical phrase timescales (10-60s), so it audibly rode gain within
# tracks — confirmed chronic across 81h of gain-log history (~12.6 audible
# swings/hr) and reproduced/fixed in a live telnet trial. 60s/120s/90s cuts
# audible swings 10x with no increase in time spent near the -36dBFS
# failsafe floor. Down faster than up: over-loud content is the more
# noticeable error, and cutting reads as safer than boosting.
dsp_norm_window = ref(60.0)     # integration window (s)

# Boot fast-settle (2026-07-06, approved by Forrest): normalize() always starts
# at 0dB gain, so with the slow on-air ramps a restart during hot content
# played ~10dB loud for 4-5 minutes (observed 04:31 restart; fixed live via a
# temporary dsp.down 10). The refs therefore BOOT fast and a one-shot task
# widens them to the on-air profile after dsp_boot_settle seconds.
dsp_up_onair    = 120.0         # gain-rise time constant, on-air (s)
dsp_down_onair  = 90.0          # gain-drop time constant, on-air (s)
dsp_boot_settle = 180.0         # seconds of fast-ramp convergence after start
dsp_norm_up     = ref(10.0)     # fast at boot; widened to dsp_up_onair below
dsp_norm_down   = ref(10.0)     # fast at boot; widened to dsp_down_onair below
                                # (LS default 0.1s stepped audibly at the 10Hz
                                # frame rate, frame.duration 0.1)

thread.run(delay=dsp_boot_settle, fun () -> begin
  dsp_norm_up.set(dsp_up_onair)
  dsp_norm_down.set(dsp_down_onair)
  log(label="dsp_norm",
      "boot fast-settle done: ramps widened to on-air profile " ^
      "(up=#{dsp_up_onair}s down=#{dsp_down_onair}s)")
end)

# 1) LUFS normalizer (slow automatic gain control).
#    track_sensitive=false: default true hard-resets gain on every track mark
#    from the automation stream — same audible jump as a fast down ramp.
radio = normalize(
  id="dsp_norm",
  enabled={ dsp_norm_on() },
  lufs=true,
  target={ dsp_norm_target() },
  window={ dsp_norm_window() },
  up={ dsp_norm_up() },
  down={ dsp_norm_down() },
  track_sensitive=false,
  gain_min=-15., gain_max=30.,
  radio)

# Keep a handle on the normalizer stage: .gain() reads the current AGC
# coefficient (linear), exposed as telnet `dsp.gain` for empirical logging.
dsp_norm_src = radio



# Post-DSP master gain — sits after normalizer+limiter so it actually affects output level.
radio = amplify({volume()}, radio)

radio_safe = mksafe(radio)

# RMS metering tap — rms() wraps the source; .rms() method returns current level (linear 0.0–1.0)
rms_tap = rms(id="meter", radio_safe)
radio_safe = lufs(id="lufsmeter", rms_tap)

# --- TELNET API ---

# Hard-cut switch: sets bus values immediately + updates selected_source label.
# Used by dashboard on page load to sync state after a mid-crossfade refresh.
server.register(namespace="radio", "select",
  fun(s) -> begin
    selected_source.set(s);
    if s == "automation" then
      automation_bus.set(1.0); live_bus.set(0.0); emergency_bus.set(0.0)
    elsif s == "live" then
      automation_bus.set(0.0); live_bus.set(1.0); emergency_bus.set(0.0)
    elsif s == "emergency" then
      automation_bus.set(0.0); live_bus.set(0.0); emergency_bus.set(1.0)
    end;
    "OK"
  end)

# Label-only: updates selected_source without touching bus or trim.
# Used by dashboard JS when it manages crossfade/bus ramping itself.
server.register(namespace="radio", "selected",
  fun(_) -> selected_source())

server.register(namespace="radio", "label",
  fun(s) -> begin selected_source.set(s); "OK" end)

# Source readiness (for BUFFERING indicator)
server.register(namespace="radio", "ready",
  fun(src) ->
    if src == "automation" then "#{automation_src.is_ready()}"
    elsif src == "live"     then "#{stream_src.is_ready()}"
    # Inner queue, not the mksafe() wrapper — mksafe is *always* ready, which
    # made this signal useless and stalled the dashboard's auto-advance on
    # tracks with unknown duration.
    elsif src == "emergency" then "#{emergency_queue.is_ready()}"
    else "unknown"
    end)

# Master volume
server.register(namespace="audio", "volume",
  fun(v) -> begin volume.set(float_of_string(default=1.0, v)); "OK" end)

server.register(namespace="audio", "get_volume",
  fun(_) -> string.float(volume()))

# Stream Label (display name for the active Stream Selector URL)
server.register(namespace="audio", "stream_label",
  fun(l) -> begin stream_label.set(l); "OK" end)

server.register(namespace="audio", "get_stream_label",
  fun(_) -> stream_label())

# TRIM — per-source level fader (does NOT affect routing)
server.register(namespace="audio", "gain",
  fun(s) -> begin
    parts = string.split(separator=" ", s)
    if list.length(parts) >= 2 then
      src = list.nth(parts, 0)
      v = float_of_string(default=1.0, list.nth(parts, 1))
      if src == "automation" then automation_trim.set(v)
      elsif src == "live"     then live_trim.set(v)
      elsif src == "emergency" then emergency_trim.set(v)
      end
    end;
    "OK"
  end)

server.register(namespace="audio", "get_gain",
  fun(src) ->
    if src == "automation" then string.float(automation_trim())
    elsif src == "live"     then string.float(live_trim())
    elsif src == "emergency" then string.float(emergency_trim())
    else "unknown"
    end)

# BUS — routing gate per source (0.0=off, 1.0=on, floats ok for crossfade)
server.register(namespace="audio", "bus",
  fun(s) -> begin
    parts = string.split(separator=" ", s)
    if list.length(parts) >= 2 then
      src = list.nth(parts, 0)
      v = float_of_string(default=0.0, list.nth(parts, 1))
      if src == "automation" then automation_bus.set(v)
      elsif src == "live"     then live_bus.set(v)
      elsif src == "emergency" then emergency_bus.set(v)
      end
    end;
    "OK"
  end)

server.register(namespace="audio", "get_bus",
  fun(src) ->
    if src == "automation" then string.float(automation_bus())
    elsif src == "live"     then string.float(live_bus())
    elsif src == "emergency" then string.float(emergency_bus())
    else "unknown"
    end)

# Metadata (last received from any source that sends it)
server.register(namespace="audio", "get_meta",
  fun(_) -> begin
    t = meta_title()
    a = meta_artist()
    if a != "" and t != "" then "#{a} — #{t}"
    elsif t != "" then t
    elsif a != "" then a
    else ""
    end
  end)

# RMS: read from the rms() wrapper via its .rms method
server.register(namespace="audio", "get_rms",
  fun(_) -> string.float(rms_tap.rms()))

# ── DSP controls ──
def is_on(v) = v == "on" or v == "true" or v == "1" end
server.register(namespace="dsp", "norm",
  fun(v) -> begin dsp_norm_on.set(is_on(v)); "norm=#{dsp_norm_on()}" end)
server.register(namespace="dsp", "target",
  fun(v) -> begin dsp_norm_target.set(float_of_string(default=-23., v)); "target=#{dsp_norm_target()} LUFS" end)
server.register(namespace="dsp", "window",
  fun(v) -> begin dsp_norm_window.set(float_of_string(default=8., v)); "window=#{dsp_norm_window()}s" end)
server.register(namespace="dsp", "up",
  fun(v) -> begin dsp_norm_up.set(float_of_string(default=10., v)); "up=#{dsp_norm_up()}s" end)
server.register(namespace="dsp", "down",
  fun(v) -> begin dsp_norm_down.set(float_of_string(default=10., v)); "down=#{dsp_norm_down()}s" end)
server.register(namespace="dsp", "gain",
  fun(_) -> begin
    g = dsp_norm_src.gain()
    "#{string.float(dB_of_lin(g), decimal_places=2)} dB (lin #{string.float(g, decimal_places=5)})"
  end)
server.register(namespace="dsp", "status",
  fun(_) -> "norm=#{dsp_norm_on()} target=#{dsp_norm_target()}LUFS window=#{dsp_norm_window()}s up=#{dsp_norm_up()}s down=#{dsp_norm_down()}s | lim=always-on limit=-2.0dBFS release=0.3s")

# BENCH: crossfade ramp length (seconds) for server-side bus smoothing
server.register(namespace="audio", "xfade_time",
  fun(v) -> begin xfade_time.set(float_of_string(default=3., v)); "xfade_time=#{xfade_time()}s" end)

# Clear cached metadata (call when switching sources so stale titles don't persist)
server.register(namespace="audio", "clear_meta",
  fun(_) -> begin
    meta_title.set("");
    meta_artist.set("");
    "OK"
  end)

# Automation fallback status (observability probe).
# Returns "true" if the fallback playlist is active — either the connection is
# down (automation_src not ready) OR the stream is connected but silent past
# the blank.strip window (automation_watched not ready either way).
# "false" if automation is connected and producing real audio.
server.register(namespace="automation", "fallback_active",
  fun(_) -> if automation_watched.is_ready() then "false" else "true" end)

# Silence window before the fallback trips (seconds). Empty arg reads the
# current value; a number sets it (takes effect on the next frame, no restart).
server.register(namespace="automation", "blank_max",
  fun(v) -> begin
    if string.trim(v) != "" then
      automation_max_blank.set(float_of_string(default=5., v))
    end;
    "blank_max=#{automation_max_blank()}s"
  end)

# Emergency queue: skip current item.
server.register(namespace="emergency_queue", "skip",
  fun(_) -> begin
    log("emergency_queue.skip: skipping queue")
    emergency_queue.skip();
    "OK"
  end)

# play_now: push a file and play it immediately.
# Checks is_ready() BEFORE pushing to know whether the queue was already active.
server.register(namespace="emergency_queue", "play_now",
  fun(track_uri) -> begin
    was_ready = emergency_queue.is_ready()
    log("emergency_queue.play_now: path=#{track_uri} was_ready=#{was_ready}");
    emergency_queue.push(request.create(track_uri));
    if was_ready then
      emergency_queue.skip()
    end;
    "OK"
  end)

output.harbor(%ffmpeg(format="mp3", %audio(codec="libmp3lame")),
  format="audio/mpeg", burst=4096, port=8010, mount="monitor.mp3",
  headers=[("Access-Control-Allow-Origin", "*")], radio_safe)
# Build lacks the prometheus optional; hand-render text exposition via harbor.
prom_rms_val  = ref(0.0)
prom_lufs_val = ref(-70.0)

thread.run(every=1., fun () -> begin
  prom_rms_val.set(rms_tap.rms())
  prom_lufs_val.set(radio_safe.lufs())
end)

def prom_metrics_handler(_) =
  body = "# HELP liquidsoap_rms Radio safe output RMS level (linear 0.0-1.0)\n"
       ^ "# TYPE liquidsoap_rms gauge\n"
       ^ "liquidsoap_rms{source=\"radio_safe\"} #{prom_rms_val()}\n"
       ^ "# HELP liquidsoap_lufs Radio safe output integrated loudness (LUFS)\n"
       ^ "# TYPE liquidsoap_lufs gauge\n"
       ^ "liquidsoap_lufs{source=\"radio_safe\"} #{prom_lufs_val()}\n"
  http.response(content_type="text/plain; version=0.0.4", data=body)
end

harbor.http.register.simple(port=9099, method="GET", "/metrics", prom_metrics_handler)
