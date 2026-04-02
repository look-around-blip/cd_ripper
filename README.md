# Optical Ripper

`optical-ripper` is a Docker-based watcher for optical drives. It waits for a disc, asks you for a media title, and then processes the disc into a folder named from that title.

Supported workflows:

- Audio CD: rip tracks to WAV with `cdparanoia`
- Audio CD: optionally create MP3 copies with `ffmpeg`
- DVD-Video: attempt a full backup with `dvdbackup`
- Data disc: create a raw ISO image with `dd`

This project is designed for Linux hosts with a locally attached optical drive.

## Features

- Runs as a long-lived container with automatic disc detection
- Uses a human-provided media title as the output folder name
- Keeps the tray open after a successful eject, then resumes detection
- Stores logs and outputs on the host through bind mounts
- Works well for repeated batch ripping

## Requirements

- Linux host with Docker Engine and Docker Compose plugin
- Local optical drive exposed as `/dev/sr0`
- Permission to access Docker and the optical drive
- Enough free disk space for WAV, MP3, ISO, or DVD backup output

Host packages that are useful for troubleshooting:

- `cdparanoia`
- `cd-discid`
- `vlc`

## Project Layout

- `Dockerfile`: container image definition
- `docker-compose.yml`: default runtime configuration
- `ripper.sh`: main detection and processing loop
- `output/`: host output for WAV files, ISO files, and DVD backups
- `mp3/`: host output for MP3 copies
- `logs/`: host logs and title request files

## Quick Start

```bash
git clone <your-repo-url>
cd optical-ripper
mkdir -p output mp3 logs/title-requests
sudo docker compose up --build -d
sudo docker compose logs -f
```

When a disc is detected, the log prints the exact command to set the media title. Example:

```bash
printf '%s\n' 'Kind Of Blue' | sudo tee ./logs/title-requests/audio-f012420f.title.txt >/dev/null
```

After the title file is written, the rip starts automatically.

## How It Works

1. The container waits for media in the optical drive.
2. When a disc is detected, it identifies the disc type.
3. It pauses and waits for a title file to be written in `logs/title-requests/`.
4. It processes the disc into a folder named from that title.
5. It ejects the tray when the job finishes.
6. It waits for manual tray close or a new disc before probing again.

## Output Structure

Audio CD example:

```text
output/Kind_Of_Blue/
mp3/Kind_Of_Blue/
```

Inside the WAV output folder:

```text
track01.cdda.wav
track02.cdda.wav
...
```

Inside the MP3 output folder:

```text
track01.cdda.mp3
track02.cdda.mp3
...
```

Data disc example:

```text
output/Archive_Disc_01/disc.iso
```

DVD backup example:

```text
output/My_DVD_Title/
```

Each output folder also includes `.media-title.txt` with the original title string.

## Running

Start in the background:

```bash
sudo docker compose up --build -d
```

Watch logs:

```bash
sudo docker compose logs -f
```

Stop the service:

```bash
sudo docker compose down
```

Rebuild after code changes:

```bash
sudo docker compose up --build -d
```

## Configuration

The default configuration lives in `docker-compose.yml`.

Environment variables:

- `CD_DEVICE`: device path inside the container, default `/dev/cdrom`
- `OUTPUT_DIR`: path for WAV, DVD, and ISO output, default `/output`
- `MP3_DIR`: path for MP3 output, default `/mp3`
- `LOG_DIR`: path for logs, default `/logs`
- `LOG_FILE_NAME`: log filename, default `ripper.log`
- `POLL_INTERVAL`: polling interval in seconds, default `10`
- `EJECT_AFTER_RIP`: eject tray after a successful job, default `"true"`
- `CREATE_MP3`: create MP3 copies for audio CDs, default `"true"`
- `MP3_BITRATE`: MP3 bitrate, default `320k`
- `TITLE_REQUEST_DIR`: in-container directory for title request files, default `/logs/title-requests`
- `HOST_TITLE_REQUEST_DIR`: host-facing path shown in log messages, default `./logs/title-requests`
- `POST_EJECT_GRACE_PERIOD`: seconds to wait after eject before normal polling resumes, default `30`

## Operational Notes

- Audio CDs do not mount like normal filesystems. They are read as tracks from the optical device.
- Data-disc imaging is a raw copy. If the disc has unreadable sectors, the output image may also be affected.
- Commercial encrypted DVDs may require extra CSS-related libraries that are not included here.
- This project assumes one optical drive and one active disc-processing job at a time.

## Troubleshooting

No disc detected:

- Confirm the drive exists as `/dev/sr0` on the host
- Check that Docker has permission to access the device
- Try `cdparanoia -Q` on the host for audio CDs

Title file written but rip does not start:

- Confirm the filename exactly matches the one printed in the logs
- Confirm the file contains a single non-empty line
- Confirm you wrote to the host path, for example `./logs/title-requests/...`

Drive closes immediately after eject:

- Increase `POST_EJECT_GRACE_PERIOD`
- Confirm the host drive reports media-change events correctly

DVD backup fails:

- Inspect `sudo docker compose logs -f`
- Check whether the disc is encrypted
- Consider adding CSS-capable libraries if you need commercial DVD support

## Security and Permissions

This container requires direct access to the optical device. Review the device mappings in `docker-compose.yml` before running it on shared systems.

## License

This repository is released under the MIT License. See [LICENSE](LICENSE).
