# Tower One

This is a LiquidSoap dashboard orginally built for non-technical community radio staff. LiquidSoap runs on a early 2010s Mac Mini repurposesed as Debian server, and functions as an Icecast decoder and switches to a backup if the box disconnects from the stream or stays below the silence threshold. The Flask app dashboard allows for GUI switching between the primary audio feed to the Broadcast tower and a redunacy backup through a hardware fallback switch and a related python script. The app also contains basic mixer controls, crossfading, a fallback media library based on Winamp, and a monitor player.

## Tower One dashboard

![Tower One dashboard showing on-air monitoring, A/B failover, source controls, and the mixer](docs/tower-one-dashboard.png)

## Emergency fallback player

![Winamp-style emergency fallback player with transport controls, a three-track sample queue, and repeat enabled](docs/emergency-fallback-player.png)

Open **Edit Playlist** under **Source Control** to view the player. The screenshot uses sample track names.

## Run Tower One locally

### Requirements

- Python 3 with `venv` and `pip`
- Flask 3.1 or later (installed from `requirements.txt`)
- Liquidsoap with FFmpeg MP3 encoding support (tested with 2.4.7)
- A web browser

### macOS (Homebrew)

```sh
brew install python liquidsoap
```

### Linux (Debian or Ubuntu)

Download the full `.deb` for your distribution and architecture from the [Liquidsoap 2.4.7 release](https://github.com/savonet/liquidsoap/releases/tag/v2.4.7). The package includes FFmpeg. From the download directory, replace `liquidsoap-package.deb` with the downloaded filename.

```sh
sudo apt update
sudo apt install python3 python3-venv ./liquidsoap-package.deb
```

### Set up Python and start the services

From the Tower One repository root, install the Python dependencies.

```sh
python3 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
```

In the repository root, start the program feed in one terminal:

```sh
liquidsoap liquidsoap/origin.liq
```

In a second terminal, start the failover engine:

```sh
liquidsoap liquidsoap/tower.liq
```

In a third terminal, start the dashboard:

```sh
.venv/bin/python -m flask --app app/app.py run --host 127.0.0.1 --port 8080
```

Open http://127.0.0.1:8080 and press play. Once the program feed is buffered, the dashboard shows **program** and the stream plays a 440 Hz tone.

## Check failover and recovery

1. Stop the program feed with Ctrl+C in the first terminal. Once the input buffer drains, the dashboard shows its automatic fallback indicator and the stream plays an 880 Hz tone.
2. Restart the program feed in that terminal. The fallback indicator clears after the feed reconnects and buffers. The output returns to 440 Hz.

The engine prioritizes the upstream source through Liquidsoap's `fallback` operator. The upstream passes through `blank.strip`, which makes a connected feed ineligible after five seconds below −65 dBFS. Choose a silence window for your programming before adapting this bench. Short windows can interrupt intentional silence.

The local bench uses browser monitoring and simulated A/B hardware controls. To add tracks, use the dashboard upload or copy audio into `.tower-data/music` and rescan the library. Optional stream and hardware endpoints can be set in the environment. Run from the repository root so Liquidsoap and Flask share the same data directory. Keep the bench bound to localhost.


I used AI tools to help develop and document this project.
