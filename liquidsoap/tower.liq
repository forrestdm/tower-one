settings.harbor.bind_addrs.set(["127.0.0.1"])
settings.server.telnet.set(true)
settings.server.telnet.bind_addr.set("127.0.0.1")
settings.server.telnet.port.set(1236)

# Bench values keep the test short. A station should choose its own silence window.
program = input.http(id="program", timeout=3., "http://127.0.0.1:8100/program.mp3")
watched = blank.strip(
  id="program_silence",
  track_sensitive=false,
  max_blank=5.,
  threshold=-65.,
  buffer(buffer=2., max=10., program)
)
backup = sine(880.)
feed = fallback(track_sensitive=false, [watched, backup])

server.register(namespace="automation", "fallback_active",
  fun(_) -> if watched.is_ready() then "false" else "true" end)
output.harbor(%ffmpeg(format="mp3", %audio(codec="libmp3lame")), format="audio/mpeg", burst=4096, port=8010, mount="/monitor.mp3", feed)
