settings.harbor.bind_addrs.set(["127.0.0.1"])
output.harbor(%ffmpeg(format="mp3", %audio(codec="libmp3lame")), format="audio/mpeg", port=8100, mount="/program.mp3", sine(440.))
